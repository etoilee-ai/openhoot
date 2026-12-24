import Foundation
import OpenHootContracts
import OpenHootInterface

/// Holds one microphone recording while proofreading is enabled. The helper has no cloud
/// client. Only an explicitly authorized scope can review a draft without reading it back.
@MainActor
package final class AstraDictationReview {
    typealias Result = DictationTranscript.AstraReview
    typealias Request = @MainActor (Data, String) async -> Result

    struct Session {
        let request: Request
        let cancel: @MainActor () -> Void
        var luna: QuickCheck?
    }

    /// A revoked check stays revoked even if the preference changes back mid-recording.
    @MainActor
    final class QuickCheck {
        let request: @MainActor (String, String) async -> Bool
        private let close: @MainActor () -> Void
        private let enabled: @MainActor () -> Bool
        private var revoked = false
        var active: Bool { !revoked && enabled() }

        init(
            request: @escaping @MainActor (String, String) async -> Bool,
            cancel: @escaping @MainActor () -> Void, enabled: @escaping @MainActor () -> Bool
        ) {
            self.request = request
            self.close = cancel
            self.enabled = enabled
        }

        func cancel() {
            guard !revoked else { return }
            revoked = true
            close()
        }
    }

    private let enabled: @MainActor () -> Bool
    private let prepare: @MainActor () -> Session
    private var session: Session?
    private var id: String?
    private var audio = Data()
    private var rawDraft: String?
    private var sealed = false
    private var deferPreparation = false
    private var pending: Task<Result, Never>?
    private var generation = UUID()

    package convenience init() {
        self.init(
            enabled: { UserDefaults.standard.bool(forKey: AppPreferences.astraDictationReviewKey) },
            prepare: {
                let reviewer = AstraWordReviewer()
                reviewer.prepare()
                var session = Session(request: reviewer.review, cancel: reviewer.cancel)
                if AppPreferences.mayReviewWithLuna() {
                    let luna = LunaWordReviewer()
                    luna.prepare()
                    session.luna = QuickCheck(
                        request: luna.shouldRelease, cancel: luna.cancel,
                        enabled: { AppPreferences.mayReviewWithLuna() })
                }
                return session
            })
    }

    init(enabled: @escaping @MainActor () -> Bool, prepare: @escaping @MainActor () -> Session) {
        self.enabled = enabled
        self.prepare = prepare
    }

    package func begin(id: String, deferPreparation: Bool = false) {
        cancel()
        guard !id.isEmpty, enabled() else { return }
        self.id = id
        self.deferPreparation = deferPreparation
    }

    package func append(_ pcm: Data, id: String) {
        guard self.id == id else { return }
        guard !sealed, pcm.count.isMultiple(of: 2), enabled() else { return cancel() }
        guard !pcm.isEmpty else { return }
        // Preparation has no access to audio or text. Never reuse a thread across recordings.
        if session == nil, !deferPreparation { session = prepare() }
        audio.append(pcm)
    }

    package func seal(id: String) {
        guard self.id == id else { return }
        sealed = true
    }

    /// The first complete result anchors the raw transcript even if local polish
    /// removes filler words or changes punctuation before the only insertion.
    package func stageDraft(_ text: String, id: String) {
        guard self.id == id, pending == nil else { return }
        guard sealed, enabled(), rawDraft == nil, !text.isEmpty else { return cancel() }
        rawDraft = text
    }

    package func cancel(id: String) {
        if self.id == id { cancel() }
    }

    package func cancelLuna() {
        session?.luna?.cancel()
        session?.luna = nil
    }

    private func releaseRecording() {
        cancelLuna()
        session?.cancel()
        session = nil
        audio = Data()
        rawDraft = nil
    }

    package func cancel() {
        generation = UUID()
        pending?.cancel()
        pending = nil
        id = nil
        releaseRecording()
        sealed = false
    }

    package func finish(
        id: String, text: String, risk: DictationRisk?, transcript: String?,
        permitted: @escaping @MainActor () -> Bool = { true }
    ) async -> DictationTranscript.AstraReview {
        guard id == self.id, pending == nil else { return .init(failure: .unavailable) }
        let token = generation
        defer { if generation == token { cancel() } }
        guard let risk, risk.score.isFinite, (0...1).contains(risk.score) else { return .init(failure: .unscored) }
        guard risk.shouldReview else { return .init(edits: []) }
        guard sealed, !audio.isEmpty, enabled(), permitted(), !Task.isCancelled else {
            return .init(failure: .unavailable)
        }
        guard let transcript, !transcript.isEmpty, !text.isEmpty,
            transcript.filter({ !$0.isWhitespace }).utf8.elementsEqual(
                (rawDraft ?? text).filter { !$0.isWhitespace }.utf8)
        else { return .init(failure: .invalid) }
        // Private captures defer even empty sessions until this draft is eligible.
        if deferPreparation { session = prepare() }
        guard let session else { return .init(failure: .unavailable) }
        // The gate sees the first pass and OpenHoot's final draft. Only the audio
        // reviewer receives PCM, and its edit anchors must match that draft.
        let raw = rawDraft ?? transcript
        rawDraft = nil
        let allowed: @MainActor () -> Bool = { [enabled] in enabled() && permitted() }
        let work = Task { [audio] in
            guard allowed(), !Task.isCancelled else { return Result(failure: .unavailable) }
            guard let luna = session.luna, luna.active else { return await session.request(audio, text) }
            return await Self.parallelReview(
                audio: audio, text: text, raw: raw, request: session.request, luna: luna, enabled: allowed)
        }
        pending = work
        audio = Data()
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard generation == token, allowed(), !Task.isCancelled, !work.isCancelled else {
            return .init(failure: .unavailable)
        }
        guard result.failure == nil, !result.edits.isEmpty else { return result }
        let edits = result.edits.filter {
            $0.original != $0.replacement && Self.matchesWholeSpan($0.original, in: text)
        }
        return .init(edits: edits, returnedCount: result.returnedCount)
    }

    /// A wait or a failed text check never completes the review. Yield only terminal
    /// decisions and close the stream before exposing the winner to the editor.
    private static func parallelReview(
        audio: Data, text: String, raw: String, request: @escaping Request,
        luna: QuickCheck, enabled: @escaping @MainActor () -> Bool
    ) async -> Result {
        let (results, replies) = AsyncStream<Result>.makeStream()
        let astraTask = Task {
            guard enabled(), !Task.isCancelled else {
                replies.yield(.init(failure: .unavailable))
                return
            }
            let result = await request(audio, text)
            if !Task.isCancelled { replies.yield(result) }
        }
        let lunaTask = Task {
            guard !Task.isCancelled, enabled(), luna.active, await luna.request(raw, text),
                !Task.isCancelled, luna.active
            else { return }
            replies.yield(.lunaRelease)
        }
        defer {
            replies.finish()
            astraTask.cancel()
            lunaTask.cancel()
        }
        for await result in results {
            if result.releasedByLuna && !luna.active { continue }
            return result
        }
        return .init(failure: .unavailable)
    }

    /// Require the exact quote in the verified draft. A partial Latin word
    /// could otherwise turn a spelling correction into a different word.
    private static func matchesWholeSpan(_ quote: String, in draft: String) -> Bool {
        guard !quote.isEmpty, quote.first?.isWhitespace == false, quote.last?.isWhitespace == false,
            let range = draft.range(of: quote, options: .literal),
            range == draft.range(of: quote, options: [.literal, .backwards]),
            range.lowerBound.samePosition(in: draft) != nil, range.upperBound.samePosition(in: draft) != nil
        else { return false }
        func word(_ c: Character?) -> Bool {
            guard let c, c.isASCII else { return false }
            return c.isLetter || c.isNumber || c == "_"
        }
        if word(quote.first) && word(draft[..<range.lowerBound].last) { return false }
        if word(quote.last) && word(draft[range.upperBound...].first) { return false }
        return true
    }
}
