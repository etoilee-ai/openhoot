import Carbon.HIToolbox
import Foundation
import OpenHootContracts
import OpenHootInterface
import Synchronization

/// Shared by one recording's microphone, context, reviewers and dictionary learning.
/// Once observed, Secure Input rules out the entire recording, even after focus moves back.
final class DictationReviewPrivacy: Sendable {
    private let secure: @Sendable () -> Bool
    private let blocked = Mutex(false)

    init(secure: @escaping @Sendable () -> Bool = { IsSecureEventInputEnabled() }) {
        self.secure = secure
    }

    func allowsReview() -> Bool {
        blocked.withLock {
            if !$0 { $0 = secure() }
            return !$0
        }
    }
}

/// Holds one microphone recording while proofreading is enabled. The helper has no cloud
/// client. An editor may accept a draft without providing readback.
@MainActor
package final class AstraDictationReview {
    typealias Result = DictationTranscript.AstraReview
    typealias Request = @MainActor (Data, String, ProofreadingDictionary.Matches) async -> Result

    struct Session {
        let request: Request
        let cancel: @MainActor () -> Void
    }

    struct SegmentSession {
        let generate: AudioDraftSegments.Generate
        let cancel: @MainActor () -> Void

        @MainActor static func live(_ timing: ContextTiming?, privacy: DictationReviewPrivacy) -> Self {
            let reviewer = AstraSegmentReviewer(privacy: privacy) { timing?.reviewer("segment", $0) }
            reviewer.prepare()
            return Self(
                generate: { part in
                    await reviewer.review(
                        pcm: part.pcm, raw: part.raw, terms: part.terms, previous: part.previous,
                        rawEnd: part.rawEnd, final: part.final)
                }, cancel: reviewer.cancel)
        }
    }

    private let prepareSegments: @MainActor (ContextTiming?, DictationReviewPrivacy) -> SegmentSession
    private var segments: AudioDraftSegments?
    private var segmentSession: SegmentSession?
    private var early: Task<Result, Never>?
    private let preference: @MainActor () -> Bool
    private let secure: @Sendable () -> Bool
    private var privacy = DictationReviewPrivacy()
    private var enabled: @MainActor () -> Bool {
        { [preference, privacy] in privacy.allowsReview() && preference() }
    }
    private let prepare: @MainActor (ContextTiming?, Bool, DictationReviewPrivacy) -> Session
    private var privateDelivery = false
    package var usesFullReview: Bool { !privateDelivery && session != nil }
    private var session: Session?
    private var id: String?
    private var audio = Data()
    private var rawDraft: String?
    private var sealed = false
    private var deferPreparation = false
    private var pending: Task<Result, Never>?
    private var generation = UUID()
    private var temporary: TemporaryDictionary?
    package var contextTrace: ContextTrace? { temporary?.trace }

    package init() {
        preference = { AppPreferences.proofreadingEnabled() }
        secure = { IsSecureEventInputEnabled() }
        prepareSegments = SegmentSession.live
        prepare = { timing, ordinary, privacy in
            let reviewer = AstraWordReviewer(ordinary: ordinary, privacy: privacy) { timing?.reviewer("astra", $0) }
            reviewer.prepare()
            return Session(
                request: { pcm, text, matches in
                    await reviewer.review(
                        pcm: pcm, transcript: text, hints: matches.spellings,
                        dictionaryMatches: matches.dictionaryMatches)
                }, cancel: reviewer.cancel)
        }
    }

    init(
        enabled: @escaping @MainActor () -> Bool,
        prepare: @escaping @MainActor () -> Session,
        prepareSegments: (@MainActor (ContextTiming?) -> SegmentSession)? = nil,
        secure: @escaping @Sendable () -> Bool = { false }
    ) {
        self.prepareSegments = { timing, privacy in
            prepareSegments?(timing) ?? SegmentSession.live(timing, privacy: privacy)
        }
        self.secure = secure
        preference = enabled
        self.prepare = { _, _, _ in prepare() }
    }

    package func begin(id: String, deferPreparation: Bool = false, origin: CaptureOrigin? = nil) {
        let windowOnly = deferPreparation && origin != nil && AppPreferences.mayReadFrontWindow()
        begin(id: id, deferPreparation: deferPreparation, windowOnly: windowOnly) {
            guard let origin else { return nil }
            if windowOnly {
                return TemporaryDictionary(origin: origin, trace: nil, windowOnly: true, privacy: privacy) {
                    [enabled] in
                    enabled() && AppPreferences.mayReadFrontWindow()
                }
            }
            guard AppPreferences.mayExtractVisibleBody() else { return nil }
            let trace = UserDefaults.standard.bool(forKey: "openhoot.contextTermDiagnostics") ? ContextTrace() : nil
            return TemporaryDictionary(origin: origin, trace: trace, privacy: privacy) { [enabled] in
                enabled() && AppPreferences.mayExtractVisibleBody()
            }
        }
    }

    func begin(
        id: String, deferPreparation: Bool = false, windowOnly: Bool = false,
        makeContext: () -> TemporaryDictionary?
    ) {
        cancel()
        privacy = DictationReviewPrivacy(secure: secure)
        guard !id.isEmpty, enabled() else { return }
        self.id = id
        self.deferPreparation = deferPreparation
        privateDelivery = deferPreparation
        // A deferred capture can start local OCR, never early extraction or audio review.
        if !deferPreparation || windowOnly { temporary = makeContext() }
    }

    package func canReview(id: String) -> Bool {
        self.id == id && enabled()
    }

    package func makeLearning(enabled: @escaping @MainActor () -> Bool) -> DictionaryLearning {
        DictionaryLearning(privacy: privacy, enabled: enabled)
    }

    /// Audio review uses this recording's first pass, never a screen reading.
    package func hasReviewDraft(id: String) -> Bool {
        self.id == id && sealed && !deferPreparation && enabled() && rawDraft?.isEmpty == false
            && session != nil
    }

    package func append(_ pcm: Data, id: String) {
        guard self.id == id else { return }
        guard !sealed, pcm.count.isMultiple(of: 2), enabled() else { return cancel() }
        guard !pcm.isEmpty else { return }
        // Preparation has no access to audio or text. Never reuse a thread across recordings.
        if session == nil, !deferPreparation {
            session = prepare(temporary?.trace?.timing, !privateDelivery, privacy)
            temporary?.recordingStarted()
        }
        audio.append(pcm)
    }

    /// Only stable, microphone-only checkpoints carry an exact audio boundary.
    /// Live captions can still change and must never reach this path.
    package func stagePrefix(
        _ prefix: DictationTranscript.ReviewPrefix, id: String, dictionary: ProofreadingDictionary,
        permitted: @escaping @MainActor () -> Bool
    ) {
        guard self.id == id, !sealed, usesFullReview, enabled(), permitted(),
            prefix.endSample > 0, prefix.endSample <= audio.count / 2, !prefix.text.isEmpty
        else { return }
        let trace = contextTrace
        let parts = segments ?? AudioDraftSegments()
        let worker = segmentSession ?? prepareSegments(trace?.timing, privacy)
        segments = parts
        segmentSession = worker
        let nearby = dictionary.allowedTemporaryHints(temporary?.recordingCandidates ?? [])
        let terms = ProofreadingDictionary.concurrentMatches(
            draft: prefix.text, saved: dictionary.enabledSpellings, nearby: nearby)
        parts.stage(
            prefix, audio: audio, terms: terms.spellings, enabled: { [enabled] in enabled() && permitted() },
            generate: { part in
                trace?.timing.mark("prefix")
                trace?.entry.reviewPrefixes = (trace?.entry.reviewPrefixes ?? 0) + 1
                return await worker.generate(part)
            })
    }

    package func seal(
        id: String, dictionary: ProofreadingDictionary? = nil, includeSaved: Bool = false,
        deliver: (@MainActor ([String], [String]) -> Void)? = nil
    ) {
        guard self.id == id, !sealed else {
            deliver?([], [])
            return
        }
        guard privacy.allowsReview() else {
            cancel()
            deliver?([], [])
            return
        }
        temporary?.trace?.timing.mark("stop")
        sealed = true
        segments?.seal()
        guard let temporary, let dictionary, let deliver, enabled(), usesFullReview else {
            self.temporary?.seal()
            deliver?([], [])
            return
        }
        temporary.seal(hasSaved: includeSaved && dictionary.hasEnabledTerms) { [weak self] names in
            guard let names, let self, self.id == id, enabled(), usesFullReview else {
                deliver([], [])
                return
            }
            let words = dictionary.localVocabulary(names, includeSaved: includeSaved)
            InputDiagnostics.record(
                "context", "firstPassHints=\(words.context.count) saved=\(words.saved.count)")
            deliver(words.context, words.saved)
        }
    }

    /// A newly concealed paste cannot use the ordinary context or dictionary.
    package func discardContext() {
        guard pending == nil, early == nil, segments == nil else { return cancel() }
        guard !privateDelivery else { return }
        privateDelivery = true
        clearContext()
    }

    package func clearContext() {
        temporary?.cancel()
        temporary = nil
    }

    /// The first complete result anchors the raw transcript even if local polish
    /// removes filler words or changes punctuation before the only insertion.
    package func stageDraft(
        _ text: String, id: String, dictionary: ProofreadingDictionary? = nil,
        permitted: @escaping @MainActor () -> Bool = { true },
        onComplete: (@MainActor (String) -> Void)? = nil
    ) {
        guard self.id == id, pending == nil, early == nil else { return }
        guard sealed, enabled(), rawDraft == nil, !text.isEmpty else { return cancel() }
        rawDraft = text
        temporary?.trace?.timing.mark("firstPass")
        temporary?.trace?.entry.firstPassCharacters = text.count
        guard let dictionary, usesFullReview, let session, permitted() else { return }
        // Do not wait for local polish, clipboard delivery, or pending term extraction.
        // Only a validated delivery can consume the result or teach the dictionary.
        early = Task { [enabled, temporary, audio, segments, segmentSession] in
            let allowed: @MainActor () -> Bool = { enabled() && permitted() }
            guard allowed(), !Task.isCancelled else { return .init(failure: .unavailable) }
            let hints = Self.spellings(in: text, dictionary: dictionary, temporary: temporary)
            let trace = temporary?.trace
            let start = DispatchTime.now().uptimeNanoseconds
            let result: Result
            let complete: Bool
            if let segments, segments.hasParts, let segmentSession {
                await segments.finish(
                    audio: audio, raw: text, terms: hints.spellings, enabled: allowed,
                    generate: { part in
                        trace?.timing.mark("tail")
                        trace?.entry.tailMS = part.pcm.count / 32
                        return await segmentSession.generate(part)
                    })
                guard let draft = segments.snapshot(raw: text), !draft.text.isEmpty else {
                    return .init(failure: .model)
                }
                trace?.entry.segmentsComplete = draft.complete
                complete = draft.complete
                result = !draft.complete && draft.text == text ? .init(edits: []) : .init(polishedText: draft.text)
            } else {
                guard allowed(), !Task.isCancelled else { return .init(failure: .unavailable) }
                result = await session.request(audio, text, hints)
                complete = true
            }
            guard allowed(), !Task.isCancelled else { return .init(failure: .unavailable) }
            trace?.timing.mark("reviewReady")
            trace?.entry.astraMS = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            // Partial assemblies and legacy edit lists still require the local draft.
            if complete, let revision = result.polishedText { onComplete?(revision) }
            return result
        }
    }

    package func cancel(id: String) {
        if self.id == id { cancel() }
    }

    /// Called only after an editor confirmed the direct insertion. No second model turn.
    package func confirmDelivery(id: String, text: String, learning: DictionaryLearning?) {
        guard self.id == id, usesFullReview, enabled(), let rawDraft else { return }
        temporary?.trace?.compare(raw: rawDraft, draft: text)
        learning?.stage(
            original: rawDraft, context: temporary?.lines() ?? [], privateNames: [], edits: [],
            candidates: temporary?.candidates ?? [])
    }

    private func releaseRecording() {
        early?.cancel()
        early = nil
        segments?.cancel()
        segments = nil
        segmentSession?.cancel()
        segmentSession = nil
        clearContext()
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
        dictionary: ProofreadingDictionary? = nil, learning: DictionaryLearning? = nil,
        permitted: @escaping @MainActor () -> Bool = { true }
    ) async -> DictationTranscript.AstraReview {
        guard id == self.id, pending == nil else { return .init(failure: .unavailable) }
        let token = generation
        defer { if generation == token { cancel() } }
        guard let risk, risk.isValid else { return .init(failure: .unscored) }
        guard sealed, !audio.isEmpty, enabled(), permitted(), !Task.isCancelled else {
            return .init(failure: .unavailable)
        }
        guard !text.isEmpty else { return .init(failure: .invalid) }
        let raw: String
        if deferPreparation {
            // The helper supplied one unpolished draft. Compare the paste with
            // that exact final text before preparing a session at either risk level.
            guard rawDraft == nil, let transcript, transcript.utf8.elementsEqual(text.utf8) else {
                return .init(failure: .invalid)
            }
            raw = text
            session = prepare(nil, false, privacy)
        } else if !risk.shouldReview {
            // The owner received this recording's first pass before local polish.
            // No transcript is repeated in a below-threshold final packet.
            guard hasReviewDraft(id: id) else { return .init(edits: []) }
            guard transcript == nil, let rawDraft else { return .init(failure: .invalid) }
            raw = rawDraft
        } else {
            guard let transcript, !transcript.isEmpty,
                transcript.filter({ !$0.isWhitespace }).utf8.elementsEqual(
                    (rawDraft ?? text).filter { !$0.isWhitespace }.utf8)
            else { return .init(failure: .invalid) }
            raw = rawDraft ?? transcript
        }
        guard let session else { return .init(failure: .unavailable) }
        rawDraft = nil
        let allowed: @MainActor () -> Bool = { [enabled] in enabled() && permitted() }
        let work = Task { [audio, deferPreparation, temporary, privateDelivery, early] in
            guard allowed(), !Task.isCancelled else { return Result(failure: .unavailable) }
            return await Self.review(
                audio: audio, text: text, raw: raw, temporary: deferPreparation ? nil : temporary,
                deferredWindow: deferPreparation ? temporary : nil,
                dictionary: privateDelivery ? nil : dictionary, learning: privateDelivery ? nil : learning,
                session: session, privateDelivery: privateDelivery, early: early,
                enabled: allowed)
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
        return result
    }

    nonisolated static func validated(_ result: Result, in text: String) -> Result {
        if result.polishedText == text { return .init(edits: []) }
        guard result.failure == nil, !result.edits.isEmpty else { return result }
        let edits = result.edits.filter { edit in
            guard edit.original != edit.replacement, let span = edit.range(in: text) else { return false }
            return isWholeSpan(span, in: text)
                || isExplicitSpaceSpan(span, in: text, edit: edit, edits: result.edits)
        }
        return .init(edits: edits, returnedCount: result.returnedCount)
    }

    private static func spellings(
        in text: String, dictionary: ProofreadingDictionary?, temporary: TemporaryDictionary?
    ) -> ProofreadingDictionary.Matches {
        let names = dictionary?.allowedTemporaryHints(temporary?.candidates ?? []) ?? []
        let matches = ProofreadingDictionary.concurrentMatches(
            draft: text, saved: dictionary?.enabledSpellings ?? [], nearby: names)
        recordHints(matches, nearby: names, trace: temporary?.trace)
        return matches
    }

    /// Reuse the first-pass turn when available. A deferred editor starts only after verification.
    static func review(
        audio: Data, text: String, raw: String, temporary: TemporaryDictionary? = nil,
        deferredWindow: TemporaryDictionary? = nil,
        dictionary: ProofreadingDictionary? = nil, learning: DictionaryLearning? = nil, session: Session,
        privateDelivery: Bool = false, early: Task<Result, Never>? = nil,
        enabled: @escaping @MainActor () -> Bool
    ) async -> Result {
        guard enabled(), !Task.isCancelled else { return .init(failure: .unavailable) }
        let trace = privateDelivery ? nil : temporary?.trace
        trace?.entry.verifiedLines = temporary?.lines().count ?? 0
        trace?.compare(raw: raw, draft: text)
        let response: Result
        if let early {
            response = await withTaskCancellationHandler {
                await early.value
            } onCancel: {
                early.cancel()
            }
        } else {
            let matches: ProofreadingDictionary.Matches
            if privateDelivery {
                let names = await deferredWindow?.deferredNames() ?? []
                deferredWindow?.cancel()
                matches = .init(spellings: names)
            } else {
                matches = spellings(in: text, dictionary: dictionary, temporary: temporary)
            }
            guard enabled(), !Task.isCancelled else { return .init(failure: .unavailable) }
            let started = DispatchTime.now().uptimeNanoseconds
            response = await session.request(audio, text, matches)
            trace?.entry.astraMS = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        }
        guard enabled(), !Task.isCancelled else { return .init(failure: .unavailable) }
        let result = validated(response, in: text)
        trace?.update {
            $0.astraProposed = result.returnedCount
            $0.astraEditCount = result.changeCount
            $0.proposed = result.returnedCount
            if result.failure == nil { $0.valid = result.changeCount }
        }
        if !privateDelivery {
            InputDiagnostics.record(
                "review",
                "proposed=\(result.returnedCount ?? 0) valid=\(result.changeCount) revision=\(result.polishedText != nil)"
            )
        }
        if !privateDelivery, result.failure == nil, let learning, dictionary != nil {
            learning.stage(
                original: text, context: temporary?.lines() ?? [], privateNames: [],
                edits: result.edits, candidates: temporary?.candidates ?? [])
        }
        temporary?.cancel()
        return result
    }

    static func recordHints(_ matches: ProofreadingDictionary.Matches, nearby: [String], trace: ContextTrace?) {
        InputDiagnostics.record(
            "context", "audioSpellings=\(matches.spellings.count) newHints=\(matches.nearby.count)")
        trace?.update {
            let visible = Set($0.extracted).intersection(nearby)
            $0.astraHints = matches.spellings.filter(visible.contains)
            $0.astraTotal = matches.spellings.count
            $0.matchedDictionaryCount = matches.dictionaryMatches.count
            $0.matchedScreenTerms = matches.dictionaryMatches.filter(visible.contains)
        }
    }

    // Resolve the full literal range first and pass it unchanged
    // to DictationCorrections. Never guess a missing space or rewrite a proposal.
    private nonisolated static func isExplicitSpaceSpan(
        _ range: Range<String.Index>, in draft: String, edit: Result.Edit, edits: [Result.Edit]
    ) -> Bool {
        let source = draft[range]
        let leading = source.first == " "
        let trailing = source.last == " "
        guard leading || trailing,
            edit.replacement.first?.isWhitespace == false,
            edit.replacement.last?.isWhitespace == false,
            Result.Edit(original: edit.original, replacement: edit.replacement).range(in: draft) == range
        else { return false }

        let lower = leading ? draft.index(after: range.lowerBound) : range.lowerBound
        let upper = trailing ? draft.index(before: range.upperBound) : range.upperBound
        guard lower < upper, isWholeSpan(lower..<upper, in: draft) else { return false }

        // A removed space may only join two ideographic letters. Exclude
        // compound graphemes, marks, numeric symbols and formatted text.
        func ideograph(_ c: Character?) -> Bool {
            guard let c, c.unicodeScalars.count == 1, let p = c.unicodeScalars.first?.properties
            else { return false }
            return p.isIdeographic && p.generalCategory == .otherLetter && p.numericType == nil
        }
        let before = draft[..<range.lowerBound].last
        let after = draft[range.upperBound...].first
        if leading && !(ideograph(before) && ideograph(edit.replacement.first)) { return false }
        if trailing && !(ideograph(after) && ideograph(edit.replacement.last)) { return false }
        // Also check the opposite, unspaced edge of a one-sided proposal.
        func identifier(_ c: Character?) -> Bool {
            guard let c, !ideograph(c) else { return false }
            return c.unicodeScalars.contains { $0.properties.isXIDContinue || $0.properties.numericType != nil }
        }
        if identifier(before) && identifier(edit.replacement.first) { return false }
        if identifier(after) && identifier(edit.replacement.last) { return false }
        // No neighboring edit may invalidate these boundary observations.
        for other in edits where other != edit {
            guard let otherRange = other.range(in: draft),
                otherRange.upperBound < range.lowerBound || otherRange.lowerBound > range.upperBound
            else { return false }
        }
        return true
    }

    package nonisolated static func isWholeSpan(_ range: Range<String.Index>, in draft: String) -> Bool {
        // A name can touch Han text or a Japanese or Korean particle.
        // Keep word boundaries inside each script, including accented words.
        enum Word { case alphabetic, hiragana, katakana, hangul, identifier }
        func word(_ c: Character?) -> Word? {
            guard let c, c.isLetter || c.isNumber || c == "_", let scalar = c.unicodeScalars.first,
                !scalar.properties.isIdeographic
            else { return nil }
            if c.isNumber || c == "_" { return .identifier }
            switch scalar.value {
            case 0x3040...0x309f: return .hiragana
            case 0x30a0...0x30ff, 0x31f0...0x31ff, 0xff66...0xff9f: return .katakana
            case 0x1100...0x11ff, 0x3130...0x318f, 0xac00...0xd7af: return .hangul
            default: return .alphabetic
            }
        }
        func joins(_ name: some Collection<Character>, _ neighbor: Character?) -> Bool {
            guard let edge = word(name.first), let adjacent = word(neighbor) else { return false }
            // Never cut off a number or underscore. For a complete numbered
            // name, use its letters to distinguish a following particle.
            if adjacent == .identifier { return true }
            if edge != .identifier { return edge == adjacent }
            for character in name {
                if let script = word(character), script != .identifier { return script == adjacent }
            }
            return true
        }
        let value = draft[range]
        return value.first?.isWhitespace == false && value.last?.isWhitespace == false
            && !joins(value, draft[..<range.lowerBound].last)
            && !joins(value.reversed(), draft[range.upperBound...].first)
    }

    /// Corrections need a unique anchor. A name may recur when learning, but
    /// it must still appear intact, not just as the prefix of a longer word.
    nonisolated static func matchesWholeSpan(_ quote: String, in draft: String, requireUnique: Bool = true) -> Bool {
        guard !quote.isEmpty, quote.first?.isWhitespace == false, quote.last?.isWhitespace == false
        else { return false }
        var start = draft.startIndex
        while let range = draft.range(of: quote, options: .literal, range: start..<draft.endIndex) {
            if requireUnique, range != draft.range(of: quote, options: [.literal, .backwards]) { return false }
            if range.lowerBound.samePosition(in: draft) != nil, range.upperBound.samePosition(in: draft) != nil,
                isWholeSpan(range, in: draft)
            {
                return true
            }
            if requireUnique { return false }
            start = range.upperBound
        }
        return false
    }
}
