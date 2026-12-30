import Foundation
import OpenHootContracts
import OpenHootInterface

/// Holds one microphone recording while proofreading is enabled. The helper has no cloud
/// client. An editor may accept a draft without providing readback.
@MainActor
package final class AstraDictationReview {
    typealias Result = DictationTranscript.AstraReview
    typealias Request = @MainActor (Data, String, ProofreadingDictionary.Matches) async -> Result

    struct Session {
        let request: Request
        let cancel: @MainActor () -> Void
        var luna: QuickCheck?
    }

    /// A revoked check stays revoked even if the preference changes back mid-recording.
    @MainActor
    final class QuickCheck {
        let request: @MainActor (String, String, [String], [String]) async -> LunaReviewDecision?
        private let close: @MainActor () -> Void
        private let enabled: @MainActor () -> Bool
        private var revoked = false
        var active: Bool { !revoked && enabled() }

        init(
            request: @escaping @MainActor (String, String, [String], [String]) async -> LunaReviewDecision?,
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
    private let prepare: @MainActor (ContextTiming?, Bool) -> Session
    private let preparePrefix: @MainActor () -> Session
    private(set) var prefixes: PrefixReview?
    package var usingParallelReview: Bool { prefixes != nil }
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
        enabled = { AppPreferences.proofreadingEnabled() }
        preparePrefix = { Self.audioSession(timing: nil, parallel: true) }
        prepare = { timing, parallel in
            var session = Self.audioSession(timing: timing, parallel: parallel)
            if AppPreferences.mayReviewWithLuna() {
                let luna = LunaWordReviewer(correcting: parallel) { timing?.reviewer("luna", $0) }
                luna.prepare()
                session.luna = QuickCheck(
                    request: luna.decide, cancel: luna.cancel,
                    enabled: { AppPreferences.mayReviewWithLuna() })
            }
            return session
        }
    }

    static func audioSession(timing: ContextTiming?, parallel: Bool) -> Session {
        let reviewer = AstraWordReviewer(parallel: parallel) { timing?.reviewer("astra", $0) }
        reviewer.prepare()
        return Session(
            request: { pcm, text, matches in
                await reviewer.review(
                    pcm: pcm, transcript: text, hints: matches.spellings,
                    dictionaryMatches: matches.dictionaryMatches)
            }, cancel: reviewer.cancel)
    }

    init(
        enabled: @escaping @MainActor () -> Bool, preparePrefix: (@MainActor () -> Session)? = nil,
        prepare: @escaping @MainActor () -> Session
    ) {
        self.preparePrefix = preparePrefix ?? prepare
        self.enabled = enabled
        self.prepare = { _, _ in prepare() }
    }

    package func begin(id: String, deferPreparation: Bool = false, origin: CaptureOrigin? = nil, parallel: Bool = false)
    {
        let windowOnly = deferPreparation && origin != nil && AppPreferences.mayReadFrontWindow()
        begin(id: id, deferPreparation: deferPreparation, parallel: parallel, windowOnly: windowOnly) {
            guard let origin else { return nil }
            if windowOnly {
                return TemporaryDictionary(origin: origin, trace: nil, windowOnly: true) { [enabled] in
                    enabled() && AppPreferences.mayReadFrontWindow()
                }
            }
            guard AppPreferences.mayExtractVisibleBody() else { return nil }
            let trace = UserDefaults.standard.bool(forKey: "openhoot.contextTermDiagnostics") ? ContextTrace() : nil
            return TemporaryDictionary(
                origin: origin, trace: trace,
                extractDuringRecording: !parallel
                    || !UserDefaults.standard.bool(forKey: "openhoot.combinedProofreading")
            ) { [enabled] in
                enabled() && AppPreferences.mayExtractVisibleBody()
            }
        }
    }

    func begin(
        id: String, deferPreparation: Bool = false, parallel: Bool = false, windowOnly: Bool = false,
        makeContext: () -> TemporaryDictionary?
    ) {
        cancel()
        guard !id.isEmpty, enabled() else { return }
        self.id = id
        self.deferPreparation = deferPreparation
        // A deferred capture can start local OCR, never early extraction or audio review.
        if !deferPreparation || windowOnly { temporary = makeContext() }
        if !deferPreparation && parallel { prefixes = PrefixReview() }
    }

    package func stagePrefix(
        _ prefix: DictationTranscript.ReviewPrefix, id: String, dictionary: ProofreadingDictionary?,
        permitted: @escaping @MainActor () -> Bool = { true }
    ) {
        guard id == self.id, !sealed, enabled(), let temporary, let luna = session?.luna, luna.active else { return }
        prefixes?.stage(
            prefix, audio: audio, recordingHints: temporary.recordingHints, dictionary: dictionary,
            enabled: { [enabled] in enabled() && luna.active && permitted() }, prepare: preparePrefix)
    }

    /// A text check needs this recording's first pass, never a screen reading.
    package func hasLunaDraft(id: String) -> Bool {
        self.id == id && sealed && !deferPreparation && enabled() && rawDraft?.isEmpty == false
            && session?.luna?.active == true
    }

    package func append(_ pcm: Data, id: String) {
        guard self.id == id else { return }
        guard !sealed, pcm.count.isMultiple(of: 2), enabled() else { return cancel() }
        guard !pcm.isEmpty else { return }
        // Preparation has no access to audio or text. Never reuse a thread across recordings.
        if session == nil, !deferPreparation {
            session = prepare(temporary?.trace?.timing, usingParallelReview)
            if session?.luna?.active == true { temporary?.recordingStarted() }
        }
        audio.append(pcm)
    }

    package func seal(
        id: String, dictionary: ProofreadingDictionary? = nil, includeSaved: Bool = false,
        deliver: (@MainActor ([String], [String]) -> Void)? = nil
    ) {
        guard self.id == id, !sealed else {
            deliver?([], [])
            return
        }
        temporary?.trace?.timing.mark("stop")
        sealed = true
        prefixes?.seal()
        guard let temporary, let dictionary, let deliver, enabled(), session?.luna?.active == true else {
            self.temporary?.seal()
            deliver?([], [])
            return
        }
        temporary.seal(hasSaved: includeSaved && dictionary.hasEnabledTerms) { [weak self] names in
            guard let names, let self, self.id == id, enabled(), session?.luna?.active == true else {
                deliver([], [])
                return
            }
            let words = dictionary.localVocabulary(names, includeSaved: includeSaved)
            InputDiagnostics.record(
                "context", "firstPassHints=\(words.context.count) saved=\(words.saved.count)")
            deliver(words.context, words.saved)
        }
    }

    /// A newly concealed delivery may still use the ordinary, post-paste gate.
    /// A prewarmed parallel proofreader can never become that gate.
    package func discardContext() {
        guard usingParallelReview else { return clearContext() }
        guard pending == nil else { return cancel() }
        let restoreGate = session?.luna?.active == true
        cancelLuna()
        if restoreGate {
            session?.cancel()
            session = enabled() ? prepare(nil, false) : nil
        }
    }

    private func clearContext() {
        prefixes?.cancel()
        prefixes = nil
        temporary?.cancel()
        temporary = nil
    }

    /// The first complete result anchors the raw transcript even if local polish
    /// removes filler words or changes punctuation before the only insertion.
    package func stageDraft(_ text: String, id: String) {
        guard self.id == id, pending == nil else { return }
        guard sealed, enabled(), rawDraft == nil, !text.isEmpty else { return cancel() }
        rawDraft = text
        temporary?.trace?.timing.mark("firstPass")
        temporary?.trace?.entry.firstPassCharacters = text.count
    }

    package func cancel(id: String) {
        if self.id == id { cancel() }
    }

    package func cancelLuna() {
        clearContext()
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
        dictionary: ProofreadingDictionary? = nil, learning: DictionaryLearning? = nil,
        permitted: @escaping @MainActor () -> Bool = { true }
    ) async -> DictationTranscript.AstraReview {
        guard id == self.id, pending == nil else { return .init(failure: .unavailable) }
        let token = generation
        defer { if generation == token { cancel() } }
        guard let risk, risk.score.isFinite, (0...1).contains(risk.score) else { return .init(failure: .unscored) }
        if let threshold = risk.threshold, !(threshold > 0 && threshold <= 1) { return .init(failure: .unscored) }
        let allowAudioFallback = risk.shouldReview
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
            session = prepare(nil, false)
        } else if !allowAudioFallback {
            // The owner received this recording's first pass before local polish.
            // No transcript is repeated in a below-threshold final packet.
            guard hasLunaDraft(id: id) else { return .init(edits: []) }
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
        // The gate sees the first pass and OpenHoot's final draft. Only the audio
        // reviewer receives PCM, and its edit anchors must match that draft.
        rawDraft = nil
        let allowed: @MainActor () -> Bool = { [enabled] in enabled() && permitted() }
        guard prefixes?.cancelled != true else { return .init(failure: .unavailable) }
        let work = Task { [audio, deferPreparation, temporary, prefixes] in
            guard allowed(), !Task.isCancelled else { return Result(failure: .unavailable) }
            return await Self.review(
                audio: audio, text: text, raw: raw, temporary: deferPreparation ? nil : temporary,
                deferredWindow: deferPreparation ? temporary : nil,
                dictionary: deferPreparation ? nil : dictionary, learning: deferPreparation ? nil : learning,
                session: session, allowAudioFallback: allowAudioFallback, prefixes: prefixes,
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
        guard result.failure == nil, !result.edits.isEmpty else { return result }
        let edits = result.edits.filter { edit in
            guard edit.original != edit.replacement, let span = edit.range(in: text) else { return false }
            return isWholeSpan(span, in: text)
                || isExplicitSpaceSpan(span, in: text, edit: edit, edits: result.edits)
        }
        return .init(edits: edits, returnedCount: result.returnedCount)
    }

    /// Luna owns the final decision even if the audio result is ready first.
    /// Without an opted-in parallel session a referral precedes any audio request.
    static func review(
        audio: Data, text: String, raw: String, context: [String]? = nil, temporary: TemporaryDictionary? = nil,
        deferredWindow: TemporaryDictionary? = nil,
        dictionary: ProofreadingDictionary? = nil, learning: DictionaryLearning? = nil, session: Session,
        allowAudioFallback: Bool, prefixes: PrefixReview? = nil,
        enabled: @escaping @MainActor () -> Bool
    ) async -> Result {
        guard enabled(), !Task.isCancelled else { return Result(failure: .unavailable) }
        // The manual list is independent of screen availability and local pronunciation.
        // The editor body and the full list never go to Astra.
        let trace = temporary?.trace
        var lines = temporary?.lines() ?? context ?? []
        let hasContext = temporary != nil || context != nil || deferredWindow != nil
        var nearby = [String]()
        var privateNames = [String]()
        var selectedManual = [String]()
        var released = false
        var concurrent: Result?
        var textual = Result(edits: [])
        if let luna = session.luna, luna.active {
            if let deferredWindow {
                lines = await deferredWindow.verifiedLines()
                guard enabled(), !Task.isCancelled, luna.active else { return .init(failure: .unavailable) }
            }
            let manual = dictionary?.manualSpellings ?? []
            let learned = hasContext ? dictionary?.learnedHints(raw: raw, draft: text) ?? [] : []
            let early = temporary?.candidates
            let names = dictionary?.allowedTemporaryHints(early ?? []) ?? []
            var seen = Set<String>()
            let spellings = (manual + learned + names).filter { seen.insert($0).inserted }
            if hasContext {
                InputDiagnostics.record(
                    "context", "jointCheck lines=\(lines.count) manual=\(manual.count) learned=\(learned.count)")
            }
            let body = early == nil ? lines : []
            trace?.update {
                $0.verifiedLines = lines.count
                $0.lunaBodyLines = body.count
                $0.lunaHints = names
            }
            let started = DispatchTime.now().uptimeNanoseconds
            let decision: LunaReviewDecision?
            if let prefixes {
                trace?.entry.parallel = true
                // Both requests use the same recording. A focus notification
                // during a model turn must not invalidate the response.
                let usesSnapshot = temporary != nil && !lines.isEmpty
                let responses = await runParallel(
                    allowAudioFallback: allowAudioFallback,
                    check: {
                        guard enabled(), luna.active, !usesSnapshot || temporary?.current == true else { return nil }
                        let result = await luna.request(raw, text, body, spellings)
                        guard !Task.isCancelled else { return nil }
                        trace?.entry.lunaMS = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
                        return result
                    },
                    listen: {
                        guard enabled(), luna.active, names.isEmpty || temporary?.current == true else {
                            return Result(failure: .unavailable)
                        }
                        let result = await prefixes.complete(
                            audio: audio, raw: raw, draft: text, session: session, trace: trace
                        ) { remainingRaw, remainingDraft in
                            let hints =
                                dictionary?.concurrentMatches(raw: remainingRaw, draft: remainingDraft, nearby: names)
                                ?? .init()
                            recordHints(hints, nearby: names, trace: trace)
                            return hints
                        }
                        guard !Task.isCancelled else { return Result(failure: .unavailable) }
                        trace?.update {
                            $0.astraMS = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
                            $0.astraEditCount = result.edits.count
                        }
                        return result
                    })
                guard let responses, enabled(), !Task.isCancelled, luna.active, !prefixes.cancelled
                else {
                    return .init(failure: .unavailable)
                }
                decision = responses.decision
                concurrent = responses.audio
                if concurrent?.failure != nil {
                    let ready = prefixes.available
                    if !ready.edits.isEmpty { concurrent = ready }
                }
                if let decision { textual = validated(.init(edits: decision.edits), in: text) }
            } else {
                decision = await luna.request(raw, text, body, spellings)
                guard enabled(), !Task.isCancelled else { return .init(failure: .unavailable) }
                trace?.entry.lunaMS = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            }
            if luna.active, let decision {
                trace?.update {
                    $0.lunaDecision = decision.review ? "refer" : "release"
                    $0.lunaEditCount = decision.edits.count
                }
                if hasContext {
                    let route = decision.review ? "refer" : "release"
                    InputDiagnostics.record("context", "jointResult=\(route) terms=\(decision.terms.count)")
                }
                released = !decision.review
                privateNames = decision.privateNames
                selectedManual = (decision.terms + textual.edits.map(\.replacement)).filter { term in
                    manual.contains { $0.utf8.elementsEqual(term.utf8) }
                }
                // A dictionary match alone must never be treated as a new screen term.
                nearby = decision.terms.filter { term in
                    lines.contains { $0.range(of: term, options: .literal) != nil }
                }
            } else {
                trace?.entry.lunaDecision = allowAudioFallback ? "failedWithFallback" : "failed"
                if hasContext { InputDiagnostics.record("context", "quickUnavailable") }
                if !allowAudioFallback { return .init(failure: .unavailable) }
            }
        } else if !allowAudioFallback || prefixes != nil {
            return .init(failure: .unavailable)
        }
        guard enabled(), !Task.isCancelled else { return .init(failure: .unavailable) }
        if let temporary {
            if session.luna?.active != true || !temporary.current { lines = [] }
            trace?.entry.lunaSelected = nearby.filter { term in
                lines.contains { matchesWholeSpan(term, in: $0, requireUnique: false) }
            }
            trace?.entry.lunaPrivateNames = trace?.entry.lunaSelected.filter(privateNames.contains)
            trace?.compare(raw: raw, draft: text)
            nearby = (nearby + (temporary.candidates ?? [])).filter { term in
                lines.contains { $0.range(of: term, options: .literal) != nil }
            }
            temporary.cancel()
        }
        // A correctly transcribed mention can be retained even without an edit or audio referral.
        if released && textual.edits.isEmpty {
            if dictionary != nil {
                learning?.stage(original: text, context: lines, privateNames: privateNames, edits: [])
            }
            return .lunaRelease
        }
        // Recheck exclusions after the network wait, before sending hints.
        let matches: ProofreadingDictionary.Matches
        if let deferredWindow {
            // Verify Luna's selections against the captured text, never the next window.
            // Drop the snapshot before waiting for Astra. These names never become learning evidence.
            lines = nearby.isEmpty ? [] : await deferredWindow.verifiedLines()
            guard enabled(), !Task.isCancelled else { return .init(failure: .unavailable) }
            var seen = Set<String>()
            let verified = nearby.filter { term in
                AstraWordReviewExchange.validSpelling(term) && seen.insert(term).inserted
                    && lines.contains { $0.range(of: term, options: .literal) != nil }
            }
            matches = .init(spellings: Array(verified.prefix(20)))
            deferredWindow.cancel()
            lines.removeAll()
        } else {
            matches =
                dictionary?.matches(
                    raw: raw, draft: text, nearby: nearby, selectedManual: selectedManual) ?? .init()
        }
        let result: Result
        if released {
            result = textual
        } else {
            let heard: Result
            if let concurrent {
                heard = concurrent
            } else {
                recordHints(matches, nearby: nearby, trace: trace)
                let started = DispatchTime.now().uptimeNanoseconds
                heard = validated(await session.request(audio, text, matches), in: text)
                trace?.entry.astraMS = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            }
            // Re-evaluate evidence after both awaits. A removed spelling or a fragment
            // of a longer screen name cannot overrule a conflicting audio correction.
            let evidence = matches.spellings.filter { term in
                let saved = dictionary?.entries.contains { $0.enabled && $0.term.utf8.elementsEqual(term.utf8) } == true
                if saved, dictionary?.loadError == nil { return true }
                return nearby.contains(term) && lines.contains { matchesWholeSpan(term, in: $0, requireUnique: false) }
            }
            result = merged(heard, textual, in: text, names: Set(evidence.map { Data($0.utf8) }))
        }
        guard enabled(), !Task.isCancelled else { return .init(failure: .unavailable) }
        trace?.update {
            $0.proposed = result.returnedCount
            if result.failure == nil { $0.valid = result.edits.count }
        }
        guard result.failure == nil, enabled(), !Task.isCancelled, let learning, dictionary != nil
        else { return result }
        // Hold evidence for this insertion. The editor starts the background text
        // check only if the original or a verified replacement was actually retained.
        // The audio hint budget does not limit the names that can be learned.
        learning.stage(original: text, context: lines, privateNames: privateNames, edits: result.edits)
        InputDiagnostics.record(
            "review",
            "proposed=\(result.returnedCount ?? 0) valid=\(result.edits.count) anchored=\(result.edits.filter { $0.anchor != nil }.count)"
        )
        return result
    }

    private enum Event: Sendable {
        case checked(LunaReviewDecision?)
        case heard(Result)
    }

    /// A cancelled transport may keep running. Never join it on the insertion path.
    /// Luna decides whether to wait for audio, even if audio finishes first.
    /// Only a failed Luna request falls back to the local risk decision.
    private static func runParallel(
        allowAudioFallback: Bool,
        check: @escaping @MainActor () async -> LunaReviewDecision?,
        listen: @escaping @MainActor () async -> Result
    ) async -> (decision: LunaReviewDecision?, audio: Result?)? {
        guard !Task.isCancelled else { return nil }
        let (events, channel) = AsyncStream<Event>.makeStream()
        let audio = Task {
            guard !Task.isCancelled else { return }
            let result = await listen()
            guard !Task.isCancelled else { return }
            channel.yield(.heard(result))
        }
        let quick = Task {
            guard !Task.isCancelled else { return }
            let result = await check()
            guard !Task.isCancelled else { return }
            channel.yield(.checked(result))
        }
        defer {
            channel.finish()
            audio.cancel()
            quick.cancel()
        }
        var decision: LunaReviewDecision?
        var checked = false
        var heard: Result?
        for await event in events {
            guard !Task.isCancelled else { return nil }
            switch event {
            case .checked(let value):
                decision = value
                checked = true
                if !(value?.review ?? allowAudioFallback) { return (value, nil) }
            case .heard(let result):
                heard = result
            }
            if checked, let heard { return (decision, heard) }
        }
        return nil
    }

    /// Resolve edits against the same insertion. An exact, verified spelling outranks
    /// a conflicting sound-alike. Elsewhere prefer the audio and keep disjoint text fixes.
    private static func merged(_ heard: Result, _ textual: Result, in draft: String, names: Set<Data>) -> Result {
        guard !textual.edits.isEmpty else { return heard }
        guard !heard.edits.isEmpty else { return textual }
        let known = textual.edits.filter { names.contains(Data($0.replacement.utf8)) }
        var chosen = [(range: Range<String.Index>, edit: Result.Edit)]()
        for edit in known + heard.edits + textual.edits {
            guard let range = edit.range(in: draft), !chosen.contains(where: { $0.range.overlaps(range) }) else {
                continue
            }
            chosen.append((range, edit))
        }
        let edits = chosen.sorted { $0.range.lowerBound < $1.range.lowerBound }.map { $0.edit }
        let returned = (heard.returnedCount ?? 0) + (textual.returnedCount ?? 0)
        return validated(.init(edits: edits, returnedCount: returned), in: draft)
    }

    static func recordHints(_ matches: ProofreadingDictionary.Matches, nearby: [String], trace: ContextTrace?) {
        InputDiagnostics.record(
            "context", "audioSpellings=\(matches.spellings.count) newHints=\(matches.nearby.count)")
        trace?.update {
            let visible = Set($0.extracted + $0.lunaSelected).intersection(nearby)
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
