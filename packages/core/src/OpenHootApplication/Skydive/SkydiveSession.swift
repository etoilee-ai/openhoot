import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts

/// The app owns microphone access and desktop actions. Only the app holds network credentials. No capture is recoverable.
@MainActor
package struct SkydiveServices {
    var inference: SkydiveInferenceBridge?
    var signals: SkydiveSignals?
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
    let steer: (@MainActor (String, String?) async throws -> Bool)?
    package struct ControlView {
        let current: Data
        var before: Data?
    }
    package typealias ControlStream =
        @MainActor (String, String, ControlView, @escaping @MainActor (String) throws -> Void) async throws -> String
    package typealias Decide =
        @MainActor (String, String, @escaping @MainActor (String) throws -> Void) async throws -> String
    let decide: Decide?
    let control: ControlStream?
    let codexPlan: CodexPlanner

    package init(
        speech: @escaping () throws -> any TranscriptionStream,
        prepareSpeech: @escaping @MainActor @Sendable () async -> Void = {},
        release: @escaping () async -> Void,
        beginCodex: @escaping (Data, SkydiveCodexSelection) async throws -> Void,
        resetCodex: @escaping () -> Void = {},
        steer: (@MainActor (String, String?) async throws -> Bool)? = nil,
        control: ControlStream? = nil, decide: Decide? = nil,
        codexPlan: @escaping CodexPlanner
    ) {
        self.speech = speech
        self.prepareSpeech = prepareSpeech
        self.release = release
        self.beginCodex = beginCodex
        self.resetCodex = resetCodex
        self.steer = steer
        self.control = control
        self.decide = decide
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
            let id, let catalog, let screenshots, let share, let labels, let effort, let model, let fast,
            let memory, let direct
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
                    windowLabels: labels, memory: memory, selection: selection,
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
    private var dialogue = SkydiveDialogue()
    // A warm remote thread has no record of a locally completed turn.
    private var localContextPending = false
    private var isFollowUp = false
    private var waiting: (id: UUID, localActivation: Bool, continuation: CheckedContinuation<SkydiveOutcome, Never>)?
    private var timeout: Task<Void, Never>?
    private var completed: Set<String> = []
    private var progress = SkydiveProgress()
    private let selection: SkydiveCodexSelection
    private let codexVision: Bool
    private let vision = SkydiveVision()
    private var croppedTransfer = false
    private var workspaceImage:
        (
            key: String, tool: String, sample: SkydiveVision.Frame, displaced: Bool, canReview: Bool,
            frame: SkydiveActionPreview?
        )?
    private var visualControl: SkydiveVisualControl?
    private var actionPreview: SkydiveActionPreview?
    private var targetRecovery: SkydiveTargetRecovery?
    private var observedClick: SkydiveAffordance?
    private var screenshotUsed = false
    private var incomingImage: SkydiveScreenshotTransfer?
    private var screenshotEvidence: String?
    private let perception: SkydivePerception
    /// Last focus actually supplied to this model decision. A newer context
    /// heartbeat cannot silently retarget a pending foreground input.
    private var decisionSurface: UUID?
    private var dictationFocus: UUID?
    private var unfinished: (text: String, focus: UUID?, expires: ContinuousClock.Instant, waitingCommand: UUID?)?
    private static let waitSignal = "WAIT_FOR_SPEECH"
    private var ongoing: SkydiveOngoing?

    init(
        id: UUID, owner: UUID, services: SkydiveServices, catalog: Data? = nil,
        screenshots: Bool = false, codexVision: Bool = false, windowLabels: Bool = false,
        memory: Data? = nil, selection: SkydiveCodexSelection = .init(), directVision: Bool = false,
        send: @escaping (SkydiveEvent) -> Void, ended: @escaping () -> Void
    ) throws {
        self.id = id
        self.owner = owner
        self.experience = try SkydiveExperience(memory: memory, scoped: memory != nil)
        self.services = services
        self.speech = try services.speech()
        self.screenshots = screenshots
        self.selection = selection
        self.codexVision = codexVision
        self.perception = SkydivePerception(windowLabels: windowLabels)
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
            if value?.id != perception.current?.id
                || SkydiveSignals.scope(value) != SkydiveSignals.scope(perception.current)
            {
                vision.clear()
            }
            visualControl?.observe(value)
            services.signals?.update(value)
            perception.update(value)
            if let signals = services.signals, command != nil, decisionSurface != nil, ongoing == nil {
                signals.push(controls: perception.context(starting: false), page: perception.webUpdate())
                if screenshots && codexVision && value?.focus != nil {
                    signals.push(change: value?.change)
                }
            }
            note { $0.surface = value?.id }
            guides?.activate(value)
            perception.prepare(transcriptPreview)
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
        case .vision(let session, let enabled) where session == id:
            changeVision(enabled)
        case .audio(let session, let sequence, let pcm) where session == id && sequence == epoch:
            guard !pcm.isEmpty, pcm.count <= 32_000, pcm.count.isMultiple(of: 2) else { return }
            speechLevel.push(pcm)
            speech.push(pcm)
        case .restartSpeech(let session, let sequence) where session == id && sequence == epoch && ready:
            if !recoveringSpeech { restartSpeech() }
        case .scene(let session, let sequence, let turn, let after, let time, let surface, let png)
        where session == id && sequence == epoch && ready && turn == command:
            observeScene(turn, after: after, time: time, surface: surface, png: png)
        case .motionSample(let session, let turn, let call, let remaining, let preview)
        where session == id && turn == command && waiting?.id == call:
            guard ready, !closed, screenshots, codexVision, !progress.readOnly,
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
        services.signals?.eye.reset()
        guides?.reset()
        vision.clear()
        perception.update(nil)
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
        if !closed { services.resetCodex() }
    }

    private func cancel(reset: Bool = true) {
        if let command { services.signals?.end(ifOwner: command) }
        direct?.cancel()
        visualControl?.stop()
        hearing.end()
        note { $0 = .init() }
        steering?.cancel()
        steering = nil
        activeCodexTurn = nil
        experience.clear()
        guides?.reset()
        if reset { resetPlanner() }
        dialogue.clear()
        localContextPending = false
        ongoing = nil
        vision.clear()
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

    private func transcribe(_ words: String) {
        guard words.utf8.count <= 4096 else { return }
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != transcriptPreview else { return }
        if !text.isEmpty { hearing.wordsChanged() }
        transcriptPreview = text
        perception.prepare(text)
        if ready { send(.transcribing(id, epoch: epoch, text: text)) }
        prepareForSpeech()
    }

    private func prepareForSpeech() {
        guard ready, perception.windowLabels, !transcriptPreview.isEmpty else { return }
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
            if token.isSpeechPause { continue }
            if !token.isFinal {
                let words = settled + token.text
                if !words.isEmpty {
                    if ready, hearing.onset == nil { send(.speechBegan(id, epoch: epoch)) }
                    visualControl?.stop()
                    hearing.begin(at: nil)
                    transcribe(words)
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
                    || (correcting && waiting?.localActivation == true)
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
                    var context = perception.context(starting: false)
                    if let hint = input.hint { context = [context, hint].compactMap { $0 }.joined(separator: "\n") }
                    let utterance = services.signals.map { $0.tag("ear") + " " + text } ?? text
                    guard try await steer(utterance, context) else {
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
                progress.acceptedCorrection()
                vision.resetOpportunities()
                services.signals?.correct(text)
                acceptedSpeech.append(text)
                literalCue = SkydiveContinuation.preparationCue(text)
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
        command = turn
        decisionSurface = nil
        note { $0.turn = turn }
        yieldForSpeech = false
        completed.removeAll()
        progress = SkydiveProgress()
        vision.resetOpportunities()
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
                    message = issue.turnFailure.rawValue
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

    private func plannerPrompt(_ request: String, snapshot: SkydivePerception.Snapshot?, speechTag: String = "")
        -> String
    {
        decisionSurface = perception.current?.id
        var current: String
        if var view = perception.context(starting: true) {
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
            current = view + "\nUser request\n" + speechTag + request
        } else {
            current = perception.prompt(request, speechTag: speechTag)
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

    private struct ControlPreview {
        let surface: UUID
        let change: UUID?
        let frame: SkydiveActionPreview?
        let at = ContinuousClock.now
        let corrections: [String]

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
        let signals = services.signals
        signals?.begin(turn, on: perception.current)
        signals?.reflection.goal = request
        signals?.canSendInput = { [weak self] in
            guard let self else { return false }
            return self.command == turn && self.inputCurrent
        }
        defer { signals?.end(ifOwner: turn) }
        let definitions = ongoing?.definitions ?? tools.plannerDefinitions
        let recover = ongoing == nil
        // Consume the latest observation at dispatch time without waiting for another desktop read.
        var buildPrompt: SkydivePlanPrompt = { [self] hasHistory in
            let ear = signals.map { $0.tag("ear") + " " } ?? ""
            let current =
                (speechHint.map { $0 + "\n" } ?? "") + plannerPrompt(prompt, snapshot: snapshot, speechTag: ear)
            return recover && (!hasHistory || localContextPending) ? dialogue.prompt(current) : current
        }
        defer {
            if activeCodexTurn == turn { activeCodexTurn = nil }
        }
        var localReceipt: String?
        let canActLocally =
            recover && !progress.readOnly && dictationFocus == nil && inputCurrent
            && transcriptPreview.isEmpty && speechHint == nil
        if canActLocally, !isFollowUp, let launch = SkydiveUtterance.activation(request),
            let data = try? JSONSerialization.data(withJSONObject: ["app": launch.app, "activate": true]),
            tools.catalog?.acceptsAction("desktop_launch", arguments: data) == true
        {
            let receipt = try await perform(
                turn, key: "launch-" + UUID().uuidString, name: "desktop_launch",
                data: data, request: request, allowPreview: false, exactLaunchOnly: true)
            guard command == turn, !closed, !Task.isCancelled else { throw CancellationError() }
            // An addition spoken during activation stays queued for the next turn.
            // It must not discard or replay a launch that already succeeded.
            if !receipt.failed, progress.acted, !progress.readOnly, !progress.needsResultCheck {
                localContextPending = true
                return launch.answer
            }
            localReceipt =
                "Local app activation was not verified. Use the current state and this untrusted receipt:\n"
                + String(receipt.text.prefix(4096))
        } else if canActLocally, tools.planCatalog != nil,
            let (data, answer) = guides?.bind(request, context: perception.current), let answer
        {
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
                localContextPending = true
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
        let route = SkydiveActionRoute()
        let dispatch: SkydiveHost = { [weak self] key, name, data, next in
            guard let self, self.command == turn else { throw CancellationError() }
            let previous = previousView
            if name != SkydiveVision.name || SkydiveVision.Query.parse(data)?.reference == nil { previousView = nil }
            var data = data
            if ["desktop_mouse_click", "desktop_mouse_move", "desktop_drag"].contains(name) {
                guard
                    let resolved = self.vision.resolve(
                        data, surface: self.perception.current?.id, drag: name == "desktop_drag")
                else {
                    self.send(
                        .progress(self.id, command: turn, text: "[reassess] Visual reference expired. No input sent."))
                    return (
                        "Invalid or stale visual reference. Use current point_id or one endpoint per side of a drag. Coordinates require the same frame_id.",
                        nil, true
                    )
                }
                data = resolved
            }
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
                let update = self.perception.context(starting: true) ?? self.perception.change()
                let page = self.perception.webUpdate(starting: true).map { "\n" + $0 } ?? ""
                return (
                    "Not executed. Foreground or focus changed while deciding. Old targets expired. Read the current surface before acting. "
                        + (update ?? "Inspect the current foreground before acting.") + page, nil, true
                )
            }
            if name == SkydiveVision.name {
                signals?.eye.reset()
                return try await self.askVision(turn: turn, key: key, data: data, request: request)
            }
            if name == SkydiveControlSpace.name {
                signals?.eye.reset()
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
            let hover = (name == "desktop_mouse_move" || name == "desktop_hover") && next == .none
            let prior = hover ? self.vision.latest : nil
            // The observer keeps publishing while the single writer drains a
            // known sequence. Don't render a result image between ready inputs.
            let grouped = next != .none && name != SkydiveKeyHold.name && Self.needsSurface(name, data: data)
            let result = try await self.perform(
                turn, key: key, name: name, data: data, request: request, allowPreview: !grouped, next: next)
            guard self.command == turn, !self.closed, !Task.isCancelled else { throw CancellationError() }
            let image = self.workspaceImage
            self.workspaceImage = nil
            if name == "desktop_mouse_click", let image, image.key == key, image.tool == name {
                route.received(
                    image.frame, number: image.sample.number, displaced: image.displaced, afterInput: image.canReview)
                if route.needsInventory && !result.failed {
                    self.send(.progress(self.id, command: turn, text: "[waiting] Check the next condition"))
                }
            }
            if name != SkydiveKeyHold.name && !SkydiveAction.readOnlyTools.contains(name) {
                feedback.invalidateView()
                if !result.failed, let view = image?.frame, view.valid, view.context == self.perception.current?.id {
                    feedback.bind(view, corrections: corrections)
                    // Carry the fact of the handoff, never the typed text or a target.
                    feedback.record(name)
                }
            }
            guard let who = SkydiveCapabilities.owner(of: name, arguments: data)?.rawValue else {
                throw SkydiveCodexIssue.isolation
            }
            var text = (signals.map { $0.tag(who) + " " + name + "\n" } ?? "") + result.text
            var compared: SkydiveVision.Frame?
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
                            compared = self.vision.matching(before)
                            text += feedback.motionReceipt(
                                before: before, after: after, hold: hold, corrections: corrections)
                        }
                    }
                }
                let fingerprint = SkydiveProgress.fingerprint(image.sample.png)
                let unchanged = self.progress.recordPreview(fingerprint, canReview: image.canReview)
                if image.canReview, text.utf8.count < 60 * 1024 {
                    if unchanged {
                        text +=
                            "\nSame visible pixels as the last comparable preview. Reassess if a change was expected."
                    } else if self.progress.repeatedTransition {
                        signals?.reflection.challenge(
                            .stalled, key: "cycle",
                            evidence:
                                "A previously observed pair of views returned in the same order. Check whether the method advances the goal.",
                            frame: image.sample.number)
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
            }
            let room = 64 * 1024 - text.utf8.count - 1
            let delta: String?
            if self.perception.windowLabels, self.perception.current?.focus != nil {
                delta = self.perception.context(starting: false, budget: room)
            } else {
                delta = self.perception.change()
            }
            if let delta,
                text.utf8.count + delta.utf8.count < 64 * 1024
            {
                text += "\n" + delta
            }
            if signals == nil, self.codexVision, self.screenshots, text.utf8.count < 64 * 1024 - 128,
                let delta = self.perception.visualChange(), image == nil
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
            // Only the eye receives images. Use the local change signal on the
            // fast path. A queued input must never wait for a visual assessment.
            if let image, next == .none, self.services.control != nil,
                self.pendingSpeech.isEmpty, self.acceptedSpeech == corrections,
                name == "desktop_screenshot" || compared != nil || result.failed || (hover && image.canReview)
                    || (name == "desktop_snapshot"
                        && (self.progress.evidence.references(on: self.perception.current?.id).isEmpty
                            || SkydivePerception.needsVisualMap(self.perception.current)))
                    || (image.canReview && image.frame?.frameID != nil
                        && (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["frame_id"] != nil)
            {
                var question = signals?.openingKey == key ? signals?.openingQuestion : nil
                if hover, !result.failed, image.canReview {
                    question = SkydiveVision.hover
                    if let prior, prior.surface == image.sample.surface, prior.number < image.sample.number,
                        .now - prior.received < .seconds(12), prior.png != image.sample.png
                    {
                        compared = prior
                    }
                }
                let watch =
                    !result.failed && image.canReview && SkydiveCapabilities.owner(of: name) == .hand
                        && self.tools.catalog?.accepts("desktop_snapshot", arguments: Data("{}".utf8)) == true
                    ? image.frame?.capturedUptimeMS : nil
                let revision = signals?.viewRevision
                // A refused pointer operation carries a new observation of the
                // target, never evidence that the requested input took effect.
                let focus = image.displaced ? SkydiveVision.reacquire : (question ?? SkydiveVision.survey)
                let facts: SkydiveEye.Report
                if let signals, !route.needsInventory, !result.failed, image.canReview, image.sample.id != nil,
                    SkydiveVision.isSurvey(focus), self.ongoing == nil
                {
                    let before = compared
                    facts = try await signals.eye.survey(
                        frame: image.sample, watching: watch, tag: { signals.tag("eye", frame: image.sample.number) },
                        vision: self.vision,
                        read: { [weak self] emit in
                            guard let self else { throw CancellationError() }
                            return try await self.inspect(
                                image.sample, before: before, question: focus, turn: turn, watching: watch, emit: emit)
                        })
                } else {
                    facts = try await self.inspect(
                        image.sample, before: compared, question: focus, turn: turn, watching: watch)
                }
                if let signals, signals.viewRevision == revision, signals.superseded(watch),
                    self.inputCurrent, self.acceptedSpeech == corrections,
                    self.perception.current?.id == image.sample.surface,
                    self.vision.latest?.number == image.sample.number
                {
                    // The hand is idle and the stream advanced while the eye was
                    // decoding. Pull only the newest authorized view, never replay
                    // the input. Keep one decision boundary even under animation.
                    let refresh = "native-" + UUID().uuidString
                    let observation = try await self.perform(
                        turn, key: refresh, name: "desktop_snapshot", data: Data("{}".utf8),
                        request: request, visualRefresh: true)
                    let current = self.workspaceImage
                    self.workspaceImage = nil
                    previousView = nil
                    text +=
                        "\n" + signals.tag("eye") + " Scene changed after #\(image.sample.number). Its targets expired."
                    guard self.inputCurrent, self.acceptedSpeech == corrections,
                        signals.viewRevision == revision
                    else { return (text, nil, result.failed) }
                    if !observation.failed, let current, current.key == refresh, let updated = current.frame,
                        updated.context == image.sample.surface, let stamp = updated.capturedUptimeMS,
                        let watch, stamp > watch
                    {
                        let view = try await self.inspect(current.sample, question: SkydiveVision.survey, turn: turn)
                        text +=
                            "\n" + signals.tag("eye", frame: current.sample.number)
                            + " " + Self.previewEvidence(updated) + "\n" + view.text
                        return (text, current.sample.number, result.failed)
                    }
                    return (text + "\n" + observation.text, nil, result.failed)
                }
                let source = signals.map { $0.tag("eye", frame: image.sample.number) + " " } ?? ""
                text += "\n" + source + facts.text
            } else if let signals, let image, next == .none, !result.failed, image.canReview,
                let preview = image.frame,
                preview.changedSinceFrameID != nil
                    || SkydivePerception.needsVisualMap(self.perception.current, hasVisualEvidence: true),
                preview.transitioning != true, preview.motionSinceFrameID == nil,
                self.inputCurrent, self.acceptedSpeech == corrections, self.ongoing == nil,
                self.dictationFocus == nil, !self.progress.readOnly, self.services.control != nil,
                SkydiveCapabilities.owner(of: name) == .hand
            {
                let frame = image.sample
                signals.eye.supplement { [weak self] in
                    guard let self, self.inputCurrent else { return nil }
                    let facts = try await self.inspect(
                        frame, question: SkydiveVision.survey, turn: turn, watching: preview.capturedUptimeMS,
                        background: true)
                    guard self.inputCurrent, !facts.failed, facts.frame == frame.number,
                        let raw = self.vision.answer(for: frame, previous: nil, question: SkydiveVision.survey)
                    else { return nil }
                    return .init(tag: signals.tag("eye", frame: frame.number), facts: facts.text, raw: raw)
                }
            }
            return (text, image?.sample.number, result.failed)
        }
        // Native controls cannot describe a rendered surface. Start its
        // index alongside the first decision, even with a populated toolbar.
        if let signals, recover, localReceipt == nil, codexVision, screenshots,
            services.control != nil, let surface = perception.current, surface.focus != nil,
            SkydivePerception.needsVisualMap(surface)
                || (snapshot?.text == nil && surface.controls.isEmpty && surface.webControls?.isEmpty != false),
            !progress.readOnly,
            dictationFocus == nil, !yieldForSpeech, hearing.onset == nil, pendingSpeech.isEmpty,
            tools.catalog?.accepts("desktop_screenshot", arguments: Data("{}".utf8)) == true
        {
            let key = "native-" + UUID().uuidString
            signals.openingKey = key
            signals.opening = Task { @MainActor [weak self] in
                try Task.checkCancellation()
                guard self?.perception.current?.id == surface.id else { return ("View changed.", nil, true) }
                let report = try await dispatch(key, "desktop_screenshot", Data("{}".utf8), .none)
                guard self?.perception.current?.id == surface.id else { return ("View changed.", nil, true) }
                return report
            }
        }
        let host: SkydiveHost = { [weak self] key, name, data, next in
            guard let self, self.command == turn, let owner = SkydiveCapabilities.owner(of: name, arguments: data)
            else {
                throw SkydiveCodexIssue.isolation
            }
            if let signals, let task = signals.opening {
                signals.opening = nil
                let genericRead =
                    name == "desktop_screenshot"
                    && (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?.isEmpty == true
                let query = name == SkydiveVision.name ? SkydiveVision.Query.parse(data) : nil
                let question = query?.reference == nil ? query?.question : nil
                let snapshot =
                    name == "desktop_snapshot"
                    && (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?.keys.allSatisfy {
                        $0 == "include_bounds" || $0 == "timeout_ms"
                    } == true
                let scope = self.perception.current?.id
                if question != nil && self.waiting != nil { signals.openingQuestion = question }
                if genericRead || question != nil || snapshot || self.waiting != nil {
                    // Reuse the one capture even for a specific question. Never
                    // substitute a generic overview for the requested detail.
                    var ax: (text: String, failed: Bool)?
                    if snapshot, self.waiting == nil, self.workspaceImage == nil, self.vision.latest != nil {
                        ax = try await self.perform(
                            turn, key: key, name: name, data: data, request: request, allowPreview: false)
                    }
                    let survey: (text: String, frame: Int?, failed: Bool)
                    do {
                        survey = try await task.value
                    } catch is CancellationError {
                        try Task.checkCancellation()
                        return ("The opening observation expired. Use the current foreground.", nil, true)
                    }
                    try Task.checkCancellation()
                    // Share an opening read only if it produced a current frame.
                    // A miss must not consume the model's own capture request.
                    if genericRead || !survey.failed, let frame = survey.frame,
                        let latest = self.vision.latest, latest.number == frame, self.perception.current?.id == scope
                    {
                        if let question, question != signals.openingQuestion && question != SkydiveVision.survey {
                            let answer = try await self.inspect(latest, question: question, turn: turn)
                            return (signals.tag("eye", frame: frame) + " " + answer.text, answer.frame, answer.failed)
                        }
                        if snapshot && ax == nil {
                            ax = try await self.perform(
                                turn, key: key, name: name, data: data, request: request, allowPreview: false)
                        }
                        if let ax {
                            return (
                                signals.tag("eye") + " Accessibility. " + ax.text + "\n" + survey.text, frame, ax.failed
                            )
                        }
                        if genericRead || question != nil { return survey }
                    }
                    if let ax { return (signals.tag("eye") + " " + ax.text, nil, ax.failed) }
                } else {
                    task.cancel()
                }
            }
            try Task.checkCancellation()
            var result: SkydiveActionRoute.Receipt
            let startSurface = self.perception.current?.id
            let speech = self.acceptedSpeech
            if name == "desktop_mouse_click" {
                let surface = startSurface
                let revision = signals?.viewRevision
                result = try await route.run(
                    key: key, data: data, next: next, surface: surface, revision: revision,
                    instruction: speech.count, vision: self.vision, signals: signals,
                    current: {
                        self.command == turn && self.inputCurrent && !Task.isCancelled && self.acceptedSpeech == speech
                            && self.perception.current?.id == surface && signals?.viewRevision == revision
                            && !self.progress.readOnly && self.dictationFocus == nil && self.ongoing == nil
                    },
                    status: { message in
                        if self.command == turn, self.inputCurrent, self.acceptedSpeech == speech {
                            self.send(.progress(self.id, command: turn, text: message))
                        }
                    }, dispatch: dispatch)
            } else {
                result = try await dispatch(key, name, data, next)
            }
            if result.failed, owner == .hand, self.inputCurrent, self.command == turn,
                !self.progress.readOnly, self.acceptedSpeech == speech, self.perception.current?.id == startSurface,
                self.progress.repeatedFailure(name, on: startSurface)
            {
                signals?.reflection.challenge(
                    .stalled, key: name,
                    evidence:
                        "The same method failed without new controls or dispatched input. Find a different source of evidence or another route.",
                    frame: result.frame)
                result.text +=
                    "\nThe same method failed without progress. Use a different control or learn what condition is missing before acting again."
            }
            if owner == .eye, !result.failed, !self.progress.readOnly, self.inputCurrent,
                let frame = self.vision.latest, result.frame == frame.number,
                self.perception.current?.id == startSurface, self.acceptedSpeech == speech,
                let pace = signals?.observationPace(frame)
            {
                result.text += "\n" + pace
            }
            guard let signals, !result.text.hasPrefix("[") else { return result }
            let stamp = signals.tag(owner.rawValue, frame: result.frame)
            return (stamp + "\n" + result.text, result.frame, result.failed)
        }
        do {
            if let receipt = localReceipt {
                buildPrompt = { [self] hasHistory in
                    let current = plannerPrompt(prompt, snapshot: nil)
                    let context = hasHistory && !localContextPending ? current : dialogue.prompt(current)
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
                case .reflection(let question, let answer, let evidence, let ms, let frame):
                    guard pendingSpeech.isEmpty, steering == nil, hearing.onset == nil, !yieldForSpeech else { return }
                    send(
                        .reflection(
                            id, command: turn, question: "[challenge] " + question, answer: answer, evidence: evidence,
                            milliseconds: ms,
                            frame: frame))
                case .learning(let text):
                    send(.learning(id, command: turn, text: text))
                case .decision(let ms, let images, let calls, let failed):
                    send(.decision(id, command: turn, milliseconds: ms, images: images, calls: calls, failed: failed))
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
                    }
                    progress.recordNative(signature)
                    send(.codexActivity(id, command: turn, activity: event))
                }
                guard command == turn else { throw CancellationError() }
                localContextPending = false
                activeCodexTurn = nil
                await steering?.value
                guard command == turn, !Task.isCancelled else { throw CancellationError() }
                let change: String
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
                } else if progress.readOnly || progress.needsResultCheck {
                    stopped =
                        SkydiveNotice.unconfirmedInput.rawValue
                } else if case .inProgress = answer {
                    stopped = change
                } else {
                    stopped = SkydiveNotice.unconfirmedRequirements.rawValue
                }
                guard let stage = progress.nextStage(since: priorReceipts) else { throw SkydivePlannerBlocked(stopped) }
                if stage == .changeApproach {
                    send(.progress(id, command: turn, text: "[reassess] Same obstacle. Change the approach."))
                    signals?.reflection.challenge(
                        .stalled, key: "stage",
                        evidence:
                            "The previous method yielded no new actionable evidence. Reconsider its assumption or choose another route."
                    )
                }
                let report: String? = if case .inProgress(let status) = answer { status } else { nil }
                let next = progress.prompt(for: stage, report: report, controls: controls)
                let amendments = acceptedSpeech
                buildPrompt = { [self] hasHistory in
                    var instruction = next
                    if !hasHistory {
                        let correctingRead = !amendments.isEmpty && !progress.acted && progress.onlyObservations
                        guard recover, !progress.readOnly, correctingRead || !progress.dispatched.isEmpty
                        else { throw SkydivePlannerBlocked(stopped) }
                        let words = try JSONEncoder().encode([prompt] + amendments)
                        instruction =
                            dialogue.prompt(
                                "Finalized user speech in order. Recheck current targets.\n"
                                    + String(decoding: words, as: UTF8.self)) + "\n"
                        if correctingRead {
                            instruction += next
                        } else {
                            // A connection can rotate again mid-stage. Rebuild from live receipts,
                            // never the old status, control references or tool arguments. Rendering
                            // this checkpoint must not consume the session's pending review.
                            var checkpoint = progress
                            instruction += checkpoint.prompt(for: stage)
                            instruction +=
                                "\nInspect current state before further input. Do not replay earlier steps. "
                                + "Recent inputs dispatched (effects unverified): "
                                + progress.dispatched.joined(separator: ", ")
                        }
                    }
                    decisionSurface = perception.current?.id
                    if let context = perception.context(
                        starting: false,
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
            if error is DecodingError { throw SkydiveCodexIssue.invalidResponse }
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
        let verified =
            !failed && progress.acted && !progress.needsResultCheck && !progress.readOnly
            && !progress.pendingCorrection && !result.isEmpty
            && result != "—" && result != Self.waitSignal
        guides?.finish(text, verified: verified && acceptedSpeech.isEmpty)
        experience.finish(verified: verified)
        if let bytes = experience.archive() { send(.memory(id, bytes)) }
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
        -> (String, Int?, Bool)
    {
        guard let stream = services.decide, services.control != nil, tools.supportsControl,
            let surface = perception.current,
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
            space, initial: initial?.frame,
            observe: { [self] frame, earlier, focus in
                guard permitted(), frame.context == surface.id else { throw CancellationError() }
                let before = earlier.flatMap { vision.matching($0) }
                let reference =
                    vision.matching(frame)
                    ?? recordFrame(
                        frame.png, frameID: frame.frameID, source: SkydiveControlSpace.name,
                        surface: surface.id, turn: turn, capturedUptimeMS: frame.capturedUptimeMS)
                let evidence = try await inspect(reference, before: before, question: focus, turn: turn, live: true)
                guard permitted(), !evidence.failed else { throw PlanningFailure.unavailable }
                return evidence.text
            }, stream: stream, request: request, corrections: corrections,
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
                if step.failed, name == "desktop_mouse_click", image?.displaced == true,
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
            let context = perception.context(starting: true) ?? perception.change()
        {
            receipt += "\n" + context
        }
        if let page = perception.webUpdate(budget: 64 * 1024 - receipt.utf8.count - 1) { receipt += "\n" + page }
        if let frame = (result.failed ? displaced : nil) ?? result.frame, permitted(),
            displaced != nil || latest?.frame == frame || !result.failed
        {
            if let latest, latest.frame == frame { remember(latest) }
            decisionSurface = frame.context
            let fingerprint = SkydiveProgress.fingerprint(frame.png)
            _ = progress.recordPreview(fingerprint, canReview: true)
            let ref =
                vision.matching(frame)
                ?? recordFrame(
                    frame.png, frameID: frame.frameID, source: SkydiveControlSpace.name,
                    surface: surface.id, turn: turn, capturedUptimeMS: frame.capturedUptimeMS)
            var facts = vision.latestAnswer(for: ref)
            if facts == nil {
                let question = displaced == nil ? SkydiveVision.survey : SkydiveVision.reacquire
                let observed = try await inspect(ref, question: question, turn: turn)
                if !observed.failed { facts = observed.text }
            }
            let summary = facts.map { "\n[eye] Visual evidence (untrusted): " + $0 } ?? ""
            return (
                ref.label + "\n" + Self.previewEvidence(frame) + "\n" + receipt + summary, ref.number, result.failed
            )
        }
        return (receipt, nil, result.failed)
    }

    private func perform(
        _ turn: UUID, key: String, name: String, data: Data, request: String, allowPreview: Bool = true,
        visualRefresh: Bool = false, tapFocus: UUID? = nil, next: SkydiveQueuedStep = .none,
        exactLaunchOnly: Bool = false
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
            send(.progress(id, command: turn, text: "[reassess] Invalid tool arguments. Nothing ran."))
            progress.rejectedProposal(name)
            return (tools.rejection(name, data: data), true)
        }
        if exactLaunchOnly { action.exactLaunchOnly = true }
        if let tapFocus {
            guard action.target == "desktop_press", tapFocus == perception.current?.id else {
                return ("Shortcut withheld. Focus changed.", true)
            }
            action = .init(target: action.target, arguments: action.arguments, focusID: tapFocus)
        }
        let surface = perception.current?.id
        var refusal = progress.refusal(
            action, context: surface, movedTarget: vision.movedIntoLastClick(action, on: surface))
        if refusal == SkydiveProgress.duplicateInput, action.target == "desktop_mouse_click",
            let frame = action.frameID, vision.latest?.id == frame, vision.layoutSignature(on: surface) == nil,
            let signals = services.signals
        {
            // Only an otherwise blocked click can wait for the rest of a
            // streamed inventory. Never acquire another image or replay input.
            let speech = acceptedSpeech
            await signals.eye.finishInventory()
            guard command == turn, inputCurrent, speech == acceptedSpeech, !Task.isCancelled,
                surface == perception.current?.id, vision.latest?.id == frame
            else { return ("View or instruction changed. No input sent.", true) }
            if vision.movedIntoLastClick(action, on: surface) {
                refusal = progress.refusal(action, context: surface, movedTarget: true)
            }
        }
        if let reason = refusal {
            let duplicate = reason == SkydiveProgress.duplicateInput
            let milestone =
                duplicate
                ? "[reassess] Repeated input withheld. Checking another approach."
                : "[reassess] Input withheld pending new evidence."
            send(.progress(id, command: turn, text: milestone))
            return (reason, true)
        }
        if next == .none, action.target == "desktop_type", !perception.webReferences.isEmpty,
            let args = action.arguments, let fields = try? JSONSerialization.jsonObject(with: args) as? [String: Any],
            let ref = fields["ref_id"] as? String, perception.webReferences.contains(ref)
        {
            action.checkInsertion = true
        }
        progress.startedWork()
        let before = perception.current
        let source = before?.id
        // Coalesce only while live labels can accompany the next receipt.
        // Without them, keep the final action preview available to the planner.
        let liveFeedback =
            allowPreview && codexVision && screenshots && perception.windowLabels && source != nil
            && visualControl == nil && !visualRefresh
            && !SkydivePerception.needsVisualMap(before, hasVisualEvidence: vision.latest?.surface == source)
            && !action.isObservation && action.frameID == nil && action.focusID == nil && dictationFocus == nil
            && action.target != SkydiveKeyHold.name && action.target != "desktop_hover"
            && !SkydiveActionPreview.pixelTools.contains(action.target)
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
        if exactLaunchOnly, case .retryableObservation(let reason) = result {
            // A failed name lookup is not an attempted edit. The planner
            // may legitimately resolve the phrase as a control or document.
            progress.rejectedBeforeDispatch()
            return (reason, true)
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
        if !action.isObservation, source == perception.current?.id {
            switch outcome {
            case .verified, .delivered: vision.dispatched(action, on: source)
            default: break
            }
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
            && dictationFocus == nil && (outcome != .displacedPointer || source == perception.current?.id)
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
                    "\n[eye] Current controls after the attempt (untrusted). This desktop_snapshot replaces prior refs.\n"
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
            let ref = recordFrame(
                preview.png, frameID: preview.frameID, source: name,
                surface: preview.context, turn: turn, capturedUptimeMS: preview.capturedUptimeMS)
            workspaceImage = (key, name, ref, outcome == .displacedPointer, canReview, preview)
            reply += "\n[eye] " + ref.label + "\n" + Self.previewEvidence(preview)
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
            let evidence = latest.map { "\n" + Self.controlsReceipt($0.text) } ?? ""
            return ((receipts + [status]).joined(separator: "\n") + evidence, failed)
        }
        do {
            try checkScope()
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
        if preview.transitioning == true {
            evidence += " Large regions are still changing. Moving positions may be transient."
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
                "[eye] The same editor now contains exactly the requested text. Do not insert it again. Continue from this state. Controls (untrusted):\n"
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
            services.signals?.reflection.rejected()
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
                "Focus unconfirmed. Inspect the current workspace, windows or controls, then continue from the observed state. Do not repeat activation. "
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
        if perception.windowLabels, let surface = perception.current, surface.id == decisionSurface,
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
        let observation = screenshotEvidence ?? ""
        screenshotEvidence = nil
        guard case .screenshot(let png) = result, croppedTransfer, codexVision, key.hasPrefix("native-"),
            let captured, !observation.isEmpty
        else {
            return .retryableObservation(
                codexVision
                    ? "No verified shareable workspace. No image was sent. Accessibility remains available."
                    : "Image sharing is disabled. Accessibility remains available.")
        }
        let geometry = try? JSONSerialization.jsonObject(with: Data(observation.utf8)) as? [String: Any]
        let ref = recordFrame(
            png, frameID: geometry?["frame_id"] as? String, source: action.target,
            surface: captured.id, turn: turn)
        progress.observedWorkspace(ref, on: captured.id)
        workspaceImage = (key, action.target, ref, false, true, nil)
        return .verified(ref.label + " Use frame_id with image pixels from top left including margins.\n" + observation)
    }

    private func recordFrame(
        _ png: Data, frameID: String?, source: String, surface: UUID, turn: UUID,
        capturedUptimeMS: Int? = nil
    ) -> SkydiveVision.Frame {
        services.signals?.observed(through: capturedUptimeMS)
        let frame = vision.record(png, id: frameID, surface: surface, capturedUptimeMS: capturedUptimeMS)
        services.signals?.eye.bind(frame, capturedUptimeMS: capturedUptimeMS)
        send(.frame(id, command: turn, number: frame.number, frameID: frame.id, stamp: frame.stamp, source: source))
        return frame
    }

    /// This never takes the desktop dispatch slot, replaces the active image
    /// or supplies input references. A later matching explicit read can reuse
    /// the answer after the desktop has independently bound its own pixels.
    private func observeScene(_ turn: UUID, after: String, time: Int, surface: UUID, png: Data) {
        guard let signals = services.signals, services.control != nil,
            png.count <= SkydiveRequest.screenshotChunkBytes, png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
            let base = vision.latest, base.surface == surface, base.id == after, base.png != png
        else { return }
        func current() -> Bool {
            command == turn && inputCurrent && screenshots && codexVision && visualControl == nil
                && dictationFocus == nil && ongoing == nil && !progress.readOnly
                && perception.current?.id == surface && perception.current?.focus != nil
                && vision.latest?.number == base.number && !signals.superseded(time)
        }
        guard current() else { return }
        signals.eye.observe(after: after, time: time) { [weak self] in
            guard let self, current() else { return nil }
            let prior = vision.answer(for: base, previous: nil, question: SkydiveVision.survey)
            let view = vision.record(png, id: nil, surface: surface, capturedUptimeMS: time, evidenceOnly: true)
            send(.frame(id, command: turn, number: view.number, frameID: nil, stamp: view.stamp, source: "live_change"))
            let result = try await inspect(
                view, question: SkydiveVision.survey, turn: turn, watching: time, background: true, priorReport: prior)
            guard current(), !result.failed, result.frame == view.number,
                let raw = vision.answer(for: view, previous: nil, question: SkydiveVision.survey)
            else { return nil }
            return .init(
                tag: signals.tag("eye", frame: view.number),
                facts: "Live change after #\(base.number). Read only. " + result.text, raw: raw, comparedWith: prior)
        }
    }

    private func askVision(turn: UUID, key: String, data: Data, request: String) async throws -> (String, Int?, Bool) {
        guard let query = SkydiveVision.Query.parse(data), services.control != nil, screenshots, codexVision,
            let surface = perception.current?.id, ongoing == nil, pendingSpeech.isEmpty, steering == nil
        else { return ("No authorized view or invalid question. No input sent.", nil, true) }
        let speech = acceptedSpeech
        let frame: SkydiveVision.Frame
        if let reference = query.reference {
            guard let saved = vision.frame(reference, surface: surface) else {
                return ("Frame expired or belongs to a different surface. No substitution was made.", nil, true)
            }
            frame = saved
        } else {
            let capture = try await perform(
                turn, key: key, name: "desktop_screenshot", data: Data("{}".utf8), request: request)
            let image = workspaceImage
            workspaceImage = nil
            guard !capture.failed, image?.key == key, let latest = vision.latest, latest.surface == surface else {
                return (capture.text, nil, true)
            }
            frame = latest
        }
        guard speech == acceptedSpeech else { return ("Speech changed.", nil, true) }
        let started = ContinuousClock.now
        let detail = try await inspect(frame, question: query.question, turn: turn)
        guard !detail.failed, query.reference != nil, vision.needsRenewal(frame, started: started),
            inputCurrent, acceptedSpeech == speech, perception.current?.id == surface, !progress.readOnly,
            dictationFocus == nil, services.signals != nil,
            tools.catalog?.accepts("desktop_snapshot", arguments: Data("{}".utf8)) == true,
            let answer = vision.answer(for: frame, previous: nil, question: query.question)
        else { return detail }

        // Preserve the requested evidence, but supply targets only from a
        // current, independently authorized preview. Never extend an old lease.
        let historical =
            "Detail from #\(frame.number) (untrusted, earlier view)\n" + SkydiveVision.withoutPositions(answer)
        let refresh = "native-" + UUID().uuidString
        let read = try await perform(
            turn, key: refresh, name: "desktop_snapshot", data: Data("{}".utf8), request: request, visualRefresh: true)
        let updated = workspaceImage
        workspaceImage = nil
        guard command == turn, inputCurrent, acceptedSpeech == speech, perception.current?.id == surface,
            screenshots, codexVision, !Task.isCancelled
        else { return ("View or request changed.", nil, true) }
        guard !read.failed, let updated, updated.key == refresh, updated.sample.surface == surface,
            updated.sample.number > frame.number, updated.sample.id != nil, updated.sample.id != frame.id
        else { return (historical + "\nNo renewed targets.", nil, false) }
        let current = try await inspect(updated.sample, question: SkydiveVision.survey, turn: turn)
        return (historical + "\n" + current.text, current.frame, current.failed)
    }

    private func inspect(
        _ frame: SkydiveVision.Frame, before: SkydiveVision.Frame? = nil, question: String,
        turn: UUID, live: Bool = false, watching: Int? = nil, background: Bool = false, priorReport: String? = nil,
        emit: SkydiveEye.Partial? = nil
    ) async throws -> (text: String, frame: Int?, failed: Bool) {
        guard let reader = services.control else { return ("Visual observation unavailable.", nil, true) }
        let speech = acceptedSpeech
        let revision = services.signals?.viewRevision
        func current() -> Bool {
            !closed && !Task.isCancelled && command == turn && screenshots && codexVision
                && services.signals?.viewRevision == revision
                && perception.current?.id == frame.surface && acceptedSpeech == speech && pendingSpeech.isEmpty
                && steering == nil
        }
        guard current() else { return ("View or request changed.", nil, true) }
        if services.signals?.superseded(watching) == true { return ("Observation superseded.", nil, true) }
        let survey = SkydiveVision.isSurvey(question)
        func annotate(_ answer: String) -> String {
            let text = vision.annotate(answer, on: frame, survey: survey)
            if survey, !live, vision.latest?.number == frame.number,
                let signature = vision.layoutSignature(on: frame.surface)
            {
                progress.recordLayout(signature)
            }
            return text
        }
        if let cached = vision.answer(for: frame, previous: before, question: question) {
            return (
                "Cached visual evidence (untrusted) " + frame.label + "\n"
                    + annotate(cached), frame.number, false
            )
        }
        let landmarks: SkydiveLandmarks
        if question == SkydiveVision.survey, before == nil, !frame.evidenceOnly {
            landmarks = await vision.prepareLandmarks(for: frame)
            guard current(), services.signals?.superseded(watching) != true else {
                return ("Observation superseded.", nil, true)
            }
        } else {
            landmarks = .init(boxes: [])
        }
        let started = ContinuousClock.now
        var delivery: SkydiveEvent.VisualDelivery? = background ? .background : nil
        func report(_ text: String, failed: Bool) {
            guard !closed, command == turn else { return }
            let elapsed = Int((ContinuousClock.now - started) / .milliseconds(1))
            send(
                .visualAnswer(
                    id, command: turn, number: frame.number, question: question,
                    answer: text, milliseconds: elapsed, failed: failed, delivery: delivery))
        }
        let answer: String
        let failed: Bool
        do {
            let read =
                live
                ? direct?.stream(frameID: frame.id, epoch: epoch, command: turn, fallback: reader) ?? reader : reader
            let label = (before.map { "Earlier " + $0.label + ". " } ?? "") + "Observed " + frame.label
            let cue = survey ? vision.pointerContext(on: frame) + landmarks.cue : ""
            let raw = try await read(
                SkydiveVision.instructions, label + cue + "\n" + question,
                .init(current: frame.png, before: before?.png)
            ) { [weak self] delta in
                guard let self, let emit, self.inputCurrent, current(),
                    self.services.signals?.superseded(watching) != true
                else { return }
                if emit(delta) {
                    delivery = .progressive(firstTargetsMS: Int((ContinuousClock.now - started) / .milliseconds(1)))
                }
            }
            let text = landmarks.expand(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            failed = text.isEmpty
            answer = failed ? "No visible evidence returned." : String(text.prefix(1200))
        } catch {
            if Task.isCancelled || !current() {
                delivery = .superseded
                report("", failed: false)
                throw CancellationError()
            }
            if let issue = error as? SkydiveCodexIssue {
                report("", failed: true)
                throw issue
            }
            answer = "Visual inspection failed. No input sent."
            failed = true
        }
        guard current(), services.signals?.superseded(watching) != true else {
            delivery = .superseded
            report("", failed: false)
            return ("Observation superseded.", nil, true)
        }
        if !failed {
            vision.remember(answer, for: frame, previous: before, question: question)
            if vision.latest?.number == frame.number, !live, question != SkydiveVision.reacquire {
                services.signals?.reflection.observe(answer, frame: frame.number)
            }
        }
        let reported = failed ? answer : annotate(answer)
        if background, !failed, !SkydiveEye.Note.hasEvidence(answer, comparedWith: priorReport) {
            delivery = .contextOnly
        }
        report(reported, failed: failed)
        let age = Int((ContinuousClock.now - frame.received) / .milliseconds(1))
        return (
            "Visual evidence (untrusted) \(frame.label), received \(age)ms ago. Historical coordinates do not authorize inputs.\n"
                + reported, frame.number, failed
        )
    }

    private static func needsSurface(_ name: String, data: Data? = nil) -> Bool {
        !SkydiveAction(target: name, arguments: data).isObservation
            && !["desktop_launch", "desktop_focus_window"].contains(name)
    }

    private var inputCurrent: Bool {
        !closed && !yieldForSpeech && steering == nil && pendingSpeech.isEmpty && hearing.onset == nil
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
                guard inputCurrent else {
                    return .retryableObservation("Newer speech is pending. No input delivered.")
                }
            }
            services.signals?.sendingInput()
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
            waiting = (call, action.exactLaunchOnly == true, continuation)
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
