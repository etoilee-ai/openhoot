import Foundation

/// The serial queue that owns a microphone's AVAudioEngine work. AVAudioEngine and Core Audio calls
/// can block without ever returning (2026-12-02: a route rebuild never came back from creating the
/// input node, and the App froze in `queue.sync`), so callers only enqueue and never wait. Work still
/// unfinished after its deadline makes the microphone unavailable until that work returns.
package final class AudioEngineQueue: @unchecked Sendable {
    package static let notResponding = AudioSourceError(AudioInputError.notResponding)

    private static let watchdog = DispatchQueue(label: "openhoot.microphone.watchdog")

    package let queue: DispatchQueue
    private let timeout: DispatchTimeInterval
    private let onTimeout: @Sendable () -> Void
    private let lock = NSLock()
    private var capture = 0
    private var needsStop = false
    private var failure: (@Sendable (AudioSourceError) -> Void)?
    private var lastWork = 0
    private var pending: Set<Int> = []
    private var expired: Set<Int> = []

    /// `onTimeout` runs once when the queue becomes unresponsive, even between captures.
    package init(
        queue: DispatchQueue, timeout: DispatchTimeInterval = .seconds(8),
        onTimeout: @escaping @Sendable () -> Void = {}
    ) {
        self.queue = queue
        self.timeout = timeout
        self.onTimeout = onTimeout
    }

    /// The caller starts a capture; earlier captures can no longer report a failure.
    package func begin(onFailure: @escaping @Sendable (AudioSourceError) -> Void) -> Int? {
        let accepted: Int? = lock.withLock {
            guard expired.isEmpty else { return nil }
            capture += 1
            needsStop = true
            failure = onFailure
            return capture
        }
        if accepted == nil { onFailure(Self.notResponding) }
        return accepted
    }

    /// Exactly one stop must drain for each open source, even if it already reported a failure.
    package func end() -> Bool {
        lock.withLock {
            guard needsStop else { return false }
            needsStop = false
            capture += 1
            failure = nil
            return true
        }
    }

    package func isActive(_ capture: Int) -> Bool {
        lock.withLock { self.capture == capture && failure != nil }
    }

    package func async(_ work: @escaping @Sendable () -> Void) {
        let id = register()
        queue.async { [self] in
            work()
            finish(id)
        }
    }

    /// Runs `work` that is already on the queue (a rebuild the queue scheduled itself) under the same
    /// deadline.
    package func run(for capture: Int, _ work: () -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard isActive(capture) else { return }
        let id = register()
        work()
        finish(id)
    }

    /// Reports `problem` once, and only while `capture` is still the caller's current capture.
    @discardableResult
    package func fail(_ capture: Int, _ problem: AudioSourceError) -> Bool {
        let report: (@Sendable (AudioSourceError) -> Void)? = lock.withLock {
            guard capture == self.capture, let failure else { return nil }
            self.failure = nil
            return failure
        }
        report?(problem)
        return report != nil
    }

    private func register() -> Int {
        let id: Int = lock.withLock {
            lastWork += 1
            pending.insert(lastWork)
            return lastWork
        }
        Self.watchdog.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.expire(id) }
        return id
    }

    private func finish(_ id: Int) {
        lock.withLock {
            pending.remove(id)
            expired.remove(id)
        }
    }

    private func expire(_ id: Int) {
        let (first, report): (Bool, (@Sendable (AudioSourceError) -> Void)?) = lock.withLock {
            guard pending.contains(id) else { return (false, nil) }
            let first = expired.isEmpty
            expired.insert(id)
            let report = failure
            failure = nil
            return (first, report)
        }
        if first { onTimeout() }
        report?(Self.notResponding)
    }
}
