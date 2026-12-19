import Foundation
import Synchronization

/// Identity of one settled intention. Never reactivate a retired permit, even
/// if the user returns to the same screen. Only the pipe writer runs off-main.
@MainActor
package final class SkydiveInputPermit {
    struct Withdrawn: Error {}
    private let open = Mutex(true)
    private var pending: (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation)?
    private var keyUp: (@MainActor (_ speechBegan: Bool) -> Void)?
    private weak var speechSuccessor: SkydiveInputPermit?

    nonisolated var allowsInput: Bool { open.withLock { $0 } }

    func hold() {
        guard allowsInput else { return }
        open.withLock { $0 = false }
        releaseKeys(speechBegan: true)
        pending = AsyncStream.makeStream()
    }

    func resolve(unchanged: Bool, successor: SkydiveInputPermit? = nil) {
        if !unchanged || pending != nil { open.withLock { $0 = unchanged } }
        if !unchanged, pending != nil { speechSuccessor = successor }
        if !unchanged { releaseKeys() }
        pending?.continuation.finish()
        pending = nil
    }

    /// Revoke a hold synchronously, before the next turn can press the same key.
    func armKeyRelease(_ release: @escaping @MainActor (_ speechBegan: Bool) -> Void) -> Bool {
        guard allowsInput, keyUp == nil else { return false }
        keyUp = release
        return true
    }

    func releaseKeys(speechBegan: Bool = false) {
        let release = keyUp
        keyUp = nil
        release?(speechBegan)
    }

    /// A speech correction can retire this writer while a release receipt is
    /// in flight. Only that receipt transfers, never permission to post input.
    func canReportRelease(to current: SkydiveInputPermit) -> Bool {
        speechSuccessor === current
    }

    func acceptsKeyRelease(current: SkydiveInputPermit, isCurrent: Bool, speechBegan: Bool) -> Bool {
        if self === current { return isCurrent && (allowsInput || (speechBegan && pending != nil)) }
        return speechBegan && canReportRelease(to: current)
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
        if changed {
            replaceInput(afterSpeech: true)
        } else {
            input.resolve(unchanged: true)
        }
    }

    func replaceInput(afterSpeech: Bool) {
        let next = SkydiveInputPermit()
        input.resolve(unchanged: false, successor: afterSpeech ? next : nil)
        resetInputFeedback()
        client.cancelBatch(ownedBy: input)
        input = next
    }
}
