import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts

/// The app owns microphone access and desktop actions. Only the app holds network credentials. No capture is recoverable.
@MainActor
package struct SkydiveServices {
    var inference: SkydiveInferenceBridge?
    let speech: () throws -> any TranscriptionStream
    let prepareSpeech: @MainActor @Sendable () async -> Void
    let release: () async -> Void
    let beginCodex: (Data, SkydiveCodexSelection) async throws -> Void
    let resetCodex: () -> Void
    package typealias CodexPlanner =
        @MainActor (
            SkydivePlanPrompt, Data, SkydiveCodexSelection, @escaping SkydiveHost, SkydivePreviewHandler?,
            @escaping SkydiveCodexReporter
        ) async throws -> SkydivePlanResult
    let observe: (@MainActor (String, Data?) async throws -> String)?
    let advice: SkydiveAnticipation.Read?
    let steer: (@MainActor (String, String?) async throws -> Bool)?
    let speculative: SkydiveDraft.Predictor?
    let preparePrediction: @MainActor () -> Void
    package struct ControlView {
        let current: Data
        var before: Data?
    }
    package typealias ControlStream =
        @MainActor (String, String, ControlView, @escaping @MainActor (String) throws -> Void) async throws -> String
    let control: ControlStream?
    let codexPlan: CodexPlanner

    package init(
        speech: @escaping () throws -> any TranscriptionStream,
        prepareSpeech: @escaping @MainActor @Sendable () async -> Void = {},
        release: @escaping () async -> Void,
        beginCodex: @escaping (Data, SkydiveCodexSelection) async throws -> Void,
        resetCodex: @escaping () -> Void = {},
        observe: (@MainActor (String, Data?) async throws -> String)? = nil,
        advice: (@MainActor (String, SkydiveAdviceMode) async throws -> String)? = nil,
        steer: (@MainActor (String, String?) async throws -> Bool)? = nil,
        speculative: (@MainActor (String) async throws -> SkydiveProposal?)? = nil,
        preparePrediction: @escaping @MainActor () -> Void = {},
        control: ControlStream? = nil,
        codexPlan: @escaping CodexPlanner
    ) {
        self.speech = speech
        self.prepareSpeech = prepareSpeech
        self.release = release
        self.beginCodex = beginCodex
        self.resetCodex = resetCodex
        self.observe = observe
        self.advice = advice
        self.steer = steer
        self.speculative = speculative
        self.preparePrediction = preparePrediction
        self.control = control
        self.codexPlan = codexPlan
    }

    func preparePlanner(_ tools: SkydiveTools?, selection: SkydiveCodexSelection) async -> SkydiveCodexIssue? {
        guard let tools, tools.catalog != nil else { return .connection }
        do {
            try await beginCodex(tools.plannerDefinitions, selection)
            return nil
        } catch { return error as? SkydiveCodexIssue ?? .connection }
    }
}

extension CoreEngine {
    func releaseSkydive() {
        guard let services = skydiveServices, skydiveOwner != nil else { return }
        skydiveOwner = nil
        skydivePreparation?.cancel()
        skydivePreparation = nil
        let previous = skydiveCleanup
        skydiveCleanup = Task {
            await previous?.value
            await services.release()
        }
    }

    func skydiveRequest(_ request: SkydiveRequest, from owner: UUID) {
        guard openHootTasksEnabled, let services = skydiveServices, let send = clients[owner] else { return }
        switch request {
        case .prepare(let id, let catalog, let screenshots, let share, let effort, let model, let fast):
            let selection = SkydiveCodexSelection(model: model, effort: effort, fast: fast)
            guard skydive == nil, skydiveOwner == nil || skydiveOwner == owner else { return }
            skydiveOwner = owner
            skydivePreparation?.cancel()
            skydivePreparation = Task { [skydiveCleanup] in
                await skydiveCleanup?.value
                guard !Task.isCancelled else { return }
                async let speech: Void = services.prepareSpeech()
                let tools = try? SkydiveTools(
                    catalog: catalog, screenshots: screenshots, previewCoordinates: share,
                    control: services.control != nil)
                let issue = await services.preparePlanner(tools, selection: selection)
                await speech
                guard !Task.isCancelled else { return }
                send(.skydive(.codexIssue(id, issue: issue)))
                send(.skydive(.prepared(id, ready: issue == nil)))
            }
        case .release:
            if skydive == nil, owner == skydiveOwner { releaseSkydive() }
        case .start(
            let id, let catalog, let screenshots, let share, let observe, let effort, let model, let fast,
            let speculate, let memory, let direct
        ):
            let selection = SkydiveCodexSelection(model: model, effort: effort, fast: fast)
            guard skydive == nil, active == nil, pendingStart == nil, speechReview == nil,
                skydiveOwner == nil || skydiveOwner == owner
            else {
                send(.skydive(.stopped(id, reason: .busy)))
                return
            }
            do {
                skydiveOwner = owner
                let session = try SkydiveSession(
                    id: id, owner: owner, services: services,
                    catalog: catalog, screenshots: screenshots, codexVision: share,
                    codexObserver: observe, speculation: speculate == true, memory: memory, selection: selection,
                    directVision: direct == true,
                    send: { send(.skydive($0)) },
                    ended: { [weak self] in
                        guard self?.skydive?.id == id else { return }
                        self?.skydive = nil
                        self?.releaseSkydive()
                    })
                skydive = session
                session.start(after: skydiveCleanup)
            } catch {
                releaseSkydive()
                send(.skydive(.stopped(id, reason: .speech)))
            }
        default:
            if skydive?.owner == owner { skydive?.receive(request) }
        }
    }
}

@MainActor
final class SkydiveSession {
    let id: UUID
    let owner: UUID
    private let services: SkydiveServices
    private var speech: any TranscriptionStream
    private let send: (SkydiveEvent) -> Void
    private let direct: SkydiveVisualBridge?
    private let ended: () -> Void
    private var tools: SkydiveTools
    private let makeTools: (Bool) throws -> SkydiveTools
    private var screenshots: Bool
    private var epoch: UInt64 = 0
    private var closed = false
    private var ready = false
    private var speechReady = false
    private var recoveringSpeech = false
    private var modelReady = false
    private var warming: Task<Void, Never>?
    private var command: UUID?
    private var running: Task<Void, Never>?
    // The speech clock runs independently of the current desktop operation.
    private let hearing = SkydiveHearing()
    private func note(_ update: (inout SkydiveHearing.Moment) -> Void) {
        hearing.note(at: speechLevel.milliseconds, update)
    }
    private static let maxPendingUtterances = 8
    private var pendingSpeech = [SkydiveSpeechInput]()
    private var speechLevel = SkydiveSpeechLevel()
    private var referenceLevel: Double?
    private var currentLevel: Double?
    private var steering: Task<Void, Never>?
    private var activeCodexTurn: UUID?
    private var yieldForSpeech = false
    private var acceptedSpeech = [String]()
    private var literalCue: String?
    private var experience: SkydiveExperience
    private var guides: SkydiveGuidebook?

    private var settled = ""
    private var transcriptPreview = ""
    private var draftPaused = false
    private var dialogue = SkydiveDialogue()
    private var isFollowUp = false
    private var waiting: (id: UUID, continuation: CheckedContinuation<SkydiveOutcome, Never>)?
    private var timeout: Task<Void, Never>?
    private var completed: Set<String> = []
    private var progress = SkydiveProgress()
    private let selection: SkydiveCodexSelection
    private let codexVision: Bool
    private var croppedTransfer = false
    private var workspaceImage:
        (key: String, tool: String, payload: SkydiveHostImage, canReview: Bool, frame: SkydiveActionPreview?)?
    private var visualControl: SkydiveVisualControl?
    private var actionPreview: SkydiveActionPreview?
    private var targetRecovery: SkydiveTargetRecovery?
    private var observedClick: SkydiveAffordance?
    private var screenshotUsed = false
    private var incomingImage: SkydiveScreenshotTransfer?
    private var screenshotEvidence: String?
    private let perception = SkydivePerception()
    private var observation: SkydiveObservation?
    private var anticipation: SkydiveAnticipation?
    private let predict: SkydiveDraft.Predictor?
    private var draft: SkydiveDraft?
    /// Last focus actually supplied to this model decision. A newer context
    /// heartbeat cannot silently retarget a pending foreground input.
    private var decisionSurface: UUID?
    private var adopting: SkydiveDraft?
    private var draftAttempts = 0
    private var stability: Task<Void, Never>?
    private var lastRevision: ContinuousClock.Instant?
    private var revisionDelay: Duration = .milliseconds(650)
    private var dictationFocus: UUID?
    private var unfinished: (text: String, focus: UUID?, expires: ContinuousClock.Instant, waitingCommand: UUID?)?
    private static let waitSignal = "WAIT_FOR_SPEECH"
    private var ongoing: SkydiveOngoing?

    init(
        id: UUID, owner: UUID, services: SkydiveServices, catalog: Data? = nil,
        screenshots: Bool = false, codexVision: Bool = false, codexObserver: Bool = false, speculation: Bool = false,
        memory: Data? = nil, selection: SkydiveCodexSelection = .init(), directVision: Bool = false,
        send: @escaping (SkydiveEvent) -> Void, ended: @escaping () -> Void
    ) throws {
        self.id = id
        self.owner = owner
        self.experience = try SkydiveExperience(memory: memory, scoped: memory != nil)
        self.services = services
        self.speech = try services.speech()
        self.screenshots = screenshots
        self.predict = speculation && codexObserver && services.observe != nil ? services.speculative : nil
        self.selection = selection
        self.codexVision = codexVision
        self.makeTools = {
            try SkydiveTools(
                catalog: catalog, screenshots: $0, previewCoordinates: codexVision, control: services.control != nil)
        }
        self.tools = try makeTools(screenshots)
        self.send = send
        self.ended = ended
        direct = directVision && screenshots && codexVision ? SkydiveVisualBridge(id: id, send: send) : nil
        if memory != nil {
            guides = SkydiveGuidebook(
                report: workReporter,
                load: { [weak self] ticket, scope in
                    guard let self, !closed else { return }
                    send(.loadGuides(id, epoch: epoch, ticket: ticket, scope: scope))
                },
                save: { [weak self] records in
                    guard let self, !closed else { return }
                    send(.saveGuides(id, epoch: epoch, records: records))
                })
        }
        if codexObserver, let observe = services.observe {
            observation = SkydiveObservation(report: workReporter, read: observe)
            if guides != nil {
                observation?.classify = { [weak self] tags, controls, id in
                    self?.guides?.classify(tags, controls: controls, on: id, context: self?.perception.current)
                }
            }
            if speculation, let advice = services.advice {
                anticipation = SkydiveAnticipation(report: workReporter, read: advice)
            }
        }
    }

    private var workReporter: SkydiveWorkTrace.Report {
        { [weak self] event in
            guard let self, !closed else { return }
            send(.parallel(id, epoch: epoch, activity: event))
        }
    }

    private func startSpeech() {
        speechLevel = SkydiveSpeechLevel()
        hearing.resetClock()
        referenceLevel = nil
        currentLevel = nil
        // A speech-only recovery keeps the command epoch. Only callbacks from
        // the current recognizer may contribute audio or words to that epoch.
        var processed = 0
        var acknowledgeFirstFrame = epoch > 0
        speech.onAudioProcessed = { [weak self, weak speech] count in
            guard let self, speech === self.speech, !closed, count > 0 else { return }
            if ready, !recoveringSpeech, hearing.stalled(afterConsuming: count) {
                restartSpeech()
                return
            }
            processed += count
            // A replacement being ready doesn't prove that the microphone handoff
            // worked. Acknowledge its first consumed frame without a one-second wait.
            guard acknowledgeFirstFrame || processed >= 32_000 else { return }
            acknowledgeFirstFrame = false
            processed %= 32_000
            recoveringSpeech = false
            send(.audioProgress(id, epoch: epoch))
        }
        speech.onTokens = { [weak self, weak speech] tokens in
            guard let self, speech === self.speech else { return }
            heard(tokens)
        }
        speech.onFailure = { [weak self, weak speech] _ in
            guard let self, speech === self.speech, !closed else { return }
            guard ready, !recoveringSpeech else { return close(.speech) }
            restartSpeech()
        }
        speech.onReady = { [weak self, weak speech] in
            guard let self, speech === self.speech, !closed else { return }
            speechReady = true
            listenWhenReady()
            steerIfActive()
            advance()
        }
        speech.start()
    }

    private func restartSpeech() {
        discardDrafts()
        recoveringSpeech = ready
        if hearing.onset != nil, let command {
            send(.inputSettled(id, command: command, changed: true))
        }
        if hearing.onset != nil || !transcriptPreview.isEmpty || !settled.isEmpty {
            send(.speechMissed(id, epoch: epoch))
        }
        settled = ""
        transcribe("")
        speechReady = false
        do {
            let previous = speech
            speech = try services.speech()
            previous.close()
            startSpeech()
        } catch { close(.speech) }
    }

