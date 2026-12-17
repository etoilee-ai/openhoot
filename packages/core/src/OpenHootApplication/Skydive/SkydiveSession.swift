import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts

/// The app owns microphone access and desktop actions. Native Codex tools stay inside its thread. No capture is recoverable.
@MainActor
package struct SkydiveServices {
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
    let steer: (@MainActor (String, String?) async throws -> Bool)?
    let codexPlan: CodexPlanner

    package init(
        speech: @escaping () throws -> any TranscriptionStream,
        prepareSpeech: @escaping @MainActor @Sendable () async -> Void = {},
        release: @escaping () async -> Void,
        beginCodex: @escaping (Data, SkydiveCodexSelection) async throws -> Void,
        resetCodex: @escaping () -> Void = {},
        observe: (@MainActor (String, Data?) async throws -> String)? = nil,
        steer: (@MainActor (String, String?) async throws -> Bool)? = nil,
        codexPlan: @escaping CodexPlanner
    ) {
        self.speech = speech
        self.prepareSpeech = prepareSpeech
        self.release = release
        self.beginCodex = beginCodex
        self.resetCodex = resetCodex
        self.observe = observe
        self.steer = steer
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
                let tools = try? SkydiveTools(catalog: catalog, screenshots: screenshots, previewCoordinates: share)
                let issue = await services.preparePlanner(tools, selection: selection)
                await speech
                guard !Task.isCancelled else { return }
                send(.skydive(.codexIssue(id, issue: issue)))
                send(.skydive(.prepared(id, ready: issue == nil)))
            }
        case .release:
            if skydive == nil, owner == skydiveOwner { releaseSkydive() }
        case .start(
            let id, let catalog, let screenshots, let share, let observe, let effort, let model, let fast):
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
                    codexObserver: observe, selection: selection,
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
    // Bound only the transcript backlog. Each endpoint gets the context at the time
    // its turn starts, including the preceding result or unfinished clause.
    private static let maxPendingUtterances = 8
    private var pendingSpeech = [String]()
    private var steering: Task<Void, Never>?
    private var activeCodexTurn: UUID?
    private var acceptedSpeech = [String]()
    private var experience = SkydiveExperience()

    private var settled = ""
    private var transcriptPreview = ""
    private var dialogue = SkydiveDialogue()
    private var waiting: (id: UUID, continuation: CheckedContinuation<SkydiveOutcome, Never>)?
    private var timeout: Task<Void, Never>?
    private var completed: Set<String> = []
    private var progress = SkydiveProgress()
    private let selection: SkydiveCodexSelection
    private let codexVision: Bool
    private var croppedTransfer = false
    private var workspaceImage: (key: String, tool: String, png: Data, canReview: Bool)?
    private var actionPreview: SkydiveActionPreview?
    private var screenshotUsed = false
    private var incomingImage: SkydiveScreenshotTransfer?
    private var screenshotEvidence: String?
    private let perception = SkydivePerception()
    private let observation: SkydiveObservation?
    private var dictationFocus: UUID?
    private var unfinished: (text: String, focus: UUID?, expires: ContinuousClock.Instant)?
    private static let waitSignal = "WAIT_FOR_SPEECH"
    private var ongoing: SkydiveOngoing?

    init(
        id: UUID, owner: UUID, services: SkydiveServices, catalog: Data? = nil,
        screenshots: Bool = false, codexVision: Bool = false, codexObserver: Bool = false,
        selection: SkydiveCodexSelection = .init(),
        send: @escaping (SkydiveEvent) -> Void, ended: @escaping () -> Void
    ) throws {
        self.id = id
        self.owner = owner
        self.services = services
        self.speech = try services.speech()
        self.screenshots = screenshots
        self.observation = codexObserver ? services.observe.map { SkydiveObservation(read: $0) } : nil
        self.selection = selection
        self.codexVision = codexVision
        self.makeTools = {
            try SkydiveTools(catalog: catalog, screenshots: $0, previewCoordinates: codexVision)
        }
        self.tools = try makeTools(screenshots)
        self.send = send
        self.ended = ended
    }

    private func startSpeech() {
        // A speech-only recovery keeps the command epoch. Only callbacks from
        // the current recognizer may contribute audio or words to that epoch.
        var processed = 0
        var acknowledgeFirstFrame = epoch > 0
        speech.onAudioProcessed = { [weak self, weak speech] count in
            guard let self, speech === self.speech, !closed, count > 0 else { return }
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
        }
        speech.start()
    }

    private func restartSpeech() {
        recoveringSpeech = ready
        if !transcriptPreview.isEmpty || !settled.isEmpty {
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
        case .context(let session, let sequence, let value) where session == id && sequence == epoch && ready:
            perception.update(value)
            perception.prepare(transcriptPreview)
            observation?.update(perception.current)
            prepareForSpeech()
        case .preparedControls(let session, let sequence, let turn, let text)
        where session == id && sequence == epoch && ready && command == nil:
            perception.receiveSnapshot(text, for: turn)
        case .vision(let session, let enabled) where session == id:
            changeVision(enabled)
        case .audio(let session, let sequence, let pcm) where session == id && sequence == epoch:
            guard !pcm.isEmpty, pcm.count <= 32_000, pcm.count.isMultiple(of: 2) else { return }
            speech.push(pcm)
        case .restartSpeech(let session, let sequence) where session == id && sequence == epoch && ready:
            if !recoveringSpeech { restartSpeech() }
        case .reply(let session, let turn, let call, let result, let preview)
        where session == id && turn == command && waiting?.id == call:
            if case .screenshot = result { return }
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
        screenshots = enabled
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
        steering?.cancel()
        steering = nil
        activeCodexTurn = nil
        experience.clear()
        if reset { resetPlanner() } else { observation?.reset() }
        dialogue.clear()
        ongoing = nil
        perception.update(nil)
        progress = SkydiveProgress()
        screenshotEvidence = nil
        workspaceImage = nil
        actionPreview = nil
        unfinished = nil
        pendingSpeech.removeAll()
        settled = ""
        transcribe("")
        command = nil
        running?.cancel()
        running = nil
        resolve(.blocked(""))
    }

    private func resolve(_ outcome: SkydiveOutcome) {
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
        transcriptPreview = text
        perception.prepare(text)
        if ready { send(.transcribing(id, epoch: epoch, text: text)) }
        prepareForSpeech()
    }

    private func prepareForSpeech() {
        guard ready, let observation, !transcriptPreview.isEmpty else { return }
        observation.speechStarted(matching: perception.candidateRoles)
        guard command == nil, pendingSpeech.isEmpty, ongoing == nil, unfinished == nil,
            tools.catalog?.accepts("desktop_snapshot", arguments: SkydiveAction.receiptSnapshot) == true,
            let snapshot = perception.reserveSnapshot()
        else { return }
        send(.prepareControls(id, epoch: epoch, command: snapshot.command, focus: snapshot.surface.id))
    }

    private func heard(_ tokens: [SpeechToken]) {
        guard !closed else { return }
        for token in tokens {
            if !token.isFinal {
                let words = settled + token.text
                if !words.isEmpty { transcribe(words) }
                continue
            }
            guard token.isEndpoint else {
                if settled.utf8.count <= 4096 { settled += token.text }
                continue
            }
            let text = settled.trimmingCharacters(in: .whitespacesAndNewlines)
            settled = ""
            // The user has finished speaking even if the previous turn is still
            // running. A late steering acknowledgement must never own a new draft.
            if !text.isEmpty, text.utf8.count <= 4096 {
                send(.transcribed(id, epoch: epoch, text: text))
            } else if !transcriptPreview.isEmpty || token.utteranceRangeMS != nil || !text.isEmpty {
                send(.speechMissed(id, epoch: epoch))
            }
            defer { transcribe("") }
            guard !text.isEmpty, text.utf8.count <= 4096 else { continue }
            let hasWork = command != nil || !pendingSpeech.isEmpty
            // A filler is still visible in chat. It must not block a later correction
            // behind the head of the steering queue. Preserve literal continuation text.
            if hasWork, ongoing == nil, unfinished == nil,
                pendingSpeech.last.map(SkydiveContinuation.incomplete) != true, SkydiveUtterance.isNoise(text)
            {
                continue
            }
            if ongoing != nil || hasWork,
                SkydiveOngoing.interruption(text) != nil || SkydiveUtterance.isCancellation(text)
            {
                // Revoke the in-flight tool and all buffered speech before changing direction.
                cancel(reset: !SkydiveUtterance.isCancellation(text))
            } else if hasWork, ongoing == nil, activeCodexTurn == nil || services.steer == nil,
                SkydiveUtterance.isCorrection(text)
            {
                cancel()
            }
            // Only explicit ongoing dictation treats successive endpoints as material
            // for one edit. Separate requests must never share a tool invocation.
            if ongoing != nil, let last = pendingSpeech.indices.last,
                pendingSpeech[last].utf8.count + 1 + text.utf8.count <= 4096
            {
                pendingSpeech[last] += "\n" + text
                continue
            }
            guard pendingSpeech.count < Self.maxPendingUtterances else {
                send(.busy(id, epoch: epoch))
                continue
            }
            pendingSpeech.append(text)
            steerIfActive()
            advance()
        }
        // An acoustic window can close before the phrase does. Keep its confirmed
        // words visible across the pause, without dispatching an unfinished command.
        if let last = tokens.last, last.isFinal, !last.isEndpoint, !settled.isEmpty {
            transcribe(settled)
        }
    }

    /// ASR endpoints are immutable. A partial hypothesis can prepare observations but cannot submit speech.
    /// Keep the head queued until the server accepts it or explicitly declines it.
    private func steerIfActive() {
        guard let turn = activeCodexTurn, turn == command, steering == nil, let steer = services.steer,
            ongoing == nil, !pendingSpeech.isEmpty
        else { return }
        steering = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    steering = nil
                    advance()
                }
            }
            while !Task.isCancelled, !closed, command == turn, activeCodexTurn == turn,
                let text = pendingSpeech.first, !SkydiveUtterance.isNoise(text),
                !SkydiveContinuation.incomplete(text), !SkydiveOngoing.starts(text)
            {
                do {
                    let context = observation?.context(for: perception.current, starting: false)
                    guard try await steer(text, context) else {
                        // Leave this endpoint and those behind it queued in order. Another arrival
                        // must not submit the same rejected input to the same turn.
                        if activeCodexTurn == turn { activeCodexTurn = nil }
                        return
                    }
                } catch {
                    guard !Task.isCancelled, command == turn else { return }
                    // A lost acknowledgement may hide a successful submission. Do not queue a second copy.
                    pendingSpeech.removeFirst()
                    send(.recognized(id, command: turn, text: text))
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
                pendingSpeech.removeFirst()
                acceptedSpeech.append(text)
                if acceptedSpeech.count > 3 { acceptedSpeech.removeFirst() }
                send(.recognized(id, command: turn, text: text))
            }
        }
    }

    private func advance() {
        guard !closed, ready, command == nil, steering == nil, !pendingSpeech.isEmpty else { return }
        begin(pendingSpeech.removeFirst())
    }

    private func begin(_ transcript: String) {
        acceptedSpeech.removeAll()
        let fragment = SkydiveUtterance.instruction(transcript)
        let prior = unfinished.flatMap { $0.expires > .now ? $0 : nil }
        unfinished = nil
        let resume =
            prior != nil && SkydiveOngoing.interruption(fragment) == nil && !SkydiveUtterance.isCancellation(fragment)
        let instruction =
            if resume, let prior {
                SkydiveContinuation.join(prior.text, fragment)
            } else { fragment }
        let text = SkydiveOngoing.interruption(instruction) ?? instruction
        dictationFocus =
            resume && prior.map({ ($0.text.isEmpty || SkydiveUtterance.needsText($0.text)) }) == true
            ? prior?.focus : nil
        let snapshot: SkydivePerception.Snapshot? =
            if !resume, ongoing == nil, !SkydiveOngoing.starts(text),
                SkydiveUtterance.acceptsRequest(text, followUp: dialogue.hasContext)
            {
                perception.takeSnapshot(for: text)
            } else { nil }
        let turn = snapshot?.command ?? UUID()
        command = turn
        completed.removeAll()
        progress = SkydiveProgress()
        screenshotUsed = false
        send(.began(id, epoch: epoch, command: turn))
        send(.recognized(id, command: turn, text: transcript))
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
                if ongoing == nil, SkydiveContinuation.incomplete(text) {
                    hold(text, turn: turn)
                    return
                }
                if resume, let prior, SkydiveUtterance.needsText(prior.text), text != fragment,
                    text.hasSuffix(fragment), !fragment.isEmpty, !SkydiveUtterance.isNoise(fragment)
                {
                    // Preserve the speech boundary for the planner. Quoted content can itself
                    // contain action words or punctuation. It does not select a tool or target.
                    let literal = String(decoding: try JSONEncoder().encode(fragment), as: UTF8.self)
                    request = String(text.dropLast(fragment.count)) + " " + literal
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
                let result = try await plan(turn, prompt: request, request: text, snapshot: snapshot)
                if result.trimmingCharacters(in: .whitespacesAndNewlines) == Self.waitSignal {
                    if ongoing == nil, !progress.readOnly,
                        SkydiveUtterance.acceptsRequest(text, followUp: dialogue.hasContext)
                    {
                        if progress.acted {
                            // Keep navigation already performed as evidence, never as speech to replay.
                            unfinished = ("", perception.current?.id, .now + .seconds(SkydiveEvent.questionSeconds))
                            finish(turn, text: text, result: Self.waitSignal)
                        } else {
                            hold(text, turn: turn)
                        }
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
        unfinished = (text, perception.current?.id, .now + .seconds(seconds))
        finish(turn, text: nil, result: "")
    }

    private func plannerPrompt(_ request: String, snapshot: SkydivePerception.Snapshot?) -> String {
        let current: String
        if var view = observation?.context(for: perception.current, starting: true) {
            if let snapshot, snapshot.command == command, snapshot.expires > .now,
                snapshot.surface == perception.current, let text = snapshot.text
            {
                let read = SkydiveAction(target: "desktop_snapshot", arguments: SkydiveAction.receiptSnapshot)
                if progress.names.isEmpty {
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
        guard ongoing == nil else { return current }
        guard let hints = experience.hints(for: perception.current) else { return current }
        return hints + "\n" + current
    }

    private enum PlanningFailure: Error { case unavailable }

    private func plan(_ turn: UUID, prompt: String, request: String, snapshot: SkydivePerception.Snapshot?) async throws
        -> String
    {
        let planner = services.codexPlan
        let definitions = ongoing?.definitions ?? tools.plannerDefinitions
        let recover = ongoing == nil
        // Consume the latest observation at dispatch time without waiting for another desktop read.
        var buildPrompt: SkydivePlanPrompt = { [self] hasHistory in
            let current = plannerPrompt(prompt, snapshot: snapshot)
            return recover && !hasHistory ? dialogue.prompt(current) : current
        }
        defer {
            if activeCodexTurn == turn { activeCodexTurn = nil }
            if command == turn { observation?.invalidateGoal(turn: turn) }
        }
        send(.inference(id, command: turn, model: selection.title))
        let host: SkydiveHost = { [weak self] key, name, data in
            guard let self else { throw CancellationError() }
            let corrections = self.acceptedSpeech
            let result = try await self.perform(turn, key: key, name: name, data: data, request: request)
            guard self.command == turn, !self.closed, !Task.isCancelled else { throw CancellationError() }
            let image = self.workspaceImage
            self.workspaceImage = nil
            var text = result.text
            if let image {
                guard self.codexVision, self.screenshots, image.tool == name, image.key == key
                else { throw PlanningFailure.unavailable }
                let fingerprint = SkydiveProgress.fingerprint(image.png)
                if self.progress.recordPreview(fingerprint, canReview: image.canReview), text.utf8.count < 60 * 1024 {
                    text += "\nSame visible pixels as the last comparable preview. Reassess if a change was expected."
                }
                if image.canReview, !result.failed, self.ongoing == nil, corrections == self.acceptedSpeech {
                    self.observation?.visualGoal(
                        request, turn: turn, preview: image.png, fingerprint: fingerprint, corrections: corrections)
                }
            }
            if text.utf8.count < 60 * 1024, let criteria = self.observation?.takeCriteria(turn: turn) {
                text += "\n" + criteria
            }
            let room = 64 * 1024 - text.utf8.count - 1
            let delta =
                self.observation.map {
                    $0.context(for: self.perception.current, starting: false, budget: room)
                } ?? self.perception.change()
            if let delta,
                text.utf8.count + delta.utf8.count < 64 * 1024
            {
                text += "\n" + delta
            }
            return (text, image?.png, result.failed)
        }
        do {
            let preview: SkydivePreviewHandler = { [weak self] update in
                guard let self, !closed, command == turn, !Task.isCancelled else { return }
                switch update {
                case .reply(let text): respond(turn, answer: text)
                case .thinking(let text): send(.thinking(id, command: turn, text: text))
                }
            }
            while !Task.isCancelled, !closed, command == turn {
                let priorReceipts = progress.receiptCount
                progress.startedWork()
                activeCodexTurn = turn
                let answer = try await planner(buildPrompt, definitions, selection, host, preview) {
                    [weak self] event, signature in
                    guard let self, command == turn, !closed else { return }
                    if event.state == .started {
                        progress.startedWork()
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
                    review = await observation?.finishAssessment(turn: turn)
                    guard command == turn, !Task.isCancelled, !closed else { throw CancellationError() }
                } else {
                    review = observation?.takeAssessment(turn: turn)
                }
                if let review, !progress.pendingCorrection { progress.consider(review) }
                switch answer {
                case .answer(let text):
                    // A response can race the acknowledgement of an accepted correction.
                    // Only a later tool call or a new stage has the updated goal.
                    if progress.pendingCorrection {
                        change = SkydiveNotice.checkingCorrection.rawValue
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
                if pendingSpeech.contains(where: { !SkydiveUtterance.isNoise($0) }) { return "—" }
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
                if pendingSpeech.contains(where: { !SkydiveUtterance.isNoise($0) }) { return "—" }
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
                let next = progress.prompt(for: stage, context: review?.prompt, report: report, controls: controls)
                buildPrompt = { [self] hasHistory in
                    guard hasHistory else { throw SkydivePlannerBlocked(stopped) }
                    if let context = observation?.context(
                        for: perception.current, starting: false,
                        budget: 64 * 1024 - next.utf8.count - 1)
                    {
                        return next + "\n" + context
                    }
                    return next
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
        if let text, !result.isEmpty, result != "—" {
            dialogue.remember(
                text, corrections: acceptedSpeech, reply: result, app: perception.current?.app, tools: progress.names,
                outcome: progress.names.isEmpty ? nil : progress.evidence.summary, unfinished: failed)
        }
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

    private func perform(_ turn: UUID, key: String, name: String, data: Data, request: String) async throws
        -> (text: String, failed: Bool)
    {
        guard command == turn, !closed, !Task.isCancelled, completed.insert(key).inserted else {
            throw CancellationError()
        }
        if let ongoing { return (try await updateWindow(ongoing.id, turn: turn, name: name, data: data), false) }
        guard SkydiveUtterance.acceptsRequest(request, followUp: dialogue.hasContext) else {
            resetPlanner()
            throw UpdateFailure.stopped("—")
        }
        let action: SkydiveAction
        do { action = try tools.parse(name, data: data) } catch SkydiveTools.Invalid.arguments {
            progress.rejectedProposal(name)
            return (tools.rejection(name, data: data), true)
        }
        if let reason = progress.refusal(action, context: perception.current?.id) {
            return (reason, true)
        }
        progress.startedWork()
        if !SkydiveProgress.isRead(action) { observation?.invalidateGoal(turn: turn, keepingCriterion: true) }
        let before = perception.current
        let source = before?.id
        let result =
            if action.isScreenshot {
                try await screenshot(action, turn: turn, key: key)
            } else {
                try await dispatch(action, turn: turn)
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
        let failed =
            switch outcome {
            case .blocked, .retryableObservation, .focusOnly, .partialInput, .uncertain: true
            default: false
            }
        // Decide before recording the input, which consumes its references.
        let refresh =
            actionPreview == nil && !progress.pendingCorrection && pendingSpeech.isEmpty
            && dictationFocus == nil && progress.evidence.needsControlRead(action, result: outcome, on: source)
        let state = progress.record(action, result: outcome, context: perception.current, inputFocus: source)
        if action.isScreenshot, case .blocked(let reason) = outcome, action.savesScreenshot || !hasControlReader {
            return (state + "\nRead failed. " + reason, true)
        }
        var reply = try feedback(outcome, for: action)
        let checkEditor: Bool
        switch outcome {
        case .focusOnly, .partialInput: checkEditor = true
        case .uncertain: checkEditor = name == "desktop_type"
        default: checkEditor = false
        }
        if checkEditor || refresh, !SkydiveProgress.isRead(action), let before,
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
        if let preview = actionPreview, action.acceptsPreview(outcome), let source,
            source == preview.context || (!SkydiveProgress.isRead(action) && source == preview.inputContext),
            perception.current?.id == preview.context, key.hasPrefix("native-"), codexVision
        {
            // The main thread receives capture timing. A mid-gesture frame cannot
            // establish that the finished action missed its goal.
            let canReview = preview.captureOffsetMS.map { $0 >= 0 } ?? SkydiveProgress.isRead(action)
            workspaceImage = (key, name, preview.png, canReview)
            var evidence = "Work area in w-\(preview.window), screen x,y,width,height \(preview.bounds)."
            if let frame = preview.frameID, let pixels = preview.pixelBounds {
                evidence +=
                    " frame_id=\(frame), image content x,y,width,height \(pixels). Edge labels are screen points."
            }
            if let offset = preview.captureOffsetMS {
                evidence +=
                    offset < 0
                    ? " Captured \(offset.magnitude) ms before tool return. Effect may be partial."
                    : " Captured \(offset) ms after tool return."
            }
            reply = evidence + "\n" + reply
        }
        actionPreview = nil
        return ((state.isEmpty ? "" : state + "\n") + reply, failed)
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

    private static func controlsReceipt(_ text: String) -> String {
        "Controls (untrusted). @ref_id role label, top-left screen points.\n" + text
    }

    private func feedback(_ outcome: SkydiveOutcome, for action: SkydiveAction) throws -> String {
        switch outcome {
        case .inputObserved(let controls):
            return
                "The same editor now contains exactly the requested text. Do not insert it again. Continue from this state. Controls (untrusted):\n"
                + controls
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
            let hint = alternateSpelling(for: action)
            return "No usable result. This lookup only checks visible controls. It does not search inside the app. "
                + hint + reason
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
        case .uncertain(let reason):
            return "Delivery uncertain. Only read to verify. Never repeat the action. " + reason
        default: throw UpdateFailure.stopped(outcome.text)
        }
    }

    /// A failed text lookup can suggest a different spelling to the planner.
    /// A phonetic match is never an identity check or an instruction to click.
    private func alternateSpelling(for action: SkydiveAction) -> String {
        guard SkydiveProgress.isRead(action), let data = action.arguments,
            let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let query = (fields["name"] ?? fields["text"]) as? String
        else { return "" }
        if let spelling = SkydiveUtterance.phoneticQuery(query) {
            return "Possible phonetic spelling \(spelling). Verify the identity separately. "
        }
        return ""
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
        guard case .screenshot(let png) = result else { return result }
        let captured = perception.current
        guard source?.id == captured?.id else {
            screenshotEvidence = nil
            return .retryableObservation("The foreground changed during capture. Previous targets expired.")
        }
        var observation = ""
        if let screenshotEvidence {
            observation =
                "Frame evidence. Bounds are global x,y,width,height. Each xy pair is [screen point, visible text].\n"
                + screenshotEvidence + "\n"
        }
        screenshotEvidence = nil
        if croppedTransfer {
            guard codexVision, key.hasPrefix("native-"), !observation.isEmpty,
                captured != nil, !Task.isCancelled, command == turn
            else { return .retryableObservation("Workspace preview no longer current.") }
            workspaceImage = (key, action.target, png, true)
            return .verified(observation)
        }
        let status =
            codexVision
            ? "The current window has no verified shareable work area."
            : "Screenshot previews are disabled for Codex."
        guard !observation.isEmpty else {
            return .retryableObservation(status + " No text was recognized. Accessibility remains available.")
        }
        return .verified(status + " Text and geometry only.\n" + observation)
    }

    private func dispatch(_ action: SkydiveAction, turn: UUID, allowPreview: Bool = true) async throws -> SkydiveOutcome
    {
        guard command == turn, waiting == nil, !Task.isCancelled else { throw CancellationError() }
        var action = action
        if action.target == "desktop_type", let dictationFocus {
            action = .init(
                target: action.target, arguments: action.arguments,
                continuousID: action.continuousID, focusID: dictationFocus)
        }
        if allowPreview && codexVision && screenshots,
            (action.isScreenshot && !action.savesScreenshot) || action.supportsPreview
        {
            action.prefersWorkspace = true
        }
        let call = UUID()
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
        case .screenshot: ""
        }
    }
}
