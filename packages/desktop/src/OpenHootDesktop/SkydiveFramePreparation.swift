import Foundation

/// One worker per observer. The capture stream owns the latest sample, so a
/// busy worker never has to queue pixels or process intervening frames.
@MainActor
final class SkydiveFramePreparation {
    private struct Key: Equatable {
        let context: UUID
        let window: SkydiveLiveFrames.Window
        let image: ObjectIdentifier
        let capturedAt: ContinuousClock.Instant

        init(_ frame: SkydiveLiveFrames.Frame, context: UUID) {
            self.context = context
            window = .init(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
            image = ObjectIdentifier(frame.image)
            capturedAt = frame.capturedAt
        }
    }

    private var last: Key?
    private var worker: Task<Void, Never>?
    private var wake: Task<Void, Never>?
    private var ticket: UUID?
    private var next = ContinuousClock.now
    var ready: Bool { worker == nil && .now >= next }

    /// A frame can arrive while the encoder is busy or throttled. Re-sample
    /// the stream once when it is free instead of queuing frames or waiting
    /// for another AX poll to notice the last change.
    func whenReady(_ sample: @escaping @MainActor () -> Void) {
        guard !ready else { return sample() }
        guard wake == nil else { return }
        wake = Task { [weak self, worker, next] in
            await worker?.value
            guard !Task.isCancelled else { return }
            do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
            guard !Task.isCancelled, let self else { return }
            wake = nil
            sample()
        }
    }

    func submit(
        _ frame: SkydiveLiveFrames.Frame, context: UUID,
        work: @escaping @MainActor () async -> Void
    ) {
        let key = Key(frame, context: context)
        // Keep the identity after the cached content expires. A stationary
        // window should not trigger another background recognition pass.
        guard ready, key != last else { return }
        last = key
        next = .now + .milliseconds(180)
        let id = UUID()
        ticket = id
        worker = Task(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            await work()
            if self?.ticket == id { self?.worker = nil }
        }
    }

    func join(_ frame: SkydiveLiveFrames.Frame, context: UUID) async {
        guard let worker, last == Key(frame, context: context) else { return }
        await worker.value
    }

    func reset() {
        wake?.cancel()
        wake = nil
        worker?.cancel()
        worker = nil
        last = nil
        ticket = nil
        next = .now
    }
}
