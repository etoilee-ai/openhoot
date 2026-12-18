import Foundation
import Synchronization

/// Identity of one settled intention. Never reactivate a retired permit, even
/// if the user returns to the same screen. Only the pipe writer runs off-main.
@MainActor
package final class SkydiveInputPermit {
    struct Withdrawn: Error {}
    private let open = Mutex(true)
    private var pending: (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation)?
    private var keyUp: (@MainActor () -> Void)?

    nonisolated var allowsInput: Bool { open.withLock { $0 } }

    func hold() {
        guard allowsInput else { return }
        open.withLock { $0 = false }
        releaseKeys()
        pending = AsyncStream.makeStream()
    }

    func resolve(unchanged: Bool) {
        if !unchanged || pending != nil { open.withLock { $0 = unchanged } }
        if !unchanged { releaseKeys() }
        pending?.continuation.finish()
        pending = nil
    }

    /// Revoke a hold synchronously, before the next turn can press the same key.
    func armKeyRelease(_ release: @escaping @MainActor () -> Void) -> Bool {
        guard allowsInput, keyUp == nil else { return false }
        keyUp = release
        return true
    }

    func releaseKeys() {
        let release = keyUp
        keyUp = nil
        release?()
    }

    /// There is one foreground writer. Observations never wait on speech.
    func wait() async -> Bool {
        while let pending, !Task.isCancelled {
            for await _ in pending.stream {}
        }
        return allowsInput && !Task.isCancelled
    }
}

extension SkydiveDesktopServer {
    package func speechBegan() {
        input.hold()
    }

    package func inputSettled(changed: Bool) {
        input.resolve(unchanged: !changed)
        if changed {
            resetInputFeedback()
            client.cancelBatch(ownedBy: input)
            input = SkydiveInputPermit()
        }
    }
}