    private func listenWhenReady() {
        guard !closed, !ready, speechReady, modelReady else { return }
        ready = true
        send(.listening(id, epoch: epoch))
        if predict != nil { services.preparePrediction() }
        if !transcriptPreview.isEmpty { send(.transcribing(id, epoch: epoch, text: transcriptPreview)) }
        advance()
    }

    func start(after previous: Task<Void, Never>? = nil) {
        startSpeech()
        guard !closed else { return }
        warming = Task { [weak self, services] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            services.inference?.bind(session: id, epoch: epoch, send: send)
            let issue = await services.preparePlanner(tools, selection: selection)
            guard !Task.isCancelled, !closed else { return }
            send(.codexIssue(id, issue: issue))
            guard issue == nil else { return close(.codex) }
            modelReady = true
            listenWhenReady()
        }
    }

    func receive(_ request: SkydiveRequest) {
        guard !closed else { return }
        switch request {
        case .inferenceReply(let session, let sequence, let ticket, let part)
        where session == id && sequence == epoch:
            services.inference?.receive(ticket, part)
        case .context(let session, let sequence, let incoming) where session == id && sequence == epoch && ready:
            let value = guides == nil ? incoming?.withoutLearning : incoming
            anticipation?.focusChanged(from: perception.current, to: value)
            if value?.preservesPreparedTargets(from: perception.current) != true,
                (adopting ?? draft)?.evidence.usable(on: value) != true
            {
                discardDrafts("context_changed")
            }
            visualControl?.observe(value)
            perception.update(value)
            note { $0.surface = value?.id }
            guides?.activate(value)
            perception.prepare(transcriptPreview)
            observation?.update(perception.current)
            prepareForSpeech()
        case .visualReply(let session, let sequence, let turn, let ticket, let part)
        where session == id && sequence == epoch && ready && command == turn:
            direct?.receive(part, epoch: sequence, command: turn, ticket: ticket)
        case .guides(let session, let sequence, let ticket, let records)
        where session == id && sequence == epoch && ready:
            guides?.receive(records, ticket: ticket)
        case .preparedControls(let session, let sequence, let turn, let text)
        where session == id && sequence == epoch && ready && command == nil:
            perception.receiveSnapshot(text, for: turn)
            considerDraft()
        case .vision(let session, let enabled) where session == id:
            changeVision(enabled)
        case .audio(let session, let sequence, let pcm) where session == id && sequence == epoch:
            guard !pcm.isEmpty, pcm.count <= 32_000, pcm.count.isMultiple(of: 2) else { return }
            speechLevel.push(pcm)
            speech.push(pcm)
        case .restartSpeech(let session, let sequence) where session == id && sequence == epoch && ready:
            if !recoveringSpeech { restartSpeech() }
        case .motionSample(let session, let turn, let call, let remaining, let preview)
        where session == id && turn == command && waiting?.id == call:
            guard ready, !closed, screenshots, codexVision, observation != nil, !progress.readOnly,
                !yieldForSpeech, pendingSpeech.isEmpty, steering == nil, hearing.onset == nil,
                preview.context == perception.current?.id
            else { return }
            visualControl?.anticipate(preview, remainingMS: remaining)
        case .reply(let session, let turn, let call, let result, let preview, let control, let recovery)
        where session == id && turn == command && waiting?.id == call:
            if case .screenshot = result { return }
            if case .retryableObservation = result { targetRecovery = recovery }
            if guides != nil, let control, control.valid { observedClick = control }
            if codexVision, screenshots, let preview, preview.valid,
                preview.context == perception.current?.id
            {
                actionPreview = preview
            }
            resolve(result)
        case .screenshotPart(
            let session, let turn, let call, let offset, let total, let bytes, let evidence, let cropped)
        where session == id && turn == command && waiting?.id == call && incomingImage != nil:
            if cropped == true && (!codexVision || !screenshots) {
                resolve(.blocked("Workspace previews disabled."))
                return
            }
            switch incomingImage?.append(
                bytes, offset: offset, total: total, evidence: evidence, workspace: cropped == true)
            {
            case .complete(let png):
                croppedTransfer = incomingImage?.workspace == true
                screenshotEvidence = incomingImage?.evidence
                resolve(.screenshot(png))
            case .invalid: resolve(.blocked(SkydiveNotice.incompleteScreenshot.rawValue))
            default: break
            }
        case .cancel(let session, let sequence) where session == id && sequence == epoch &+ 1:
            epoch = sequence
            services.inference?.bind(session: id, epoch: epoch, send: send)
            cancel()
            ready = false
            restartSpeech()
        case .stop(let session) where session == id: close(nil)
        default: break
        }
    }

    private func changeVision(_ enabled: Bool) {
        guard enabled != screenshots else { return }
        do { tools = try makeTools(enabled) } catch {
            close(.unavailable)
            return
        }
        visualControl?.stop()
        screenshots = enabled
        discardDrafts()
        guides?.reset()
        perception.update(nil)
        observation?.reset()
        if screenshotUsed, command != nil {
            cancel()
            send(.listening(id, epoch: epoch))
        }
    }

    func close(_ reason: SkydiveEvent.Problem?) {
        guard !closed else { return }
        closed = true
        warming?.cancel()
        services.inference?.unbind()
        cancel()
        speech.close()
        send(.stopped(id, reason: reason))
        ended()
    }

    private func resetPlanner() {
        observation?.reset()
        if !closed { services.resetCodex() }
    }

    private func cancel(reset: Bool = true) {
        direct?.cancel()
        visualControl?.stop()
        hearing.end()
        note { $0 = .init() }
        anticipation?.reset()
        discardDrafts()
        steering?.cancel()
        steering = nil
        activeCodexTurn = nil
        experience.clear()
        guides?.reset()
        if reset { resetPlanner() } else { observation?.reset() }
        dialogue.clear()
        ongoing = nil
        perception.update(nil)
        progress = SkydiveProgress()
        screenshotEvidence = nil
        workspaceImage = nil
        actionPreview = nil
        unfinished = nil
        literalCue = nil
        pendingSpeech.removeAll()
        settled = ""
        transcribe("")
        command = nil
        running?.cancel()
        running = nil
        resolve(.blocked(""))
    }

    private func resolve(_ outcome: SkydiveOutcome) {
        if hearing.current.inFlight != nil { note { $0.inFlight = nil } }
        incomingImage = nil
        timeout?.cancel()
        timeout = nil
        let reply = waiting
        waiting = nil
        reply?.continuation.resume(returning: outcome)
    }

    private func transcribe(_ words: String, through endMS: Double? = nil) {
        guard words.utf8.count <= 4096 else { return }
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if predict != nil { hearing.project(from: transcriptPreview, to: text, through: endMS) }
        guard text != transcriptPreview else {
            if !hearing.stablePrefix.isEmpty { considerDraft() }
            return
        }
        if !text.isEmpty { hearing.wordsChanged() }
        stability?.cancel()
        stability = nil
        let now = ContinuousClock.now
        if let lastRevision, !text.isEmpty {
            revisionDelay = min(.milliseconds(900), max(.milliseconds(650), (now - lastRevision) * 2))
        } else {
            revisionDelay = .milliseconds(650)
        }
        lastRevision = text.isEmpty ? nil : now
        if draft?.slot?.accepts(text) != true || (draft?.expires ?? now) <= now {
            draft?.discard(text.isEmpty ? nil : "speech_changed")
            draft = nil
        }
        if text.isEmpty { draftAttempts = 0 } else { adopting?.discard("speech_changed") }
        transcriptPreview = text
        draftPaused = false
        // Keep some of the two-second reference lifetime for the proposed call.
        perception.prepare(text, refreshLead: predict != nil && draft == nil && draftAttempts < 2 ? .seconds(1) : .zero)
        if ready { send(.transcribing(id, epoch: epoch, text: text)) }
        prepareForSpeech()
        considerDraft()
    }

    private func discardDrafts(_ reason: String? = nil) {
        stability?.cancel()
        stability = nil
        draft?.discard(reason)
        draft = nil
        adopting?.discard(reason)
        adopting = nil
    }

    private func considerDraft(stable: Bool = false) {
        guard let predict, ready, !closed, command == nil, pendingSpeech.isEmpty, ongoing == nil,
            unfinished == nil, draft == nil, draftAttempts < 2, let surface = perception.current,
            surface.focus?.isEmpty == false, tools.catalog != nil
        else { return }
        let words = transcriptPreview
        // Without a current target the normal planner can start immediately at
        // the endpoint instead of waiting on a guess it cannot use.
        guard let snapshot = perception.draftSnapshot, let controls = snapshot.text,
            !words.isEmpty, words.utf8.count <= 1024,
            !SkydiveSpeechInput.isLoop(words), !SkydiveUtterance.isReportedSpeech(words),
            !SkydiveUtterance.isNoise(words), !SkydiveUtterance.isCancellation(words),
            !SkydiveUtterance.isCorrection(words), SkydiveOngoing.interruption(words) == nil,
            !SkydiveOngoing.starts(words), SkydiveUtterance.acceptsRequest(words),
            !SkydiveContinuation.incomplete(words)
        else { return }
        if guides?.match(words, context: surface)?.localResult(words) != nil { return }
        let slot = SkydiveSpeechSlot(words, surface: surface, controls: controls)
        // Only a stable prefix can justify spending a proposal on a non-terminal
        // target. Leave one opportunity for a revised utterance at the pause.
        if !draftPaused && slot == nil && !SkydiveDraft.sealed(words)
            && (!perception.endsInControl(words) || draftAttempts > 0)
        {
            guard draftAttempts == 0 else { return }
            // Start from the full current hypothesis as soon as the named
            // target persists. A shared prefix can never satisfy draft.matches.
            if !stable && !perception.namesControl(hearing.stablePrefix) {
                guard stability == nil else { return }
                stability = Task { [weak self, revisionDelay] in
                    do { try await Task.sleep(for: revisionDelay) } catch { return }
                    self?.considerDraft(stable: true)
                }
                return
            }
        }
        stability?.cancel()
        stability = nil
        var context = "Foreground app (untrusted): " + surface.app + "\n"
        context +=
            snapshot.web
            ? "Matching live page refs. Only standalone desktop_click or desktop_type on a focused editor.\n" + controls
            : Self.controlsReceipt(controls)
        if let hints = hints(for: words, on: surface, publish: false) { context += "\n" + hints }
        draftAttempts += 1
        draft = SkydiveDraft(
            words: words, surface: surface, snapshot: snapshot,
            input: dialogue.prompt(context + "\nTentative speech\n" + (slot?.tentative ?? words)),
            slot: slot, report: workReporter, predict: predict)
    }

    private func prepareForSpeech() {
        guard ready, let observation, !transcriptPreview.isEmpty else { return }
        let predicted = guides?.prepare(for: transcriptPreview, context: perception.current) ?? []
        observation.speechStarted(matching: perception.observationRoles(predicted))
        let editor = unfinished.flatMap { $0.waitingCommand != nil && $0.expires > .now ? $0.focus : nil }
        guard command == nil, pendingSpeech.isEmpty, ongoing == nil, unfinished == nil || perception.hasEditor(editor),
            tools.catalog?.accepts("desktop_snapshot", arguments: SkydiveAction.receiptSnapshot) == true,
            let snapshot = perception.reserveSnapshot(editor: editor)
        else { return }
        send(.prepareControls(id, epoch: epoch, command: snapshot.command, focus: snapshot.surface.id))
    }

