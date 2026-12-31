import Foundation

/// Owns a long dictation. Each piece uses its own isolated thread, even on a reused connection.
@MainActor
final class AstraSegmentReviewer {
    private typealias Session = WordReviewerProcess<AudioDraftOutput>
    private let tail: Session
    private let privacy: DictationReviewPrivacy
    private let mark: @Sendable (String) -> Void
    private var prefixes: [ObjectIdentifier: Session] = [:]
    private var cancelled = false

    init(privacy: DictationReviewPrivacy = .init(), mark: @escaping @Sendable (String) -> Void = { _ in }) {
        self.privacy = privacy
        self.mark = mark
        tail = Session(role: .segment, privacy: privacy, mark: mark)
    }

    deinit {
        tail.cancel()
        for session in prefixes.values { session.cancel() }
    }

    /// Reserve the release-critical connection before any prefix can borrow it. Sends no turn.
    func prepare() { tail.prepare() }

    func cancel() {
        cancelled = true
        tail.cancel()
        for session in prefixes.values { session.cancel() }
        prefixes.removeAll()
    }

    func review(
        pcm: Data, raw: String, terms: [String], previous: String, rawEnd: String, final: Bool
    ) async -> AudioDraftOutput? {
        guard !cancelled, !Task.isCancelled, AudioDraftOutput.validInput(pcm: pcm, raw: raw, terms: terms) else {
            if final { tail.cancel() }
            return nil
        }
        prepare()
        let session = final ? tail : Session(role: .segment, privacy: privacy, mark: mark)
        if !final { prefixes[ObjectIdentifier(session)] = session }
        defer { if !final { prefixes.removeValue(forKey: ObjectIdentifier(session)) } }
        let result = await session.run(timeout: nil) { exchange in
            try exchange.reviewSegment(
                pcm: pcm, raw: raw, terms: terms, previous: previous, rawEnd: rawEnd, final: final)
        }
        guard !cancelled, !Task.isCancelled, case .success(let draft) = result else { return nil }
        return draft
    }
}
