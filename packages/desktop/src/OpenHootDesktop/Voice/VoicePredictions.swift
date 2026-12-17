import Foundation

/// A process-wide bound for overlapping model requests. The desktop still has one writer.
enum VoiceConcurrency {
    static let limit = bounded(Int(ProcessInfo.processInfo.environment["OPENHOOT_VOICE_CONCURRENCY"] ?? "") ?? 4)
    static func bounded(_ value: Int) -> Int { min(4, max(1, value)) }
    static let drainTime = Duration.milliseconds(1500)
}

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
    private let limit: Int

    init(limit: Int = VoiceConcurrency.limit) {
        self.limit = VoiceConcurrency.bounded(limit)
    }

    func stop() {
        for item in running {
            item.flight.resolve(accepted: false)
            item.deadline?.cancel()
            item.task.cancel()
        }
        running.removeAll()
    }

    private func release(_ flight: VoiceFlight) {
        guard let index = running.firstIndex(where: { $0.flight === flight }) else { return }
        running.remove(at: index).deadline?.cancel()
    }

    private func reserve() throws {
        try Task.checkCancellation()
        guard running.count >= limit else { return }
        guard let index = running.firstIndex(where: { $0.flight.retired }) else {
            throw VoiceServiceError.unavailable
        }
        // The socket pool releases a retired wire separately. Never hold a new
        // frame behind a defunct model task that is still unwinding its receive.
        let old = running.remove(at: index)
        old.deadline?.cancel()
        old.task.cancel()
    }

    func respond(
        _ request: VoiceModelRequest, model: any VoiceModel,
        progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion {
        guard let flight = request.flight, !flight.retired else { throw CancellationError() }
        try reserve()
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
            do { try await Task.sleep(for: VoiceConcurrency.drainTime) } catch { return }
            pending.task.cancel()
        }
    }
}

/// Each independent connection owns a single reader and its own previous_response_id.
/// Prewarming overlaps handshakes only. Every prediction is submitted once.
@MainActor
final class VoiceSockets {
    private var sockets: [VoiceSocket]
    private var generation = UUID()

    init(limit: Int = VoiceConcurrency.limit, makeSocket: @MainActor () -> VoiceSocket = { VoiceSocket() }) {
        sockets = (0..<VoiceConcurrency.bounded(limit)).map { _ in makeSocket() }
    }

    init(primary: VoiceSocket, secondary: VoiceSocket) {
        sockets = [primary, secondary]
    }

    func prepare(_ session: ChatGPTPlan.Session) {
        for socket in sockets { socket.prepare(session) }
    }

    /// Race only in-progress upgrades. No model request or picture is duplicated.
    /// Keep the losing connection warm for a subsequent superseding observation.
    func readyForSend(_ request: VoiceModelRequest, session: ChatGPTPlan.Session) async throws -> VoiceSocket {
        try Task.checkCancellation()
        guard request.flight?.retired != true else { throw CancellationError() }
        let epoch = generation
        let openings = sockets.compactMap { $0.opening(for: session) }
        if request.draft == nil, request.judge == nil, openings.count > 1,
            !sockets.contains(where: { !$0.busy && $0.ready })
        {
            let (signals, sink) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(openings.count))
            let listeners = openings.map { upgrade in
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
                if success || attempts == openings.count { break }
            }
            try Task.checkCancellation()
            guard generation == epoch, request.flight?.retired != true else { throw CancellationError() }
        }
        // A newer observation gets priority over a drain even with a one-wire pool.
        // Never interrupt an active prediction merely to free capacity.
        var delay = 5
        while sockets.allSatisfy({ $0.busy }) {
            if let oldest = sockets.compactMap({ socket in socket.drainingSince.map { ($0, socket) } })
                .min(by: { $0.0 < $1.0 })
            {
                oldest.1.close()
                VoiceDiagnostics.record("drain_preempted", count: sockets.count)
                break
            }
            try await Task.sleep(for: .milliseconds(delay))
            try Task.checkCancellation()
            guard generation == epoch, request.flight?.retired != true else { throw CancellationError() }
            delay = min(50, delay * 2)
        }
        return select(for: request, session: session)
    }

    func select(for request: VoiceModelRequest, session: ChatGPTPlan.Session) -> VoiceSocket {
        let spare = request.draft != nil || request.judge != nil
        var candidates = sockets.indices.filter { !sockets[$0].busy }
        if spare { candidates.reverse() }
        let selected =
            candidates.first(where: { sockets[$0].ready })
            ?? candidates.first(where: { sockets[$0].available }) ?? candidates.first ?? 0
        if spare { return sockets[selected] }
        if selected != 0 {
            sockets.swapAt(0, selected)
            VoiceDiagnostics.record("socket_promoted")
        }
        // A long run can outlive the unused connection. Rotate only the idle
        // spare alongside a real visual decision, with no timer or model send.
        if request.step != nil || request.lineTurn != nil {
            for spare in sockets.dropFirst() where !spare.busy && !spare.available {
                spare.prepare(session)
            }
        }
        return sockets[0]
    }

    func close() {
        generation = UUID()
        for socket in sockets { socket.close() }
    }
}