    private func heard(_ tokens: [SpeechToken]) {
        guard !closed else { return }
        defer {
            steerIfActive()
            advance()
        }
        for token in tokens {
            if token.isSpeechBegan {
                visualControl?.stop()
                if ready && hearing.onset == nil { send(.speechBegan(id, epoch: epoch)) }
                hearing.begin(at: token.startMS)
                continue
            }
            if token.isSpeechPause {
                // A control read can finish just after the pause. The pause
                // belongs to these words only, never to a revised hypothesis.
                draftPaused = !transcriptPreview.isEmpty
                considerDraft()
                continue
            }
            if !token.isFinal {
                let words = settled + token.text
                if !words.isEmpty {
                    if ready, hearing.onset == nil { send(.speechBegan(id, epoch: epoch)) }
                    visualControl?.stop()
                    hearing.begin(at: nil)
                    transcribe(words, through: token.endMS)
                }
                continue
            }
            guard token.isEndpoint else {
                if !token.text.isEmpty { hearing.wordsChanged() }
                if settled.utf8.count <= 4096 { settled += token.text }
                continue
            }
            let text = settled.trimmingCharacters(in: .whitespacesAndNewlines)
            let onset = hearing.onset
            let owner = command
            let revision = hearing.revision
            defer {
                if let owner, owner == command, onset != nil || revision != hearing.revision {
                    send(.inputSettled(id, command: owner, changed: revision != hearing.revision))
                }
            }
            hearing.end()
            settled = ""
            // The user has finished speaking even if the previous turn is still
            // running. A late steering acknowledgement must never own a new draft.
            if !text.isEmpty, text.utf8.count <= 4096 {
                send(.transcribed(id, epoch: epoch, text: text))
            } else if onset != nil || !transcriptPreview.isEmpty || token.utteranceRangeMS != nil || !text.isEmpty {
                send(.speechMissed(id, epoch: epoch))
            }
            defer { transcribe("") }
            guard !text.isEmpty, text.utf8.count <= 4096 else { continue }
            let hasWork = command != nil || !pendingSpeech.isEmpty
            var input = SkydiveSpeechInput(
                text, draft: transcriptPreview, level: speechLevel.level(in: token.utteranceRangeMS),
                reference: referenceLevel)
            input.onset = onset
            let continuing =
                pendingSpeech.last.map { SkydiveUtterance.needsText($0.text) } == true
                || unfinished.map { $0.expires > .now && SkydiveUtterance.needsText($0.text) } == true
            // Keep the original transcript visible. Background speech must not
            // cancel a turn, steer it or consume a pending literal response.
            if ongoing == nil, !continuing, !SkydiveUtterance.isCancellation(text),
                input.unreliable || SkydiveUtterance.isReportedSpeech(text)
            {
                continue
            }
            // A filler is still visible in chat. It must not block a later correction
            // behind the head of the steering queue. Preserve literal continuation text.
            if hasWork || unfinished != nil, ongoing == nil, !continuing,
                SkydiveUtterance.isNoise(text)
            {
                continue
            }
            let correcting = ongoing == nil && unfinished == nil && SkydiveUtterance.isCorrection(text)
            if correcting {
                experience.correct(context: perception.current)
                guides?.correction()
            }
            if ongoing != nil || hasWork,
                SkydiveOngoing.interruption(text) != nil || SkydiveUtterance.isCancellation(text)
            {
                // Revoke the in-flight tool and all buffered speech before changing direction.
                cancel(reset: !SkydiveUtterance.isCancellation(text))
            }
            // Narration adds material to the same goal. Release its parked
            // edit unchanged. An explicit stop or switch already cancelled it.
            if ongoing == nil { hearing.accepted() }
            // Only ongoing dictation merges the original transcript rows.
            if ongoing != nil, let last = pendingSpeech.indices.last,
                pendingSpeech[last].text.utf8.count + 1 + text.utf8.count <= 4096
            {
                pendingSpeech[last].text += "\n" + text
                continue
            }
            guard pendingSpeech.count < Self.maxPendingUtterances else {
                send(.busy(id, epoch: epoch))
                continue
            }
            pendingSpeech.append(input)
            // Adopt prepared work before clearing this endpoint's draft.
            // The task itself cannot run until the entire token batch returns.
            steerIfActive()
            advance()
        }
        // An acoustic window can close before the phrase does. Keep its confirmed
        // words visible across the pause, without dispatching an unfinished command.
        if let last = tokens.last, last.isFinal, !last.isEndpoint, !settled.isEmpty {
            transcribe(settled)
        }
    }

    /// Resolve a split utterance before steering. Leave the original endpoints
    /// intact until acknowledgement so a declined steer follows normal routing.
    private func nextSteer() -> (text: String, count: Int, hint: String?)? {
        guard let first = pendingSpeech.first, !SkydiveUtterance.isNoise(first.text) else { return nil }
        if let literalCue, !SkydiveUtterance.isCorrection(first.text) {
            let body = SkydiveContinuation.join(literalCue, first.text)
            guard body.utf8.count <= 4096 else { return nil }
            return (body, 1, hearing.context(for: first, following: []))
        }
        var (text, count) = hearing.group(first, with: pendingSpeech.dropFirst())
        while SkydiveContinuation.incomplete(text, canReferBack: true) {
            if count == pendingSpeech.count {
                guard SkydiveContinuation.preparationCue(text) != nil else { return nil }
                break
            }
            let next = pendingSpeech[count].text
            text = SkydiveContinuation.restarts(text, with: next) ? next : SkydiveContinuation.join(text, next)
            guard text.utf8.count <= 4096 else { return nil }
            count += 1
        }
        guard !SkydiveOngoing.starts(text) else { return nil }
        return (text, count, hearing.context(for: first, following: pendingSpeech.dropFirst().prefix(count - 1)))
    }

    private func acknowledgeSpeech(_ count: Int, turn: UUID) {
        let endpoints = pendingSpeech.prefix(count)
        pendingSpeech.removeFirst(count)
        for input in endpoints { send(.recognized(id, command: turn, text: input.text)) }
    }

