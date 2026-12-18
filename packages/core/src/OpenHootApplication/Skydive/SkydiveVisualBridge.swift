import Foundation
import OpenHootContracts

/// A single visual decision at a time. Only the desktop can resolve the
/// frame ID to an approved image. The helper never sees the account token.
@MainActor
final class SkydiveVisualBridge {
    private struct Pending {
        let epoch: UInt64
        let command: UUID
        let ticket: UUID
        let stream: AsyncStream<SkydiveVisualPart>.Continuation
        let timeout: Task<Void, Never>
        var bytes = 0
    }

    private let id: UUID
    private let send: (SkydiveEvent) -> Void
    private var pending: Pending?
    private var retryAt: ContinuousClock.Instant?
    private struct Interrupted: Error {}

    init(id: UUID, send: @escaping (SkydiveEvent) -> Void) {
        self.id = id
        self.send = send
    }

    func receive(_ part: SkydiveVisualPart, epoch: UInt64, command: UUID, ticket: UUID) {
        guard let request = pending, request.epoch == epoch, request.command == command, request.ticket == ticket else {
            return
        }
        if case .delta(let text) = part {
            guard !text.isEmpty, text.utf8.count <= 131_072 - request.bytes else {
                cancel()
                return
            }
            pending?.bytes += text.utf8.count
            if case .dropped = request.stream.yield(part) { cancel() }
            return
        }
        pending = nil
        request.timeout.cancel()
        request.stream.yield(part)
        request.stream.finish()
    }

    func cancel() {
        guard let request = pending else { return }
        pending = nil
        request.timeout.cancel()
        request.stream.finish()
        send(.cancelVisualDecision(id, epoch: request.epoch, ticket: request.ticket))
    }

    func stream(
        frameID: String?, epoch: UInt64, command: UUID, fallback: @escaping SkydiveServices.ControlStream
    ) -> SkydiveServices.ControlStream {
        guard let frameID, retryAt.map({ $0 <= .now }) ?? true else { return fallback }
        return { [self] instructions, goal, view, delta in
            try Task.checkCancellation()
            cancel()
            // The direct socket can resolve only the latest frame ID. A visual
            // comparison travels together on the same provider's control lane.
            if view.before != nil { return try await fallback(instructions, goal, view, delta) }
            let ticket = UUID()
            let channel = AsyncStream<SkydiveVisualPart>.makeStream(bufferingPolicy: .bufferingOldest(256))
            let timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(40)) } catch { return }
                if self?.pending?.ticket == ticket { self?.cancel() }
            }
            pending = Pending(
                epoch: epoch, command: command, ticket: ticket, stream: channel.continuation, timeout: timeout)
            defer { if pending?.ticket == ticket { cancel() } }
            send(
                .visualDecision(
                    id, epoch: epoch, command: command, ticket: ticket, frameID: frameID,
                    instructions: instructions, goal: goal))
            var received = ""
            for await part in channel.stream {
                try Task.checkCancellation()
                switch part {
                case .delta(let text):
                    try delta(text)
                    received += text
                case .completed where !received.isEmpty:
                    return received
                case .usageLimit:
                    throw SkydiveCodexIssue.usageLimit
                case .unavailable where received.isEmpty:
                    // Only a failure before generation can fall back. A drag
                    // may already have run after the first complete line.
                    retryAt = .now + .seconds(30)
                    return try await fallback(instructions, goal, view, delta)
                default:
                    throw Interrupted()
                }
            }
            throw CancellationError()
        }
    }
}
