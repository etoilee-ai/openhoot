import Foundation
import OpenHootContracts
import OpenHootInterface

@MainActor
protocol SubscriptionPolishing: AnyObject {
    func prepare()
    func cancel()
    func polish(raw: String, context: [String], terms: [String]) async -> LunaPolishResult?
}

extension LunaPolisher: SubscriptionPolishing {}
extension ClaudePolisher: SubscriptionPolishing {}

/// Owns a single draft, from capture until insertion or referral for a separate review.
@MainActor
package final class LunaDictation {
    package struct Draft: Sendable {
        package let text: String
        package let review: Bool
        package let failed: Bool
    }

    struct Services {
        var seal: @MainActor () -> Void
        var payload: @MainActor (String) async -> (context: [String], terms: [String])?
        var current: @MainActor () async -> Bool
        var polish: @MainActor (String, [String], [String]) async -> LunaPolishResult?
        var review: @MainActor (Data, String, [String]) async -> DictationTranscript.AstraReview
        var cancel: @MainActor () -> Void
        var audioPolish: AudioDraftSegments.Generate? = nil
        var spellings: @MainActor (String) -> [String] = { _ in [] }
    }

    private enum State { case recording, sealed, polishing, referred, done }
    private var state = State.recording
    private var releasedAt: ContinuousClock.Instant?
    static let waitLimit: Duration = .milliseconds(1800)
    private var audio = Data()
    private var referredText: String?
    private var lateDecision: Task<Draft, Never>?
    private var gateDeadline: Task<Void, Never>?
    private var localDraft: String?
    private var hints: [String] = []
    private let services: Services
    let parallel: LunaParallelReview?
    package var usingParallelReview: Bool { parallel != nil }
    package var acceptsStablePrefixes: Bool {
        usingParallelReview || (route.audioPolish && !windowDraft && audioContext != nil)
    }
    let segments = AudioDraftSegments()
    package private(set) var audioDeadlineReached = false
    static let audioWaitLimit: Duration = .milliseconds(3650)
    private let audioContext: TemporaryDictionary?
    private let savedDictionary: ProofreadingDictionary?
    private var snapshot: TemporaryDictionary? { audioContext ?? parallel?.context }
    package var deliversVocabulary: Bool { snapshot != nil }
    package var contextTrace: ContextTrace? { snapshot?.trace }
    package private(set) var draftLearning: DictionaryLearning?
    private let enabled: @MainActor () -> Bool

    package let route: SubscriptionPolishRoute
    package let windowDraft: Bool
    package var allowsReview: Bool { route.proofreading }

    package static func subscription(
        route: SubscriptionPolishRoute, origin: CaptureOrigin, dictionary: ProofreadingDictionary,
        windowDraft: Bool = false, connected: @escaping @MainActor () -> Bool
    ) -> LunaDictation? {
        let window = windowDraft ? DictationContextReader.unknownWindow(origin) : nil
        if windowDraft && (window == nil || !route.proofreading || route.parallel || route.provider != .codex) {
            return nil
        }
        let concurrent = route.parallel
        let enabled: @MainActor () -> Bool = {
            connected() && (!windowDraft || AppPreferences.polishWithWindow())
                && (!route.proofreading || AppPreferences.proofreadingEnabled())
                && (!concurrent
                    || AppPreferences.parallelProofreadingRequested() && AppPreferences.mayExtractVisibleBody())
        }
        guard enabled() else { return nil }
        let useContext = route.proofreading && route.provider == .codex && AppPreferences.mayExtractVisibleBody()
        let context = LunaPolishContext(
            origin: origin, dictionary: dictionary, readBody: useContext && !concurrent, window: window,
            enabled: enabled)
        let trace =
            concurrent && UserDefaults.standard.bool(forKey: "openhoot.contextTermDiagnostics") ? ContextTrace() : nil
        let audioContext =
            route.audioPolish
            ? TemporaryDictionary(origin: origin, trace: trace, enabled: enabled) : nil
        let parallel =
            concurrent && !route.audioPolish
            ? LunaParallelReview(
                dictionary: dictionary,
                context: TemporaryDictionary(origin: origin, trace: trace, enabled: enabled),
                tailSession: AstraDictationReview.audioSession(timing: trace?.timing), verify: context.current,
                polishPrefix: { text, nearby in
                    guard enabled(), !Task.isCancelled else { return nil }
                    let polisher = LunaPolisher()
                    return await polisher.polish(
                        raw: text, context: dictionary.allowedTemporaryHints(nearby),
                        terms: context.spellings(raw: text))
                }, prepare: { AstraDictationReview.audioSession(timing: nil) }) : nil
        let timing = trace?.timing
        let audioPolisher: AstraAudioPolisher?
        let polisher: (any SubscriptionPolishing)?
        if route.audioPolish {
            polisher = nil
            audioPolisher = AstraAudioPolisher { step in
                timing?.reviewer("astra", step)
                switch step {
                case "thread", "turn", "completed": InputDiagnostics.record("astraPolish", step)
                default: break
                }
            }
        } else {
            audioPolisher = nil
            switch route.provider {
            case .codex:
                polisher = LunaPolisher { step in
                    timing?.reviewer("luna", step)
                    switch step {
                    case "thread", "turn", "recovering", "completed": InputDiagnostics.record("lunaPolish", step)
                    default: break
                    }
                }
            case .claude:
                polisher = ClaudePolisher()
            }
        }
        let reviewer =
            !route.proofreading || concurrent
            ? nil
            : AstraWordReviewer { step in
                switch step {
                case "thread", "turn", "completed": InputDiagnostics.record("lunaAstra", step)
                default: break
                }
            }
        // Prepare independent empty sessions. Neither call submits a turn or recording.
        polisher?.prepare()
        audioPolisher?.prepare()
        reviewer?.prepare()
        return LunaDictation(
            enabled: enabled,
            services: Services(
                seal: context.seal,
                payload: { raw in
                    guard let payload = await context.payload(raw: raw) else { return nil }
                    // A text-only selection does not authorize screen or dictionary sharing.
                    return route.proofreading && route.provider == .codex ? payload : ([], [])
                }, current: context.current,
                polish: { raw, lines, terms in
                    await polisher?.polish(raw: raw, context: lines, terms: terms)
                },
                review: { audio, text, hints in
                    guard enabled(), let reviewer else { return .init(failure: .unavailable) }
                    return await reviewer.review(
                        pcm: audio, transcript: text,
                        hints: dictionary.allowedTemporaryHints(hints))
                },
                cancel: {
                    context.cancel()
                    polisher?.cancel()
                    audioPolisher?.cancel()
                    reviewer?.cancel()
                },
                audioPolish: { request in
                    guard let audioPolisher, enabled(), !Task.isCancelled else { return nil }
                    // Reserve the prewarmed session for the release-critical tail.
                    let session = request.final ? audioPolisher : AstraAudioPolisher()
                    return await session.polish(
                        pcm: request.pcm, raw: request.raw, context: request.context,
                        terms: request.terms, previous: request.previous)
                }, spellings: context.spellings), parallel: parallel, route: route, windowDraft: windowDraft,
            audioContext: audioContext, savedDictionary: dictionary)
    }

    init(
        enabled: @escaping @MainActor () -> Bool, services: Services, parallel: LunaParallelReview? = nil,
        route: SubscriptionPolishRoute? = nil, windowDraft: Bool = false,
        audioContext: TemporaryDictionary? = nil, savedDictionary: ProofreadingDictionary? = nil
    ) {
        self.windowDraft = windowDraft
        self.route = route ?? .init(provider: .codex, proofreading: true, parallel: parallel != nil)
        self.parallel = parallel
        self.audioContext = audioContext
        self.savedDictionary = savedDictionary
        self.services = services
        self.enabled = enabled
    }

    package func append(_ block: Data) {
        guard allowsReview, state == .recording, !block.isEmpty else { return }
        guard block.count.isMultiple(of: 2) else { return cancel() }
        if audio.isEmpty { snapshot?.recordingStarted() }
        audio.append(block)
    }

    package func stagePrefix(_ prefix: DictationTranscript.ReviewPrefix) {
        guard state == .recording, enabled() else { return }
        if route.audioPolish, !windowDraft, let audioContext, let generate = services.audioPolish {
            segments.stage(
                prefix, audio: audio, context: audioContext, spellings: services.spellings,
                enabled: enabled, generate: generate)
        } else {
            parallel?.stage(prefix, audio: audio, enabled: enabled)
        }
    }

    package func seal(
        releasedAt: ContinuousClock.Instant = .now,
        includeSaved: Bool = false,
        deliver: (@MainActor ([String], [String]) -> Void)? = nil
    ) {
        guard state == .recording else {
            deliver?([], [])
            return
        }
        state = .sealed
        segments.seal()
        self.releasedAt = releasedAt
        contextTrace?.timing.mark("stop")
        services.seal()
        if let audioContext, let savedDictionary {
            audioContext.sealVocabulary(dictionary: savedDictionary, includeSaved: includeSaved, deliver: deliver)
            return
        }
        guard let parallel else {
            deliver?([], [])
            return
        }
        parallel.seal(includeSaved: includeSaved, deliver: deliver)
    }

    package func current() async -> Bool {
        await services.current()
    }

    /// Keep the short-input deadline. On a long input, allow time to generate
    /// the remaining words and to finish an earlier part still in flight.
    static func budget(total: Int, remaining: Int) -> Duration {
        let extra = min(3_700, max(0, remaining - 32) * 24)
        let floor = total >= 90 ? 3_500 : 1_800
        return max(waitLimit + .milliseconds(extra), .milliseconds(floor))
    }

    /// The timer starts on release. Cancellation closes the one-shot result
    /// stream even when the provider cannot stop a generation immediately.
    package func polish(_ raw: DictationTranscript) async -> Draft {
        let fallback = Draft(text: raw.text, review: false, failed: true)
        guard state == .sealed, let releasedAt, !Task.isCancelled else { return fallback }
        if windowDraft {
            guard !raw.rawOnly, raw.reviewTranscript == nil, let risk = raw.reviewRisk,
                (0...1).contains(risk.score), raw.ended, raw.unconfirmed.isEmpty,
                !raw.failed, !raw.polishing, !raw.polishFailed, !raw.text.isEmpty
            else {
                cancel()
                return fallback
            }
        }
        let count = raw.text.count
        // Recognition and all outstanding audio turns share one release-to-draft budget.
        let budget: Duration =
            route.audioPolish
            ? Self.audioWaitLimit
            : Self.budget(total: count, remaining: parallel?.tailCharacters(in: raw.text) ?? count)
        let deadline = releasedAt.advanced(by: budget)
        InputDiagnostics.record(
            "subscriptionPolish", "budgetMS=\(Int(budget / Duration.milliseconds(1))) windowDraft=\(windowDraft)")
        guard ContinuousClock.now < deadline else { return timeout(fallback) }
        let (stream, result) = AsyncStream<Draft>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let timer = Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            result.finish()
        }
        let work = Task {
            guard !Task.isCancelled else { return fallback }
            let draft = await makeDraft(raw, fallback: fallback)
            if !Task.isCancelled, ContinuousClock.now < deadline { result.yield(draft) }
            result.finish()
            return draft
        }
        defer {
            if lateDecision == nil { work.cancel() }
            timer.cancel()
            result.finish()
        }
        for await draft in stream {
            guard !Task.isCancelled else { break }
            let ms = releasedAt.duration(to: .now) / Duration.milliseconds(1)
            InputDiagnostics.record("subscriptionPolish", "stopToDecisionMS=\(Int(ms)) failed=\(draft.failed)")
            return draft
        }
        if Task.isCancelled {
            cancel()
            return fallback
        }
        // The insertion deadline is not a negative decision. Keep only the gate of
        // the existing turn alive while the first transcript goes to the editor.
        if parallel?.started == true, state == .polishing || state == .referred, enabled() {
            lateDecision = work
            contextTrace?.entry.insertedFallback = true
            gateDeadline = Task { [weak self] in
                do {
                    try await Task.sleep(until: deadline.advanced(by: Self.waitLimit), clock: .continuous)
                } catch { return }
                guard let self, state == .polishing else { return }
                contextTrace?.entry.lunaDecision = "timeout"
                cancel()
            }
            return fallback
        }
        return timeout(fallback)
    }

    /// Bind a late decision to the exact fallback the app is about to insert.
    /// This cannot start a new request, authorize an unknown field or paste a late draft.
    package func prepareReview(of draft: Draft, inserting text: String) -> Bool {
        guard allowsReview, enabled(), state != .done, !text.isEmpty else { return false }
        if !draft.failed { return draft.review && draft.text.utf8.elementsEqual(text.utf8) }
        guard lateDecision != nil, parallel?.started == true, localDraft == nil else { return false }
        localDraft = text
        return true
    }

    private func timeout(_ fallback: Draft) -> Draft {
        InputDiagnostics.record("subscriptionPolish", "deadlineExceeded")
        audioDeadlineReached = route.audioPolish
        if route.audioPolish, state == .polishing, enabled(), !Task.isCancelled,
            let draft = segments.snapshot(raw: fallback.text)
        {
            cancel()
            return Draft(text: draft.text, review: false, failed: false)
        }
        cancel()
        if !route.audioPolish { contextTrace?.entry.lunaDecision = "timeout" }
        return fallback
    }

    private func makeDraft(_ raw: DictationTranscript, fallback: Draft) async -> Draft {
        guard state == .sealed, raw.rawOnly || windowDraft, raw.ended, raw.unconfirmed.isEmpty, !raw.failed,
            !raw.polishing, !raw.polishFailed, !raw.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            enabled(), !Task.isCancelled
        else {
            InputDiagnostics.record("lunaPolish", "skipped beforeRequest")
            return fallback
        }
        state = .polishing
        contextTrace?.timing.mark("firstPass")
        contextTrace?.entry.firstPassCharacters = raw.text.count
        let start = DispatchTime.now().uptimeNanoseconds
        guard var payload = await services.payload(raw.text), state == .polishing, enabled(), !Task.isCancelled,
            parallel?.prefixes.cancelled != true, parallel?.context?.phase != .focusChanged
        else {
            InputDiagnostics.record("lunaPolish", "skipped contextUnavailable")
            cancel()
            return fallback
        }
        if route.audioPolish {
            return await audioDraft(raw: raw.text, payload: payload, fallback: fallback)
        }
        if let parallel {
            let lines = parallel.context?.lines() ?? []
            let names = parallel.context?.candidates ?? []
            // Both sources reach the polish turn. A pending extraction must not
            // hide a name from the visible text or postpone insertion.
            payload.context = names.isEmpty ? lines : VisibleBody.window(names + lines)
            contextTrace?.update {
                $0.lunaHints = names
                $0.parallel = true
                $0.lunaBodyLines = payload.context.count
                $0.verifiedLines = payload.context.count
            }
            // Window OCR affects context only. A parallel session never waits for a text referral.
            parallel.start(raw.text, audio: audio, enabled: enabled)
        }
        InputDiagnostics.record("lunaPolish", "request lines=\(payload.context.count) terms=\(payload.terms.count)")
        let answer: LunaPolishResult?
        if let parallel {
            answer = await parallel.polish(raw.text) { remaining in
                await services.polish(remaining, payload.context, payload.terms)
            }
        } else {
            answer = await services.polish(raw.text, payload.context, payload.terms)
        }
        guard let result = answer,
            state == .polishing, enabled(), !Task.isCancelled
        else {
            let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let interrupted = state != .polishing || !enabled() || Task.isCancelled
            contextTrace?.entry.lunaMS = elapsed
            if contextTrace?.entry.lunaDecision != "timeout" {
                contextTrace?.entry.lunaDecision = interrupted ? "cancelled" : "failedOriginal"
            }
            InputDiagnostics.record("lunaPolish", "original ms=\(elapsed) interrupted=\(interrupted)")
            cancel()
            return fallback
        }
        contextTrace?.entry.lunaMS = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        contextTrace?.entry.lunaDecision = result.review ? "refer" : "release"
        contextTrace?.compare(raw: raw.text, draft: result.text)
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            cancel()
            return result.text.isEmpty && !result.review ? Draft(text: "", review: false, failed: false) : fallback
        }
        let review = allowsReview && result.review && !audio.isEmpty
        let duration = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        InputDiagnostics.record(
            "lunaPolish",
            "ready ms=\(duration) requested=\(result.review) hasAudio=\(!audio.isEmpty) review=\(review)")
        if review {
            state = .referred
            referredText = text
            if parallel == nil {
                var seen = Set<String>()
                hints = Array((result.candidates + payload.terms).filter { seen.insert($0).inserted }.prefix(20))
            }
        } else {
            cancel()
        }
        return Draft(text: text, review: review, failed: false)
    }

    /// The final text is inserted exactly once. Do not send a second turn for approval or replacement.
    private func audioDraft(
        raw: String, payload: (context: [String], terms: [String]), fallback: Draft
    ) async -> Draft {
        defer { cancel() }
        guard !windowDraft, !audio.isEmpty, let generate = services.audioPolish else { return fallback }
        let lines = await audioContext?.verifiedLines() ?? payload.context
        guard state == .polishing, enabled(), !Task.isCancelled, audioContext?.phase != .focusChanged else {
            return fallback
        }
        let names = audioContext?.candidates ?? []
        let body = names.isEmpty ? lines : VisibleBody.window(names + lines)
        contextTrace?.update {
            $0.verifiedLines = lines.count
            $0.astraHints = names
            $0.astraTotal = payload.terms.count + names.count
        }
        let start = DispatchTime.now().uptimeNanoseconds
        await segments.finish(
            audio: audio, raw: raw, context: body, terms: payload.terms, enabled: enabled, generate: generate)
        let result = segments.snapshot(raw: raw)
        let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        contextTrace?.entry.astraMS = ms
        InputDiagnostics.record(
            "astraPolish", "ms=\(ms) lines=\(lines.count) terms=\(payload.terms.count) success=\(result != nil)")
        guard let result, state == .polishing, enabled(), !Task.isCancelled else { return fallback }
        let text = result.text
        contextTrace?.compare(raw: raw, draft: text)
        if result.complete && !text.isEmpty && !names.isEmpty {
            let learning = DictionaryLearning(enabled: enabled)
            learning.stage(original: raw, context: lines, hints: names, edits: [])
            draftLearning = learning
        }
        return Draft(text: text, review: false, failed: false)
    }

    package func review(
        text: String, learning: DictionaryLearning? = nil, permitted: @escaping @MainActor () -> Bool
    ) async -> DictationTranscript.AstraReview {
        if let lateDecision {
            guard localDraft?.utf8.elementsEqual(text.utf8) == true, enabled(), permitted(), !Task.isCancelled else {
                cancel()
                return .init(failure: .unavailable)
            }
            let decision = await lateDecision.value
            guard !decision.failed, decision.review else { return .lunaRelease }
        }
        guard state == .referred, let expected = localDraft ?? referredText, expected.utf8.elementsEqual(text.utf8),
            enabled(), permitted(), !Task.isCancelled
        else {
            InputDiagnostics.record("lunaAstra", "skipped notPermitted")
            return .init(failure: .unavailable)
        }
        if windowDraft {
            guard await services.current(), state == .referred, permitted(), enabled(), !Task.isCancelled else {
                cancel()
                return .init(failure: .unavailable)
            }
        }
        InputDiagnostics.record("lunaAstra", "review hints=\(hints.count)")
        self.referredText = nil
        defer { cancel() }
        let result: DictationTranscript.AstraReview
        if let parallel {
            result = await parallel.result(for: text, learning: learning, localFallback: localDraft != nil)
        } else {
            result = await services.review(audio, text, hints)
        }
        guard state == .referred, enabled(), permitted(), !Task.isCancelled else {
            return .init(failure: .unavailable)
        }
        let validated = AstraDictationReview.validated(result, in: text)
        if let failure = validated.failure {
            InputDiagnostics.record("lunaAstra", "failure=\(failure)")
        } else {
            InputDiagnostics.record("lunaAstra", "edits=\(validated.edits.count)")
        }
        return validated
    }

    package func cancel() {
        guard state != .done else { return }
        state = .done
        gateDeadline?.cancel()
        gateDeadline = nil
        lateDecision?.cancel()
        lateDecision = nil
        localDraft = nil
        parallel?.cancel()
        segments.cancel()
        audioContext?.cancel()
        services.cancel()
        audio = Data()
        referredText = nil
        hints = []
    }
}