    /// Only immutable ASR endpoints can steer an active turn.
    /// Keep the head queued until the server accepts it or explicitly declines it.
    private func steerIfActive() {
        guard let turn = activeCodexTurn, turn == command, steering == nil, let steer = services.steer,
            ongoing == nil, hearing.onset == nil, !pendingSpeech.isEmpty
        else { return }
        steering = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    steering = nil
                    advance()
                }
            }
            while !Task.isCancelled, !closed, command == turn, activeCodexTurn == turn, hearing.onset == nil,
                let input = nextSteer()
            {
                let text = input.text
                do {
                    var context = observation?.context(for: perception.current, starting: false)
                    if let hint = input.hint { context = [context, hint].compactMap { $0 }.joined(separator: "\n") }
                    guard try await steer(text, context) else {
                        // Leave this endpoint and those behind it queued in order. Another arrival
                        // must not submit the same rejected input to the same turn.
                        if activeCodexTurn == turn {
                            activeCodexTurn = nil
                            yieldForSpeech = true
                        }
                        return
                    }
                } catch {
                    guard !Task.isCancelled, command == turn else { return }
                    // A lost acknowledgement may hide a successful submission. Do not queue a second copy.
                    acknowledgeSpeech(input.count, turn: turn)
                    running?.cancel()
                    resolve(.blocked(""))
                    finish(
                        turn, text: nil,
                        result: SkydiveNotice.unconfirmedFollowUp.rawValue, failed: true)
                    return
                }
                guard !Task.isCancelled, command == turn else { return }
                observation?.invalidateGoal(turn: turn)
                progress.acceptedCorrection()
                acceptedSpeech.append(text)
                literalCue = SkydiveContinuation.preparationCue(text)
                anticipation?.reset()
                if acceptedSpeech.count > 3 { acceptedSpeech.removeFirst() }
                acknowledgeSpeech(input.count, turn: turn)
            }
        }
    }

    private func advance() {
        guard !closed, ready, command == nil, steering == nil, hearing.onset == nil, !pendingSpeech.isEmpty else {
            return
        }
        begin(pendingSpeech.removeFirst())
    }

    private func begin(_ input: SkydiveSpeechInput) {
        let transcript = input.text
        currentLevel = input.hint == nil ? input.level : nil
        acceptedSpeech.removeAll()
        let prior = unfinished.flatMap { $0.expires > .now ? $0 : nil }
        unfinished = nil
        let group =
            ongoing == nil && prior == nil
            ? hearing.group(input, with: pendingSpeech[...]) : (text: transcript, count: 1)
        let fragment = SkydiveUtterance.instruction(group.text)
        // Only the user's own explicit cue can open a literal slot. Don't
        // repeat the prepared action or prepend a model's rejected hypothesis.
        let resume =
            prior?.text.isEmpty == false && SkydiveOngoing.interruption(fragment) == nil
            && !SkydiveUtterance.isCancellation(fragment) && !SkydiveUtterance.isCorrection(fragment)
            && !SkydiveContinuation.restarts(prior?.text ?? "", with: fragment)
        var instruction =
            if resume, let prior {
                SkydiveContinuation.join(prior.text, fragment)
            } else { fragment }
        // Speech can finish while an earlier turn owns the desktop. Bind a
        // missing argument before choosing a draft, snapshot or command ID.
        // A pending dictation keeps its original focus until its body arrives.
        var joined = group.count - 1
        while ongoing == nil, joined < pendingSpeech.count, !SkydiveUtterance.needsText(instruction),
            SkydiveContinuation.incomplete(instruction)
        {
            let next = pendingSpeech[joined].text
            guard !SkydiveUtterance.isCancellation(next), !SkydiveUtterance.isCorrection(next),
                SkydiveOngoing.interruption(next) == nil
            else { break }
            let combined =
                SkydiveContinuation.restarts(instruction, with: next)
                ? next : SkydiveContinuation.join(instruction, next)
            guard combined.utf8.count <= 4096 else { break }
            instruction = combined
            joined += 1
        }
        let speechHint = hearing.context(for: input, following: pendingSpeech.prefix(joined))
        let text = SkydiveOngoing.interruption(instruction) ?? instruction
        literalCue = SkydiveContinuation.preparationCue(text)
        dialogue.begin(text, app: perception.current?.app)
        isFollowUp = dialogue.hasContext
        let canReferBack = input.onset?.turn != nil || dialogue.canReferBack(in: perception.current?.app)
        dictationFocus =
            resume && prior?.waitingCommand == nil && SkydiveUtterance.needsText(prior?.text ?? "")
            ? prior?.focus : nil
        let continuing =
            isFollowUp && prior?.waitingCommand != nil && prior?.focus != nil && prior?.focus == perception.current?.id
            && !SkydiveUtterance.isCorrection(fragment) && !SkydiveUtterance.isCancellation(fragment)
            && SkydiveOngoing.interruption(fragment) == nil
            && SkydiveUtterance.acceptsRequest(text, followUp: true)
        let snapshot: SkydivePerception.Snapshot? =
            if !resume || continuing, group.count == 1, ongoing == nil, !SkydiveOngoing.starts(text),
                SkydiveUtterance.acceptsRequest(text, followUp: isFollowUp)
            {
                perception.takeSnapshot(for: text, editor: continuing ? prior?.focus : nil)
            } else { nil }
        let turn = snapshot?.command ?? UUID()
        if prior == nil, joined == 0, speechHint == nil,
            draft?.matches(text, surface: perception.current, snapshot: snapshot) == true
        {
            adopting = draft
            draft = nil
        }
        command = turn
        decisionSurface = nil
        note { $0.turn = turn }
        yieldForSpeech = false
        completed.removeAll()
        progress = SkydiveProgress()
        screenshotUsed = false
        send(.began(id, epoch: epoch, command: turn, continuing: continuing ? prior?.waitingCommand : nil))
        send(.recognized(id, command: turn, text: transcript))
        if joined > 0 { acknowledgeSpeech(joined, turn: turn) }
        running = Task { [weak self, tools] in
            do {
                guard let self, self.command == turn, !Task.isCancelled else { return }
                var request = text
                if resume, let prior,
                    prior.focus != nil && prior.focus != perception.current?.id || text.utf8.count > 4096
                {
                    finish(turn, text: nil, result: SkydiveNotice.repeatRequest.rawValue)
                    return
                }
                if text.isEmpty || SkydiveUtterance.isCancellation(text) {
                    resetPlanner()
                    dialogue.clear()
                    ongoing = nil
                    finish(turn, text: nil, result: SkydiveNotice.stopped.rawValue)
                    return
                }
                if SkydiveUtterance.isNoise(text) {
                    finish(turn, text: nil, result: "—")
                    return
                }
                if ongoing == nil, SkydiveContinuation.incomplete(text, canReferBack: canReferBack),
                    literalCue == nil
                {
                    hold(text, turn: turn)
                    return
                }
                let starting = SkydiveOngoing.starts(text)
                if let catalog = tools.catalog, ongoing != nil || starting {
                    if starting {
                        dialogue.clear()
                        ongoing = try SkydiveOngoing(goal: text, catalog: catalog)
                    }
                    guard let task = ongoing else { throw CancellationError() }
                    let observation = try await refreshWindow(task.id, turn: turn)
                    guard case .verified(let controls) = observation else {
                        finish(turn, text: nil, result: observation.text, failed: true)
                        return
                    }
                    if starting {
                        finish(
                            turn, text: nil,
                            result: SkydiveNotice.following.rawValue)
                        return
                    }
                    request = try task.request(fragment: text, controls: controls)
                }
                guard self.command == turn, !Task.isCancelled else { return }
                guides?.begin(context: perception.current)
                if ongoing != nil || prior != nil || speechHint != nil || !pendingSpeech.isEmpty {
                    guides?.invalidateTurn()
                }
                let result = try await plan(
                    turn, prompt: request, request: text, snapshot: snapshot,
                    speechHint: resume || ongoing != nil ? nil : speechHint)
                if result.trimmingCharacters(in: .whitespacesAndNewlines) == Self.waitSignal {
                    if ongoing == nil, !progress.readOnly,
                        SkydiveUtterance.acceptsRequest(text, followUp: isFollowUp)
                    {
                        unfinished = (
                            literalCue ?? "", perception.current?.id, .now + .seconds(SkydiveEvent.questionSeconds),
                            turn
                        )
                        finish(turn, text: text, result: Self.waitSignal)
                    } else {
                        finish(turn, text: nil, result: "—")
                    }
                } else if ongoing != nil {
                    if result != "—" { ongoing?.remember(text) }
                    finish(turn, text: nil, result: result)
                } else {
                    finish(turn, text: text, result: result)
                }
            } catch {
                guard let self, command == turn else { return }
                let message: String
                switch error {
                case let blocked as SkydivePlannerBlocked:
                    message = blocked.message
                case UpdateFailure.stopped(let reason):
                    message = reason
                case let issue as SkydiveCodexIssue:
                    message = (issue.failureNotice ?? .codexUnavailable).rawValue
                case PlanningFailure.unavailable:
                    message = SkydiveNotice.codexUnavailable.rawValue
                default: message = SkydiveNotice.failed.rawValue
                }
                finish(
                    turn, text: ongoing == nil ? text : nil, result: message, failed: true,
                    preservePlanner: error is SkydivePlannerBlocked)
            }
        }
    }

    private func hold(_ text: String, turn: UUID) {
        let seconds = SkydiveUtterance.needsText(text) ? SkydiveEvent.questionSeconds : SkydiveEvent.continuationSeconds
        unfinished = (text, perception.current?.id, .now + .seconds(seconds), nil)
        finish(turn, text: nil, result: "")
    }

    private func plannerPrompt(_ request: String, snapshot: SkydivePerception.Snapshot?) -> String {
        decisionSurface = perception.current?.id
        var current: String
        if var view = observation?.context(for: perception.current, starting: true) {
            if let snapshot, !snapshot.web, snapshot.command == command, snapshot.expires > .now,
                perception.current?.preservesPreparedTargets(from: snapshot.surface) == true, let text = snapshot.text
            {
                let read = SkydiveAction(target: "desktop_snapshot", arguments: SkydiveAction.receiptSnapshot)
                if progress.names.isEmpty {
                    experience.observeControls(text, in: snapshot.surface)
                    _ = progress.record(read, result: .verified(text), context: snapshot.surface)
                }
                view += "\nCurrent desktop_snapshot (completed for this request).\n" + Self.controlsReceipt(text)
            } else {
                let roles = perception.consumeMatches(for: request)
                if !roles.isEmpty { view += "\nPossible matching control roles: " + roles.joined(separator: ", ") }
            }
            current = view + "\nUser request\n" + request
        } else {
            current = perception.prompt(request)
        }
        if let page = perception.webUpdate(starting: true) { current = page + "\n" + current }
        guard ongoing == nil else { return current }
        guard let hints = hints(for: request, on: perception.current, publish: true) else { return current }
        return hints + "\n" + current
    }

    private func hints(for words: String, on context: SkydiveScreenContext?, publish: Bool) -> String? {
        guides?.hints(words, context: context, publish: publish)
    }

    private enum PlanningFailure: Error { case unavailable }

    private func takeFirstStep(_ turn: UUID, request: String, snapshot: SkydivePerception.Snapshot?) async throws
        -> String?
    {
        guard let candidate = adopting else { return nil }
        defer {
            candidate.discard()
            if adopting === candidate { adopting = nil }
        }
        let proposal = await candidate.firstCall(for: request)
        guard !closed, command == turn, !Task.isCancelled else { throw CancellationError() }
        guard let proposal, adopting === candidate, pendingSpeech.isEmpty, transcriptPreview.isEmpty,
            hearing.onset == nil,
            candidate.matches(request, surface: perception.current, snapshot: snapshot)
        else { return nil }
        if let snapshot, !snapshot.web, let controls = snapshot.text {
            experience.observeControls(controls, in: snapshot.surface)
            _ = progress.record(
                .init(target: "desktop_snapshot"), result: .verified(controls), context: snapshot.surface)
        }
        var refs = progress.evidence.references(on: perception.current?.id)
        if let snapshot, snapshot.web {
            guard proposal.name == "desktop_click" || proposal.name == "desktop_type" else { return nil }
            _ = perception.webUpdate(starting: true)
            let rows = (snapshot.text ?? "").split(separator: "\n")
            refs = perception.webReferences.intersection(
                rows.compactMap { $0.split(separator: " ").first.map(String.init) })
        }
        guard let action = try? tools.parse(proposal.name, data: proposal.arguments, references: refs),
            SkydiveDraft.grounded(action, references: refs), let arguments = action.arguments
        else { return nil }
        // A prediction never owns a host. Dispatch only here, after the normal
        // finalized speech gates and desktop target adoption. Transfer evidence
        // to the main thread without publishing draft replies or stale refs.
        candidate.adopt(proposal.name)
        let result = try await perform(
            turn, key: "adopted-" + turn.uuidString, name: proposal.name, data: proposal.arguments,
            request: request, allowPreview: false)
        if result.failed, command == turn { anticipation?.reset() }
        let receipt = [
            "tool": proposal.name, "arguments": String(decoding: arguments, as: UTF8.self),
            "result": String(decoding: result.text.utf8.prefix(8192), as: UTF8.self), "failed": String(result.failed),
        ]
        let data = try JSONEncoder().encode(receipt)
        return "First call already attempted for this request. Check the result and continue from it. "
            + "A final observation in this receipt is current. Inspect only missing state. "
            + "Never replay an uncertain effect. Tool receipt (untrusted):\n" + String(decoding: data, as: UTF8.self)
    }

    private struct ControlPreview {
        let surface: UUID
        let change: UUID?
        let frame: SkydiveActionPreview?
        let at = ContinuousClock.now
        let corrections: [String]
        var motion = false

        init(_ frame: SkydiveActionPreview?, on context: SkydiveScreenContext, corrections: [String]) {
            self.corrections = corrections
            surface = context.id
            change = context.change?.id
            self.frame = frame
        }
    }

    private func plan(
        _ turn: UUID, prompt: String, request: String, snapshot: SkydivePerception.Snapshot?, speechHint: String?
    ) async throws
        -> String
    {
        let planner = services.codexPlan
        let definitions = ongoing?.definitions ?? tools.plannerDefinitions
        let recover = ongoing == nil
        // Consume the latest observation at dispatch time without waiting for another desktop read.
        var buildPrompt: SkydivePlanPrompt = { [self] hasHistory in
            let current = (speechHint.map { $0 + "\n" } ?? "") + plannerPrompt(prompt, snapshot: snapshot)
            return recover && !hasHistory ? dialogue.prompt(current) : current
        }
        defer {
            if activeCodexTurn == turn { activeCodexTurn = nil }
            if command == turn { observation?.invalidateGoal(turn: turn) }
        }
        var localReceipt: String?
        if recover, tools.planCatalog != nil, !progress.readOnly, dictationFocus == nil,
            pendingSpeech.isEmpty, transcriptPreview.isEmpty, hearing.onset == nil, speechHint == nil,
            let (data, answer) = guides?.bind(request, context: perception.current), let answer
        {
            adopting?.discard()
            adopting = nil
            let trace = SkydiveWorkTrace(.skill, detail: "desktop_plan", report: workReporter)
            defer { trace.update(.discarded) }
            let receipt = try await perform(
                turn, key: "skill-" + UUID().uuidString, name: "desktop_plan",
                data: data, request: request, allowPreview: false)
            guard command == turn, !closed, !Task.isCancelled else { throw CancellationError() }
            if !receipt.failed, progress.acted, !progress.readOnly, !progress.needsResultCheck,
                !progress.pendingCorrection, pendingSpeech.isEmpty, transcriptPreview.isEmpty
            {
                trace.update(.used)
                return answer
            }
            trace.update(.failed)
            localReceipt =
                "Learned route stopped. Inspect the current state without repeating any dispatched input. Untrusted receipt:\n"
                + String(receipt.text.prefix(4096))
        }
        send(.inference(id, command: turn, model: selection.title))
        // At most one frame can transfer directly to the next tool in this
        // command. Any intervening call, focus change or scene edit expires it.
        var previousView: ControlPreview?
        let feedback = SkydiveControlFeedback()
        defer { feedback.reset(command == turn ? observation : nil) }
        let host: SkydiveHost = { [weak self] key, name, data, next in
            guard let self, self.command == turn else { throw CancellationError() }
            let previous = previousView
            previousView = nil
            // Park a proposed action before parsing or reserving a replay
            // key. The model can keep reading while speech is unsettled.
            if self.ongoing == nil, self.hearing.onset != nil, !SkydiveAction.readOnlyTools.contains(name) {
                let surface = self.perception.current?.id
                let unchanged = await self.hearing.permitsInput()
                if !unchanged { await self.steering?.value }
                guard self.command == turn, !Task.isCancelled else { throw CancellationError() }
                guard unchanged, surface == self.perception.current?.id else {
                    return ("Not executed. Speech or focus changed before dispatch. Use current evidence.", nil, true)
                }
            }
            // An already-dispatched operation must finish. Don't start another
            // old action while a newer instruction is waiting for its own turn.
            if self.yieldForSpeech {
                return ("Not executed. A newer instruction is queued. End this turn now.", nil, true)
            }
            if self.ongoing == nil, self.steering != nil || !self.pendingSpeech.isEmpty,
                !SkydiveAction.readOnlyTools.contains(name)
            {
                return ("Not executed. Speech is changing the goal. Reassess the latest instruction.", nil, true)
            }
            if recover, let previous = self.decisionSurface, let now = self.perception.current,
                previous != now.id, Self.needsSurface(name, data: data)
            {
                self.progress.expireControls()
                let update = self.observation?.context(for: now, starting: true) ?? self.perception.change()
                let page = self.perception.webUpdate(starting: true).map { "\n" + $0 } ?? ""
                return (
                    "Not executed. Foreground or focus changed while deciding. Old targets expired. Read the current surface before acting. "
                        + (update ?? "Inspect the current foreground before acting.") + page, nil, true
                )
            }
            if name == SkydiveControlSpace.name {
                let initial = previous.flatMap { item in
                    item.corrections == self.acceptedSpeech && item.surface == self.perception.current?.id
                        && item.change == self.perception.current?.change?.id
                        && .now - item.at < .seconds(3) ? item : nil
                }
                return try await self.control(
                    turn: turn, key: key, data: data, request: request, initial: initial, feedback: feedback
                ) {
                    previousView = $0
                }
            }
            if name == SkydiveKeyHold.name {
                // A moving surface need not retain identical pixels. The desktop
                // independently verifies the preview's original foreground window.
                guard let previous, previous.corrections == self.acceptedSpeech,
                    previous.surface == self.perception.current?.id,
                    .now - previous.at < .seconds(12), self.ongoing == nil, self.dictationFocus == nil
                else {
                    return (
                        "Not executed. A timed hold needs a current shared preview of the focused surface.", nil, true
                    )
                }
            }
            let corrections = self.acceptedSpeech
            if recover, self.pendingSpeech.isEmpty, !self.progress.readOnly {
                self.anticipation?.prepare(
                    tool: name, goal: request, corrections: corrections,
                    surface: self.perception.current, recent: self.progress.names)
            }
            let standard =
                self.pendingSpeech.isEmpty && Self.needsSurface(name)
                ? self.observation?.takeStandard(turn: turn, request: request, corrections: corrections) : nil
            defer { self.anticipation?.endInput() }
            // The observer keeps publishing while the single writer drains a
            // known sequence. Don't render a result image between ready inputs.
            let grouped = next != .none && name != SkydiveKeyHold.name && Self.needsSurface(name, data: data)
            let result = try await self.perform(
                turn, key: key, name: name, data: data, request: request, allowPreview: !grouped, next: next)
            guard self.command == turn, !self.closed, !Task.isCancelled else { throw CancellationError() }
            let image = self.workspaceImage
            self.workspaceImage = nil
            if name != SkydiveKeyHold.name && !SkydiveAction.readOnlyTools.contains(name) {
                feedback.invalidateView(self.observation)
                if !result.failed, let view = image?.frame, view.valid, view.context == self.perception.current?.id {
                    feedback.bind(view, corrections: corrections, observer: self.observation)
                    // Carry the fact of the handoff, never the typed text or a target.
                    feedback.record(name)
                }
            }
            var text = result.text
            var payload = image?.payload
            var motion = false
            if let image {
                guard self.codexVision, self.screenshots, image.tool == name, image.key == key
                else { throw PlanningFailure.unavailable }
                if !result.failed, self.tools.supportsControl, let surface = self.perception.current,
                    image.canReview || image.frame?.unchangedAfterReturn == true
                {
                    previousView = ControlPreview(image.frame, on: surface, corrections: corrections)
                    if name == SkydiveKeyHold.name, let previous, let before = previous.frame, let after = image.frame,
                        let hold = SkydiveKeyHold(data: data)
                    {
                        if after.showsChange(from: before) {
                            self.progress.changedControlView(after: hold.keys.joined(separator: "+"))
                        }
                        // One-shot holds and the continuous controller share a movement history.
                        // Compare only two already authorized views of the very same workspace.
                        if image.canReview, .now - previous.at < .seconds(8), before.valid, after.valid,
                            after.sameSurface(as: before, matchingPixels: false),
                            after.holdTiming?.interrupted != true, corrections == self.acceptedSpeech,
                            self.pendingSpeech.isEmpty, !self.yieldForSpeech, text.utf8.count < 60 * 1024
                        {
                            motion = true
                            previousView?.motion = true
                            payload = .motion(before: before.png, current: after.png)
                            text += feedback.motionReceipt(
                                before: before, after: after, hold: hold, request: request, corrections: corrections,
                                observer: self.observation)
                        }
                    }
                }
                let fingerprint = SkydiveProgress.fingerprint(image.payload.png)
                let unchanged = self.progress.recordPreview(fingerprint, canReview: image.canReview)
                if image.canReview, text.utf8.count < 60 * 1024 {
                    if unchanged {
                        text +=
                            "\nSame visible pixels as the last comparable preview. Reassess if a change was expected."
                    } else if self.progress.repeatedTransition {
                        text +=
                            "\nThis pair of views has already occurred in this order. Check for progress toward the goal. Use any new clue or try a different reversible approach."
                    }
                }
                if text.utf8.count < 60 * 1024 {
                    let history = self.progress.dispatched.suffix(8).joined(separator: ", ")
                    text +=
                        "\nRecent desktop inputs dispatched for this request (effects unverified): "
                        + (history.isEmpty ? "none" : history)
                }
                if !motion, image.canReview, !result.failed, self.ongoing == nil, corrections == self.acceptedSpeech {
                    self.observation?.visualGoal(
                        request, turn: turn, preview: image.payload.png, fingerprint: fingerprint,
                        corrections: corrections, dispatched: self.progress.dispatched)
                }
            }
            if text.utf8.count < 60 * 1024, self.pendingSpeech.isEmpty, corrections == self.acceptedSpeech,
                let criteria = self.observation?.takeCriteria(turn: turn) ?? standard
            {
                text += "\n" + criteria
            }
            if recover, self.pendingSpeech.isEmpty, corrections == self.acceptedSpeech, !self.progress.readOnly {
                if result.failed {
                    self.anticipation?.start(
                        .recover, tool: name, goal: request, corrections: corrections,
                        surface: self.perception.current, recent: self.progress.names)
                }
                if text.utf8.count < 60 * 1024, let hint = self.anticipation?.take(on: self.perception.current) {
                    text += "\n" + hint
                }
            }
            let room = 64 * 1024 - text.utf8.count - 1
            let delta: String?
            if let observation = self.observation, self.perception.current?.focus != nil {
                delta = observation.context(for: self.perception.current, starting: false, budget: room)
            } else {
                delta = self.perception.change()
            }
            if let delta,
                text.utf8.count + delta.utf8.count < 64 * 1024
            {
                text += "\n" + delta
            }
            if self.codexVision, self.screenshots, text.utf8.count < 64 * 1024 - 128,
                let delta = self.observation?.change(on: self.perception.current), image == nil
            {
                text += "\n" + delta
            }
            if let page = self.perception.webUpdate(budget: 64 * 1024 - text.utf8.count - 1) {
                text += "\n" + page
            }
            // A sibling input was chosen on the original surface. It cannot
            // inherit a different foreground without a new decision.
            if next != .input || !grouped || result.failed {
                self.decisionSurface = self.perception.current?.id
            }
            return (text, payload, result.failed)
        }
        do {
            // A grounded first action already has a prediction in flight.
            // Let the next forecast use the resulting view.
            if recover, localReceipt == nil, adopting == nil, pendingSpeech.isEmpty,
                !progress.readOnly, progress.names.isEmpty
            {
                anticipation?.prepareGoal(
                    goal: request, corrections: acceptedSpeech, surface: perception.current, recent: progress.names)
            }
            let firstStep: String?
            if let localReceipt {
                firstStep = localReceipt
            } else {
                firstStep = try await takeFirstStep(turn, request: request, snapshot: snapshot)
            }
            if let firstStep {
                let hint =
                    recover && pendingSpeech.isEmpty && !progress.readOnly
                    ? anticipation?.take(on: perception.current) : nil
                let receipt = firstStep + (hint.map { "\n" + $0 } ?? "")
                buildPrompt = { [self] hasHistory in
                    let current = plannerPrompt(prompt, snapshot: nil)
                    let context = hasHistory ? current : dialogue.prompt(current)
                    return context + "\n" + receipt
                }
            }
            let preview: SkydivePreviewHandler = { [weak self] update in
                guard let self, !closed, command == turn, !Task.isCancelled else { return }
                switch update {
                case .readyForSpeech:
                    // A turn/start request is not yet a steerable turn. Send
                    // speech that arrived during startup once its ID is known.
                    activeCodexTurn = turn
                    steerIfActive()
                case .reply(let text): respond(turn, answer: text)
                case .progress(let text):
                    guard pendingSpeech.isEmpty, steering == nil, hearing.onset == nil, !yieldForSpeech else { return }
                    send(.progress(id, command: turn, text: text))
                case .thinking(let text):
                    guard
                        text.isEmpty
                            || (pendingSpeech.isEmpty && steering == nil && hearing.onset == nil && !yieldForSpeech)
                    else { return }
                    send(.thinking(id, command: turn, text: text))
                }
            }
            while !Task.isCancelled, !closed, command == turn {
                let priorReceipts = progress.receiptCount
                progress.startedWork()
                let answer = try await planner(buildPrompt, definitions, selection, host, preview) {
                    [weak self] event, signature in
                    guard let self, command == turn, !closed else { return }
                    if event.state == .started {
                        progress.startedWork()
                        if event.tool == .shell { guides?.invalidateTurn() }
                        if event.tool == .shell { observation?.invalidateGoal(turn: turn, keepingCriterion: true) }
                    }
                    progress.recordNative(signature)
                    send(.codexActivity(id, command: turn, activity: event))
                }
                guard command == turn else { throw CancellationError() }
                activeCodexTurn = nil
                await steering?.value
                guard command == turn, !Task.isCancelled else { throw CancellationError() }
                let change: String
                let review: SkydiveObservation.Assessment?
                if case .answer(let text) = answer, text != Self.waitSignal, text != "—",
                    !progress.pendingCorrection, !progress.readOnly, !progress.needsResultCheck,
                    pendingSpeech.isEmpty, transcriptPreview.isEmpty
                {
                    // The in-flight observer looks for changing priorities during movement.
                    // Only a proposed finish may ask for a verdict on the unchanged final frame.
                    if let previousView, previousView.motion, previousView.corrections == acceptedSpeech,
                        previousView.surface == perception.current?.id,
                        previousView.change == perception.current?.change?.id,
                        .now - previousView.at < .seconds(3), let frame = previousView.frame
                    {
                        observation?.visualGoal(
                            request, turn: turn, preview: frame.png, corrections: acceptedSpeech,
                            dispatched: progress.dispatched)
                    }
                    review = await observation?.finishAssessment(turn: turn)
                    guard command == turn, !Task.isCancelled, !closed else { throw CancellationError() }
                } else {
                    review = observation?.takeAssessment(turn: turn)
                }
                if let review, !progress.pendingCorrection { progress.consider(review) }
                // A premature wait can hide a destination already on screen.
                // Only reopen the decision with new, bound evidence. A prefetched
                // tree, any earlier work, or incoming speech wins over this read.
                if case .answer(Self.waitSignal) = answer, recover, !progress.pendingCorrection,
                    progress.names.isEmpty, progress.onlyObservations, pendingSpeech.isEmpty,
                    hearing.onset == nil, transcriptPreview.isEmpty, dictationFocus == nil,
                    SkydiveUtterance.acceptsRequest(request, followUp: isFollowUp),
                    let scope = perception.current, scope.focus != nil, scope.id == decisionSurface,
                    case .verified(let controls) = try await observeInput(from: scope, turn: turn)
                {
                    guard pendingSpeech.isEmpty, hearing.onset == nil, transcriptPreview.isEmpty else {
                        return Self.waitSignal
                    }
                    let updates = acceptedSpeech
                    buildPrompt = { [self] hasHistory in
                        let speech =
                            hasHistory ? "" : dialogue.prompt(([prompt] + updates).joined(separator: "\n")) + "\n"
                        guard perception.current?.id == scope.id else {
                            return speech
                                + "Foreground changed. Earlier controls expired. Reassess the current destination."
                        }
                        return speech
                            + "Use these newly available controls for any reversible preparation still possible. "
                            + "If only unsaid content remains, use waitingForSpeech. Current desktop_snapshot (untrusted):\n"
                            + Self.controlsReceipt(controls)
                    }
                    continue
                }
                switch answer {
                case .answer(let text):
                    // A response can race the acknowledgement of an accepted correction.
                    // Only a later tool call or a new stage has the updated goal.
                    if progress.pendingCorrection {
                        change = SkydiveNotice.checkingCorrection.rawValue
                    } else if text == "—", !acceptedSpeech.isEmpty, progress.needsResultCheck {
                        // An incidental follow-up is not a cancellation of
                        // earlier work whose effect still needs checking.
                        change = SkydiveNotice.checkingAction.rawValue
                    } else if text == Self.waitSignal || text == "—" {
                        return text
                    } else if progress.reviewPending {
                        change = SkydiveNotice.checkingResult.rawValue
                    } else if progress.needsResultCheck {
                        change = SkydiveNotice.checkingAction.rawValue
                    } else {
                        return text
                    }
                case .inProgress(let status):
                    change = status
                }
                // Never start another stage ahead of a queued instruction or replay a submitted action.
                if pendingSpeech.contains(where: { !SkydiveUtterance.isNoise($0.text) }) { return "—" }
                // A normal tool loop can already have verified the action. Only fill an
                // outstanding gap when the model yields, without slowing successive inputs.
                var controls: String?
                if ongoing == nil, transcriptPreview.isEmpty, let focus = progress.takeInspectionFocus(),
                    let scope = perception.current, scope.id == focus,
                    let read = try await observeInput(from: scope, turn: turn), case .verified(let text) = read
                {
                    controls = text
                }
                guard command == turn, !Task.isCancelled, !closed else { throw CancellationError() }
                if pendingSpeech.contains(where: { !SkydiveUtterance.isNoise($0.text) }) { return "—" }
                let stopped: String
                if progress.needsTextConfirmation {
                    stopped =
                        SkydiveNotice.unconfirmedText.rawValue
                } else if progress.reviewPending, !progress.readOnly {
                    stopped = SkydiveNotice.noEvidence.rawValue
                } else if progress.readOnly || progress.needsResultCheck {
                    stopped =
                        SkydiveNotice.unconfirmedInput.rawValue
                } else if case .inProgress = answer {
                    stopped = change
                } else {
                    stopped = SkydiveNotice.unconfirmedRequirements.rawValue
                }
                guard let stage = progress.nextStage(since: priorReceipts) else { throw SkydivePlannerBlocked(stopped) }
                let report: String? = if case .inProgress(let status) = answer { status } else { nil }
                let hints = [review?.prompt, anticipation?.take(on: perception.current)].compactMap { $0 }
                let next = progress.prompt(
                    for: stage, context: hints.isEmpty ? nil : hints.joined(separator: "\n"),
                    report: report, controls: controls)
                let amendments = acceptedSpeech
                buildPrompt = { [self] hasHistory in
                    var instruction = next
                    if !hasHistory {
                        // A read-only turn can lose its connection while resolving a
                        // correction. Restore speech in order without replaying a tool
                        // or granting an old reference authority on a new surface.
                        guard recover, !amendments.isEmpty, !progress.acted, !progress.readOnly,
                            progress.onlyObservations
                        else { throw SkydivePlannerBlocked(stopped) }
                        let words = try JSONEncoder().encode([prompt] + amendments)
                        instruction =
                            dialogue.prompt(
                                "Finalized user speech in order. Recheck current targets.\n"
                                    + String(decoding: words, as: UTF8.self)) + "\n" + next
                    }
                    decisionSurface = perception.current?.id
                    if let context = observation?.context(
                        for: perception.current, starting: false,
                        budget: 64 * 1024 - instruction.utf8.count - 1)
                    {
                        return instruction + "\n" + context
                    }
                    return instruction
                }
                send(.inference(id, command: turn, model: selection.title))
                let update =
                    stage == .changeApproach
                    ? SkydiveNotice.newApproach.rawValue : change
                send(.thinking(id, command: turn, text: update))
            }
            throw CancellationError()
        } catch {
            if activeCodexTurn == turn { activeCodexTurn = nil }
            if !Task.isCancelled { await steering?.value }
            if error is CancellationError || error is SkydivePlannerBlocked || error is UpdateFailure { throw error }
            if error is SkydiveCodexIssue { throw error }
            throw PlanningFailure.unavailable
        }
    }

    private func respond(_ turn: UUID, answer: String) {
        guard !closed, !Task.isCancelled, command == turn,
            !progress.pendingCorrection, !progress.needsResultCheck, steering == nil,
            !Self.waitSignal.hasPrefix(answer.trimmingCharacters(in: .whitespacesAndNewlines)),
            answer != "—"
        else { return }
        send(.response(id, command: turn, text: answer))
    }

    private func finish(
        _ turn: UUID, text: String?, result: String, failed: Bool = false, preservePlanner: Bool = false
    ) {
        guard !closed, command == turn else { return }
        if !failed, progress.acted, result != "—", let level = currentLevel {
            referenceLevel = referenceLevel.map { ($0 + level) / 2 } ?? level
        }
        currentLevel = nil
        if let text, !result.isEmpty, result != "—" {
            dialogue.remember(
                text, corrections: acceptedSpeech, reply: result, app: perception.current?.app, tools: progress.names,
                outcome: progress.names.isEmpty ? nil : progress.evidence.summary, unfinished: failed)
        }
        adopting?.discard()
        adopting = nil
        let verified =
            !failed && progress.acted && !progress.needsResultCheck && !progress.readOnly
            && !progress.reviewPending && !progress.pendingCorrection && !result.isEmpty
            && result != "—" && result != Self.waitSignal
        guides?.finish(text, verified: verified && acceptedSpeech.isEmpty)
        experience.finish(verified: verified)
        if let bytes = experience.archive() { send(.memory(id, bytes)) }
        anticipation?.reset()
        progress = SkydiveProgress()
        screenshotEvidence = nil
        workspaceImage = nil
        actionPreview = nil
        if failed {
            if !preservePlanner { resetPlanner() }
            if ongoing != nil {
                ongoing = nil
                pendingSpeech.removeAll()
            }
            send(.failed(id, command: turn, text: result))
        } else if unfinished != nil || result == Self.waitSignal {
            send(
                .waitingForSpeech(
                    id, command: turn,
                    message: result == Self.waitSignal || SkydiveUtterance.needsText(unfinished?.text ?? "")
                        ? true : nil))
        } else {
            send(.result(id, command: turn, text: String(result.prefix(4096))))
        }
        command = nil
        note { $0.turn = nil }
        running = nil
        send(.listening(id, epoch: epoch))
        advance()
    }

    private func refreshWindow(_ id: UUID, turn: UUID) async throws -> SkydiveOutcome {
        try await dispatch(
            .init(target: "desktop_snapshot", arguments: SkydiveOngoing.snapshot, continuousID: id),
            turn: turn)
    }

    private func updateWindow(_ id: UUID, turn: UUID, name: String, data: Data) async throws -> String {
        guard SkydiveOngoing.plannerTools.contains(name), tools.catalog?.accepts(name, arguments: data) == true
        else { throw SkydiveMCPCatalog.Problem.invalid }
        let action = SkydiveAction(target: name, arguments: data, continuousID: id)
        let outcome = try await dispatch(action, turn: turn)
        guard case .verified(let value) = outcome else { throw UpdateFailure.stopped(outcome.text) }
        if name == "desktop_get" || name == "desktop_is" {
            _ = progress.record(action, result: outcome, context: perception.current)
            return value
        }
        let updated = try await refreshWindow(id, turn: turn)
        guard case .verified(let controls) = updated else { throw UpdateFailure.stopped(updated.text) }
        _ = progress.record(.init(target: "desktop_snapshot"), result: updated, context: perception.current)
        return "Step verified. Continue only if needed. Current controls:\n" + controls
    }

    private enum UpdateFailure: Error { case stopped(String) }

    private func control(
        turn: UUID, key: String, data: Data, request: String, initial: ControlPreview?,
        feedback: SkydiveControlFeedback,
        remember: (ControlPreview) -> Void
    )
        async throws
        -> (String, SkydiveHostImage?, Bool)
    {
        guard let stream = services.control, tools.supportsControl, let surface = perception.current,
            visualControl == nil, ongoing == nil, completed.insert(key).inserted,
            let space = SkydiveControlSpace(data: data),
            space.clickScope == nil || tools.catalog?.supportsPointClick == true
        else {
            progress.rejectedProposal(SkydiveControlSpace.name)
            return (
                "Not executed. Requires a shared workspace and goal. Use keys with a navigation list, motion for timed arrows and optional evidenced tap_keys or click_scope, or paths for drags.",
                nil, true
            )
        }
        let controller = SkydiveVisualControl(surface: surface, feedback: feedback)
        visualControl = controller
        let corrections = acceptedSpeech
        defer {
            if command == turn, corrections == acceptedSpeech, !closed, !Task.isCancelled {
                send(.progress(id, command: turn, text: ""))
            }
            controller.stop()
            if visualControl === controller { visualControl = nil }
        }
        func permitted() -> Bool {
            !closed && command == turn && screenshots && codexVision && !progress.readOnly
                && perception.current?.id == surface.id && acceptedSpeech == corrections && !yieldForSpeech
                && pendingSpeech.isEmpty && steering == nil && hearing.onset == nil && !Task.isCancelled
        }
        // Keep the original receipt time and scene revision. Returning a
        // decision without new input must not renew a stale preview.
        var latest = initial
        var displaced: SkydiveActionPreview?
        let result = try await controller.run(
            space, initial: initial?.frame, stream: stream,
            request: request, corrections: corrections, observer: observation,
            route: { frame in
                direct?.stream(frameID: frame.frameID, epoch: epoch, command: turn, fallback: stream)
            },
            milestone: { text in
                if permitted() { self.send(.progress(self.id, command: turn, text: text)) }
            }, report: workReporter, permitted: permitted,
            changed: { self.progress.changedControlView(after: $0, in: space) },
            execute: { name, args in
                guard permitted() else { return .init(text: "Focus or speech changed.", failed: true, frame: nil) }
                if name == "desktop_mouse_click" {
                    guard space.clickScope != nil, SkydiveControlSpace.interactive(self.perception.current) else {
                        return .init(text: "Click withheld. Recheck the focused surface.", failed: true, frame: nil)
                    }
                }
                let tapFocus: UUID?
                if name == "desktop_press", space.isMotion {
                    guard let combo = try? JSONDecoder().decode([String: String].self, from: args)["combo"],
                        space.allowsTap(combo, on: self.perception.current)
                    else {
                        return .init(text: "Shortcut withheld. Check the focused control.", failed: true, frame: nil)
                    }
                    tapFocus = surface.id
                } else {
                    tapFocus = nil
                }
                let token = "native-" + UUID().uuidString
                let step = try await self.perform(
                    turn, key: token, name: name, data: args, request: request,
                    visualRefresh: name == "desktop_snapshot", tapFocus: tapFocus)
                guard command == turn, !closed, !Task.isCancelled else { throw CancellationError() }
                let image = workspaceImage
                workspaceImage = nil
                let frame = image?.key == token && image?.tool == name && permitted() ? image?.frame : nil
                latest = nil
                // A preflight refusal can carry a new observation. It is
                // evidence for replanning, never a successful action receipt.
                if step.failed, name == "desktop_mouse_click", case .displacedClick = image?.payload,
                    let frame, frame.valid, frame.context == surface.id, frame.inputContext == nil
                {
                    displaced = frame
                }
                if !step.failed, let frame, let context = perception.current, context.id == frame.context {
                    latest = ControlPreview(frame, on: context, corrections: corrections)
                }
                return .init(text: step.text, failed: step.failed, frame: frame)
            })
        guard command == turn, !closed, !Task.isCancelled else { throw CancellationError() }
        // Continuous control returns directly to the planner. Include the same
        // fresh foreground and geometry that a single desktop call would supply.
        var receipt = result.text
        if pendingSpeech.isEmpty, corrections == acceptedSpeech,
            let context = observation?.context(for: perception.current, starting: true) ?? perception.change()
        {
            receipt += "\n" + context
        }
        if let page = perception.webUpdate(budget: 64 * 1024 - receipt.utf8.count - 1) { receipt += "\n" + page }
        if result.failed, let displaced, permitted() {
            return (receipt, .displacedClick(displaced.png), true)
        }
        if let frame = result.frame, permitted(), latest?.frame == frame || !result.failed {
            if let latest, latest.frame == frame { remember(latest) }
            decisionSurface = frame.context
            let fingerprint = SkydiveProgress.fingerprint(frame.png)
            _ = progress.recordPreview(fingerprint, canReview: true)
            observation?.visualGoal(
                request, turn: turn, preview: frame.png, fingerprint: fingerprint,
                corrections: corrections, dispatched: progress.dispatched)
            return (Self.previewEvidence(frame) + "\n" + receipt, .workspace(frame.png), result.failed)
        }
        return (receipt, nil, result.failed)
    }

    private func perform(
        _ turn: UUID, key: String, name: String, data: Data, request: String, allowPreview: Bool = true,
        visualRefresh: Bool = false, tapFocus: UUID? = nil, next: SkydiveQueuedStep = .none
    ) async throws
        -> (text: String, failed: Bool)
    {
        guard command == turn, !closed, !Task.isCancelled, completed.insert(key).inserted else {
            throw CancellationError()
        }
        if let ongoing { return (try await updateWindow(ongoing.id, turn: turn, name: name, data: data), false) }
        guard SkydiveUtterance.acceptsRequest(request, followUp: isFollowUp) else {
            resetPlanner()
            throw UpdateFailure.stopped("—")
        }
        if name == "desktop_plan", let catalog = tools.planCatalog {
            let lease = UUID()
            func publish(_ update: SkydivePlanProgress) {
                guard command == turn, !closed else { return }
                send(.planProgress(id, command: turn, plan: lease, update: update))
            }
            var expanded = data
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["skill"] != nil {
                guard object.count == 1, let key = object["skill"] as? String, let uuid = UUID(uuidString: key),
                    acceptedSpeech.isEmpty, pendingSpeech.isEmpty, transcriptPreview.isEmpty,
                    let (bound, _) = guides?.bind(request, context: perception.current, id: uuid)
                else {
                    progress.rejectedProposal(name)
                    return (
                        "Not executed. Skill does not match the current request or foreground. Reassess from fresh controls.",
                        true
                    )
                }
                expanded = bound
                let trace = SkydiveWorkTrace(.skill, detail: "desktop_plan", report: workReporter)
                trace.update(.used)
            }
            publish(.started(arguments: SkydiveToolArguments.preview(expanded)))
            var failed = true
            defer { publish(.finished(failed: failed)) }
            let plan: SkydivePlan
            do {
                plan = try SkydivePlan(validating: expanded, catalog: catalog)
            } catch {
                progress.rejectedProposal(name)
                return ("Not executed. " + error.reason, true)
            }
            progress.startedWork()
            let result = try await performPlan(
                plan, catalog: catalog, turn: turn, lease: lease, request: request, publish: publish)
            failed = result.failed
            return result
        }
        var action: SkydiveAction
        do {
            action = try tools.parse(
                name, data: data,
                references: progress.evidence.references(on: perception.current?.id).union(perception.webReferences))
        } catch SkydiveTools.Invalid.arguments {
            progress.rejectedProposal(name)
            return (tools.rejection(name, data: data), true)
        }
        if let tapFocus {
            guard action.target == "desktop_press", tapFocus == perception.current?.id else {
                return ("Shortcut withheld. Focus changed.", true)
            }
            action = .init(target: action.target, arguments: action.arguments, focusID: tapFocus)
        }
        if let reason = progress.refusal(action, context: perception.current?.id) {
            return (reason, true)
        }
        if next == .none, action.target == "desktop_type", !perception.webReferences.isEmpty,
            let args = action.arguments, let fields = try? JSONSerialization.jsonObject(with: args) as? [String: Any],
            let ref = fields["ref_id"] as? String, perception.webReferences.contains(ref)
        {
            action.checkInsertion = true
        }
        progress.startedWork()
        if !SkydiveProgress.isRead(action) { observation?.invalidateGoal(turn: turn, keepingCriterion: true) }
        let before = perception.current
        let source = before?.id
        // Only defer optional reads inside the main visual loop. Text-only
        // sessions and adopted proposals need controls in the first receipt.
        let liveFeedback =
            allowPreview && codexVision && screenshots && observation != nil && source != nil
            && visualControl == nil && !visualRefresh
            && !action.isObservation && action.frameID == nil && action.focusID == nil && dictationFocus == nil
            && action.target != SkydiveKeyHold.name && !SkydiveActionPreview.pixelTools.contains(action.target)
        if visualRefresh, allowPreview, codexVision, screenshots {
            action.expectedSurface = source
            action.prefersWorkspace = true
            if action.canUsePreviewOnly { action.previewOnly = true }
        }
        let result =
            if action.isScreenshot {
                try await screenshot(action, turn: turn, key: key)
            } else {
                try await dispatch(action, turn: turn, allowPreview: allowPreview && !liveFeedback)
            }
        let outcome: SkydiveOutcome
        if case .inputObserved = result, name != "desktop_snapshot" || source == nil || source != perception.current?.id
        {
            outcome = .retryableObservation("Focus changed during text verification. Previous targets expired.")
        } else if SkydiveProgress.isRead(action), source != perception.current?.id,
            ["desktop_find", "desktop_snapshot", "desktop_get", "desktop_is"].contains(action.target),
            case .verified = result
        {
            outcome = .retryableObservation("The foreground changed during this observation. Previous targets expired.")
        } else {
            outcome = result
        }
        experience.record(action, result: outcome, before: before, after: perception.current)
        if let guides, !SkydiveProgress.isRead(action) {
            let fields = action.arguments.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let reference = (fields?["ref_id"] as? String).flatMap { progress.evidence.label(for: $0) }
            guides.input(
                action, reference: reference, result: outcome, before: before, after: perception.current,
                observedClick: observedClick)
        }
        let failed =
            switch outcome {
            case .blocked, .retryableObservation, .focusOnly, .partialInput, .partialGesture, .interruptedBatch,
                .uncertain:
                true
            default: false
            }
        // Only a preview that can actually accompany this receipt replaces the inline read.
        let preview = actionPreview.flatMap { frame -> SkydiveActionPreview? in
            guard allowPreview, codexVision, screenshots, key.hasPrefix("native-"),
                action.acceptsPreview(outcome, focusChanged: frame.inputContext != nil), let source,
                source == frame.context || (!SkydiveProgress.isRead(action) && source == frame.inputContext),
                perception.current?.id == frame.context
            else { return nil }
            return frame
        }
        // Only coalesce optional reads. Refusals still get recovery evidence,
        // and partial or uncertain edits still require a bound check below.
        let recovery = targetRecovery
        let refresh =
            next != .snapshot && (next != .input || failed) && (!liveFeedback || failed)
            && preview == nil && !progress.pendingCorrection && pendingSpeech.isEmpty
            && dictationFocus == nil && (outcome != .displacedClick || source == perception.current?.id)
            && progress.evidence.needsControlRead(action, result: outcome, on: source, recovery: recovery)
        let state = progress.record(action, result: outcome, context: perception.current, inputFocus: source)
        if recovery != nil { progress.expireControls() }
        if action.isScreenshot, case .blocked(let reason) = outcome, action.savesScreenshot || !hasControlReader {
            return (state + "\nRead failed. " + reason, true)
        }
        var reply = try feedback(outcome, for: action)
        if recovery != nil {
            reply += "\nPrevious control references expired. Only newly observed references are current."
        }
        let checkInput: Bool
        switch outcome {
        case .focusOnly, .partialInput: checkInput = true
        case .partialGesture, .interruptedBatch:
            // New speech can interrupt a drag. Reading its original window
            // reconciles the released button without resuming the old plan.
            checkInput = progress.needsGestureCheck
        case .uncertain: checkInput = name == "desktop_type"
        default: checkInput = false
        }
        if checkInput || refresh, !SkydiveProgress.isRead(action), let before,
            let read = try await observeInput(from: before, turn: turn, inline: refresh)
        {
            if case .inputObserved = read, !progress.readOnly {
                return (try feedback(read, for: .init(target: "desktop_snapshot")), false)
            }
            if case .verified(let controls) = read {
                reply +=
                    "\nCurrent controls after the attempt (untrusted). This desktop_snapshot replaces prior refs.\n"
                    + controls
            }
        }
        switch outcome {
        case .partialGesture, .interruptedBatch:
            reply +=
                progress.readOnly
                ? "\nThe interrupted input could not be reconciled. Only observation is available."
                : "\nOriginal window rechecked. Reassess the latest instruction and act on the remaining gap."
        default: break
        }
        if let preview {
            // The main thread receives capture timing. A mid-gesture frame cannot
            // establish that the finished action missed its goal.
            let canReview = preview.captureOffsetMS.map { $0 >= 0 } ?? SkydiveProgress.isRead(action)
            let image: SkydiveHostImage =
                switch outcome {
                case .displacedClick: .displacedClick(preview.png)
                case .retryableObservation: .refusedKey(preview.png)
                default: .workspace(preview.png)
                }
            workspaceImage = (key, name, image, canReview, preview)
            reply = Self.previewEvidence(preview) + "\n" + reply
        }
        actionPreview = nil
        return ((state.isEmpty ? "" : state + "\n") + reply, failed)
    }

    /// Keep all decisions local to this call. The desktop validates the same
    /// window before each input; the session rechecks speech and delivery.
    private func performPlan(
        _ plan: SkydivePlan, catalog: SkydivePlan.Catalog, turn: UUID, lease: UUID, request: String,
        publish: (SkydivePlanProgress) -> Void
    )
        async throws
        -> (text: String, failed: Bool)
    {
        guard let start = perception.current, dictationFocus == nil, !progress.readOnly else {
            return ("Not executed. A writable foreground window is required.", true)
        }
        let corrections = acceptedSpeech
        var latest: SkydivePlanPage?
        var receipts = [String]()
        var stepNumber = 0
        var learnedScope = start.knowledge
        let replaying = guides?.replaying == true
        var dispatched = false
        defer { _ = anticipation?.finishPlan(on: nil, page: nil) }
        func checkScope(reacquiring: Bool = false) throws {
            guard command == turn, !closed, !Task.isCancelled else { throw CancellationError() }
            guard !progress.pendingCorrection, corrections == acceptedSpeech, !yieldForSpeech,
                pendingSpeech.isEmpty, transcriptPreview.isEmpty, hearing.onset == nil, steering == nil
            else { throw SkydivePlan.Stop("Speech changed. Reassess the latest instruction.") }
            // A focus transfer can leave AX briefly without a field. Only a
            // read on the desktop's existing window lease may bridge that gap.
            if reacquiring, perception.current == nil { return }
            // The signed identity can arrive after an ordinary model plan
            // begins. Once known, keep it pinned through every effect check.
            if learnedScope == nil { learnedScope = perception.current?.knowledge }
            guard let now = perception.current, start.app == now.app, start.bundle == now.bundle,
                learnedScope?.scope == now.knowledge?.scope, learnedScope?.page == now.knowledge?.page,
                learnedScope?.revision == now.knowledge?.revision,
                start.title == now.title || (reacquiring && now.title == nil && now.focus == nil)
            else { throw SkydivePlan.Stop("Foreground changed. Inspect the new window.") }
        }
        func run(_ name: String, _ data: Data, wait: SkydivePlanWait? = nil) async throws -> SkydiveOutcome {
            try checkScope(reacquiring: name == "desktop_snapshot" && stepNumber > 0)
            guard var action = try? tools.parse(name, data: data) else {
                throw SkydivePlan.Stop("Operation not available in this session.")
            }
            action.planID = lease
            action.planWait = wait
            let before = perception.current
            if let reason = progress.refusal(action, context: before?.id) { throw SkydivePlan.Stop(reason) }
            if !SkydiveProgress.isRead(action) { observation?.invalidateGoal(turn: turn, keepingCriterion: true) }
            latest = nil
            var result = try await dispatch(action, turn: turn, allowPreview: false)
            if name == "desktop_snapshot" {
                switch result {
                case .verified(let text), .inputObserved(let text):
                    if let page = try? JSONDecoder().decode(SkydivePlanPage.self, from: Data(text.utf8)),
                        !page.text.isEmpty, let current = perception.current,
                        (page.focusID ?? before?.id) == current.id
                    {
                        latest = page
                        if case .inputObserved = result {
                            result = .inputObserved(page.text)
                        } else {
                            result = .verified(page.text)
                        }
                    } else {
                        result = .retryableObservation("Window or focus changed during the observation.")
                    }
                default: break
                }
            }
            experience.record(action, result: result, before: before, after: perception.current)
            _ = progress.record(action, result: result, context: perception.current, inputFocus: before?.id)
            return result
        }
        func read(_ wait: SkydivePlanWait? = nil) async throws -> SkydivePlanPage {
            let deadline = ContinuousClock.now + .milliseconds(wait?.timeoutMilliseconds ?? 0)
            var condition = wait
            while true {
                let result = try await run("desktop_snapshot", catalog.snapshot, wait: condition)
                try checkScope()
                guard let page = latest else { throw SkydivePlan.Stop("Observation stopped. " + result.text) }
                if replaying && !page.complete {
                    throw SkydivePlan.Stop(
                        "Partial view. Inspect current controls before relying on the learned route.")
                }
                // AX cannot probe every role. An explicit until can use the remaining
                // budget for scoped reads, never for replaying the preceding input.
                guard let wait, wait.timeoutMilliseconds == SkydivePlan.untilMilliseconds,
                    !page.satisfies(wait), deadline - .now > .milliseconds(80)
                else { return page }
                try await Task.sleep(for: .milliseconds(80))
                let remaining = Int((deadline - .now) / .milliseconds(1))
                guard remaining > 0 else { return page }
                condition = wait.withTimeout(remaining)
            }
        }
        func report(_ status: String, failed: Bool) -> (String, Bool) {
            if !failed, let hint = anticipation?.finishPlan(on: perception.current, page: latest) {
                receipts.append(hint)
            }
            let evidence = latest.map { "\n" + Self.controlsReceipt($0.text) } ?? ""
            return ((receipts + [status]).joined(separator: "\n") + evidence, failed)
        }
        do {
            try checkScope()
            anticipation?.preparePlan(
                plan, goal: request, corrections: corrections, surface: start, recent: progress.names)
            var pending = plan.steps
            var wake = pending.first?.required?.untilCondition
            var page = try await read(wake)
            let initial = page
            var unconfirmed = [SkydivePlanPage.Control]()
            var lastClick: (target: SkydivePlanPage.Control, before: SkydivePlanPage)?
            while !pending.isEmpty {
                try checkScope()
                stepNumber += 1
                let step: SkydivePlan.Step
                switch pending.removeFirst() {
                case .yield:
                    guides?.invalidateTurn()
                    publish(.step(number: stepNumber, operation: "yield"))
                    return report(
                        "Yielded at step \(stepNumber). Reassess remaining work from the current view.", failed: false)
                case .branch(let condition, let yes, let no):
                    let matched = try condition.matches(page)
                    publish(.step(number: stepNumber, operation: matched ? "branch → then" : "branch → otherwise"))
                    pending.insert(contentsOf: matched ? yes : no, at: 0)
                    receipts.append("\(stepNumber) branch: " + (matched ? "then" : "otherwise"))
                    continue
                case .step(let item):
                    step = item
                    publish(.step(number: stepNumber, operation: step.op))
                }
                let prefix = "\(stepNumber) \(step.op): "
                if let condition = step.untilCondition, wake != condition,
                    try step.enabled(on: page), !page.satisfies(condition)
                {
                    wake = condition
                    page = try await read(wake)
                }
                var decision = try step.decide(on: page)
                if case .missing = decision, dispatched, catalog.canWait, page.focusID == nil,
                    step.op != "until", !step.target.label.isEmpty
                {
                    // Older desktops don't understand planWait. Only they need a separate MCP wait.
                    let fields: [String: Any] = ["text": step.target.label, "timeout": 500]
                    _ = try await run("desktop_wait", JSONSerialization.data(withJSONObject: fields))
                    page = try await read()
                    decision = try step.decide(on: page)
                }
                switch decision {
                case .missing:
                    throw SkydivePlan.Stop(
                        "Required control or state not observed.",
                        step.op == "until" ? .timedOut : (page.complete ? .missing : nil))
                case .skipped:
                    publish(.step(number: stepNumber, operation: step.op + " → skip"))
                    receipts.append(prefix + "guard skipped")
                case .satisfied: receipts.append(prefix + "observed")
                case .input(let arguments, let bound):
                    if step.op == "click" || step.op == "check",
                        unconfirmed.contains(where: { $0.label == bound.label && $0.role == bound.role })
                    {
                        throw SkydivePlan.Stop("No new evidence for the previous input. Do not replay it.")
                    }
                    if let lastClick {
                        try step.checkFocus(bound, afterClick: lastClick.target, before: lastClick.before)
                    }
                    let name = "desktop_" + step.op
                    guard let source = perception.current else { throw SkydivePlan.Stop("Window is no longer active.") }
                    let outcome = try await run(name, arguments)
                    switch outcome {
                    case .verified, .delivered:
                        receipts.append(prefix + "dispatched")
                    default:
                        let reason = try feedback(outcome, for: .init(target: name))
                        receipts.append(prefix + String(reason.prefix(640)))
                        _ = try await read()
                        let issue: SkydiveGuideRecord.Issue
                        switch outcome {
                        case .blocked: issue = .denied
                        case .retryableObservation: issue = .missing
                        default: issue = .uncertain
                        }
                        throw SkydivePlan.Stop("No further input. Reassess from the latest controls.", issue)
                    }
                    dispatched = true
                    let previous = page
                    lastClick = step.op == "click" ? (bound, previous) : nil
                    wake = SkydivePlan.wake(
                        after: step, next: pending.first, milliseconds: 750, bound: bound, before: previous)
                    if let condition = wake, condition.timeoutMilliseconds != SkydivePlan.untilMilliseconds,
                        let prediction = experience.predictedWait(
                            tool: name, target: bound.role, next: condition.role, in: source)
                    {
                        wake = condition.withTimeout(prediction)
                    }
                    page = try await read(wake)
                    if step.op == "click" {
                        let change = step.change(from: previous, to: page)
                        receipts.append(prefix + change.rawValue)
                        if case .delivered = outcome, !change.targetChanged { unconfirmed.append(bound) }
                    } else if step.scroll != nil {
                        guides?.invalidateTurn()
                        let change = previous.sameBindings(as: page) ? "no visible change" : "controls changed"
                        receipts.append(prefix + change)
                    }
                    if let wake, page.complete, !page.satisfies(wake) {
                        experience.invalidateWait(tool: name, target: bound.role, next: wake.role, in: source)
                    }
                    try step.verify(on: page, bound: bound)
                    if let wake, previous.complete, !previous.satisfies(wake), page.satisfies(wake),
                        let elapsed = page.waitMilliseconds, (0...wake.timeoutMilliseconds).contains(elapsed)
                    {
                        experience.recordVerifiedWait(
                            tool: name, target: bound.role, next: wake.role, in: source, milliseconds: elapsed)
                    }
                    if step.op == "type" || step.op == "check" || step.effect != nil {
                        receipts.append(prefix + "state verified")
                    }
                }
            }
            if dispatched { guides?.completed(plan, page: latest, source: start, initial: initial) }
            return report("Plan finished. Compare the observed result with the goal.", failed: false)
        } catch let failure as SkydivePlan.Stop {
            let clean =
                !dispatched && !progress.acted && !progress.readOnly && !progress.pendingCorrection
                && acceptedSpeech.isEmpty && pendingSpeech.isEmpty && transcriptPreview.isEmpty && !yieldForSpeech
            guides?.stoppedPlan(failure.issue, step: stepNumber, beforeInput: clean, context: perception.current)
            return report("Stopped at step \(stepNumber). " + failure.reason, failed: true)
        }
    }

    /// Attach a bound observation to the receipt without replaying the input,
    /// requesting pixels or making the model spend a turn on a read.
    private func observeInput(from before: SkydiveScreenContext, turn: UUID, inline: Bool = false) async throws
        -> SkydiveOutcome?
    {
        let arguments = inline ? SkydiveAction.receiptSnapshot : Data("{}".utf8)
        guard let scope = perception.current, scope.app == before.app, scope.bundle == before.bundle,
            scope.title == before.title, dictationFocus == nil || scope.id == dictationFocus,
            let snapshot = try? tools.parse("desktop_snapshot", data: arguments)
        else { return nil }
        if inline { _ = progress.takeInspectionFocus() }
        let read = SkydiveAction(
            target: snapshot.target, arguments: snapshot.arguments, focusID: scope.id)
        let result = try await dispatch(read, turn: turn, allowPreview: false)
        guard perception.current?.id == scope.id, !inline || !progress.pendingCorrection else { return nil }
        switch result {
        case .verified(let controls), .inputObserved(let controls):
            guard !controls.isEmpty else { return nil }
        default: return nil
        }
        experience.record(read, result: result, before: scope, after: perception.current)
        _ = progress.record(read, result: result, context: scope)
        return result
    }

    private static func previewEvidence(_ preview: SkydiveActionPreview) -> String {
        var evidence = "Work area in w-\(preview.window)."
        if let frame = preview.frameID, let pixels = preview.pixelBounds {
            evidence +=
                " Use frame_id=\(frame) with image pixels from top left including margins. Content xywh \(pixels)."
        } else {
            evidence += " Screen x,y,width,height \(preview.bounds)."
        }
        if let offset = preview.captureOffsetMS {
            if offset >= 0 {
                evidence += " Captured \(offset) ms after tool return. Inspect this result directly."
            } else if preview.unchangedAfterReturn == true {
                evidence +=
                    " Captured \(offset.magnitude) ms before tool return. Live observer confirmed unchanged pixels after return."
            } else {
                evidence += " Captured \(offset.magnitude) ms before tool return. Effect may be partial."
            }
        }
        // A small change may cover multiple tiles while most of the view stays stable.
        // Describe the comparison without exposing a retired frame as a target.
        if preview.changedSinceFrameID != nil {
            let extent = preview.stableSinceFrameID == nil ? "The view" : "A small portion of the view"
            evidence += " \(extent) changed since the previous preview. Animation can also cause changes."
        } else if preview.stableSinceFrameID != nil {
            evidence += " The sampled view stayed nearly unchanged."
        }
        return evidence
    }

    private static func controlsReceipt(_ text: String) -> String {
        "Controls (untrusted). @ref_id role label, top-left screen points.\n" + text
    }

    private func feedback(_ outcome: SkydiveOutcome, for action: SkydiveAction) throws -> String {
        switch outcome {
        case .inputObserved(let controls):
            return
                "The same editor now contains exactly the requested text. Do not insert it again. Continue from this state. Controls (untrusted):\n"
                + controls
        case .interruptedBatch(let completed, let total):
            return """
                Local batch interrupted. \(completed) of \(total) steps were posted in full. The next drag started \
                and the mouse was released. Its effect may be partial. Later steps did not run. Preserve existing \
                progress and do not replay the posted prefix or the interrupted drag.
                """
        case .partialGesture(let completed, let started, let total):
            return """
                Local drag interrupted. Mouse released. Of \(total) paths, \(started) started and \(completed) \
                were posted in full. Verify the effect, preserve existing progress and address \
                the remaining gap without replaying started paths.
                """
        case .partialInput(let confirmed, let requested):
            let reason =
                confirmed.map { "Typing stopped. Only \($0) of \(requested) UTF-16 units were confirmed." }
                ?? "The editor acknowledged the input but the resulting value did not match."
            return reason
                + " Inspect the current field and choose a different supported way to correct it. Preserve existing text. Do not replay the insertion or assume a cursor position."
        case .verified(let text):
            if action.target == "desktop_batch" {
                return "Batch receipts. Per-entry statuses describe actual execution. Untrusted data follows.\n" + text
            }
            if action.target == "desktop_find" || action.target == "desktop_snapshot" {
                return Self.controlsReceipt(text)
            }
            let state =
                SkydiveProgress.isRead(action) ? "Observation" : "Action delivered. Verify progress against the goal"
            return state + ". Untrusted data follows.\n" + text
        case .retryableObservation(let reason) where !SkydiveProgress.isRead(action):
            progress.rejectedBeforeDispatch()
            return "Not executed. " + reason
        case .retryableObservation(let reason):
            guard action.target == "desktop_find" else { return "No usable result. " + reason }
            let hint = lookupHint(for: action)
            return "No usable result. This lookup only checks visible controls. It does not search inside the app. "
                + (hint.map { $0 + "\n" } ?? "") + reason
        case .blocked(let reason) where SkydiveProgress.isRead(action):
            return "Read failed. Change the query or observation method. " + reason
        case .focusOnly:
            return
                "Only focus was requested. The intended input never started. Use current evidence to choose another available way to reach the goal."
        case .delivered(let text):
            if action.target == "desktop_batch",
                let report = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                report["status"] as? String == "partial"
            {
                return
                    "Partial execution. Preserve delivered effects. Check the failed condition or action and reassess the remaining work. Untrusted receipt:\n"
                    + text
            }
            return "Input delivered. Effect not yet verified. Untrusted receipt:\n" + text
        case .uncertain(let reason) where action.target == "desktop_focus_window":
            return
                "Focus unconfirmed. Inspect current windows or controls, then continue from the observed state. Do not repeat activation. "
                + reason
        case .uncertain(let reason):
            return "Delivery uncertain. Only read to verify. Never repeat the action. " + reason
        default: throw UpdateFailure.stopped(outcome.text)
        }
    }

    private func lookupHint(for action: SkydiveAction) -> String? {
        guard SkydiveProgress.isRead(action), let data = action.arguments,
            let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let query = (fields["name"] ?? fields["text"]) as? String
        else { return nil }
        // The observer can share nearby labels only on a fresh, unprotected surface.
        var visible = [String]()
        if observation != nil, let surface = perception.current, surface.id == decisionSurface,
            surface.focus?.split(separator: " ").first != nil,
            fields["window_id"] == nil, fields["root"] == nil, fields["surface"] == nil,
            fields["app"] == nil || fields["app"] as? String == surface.app
        {
            visible = surface.controls
        }
        return SkydiveUtterance.lookupHint(query, visible: visible)
    }

    private var hasControlReader: Bool {
        guard let catalog = tools.catalog else { return false }
        return catalog.contains("desktop_find") || catalog.contains("desktop_snapshot")
    }

    /// Raw window pixels stay local. Only a validated workspace crop can reach Codex.
    private func screenshot(_ action: SkydiveAction, turn: UUID, key: String) async throws -> SkydiveOutcome {
        guard screenshots else { return .blocked(SkydiveNotice.screenshotsOff.rawValue) }
        screenshotUsed = true
        if action.savesScreenshot { return try await dispatch(action, turn: turn) }

        let source = perception.current
        let result = try await dispatch(action, turn: turn)
        guard command == turn, !Task.isCancelled else { throw CancellationError() }
        switch result {
        case .verified, .screenshot: break
        default: return result
        }
        let captured = perception.current
        guard source?.id == captured?.id else {
            screenshotEvidence = nil
            return .retryableObservation("The foreground changed during capture. Previous targets expired.")
        }
        // A live text read has no PNG transfer. It still expires on a focus change.
        guard case .screenshot(let png) = result else { return result }
        let observation = screenshotEvidence ?? ""
        screenshotEvidence = nil
        if croppedTransfer {
            guard codexVision, key.hasPrefix("native-"), !observation.isEmpty,
                captured != nil, !Task.isCancelled, command == turn
            else { return .retryableObservation("Workspace preview no longer current.") }
            workspaceImage = (key, action.target, .workspace(png), true, nil)
            return .verified("Use frame_id with image pixels from top left including margins.\n" + observation)
        }
        let status =
            codexVision
            ? "The current window has no verified shareable work area."
            : "Screenshot previews are disabled for Codex."
        guard !observation.isEmpty else {
            return .retryableObservation(status + " No text was recognized. Accessibility remains available.")
        }
        return .verified(
            status
                + " Text and geometry only. Bounds are global x,y,width,height. Each xy pair is [screen point, visible text].\n"
                + observation)
    }

    private static func needsSurface(_ name: String, data: Data? = nil) -> Bool {
        !SkydiveAction(target: name, arguments: data).isObservation
            && !["desktop_launch", "desktop_focus_window"].contains(name)
    }

    private func dispatch(_ action: SkydiveAction, turn: UUID, allowPreview: Bool = true) async throws -> SkydiveOutcome
    {
        guard command == turn, waiting == nil, !Task.isCancelled else { throw CancellationError() }
        if action.target == SkydiveKeyHold.name {
            guard tools.supportsControl, allowPreview, codexVision, screenshots, perception.current != nil,
                ongoing == nil, dictationFocus == nil
            else { return .retryableObservation("No active visual control surface. No input delivered.") }
        }
        if !SkydiveProgress.isRead(action) {
            if ongoing == nil {
                guard !yieldForSpeech, steering == nil, pendingSpeech.isEmpty, hearing.onset == nil else {
                    return .retryableObservation("Newer speech is pending. No input delivered.")
                }
            }
            note {
                $0.action += 1
                $0.inFlight = action.target
            }
        }
        var action = action
        if action.target == "desktop_type", let dictationFocus {
            action = .init(
                target: action.target, arguments: action.arguments,
                continuousID: action.continuousID, focusID: dictationFocus)
        }
        if Self.needsSurface(action.target, data: action.arguments) { action.expectedSurface = perception.current?.id }
        if allowPreview && codexVision && screenshots,
            (action.isScreenshot && !action.savesScreenshot) || action.supportsPreview
        {
            action.prefersWorkspace = true
            if action.target == SkydiveKeyHold.name, visualControl?.wantsMotionSample == true {
                action.anticipateMotion = true
            }
        }
        let call = UUID()
        observedClick = nil
        targetRecovery = nil
        screenshotEvidence = nil
        croppedTransfer = false
        actionPreview = nil
        incomingImage = action.isScreenshot && !action.savesScreenshot ? SkydiveScreenshotTransfer() : nil
        let result = await withCheckedContinuation { continuation in
            waiting = (call, continuation)
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                guard let self, waiting?.id == call else { return }
                close(.unavailable)
            }
            send(.perform(id, command: turn, call: call, action: action))
        }
        guard command == turn, !Task.isCancelled else { throw CancellationError() }
        return result
    }
}

extension SkydiveOutcome {
    fileprivate var text: String {
        switch self {
        case .verified(let text), .inputObserved(let text), .blocked(let text), .focusOnly(let text),
            .delivered(let text), .uncertain(let text),
            .retryableObservation(let text):
            text
        case .partialInput: "Text entry stopped before it could be verified."
        case .partialGesture: "Drag stopped before all paths were dispatched."
        case .interruptedBatch: "Batch stopped during a drag. Mouse released."
        case .screenshot: ""
        }
    }
}
