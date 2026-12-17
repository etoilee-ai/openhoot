import Foundation

/// A prediction can return one candidate to the harness. Losing that right is
/// synchronous, even if the network takes longer to retire the physical request.
@MainActor
final class VoiceFlight {
    private(set) var retired = false
    private(set) var submitted = false
    private var resolved = false
    var onRetire: (@MainActor () -> Void)?
    var onAccept: (@MainActor () -> Void)?

    func sent() { submitted = true }

    func resolve(accepted: Bool) {
        guard !resolved else { return }
        resolved = true
        retired = !accepted
        let callback = accepted ? onAccept : onRetire
        onRetire = nil
        onAccept = nil
        callback?()
    }
}

/// Only inference may overlap. The caller still serializes the actual native
/// work, user reviews, observation ownership and history. The oldest obsolete
/// inference may finish on its own wire while a newer frame is being evaluated.
@MainActor
final class VoicePredictions {
    private struct Pending {
        let flight: VoiceFlight
        let task: Task<Void, Never>
        var deadline: Task<Void, Never>?
    }

    private var running: [Pending] = []
    private var capacity: AsyncStream<Void>.Continuation?

    func stop() {
        for item in running {
            item.flight.resolve(accepted: false)
            item.deadline?.cancel()
            item.task.cancel()
        }
        capacity?.finish()
        capacity = nil
    }

    private func release(_ flight: VoiceFlight) {
        guard let index = running.firstIndex(where: { $0.flight === flight }) else { return }
        running.remove(at: index).deadline?.cancel()
        capacity?.finish()
        capacity = nil
    }

    private func reserve() async throws {
        // There is only one caller waiting for a slot, never a queue of frames.
        while running.count >= 2 {
            try Task.checkCancellation()
            guard let oldest = running.first, oldest.flight.retired else { throw VoiceServiceError.unavailable }
            oldest.task.cancel()
            let (changes, signal) = AsyncStream<Void>.makeStream()
            capacity = signal
            var iterator = changes.makeAsyncIterator()
            _ = await iterator.next()
        }
        try Task.checkCancellation()
    }

    func respond(
        _ request: VoiceModelRequest, model: any VoiceModel,
        progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion {
        try await reserve()
        guard let flight = request.flight, !flight.retired else { throw CancellationError() }
        let (results, reply) = AsyncThrowingStream<VoiceCompletion, Error>.makeStream(
            bufferingPolicy: .bufferingOldest(1))
        if !running.isEmpty { VoiceDiagnostics.record("prediction_overlap") }
        let task = Task { @MainActor [weak self] in
            defer {
                self?.release(flight)
                reply.finish()
            }
            do {
                try Task.checkCancellation()
                let result = try await model.respond(request) { line in
                    if !flight.retired && !Task.isCancelled { progress(line) }
                }
                try Task.checkCancellation()
                if !flight.retired { reply.yield(result) }
            } catch {
                if !flight.retired { reply.finish(throwing: error) }
            }
        }
        running.append(Pending(flight: flight, task: task))
        var iterator = results.makeAsyncIterator()
        guard let result = try await iterator.next(), !Task.isCancelled else {
            withdraw(flight)
            throw CancellationError()
        }
        return result
    }

    func withdraw(_ flight: VoiceFlight) {
        flight.resolve(accepted: false)
        guard let index = running.firstIndex(where: { $0.flight === flight }) else { return }
        let pending = running[index]
        guard pending.deadline == nil else { return }
        guard flight.submitted else {
            pending.task.cancel()
            return
        }
        // A short drain preserves an already-warm socket. No repairs, retries,
        // cursor updates or UI output are legal once the consumer has moved on.
        running[index].deadline = Task {
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            pending.task.cancel()
        }
    }
}

/// Two independent Responses connections. A single socket owns a single
/// reader and its own previous_response_id. Switch only when the preferred
/// socket is occupied or has been closed. Never duplicate a model request.
@MainActor
final class VoiceSockets {
    private var primary: VoiceSocket
    private var secondary: VoiceSocket
    private var generation = UUID()

    init(primary: VoiceSocket = VoiceSocket(), secondary: VoiceSocket = VoiceSocket()) {
        self.primary = primary
        self.secondary = secondary
    }

    func prepare(_ session: ChatGPTPlan.Session) {
        primary.prepare(session)
        secondary.prepare(session)
    }

    /// Race only in-progress upgrades. No model request or picture is duplicated.
    /// Keep the losing connection warm for a subsequent superseding observation.
    func readyForSend(_ request: VoiceModelRequest, session: ChatGPTPlan.Session) async throws -> VoiceSocket {
        try Task.checkCancellation()
        guard request.flight?.retired != true else { throw CancellationError() }
        if request.draft == nil, request.judge == nil,
            let a = primary.opening(for: session), let b = secondary.opening(for: session)
        {
            let epoch = generation
            let (signals, sink) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(2))
            let listeners = [a, b].map { upgrade in
                Task {
                    do {
                        try await upgrade.value
                        sink.yield(true)
                    } catch {
                        sink.yield(false)
                    }
                }
            }
            defer {
                sink.finish()
                for listener in listeners { listener.cancel() }
            }
            var attempts = 0
            for await success in signals {
                attempts += 1
                if success || attempts == 2 { break }
            }
            try Task.checkCancellation()
            guard generation == epoch, request.flight?.retired != true else { throw CancellationError() }
        }
        // Two superseded speech drafts can still be unwinding their reads
        // when the final transcript arrives. Wait before choosing a socket.
        // Never resubmit a request or attach it to the retiring turn.
        let epoch = generation
        var delay = 5
        while primary.busy && secondary.busy {
            try await Task.sleep(for: .milliseconds(delay))
            try Task.checkCancellation()
            guard generation == epoch, request.flight?.retired != true else { throw CancellationError() }
            delay = min(50, delay * 2)
        }
        return select(for: request, session: session)
    }

    func select(for request: VoiceModelRequest, session: ChatGPTPlan.Session) -> VoiceSocket {
        if request.draft != nil || request.judge != nil {
            return secondary.busy ? primary : secondary
        }
        let faster = !primary.ready && secondary.ready
        if !secondary.busy && (primary.busy || faster || (!primary.available && secondary.available)) {
            swap(&primary, &secondary)
            VoiceDiagnostics.record("socket_promoted")
        }
        // A long run can outlive the unused connection. Rotate only the idle
        // spare alongside a real visual decision, with no timer or model send.
        if request.step != nil && !secondary.busy && !secondary.available {
            secondary.prepare(session)
        }
        return primary
    }

    func close() {
        generation = UUID()
        primary.close()
        secondary.close()
    }
}
