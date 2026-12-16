import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

/// Owns transcript coverage, coalescing, stale-response fences and the final detector drain.
@MainActor
final class DetectionWorkflow {
    private let config: Configuration
    private let detector: any TaskDetecting
    private let ledger: TaskLedger
    private let cancellationEvidence: CancellationEvidence
    private let voiceExecutor: (any TaskExecuting)?
    private struct Target {
        let id: String
        let revision: Int
        let turn: String?
        let running: Bool
    }
    private var originalTargets: [Target] = []
    /// A legacy standalone capture can recover provider-confirmed words. An
    /// interrupted correction must never be applied to pending or newly active work.
    var hasFollowUpTarget: Bool { !originalTargets.isEmpty || !liveTargets.isEmpty }
    private var preparation: Task<Void, Never>?
    private var deliveringGuidance = false
    private(set) var guidedTaskID: String?
    private var stoppedAt: ContinuousClock.Instant?
    private var finalizedAt: ContinuousClock.Instant?
    private var routedAt: ContinuousClock.Instant?
    private var voiceRoute: String?
    private let taskContexts: () -> [TaskContext]
    private var captureID = UUID().uuidString.lowercased()
    private let transcriptChanged: () -> Void
    private let errorChanged: (CoreProblem?) -> Void
    private let effects: ([TaskEffect], RuntimeDiagnostics.DetectionTiming?, String?) -> Void
    private let heard: (String) -> Void
    /// A spoken task's input: the text the detector wrote for the place the person writes, to be
    /// typed there by the App that started it; nothing is dispatched.
    private let typed: (_ wakeID: String, _ text: String) -> Void
    private let wakeChanged: () -> Void
    private var wake: WakeAcknowledgement
    private var publishedWakeID: String?
    /// A spoken task capture listens as a wake does from its start, without the name: everything said
    /// is a request to OpenHoot, judged once when the capture stops and dispatched as the person's own.
    /// Its listening ends at the caller's first endpoint after their words, which stops the capture
    /// so nothing heard after it reopens listening (owner 2026-12-06), at the wake's longest wait, or
    /// at the stop.
    private var openHootTask: (id: String, dispatched: Bool)?
    /// The person holds the shortcut down: the spoken task listens through every pause and ends only
    /// when it is released, at the stop (owner 2026-12-06).
    private var openHootTaskHeld = false
    /// The spoken task ended at its pause: what the stream still hears while the microphone closes is
    /// not part of the request.
    private var openHootTaskEndedAtPause = false
    /// The detector placed the spoken task's words somewhere: it answered with an update, applied or
    /// not. Words it never placed are dispatched as they were said when the capture ends.
    private var openHootTaskPlaced = false
    /// The person cancelled the spoken task with Esc, while it listened or while its request was
    /// still being detected (owner 2026-12-05): nothing more is asked, dispatched or typed, and the
    /// App hears no outcome.
    private var openHootTaskDiscarded = false
    /// The spoken task's wake, the id its `openhoot.task.ended` and input carry.
    var openHootTaskID: String? { openHootTask?.id }
    /// What was in front on the Mac when the spoken task started, once the App has read it; the
    /// revisions the spoken task starts carry it to the agent.
    var openHootTaskScreen: OpenHootTaskScreen?
    /// Saves a spoken task's picture of the window with a task revision; returns its file.
    private let saveScreenImage: (Data, _ taskID: String, _ revision: Int) -> String?
    private let listeningEnded: () -> Void
    var wakeID: String? { wake.turn?.id }
    /// The spoken task's request is said: the person stopped at an endpoint. The App says it got the
    /// request at once, not after detection (owner 2026-12-03), as the capture stops.
    var requestHeard: Bool { openHootTask != nil && wake.settled }
    private var publishedRequestHeard = false
    private func publishWakeState() {
        guard publishedWakeID != wakeID || publishedRequestHeard != requestHeard else { return }
        publishedWakeID = wakeID
        publishedRequestHeard = requestHeard
        wakeChanged()
    }
    private func cancelWake() {
        wake.cancel()
        publishWakeState()
    }
    private var wakeTime: Double { ProcessInfo.processInfo.systemUptime * 1000 }
    private var detectorError: CoreProblem?
    /// The latest answered request failed at the provider; skipped task updates are not a failure.
    private var lastRequestFailed = false
    private var generation = 0
    private var closing = false
    var capture = "off"
    /// A newer capture owns the live transcript, so this one's quote positions no longer locate
    /// anything there and are not given to the ledger.
    var superseded = false
    private(set) var rejectedCancellations: [[String: Any]] = []
    private(set) var assembler = TranscriptAssembler()
    private(set) var conversation = DetectionConversation()
    private(set) var covered = 0
    private var detectorTask: Task<Void, Never>?
    private var detectionRequest: (id: UUID, rows: [TaskRevision])?
    private var finalDrainID: UUID?
    private var drainWaiter: CheckedContinuation<Void, Never>?
    private var finalDrainDeadline: Task<Void, Never>?
    private var lastWords = ""
    private var wordChangedAt = 0.0

    init(
        config: Configuration, detector: any TaskDetecting, ledger: TaskLedger,
        cancellationEvidence: CancellationEvidence,
        voiceExecutor: (any TaskExecuting)? = nil,
        taskContexts: @escaping () -> [TaskContext],
        transcriptChanged: @escaping () -> Void,
        errorChanged: @escaping (CoreProblem?) -> Void,
        heard: @escaping (String) -> Void,
        typed: @escaping (String, String) -> Void = { _, _ in },
        wakeChanged: @escaping () -> Void,
        listeningEnded: @escaping () -> Void = {},
        saveScreenImage: @escaping (Data, String, Int) -> String? = { _, _, _ in nil },
        effects: @escaping ([TaskEffect], RuntimeDiagnostics.DetectionTiming?, String?) -> Void
    ) {
        self.config = config
        self.detector = detector
        self.ledger = ledger
        self.cancellationEvidence = cancellationEvidence
        self.voiceExecutor = voiceExecutor
        self.taskContexts = taskContexts
        self.transcriptChanged = transcriptChanged
        self.errorChanged = errorChanged
        self.effects = effects
        self.heard = heard
        self.typed = typed
        self.wakeChanged = wakeChanged
        self.listeningEnded = listeningEnded
        self.saveScreenImage = saveScreenImage
        wake = WakeAcknowledgement()
    }

    var diagnostics: [String: Any] {
        var result: [String: Any] = [
            "hedgeMs": config.detectorHedge * 1000, "timeoutMs": config.detectorTimeout * 1000,
            "historyMessages": conversation.frames.count, "confirmedSentences": assembler.sentences.count,
            "coveredSentences": covered, "inFlight": detectionRequest != nil,
            "queued": false,
        ]
        // Times start at the request to close the microphone. They exclude the acoustic
        // pause before that request and any agent work after dispatch.
        if let stoppedAt, let finalizedAt, let voiceRoute {
            result["voiceRoute"] = voiceRoute
            result["finalizeMs"] = Int((finalizedAt - stoppedAt) / .milliseconds(1))
            if let routedAt {
                result["routeMs"] = Int((routedAt - finalizedAt) / .milliseconds(1))
            }
        }
        return result
    }
    /// The same fields before any capture has started.
    static func idleDiagnostics(_ config: Configuration) -> [String: Any] {
        [
            "hedgeMs": config.detectorHedge * 1000, "timeoutMs": config.detectorTimeout * 1000,
            "historyMessages": 0, "confirmedSentences": 0, "coveredSentences": 0,
            "inFlight": false, "queued": false,
        ]
    }

    /// The screen as a started revision keeps it, with the picture saved alongside the task. Its
    /// image is only ever the one saved here, never a path the App sent.
    private func screen(_ shown: OpenHootTaskScreen?, for id: String) -> TaskScreen? {
        guard var screen = shown?.screen else { return nil }
        screen.image = nil
        if let image = shown?.image, let revision = ledger.task(id)?.revision {
            screen.image = saveScreenImage(image, id, revision)
        }
        return screen
    }

    func reset(captureID: String) {
        finishPreparation()
        guidedTaskID = nil
        stoppedAt = nil
        finalizedAt = nil
        routedAt = nil
        voiceRoute = nil
        self.captureID = captureID
        originalTargets = []
        deliveringGuidance = false
        wake = WakeAcknowledgement()
        openHootTask = nil
        openHootTaskDiscarded = false
        openHootTaskScreen = nil
        publishWakeState()
        generation += 1
        detector.reset()
        assembler = TranscriptAssembler(keepsVerbatimText: true)
        conversation = DetectionConversation()
        conversation.synchronize(taskContexts(), captureID: captureID)
        covered = 0
        lastWords = ""
        detectorError = nil
        lastRequestFailed = false
        capture = "starting"
    }
    func flush() {
        assembler.flush()
        conversation.hear(assembler, enabled: openHootTask != nil)
        if openHootTask == nil { covered = assembler.sentences.count }
        recoverWake()
    }
    private func recoverWake() {
        guard openHootTask != nil, wake.turn != nil else { return cancelWake() }
        wake.relisten(now: wakeTime)
        publishWakeState()
    }

    func ledgerChanged(_ task: TaskRecord? = nil) {
        conversation.synchronize(taskContexts(), captureID: captureID, changed: task)
        guard !deliveringGuidance, let pending = detectionRequest, pending.rows != ledgerRevisionSignature else {
            return
        }
        invalidateDetection()
        if capture == "stopping", finalDrainID != nil {
            requestDetection()
        }
    }
    func beginStopping() {
        if openHootTask != nil { stoppedAt = .now }
        cancelWake()
        capture = "stopping"
        invalidateDetection(preservingCompleted: false)
    }
    /// The person holds the shortcut down for this spoken task: its pauses no longer end it.
    func holdOpenHootTask() {
        guard openHootTask != nil, capture == "on" || capture == "starting" else { return }
        openHootTaskHeld = true
    }
    /// Starts listening for a spoken task; the App sounds and shows it as a wake.
    func beginOpenHootTask() {
        // Bind before the first word. A replacement task or turn must never inherit a correction.
        originalTargets = liveTargets
        if detector.configured, !(originalTargets.count == 1 && originalTargets.first?.turn != nil) {
            preparation = Task { [detector] in await detector.prepareSpokenTask() }
        }
        let said = (assembler.sentences + assembler.tail).reduce(0) {
            $0 + TaskLedger.words($1.text).count
        }
        let id = wake.invoke(at: said, now: wakeTime)
        openHootTask = (id, false)
        openHootTaskHeld = false
        openHootTaskEndedAtPause = false
        openHootTaskPlaced = false
        openHootTaskDiscarded = false
        publishWakeState()
        heard(id)
    }
    private func finishPreparation() {
        preparation?.cancel()
        preparation = nil
    }

    /// Esc on a spoken task (owner 2026-12-05): the detection in flight is dropped with its answer,
    /// and the final drain, the dispatch of unplaced words and the outcome are skipped.
    func discardOpenHootTask() {
        guard openHootTask != nil else { return }
        openHootTaskDiscarded = true
        finishPreparation()
        generation += 1
        cancelWake()
        invalidateDetection(preservingCompleted: false)
        finalDrainID = nil
        finalDrainDeadline?.cancel()
        finalDrainDeadline = nil
    }
    /// When the capture ends, a spoken task whose words the detector never placed still hands them
    /// to an agent (owner 2026-12-03): whatever the detector answered (nothing, a failure, a
    /// timeout), everything the person said is a request, unless it was nothing but hesitation
    /// ("嗯", "呃"). The words go as they were said; the agent works out the request from them, the
    /// screen and the other tasks, as a follow-up of the task they lean on.
    func dispatchUnplacedRequest() {
        guard let openHootTask, !openHootTask.dispatched, !openHootTaskPlaced, !openHootTaskDiscarded, !closing
        else { return }
        guard let update = Self.unplacedRequest(openHootTaskWords) else { return }
        // A failed classifier cannot turn a possible change of direction into a second agent.
        if originalTargets.contains(where: { $0.turn != nil }) {
            guidanceProblem(.unavailable)
            return
        }
        voiceRoute = "fallback"
        startSpokenRequest(update, wakeID: openHootTask.id)
    }

    private func startSpokenRequest(_ update: TaskUpdate, wakeID: String) {
        let context = TaskTranscriptContext(
            meetingID: captureID, sentences: assembler.sentences, provisional: assembler.tail,
            quote: update.quote)
        do {
            let applied = try ledger.apply(
                update, spoken: superseded ? nil : assembler.spoken(update.quote),
                context: context, batch: ledger.detectionBatch([update]),
                dispatch: Self.handlingRequest)
            for case .start(let id) in applied {
                ledger.setScreen(screen(openHootTaskScreen, for: id), for: id)
            }
            if !applied.isEmpty { self.openHootTask?.dispatched = true }
            effects(applied, nil, wakeID)
        } catch {
            detectorError = CoreProblem(
                "detect.updates_skipped", ["count": "1"], text: "无法创建语音任务。")
            errorChanged(detectorError)
        }
    }
    private var openHootTaskWords: String {
        (assembler.verbatimConfirmed + assembler.verbatimTail).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Only a real request in a submitted spoken task counts, even when its detection later fails.
    var hasOpenHootTaskRequest: Bool {
        openHootTask != nil && !openHootTaskDiscarded && Self.requestBody(openHootTaskWords) != nil
    }

    private static func requestBody(_ said: String) -> String? {
        let body = WakeAcknowledgement.withoutLeadingHesitation(said).replacingOccurrences(
            of: "^[\\s\\p{P}]+", with: "", options: .regularExpression)
        return TaskLedger.words(body).isEmpty ? nil : body
    }

    /// The task for words the detector never placed; nil for nothing but hesitation. The island
    /// shows handlingRequest for it.
    static func unplacedRequest(_ said: String) -> TaskUpdate? {
        guard let body = requestBody(said) else { return nil }
        let limit = 24
        let title =
            body.count > limit
            ? String(body.prefix(limit)) + "…"
            : body.replacingOccurrences(
                of: "[\\p{P}&&[^？?]]+$", with: "", options: .regularExpression)
        return TaskUpdate(
            action: "create", id: nil,
            key: "spoken-request-\(UUID().uuidString.prefix(8).lowercased())",
            origin: "user", kind: "action", title: title, dispatchText: "",
            instruction: """
                \(said)

                (These are the person's own words to OpenHoot, as transcribed. The detector could not \
                tell what they ask for. Work out the request from them, the screen and the other \
                tasks: words that lean on something unsaid usually follow up on the latest task. \
                Then do it or answer it.)
                """,
            quote: said, repo: nil)
    }
    static let handlingRequest = CoreProblem("task.handling_request", text: "正在处理你说的事")
    /// After a spoken task's final detection: whether anything was dispatched. Nil when the capture
    /// was not a spoken task, or when detection failed, whose problem is reported instead.
    var openHootTaskOutcome: (id: String, dispatched: Bool)? {
        guard let openHootTask, !openHootTaskDiscarded,
            openHootTask.dispatched || (detectorError == nil && !lastRequestFailed)
        else { return nil }
        return openHootTask
    }
    func endCapture() {
        if finalizedAt != nil { routedAt = .now }
        finishPreparation()
        openHootTask = nil
        openHootTaskHeld = false
        openHootTaskEndedAtPause = false
        openHootTaskPlaced = false
        openHootTaskDiscarded = false
        openHootTaskScreen = nil
        cancelWake()
        generation += 1
        capture = "off"
    }
    func shutdown() {
        finishPreparation()
        openHootTask = nil
        openHootTaskScreen = nil
        cancelWake()
        closing = true
        generation += 1
        invalidateDetection(preservingCompleted: false)
        finalDrainID = nil
        finalDrainDeadline?.cancel()
        finalDrainDeadline = nil
    }
    func drain() async {
        guard !openHootTaskDiscarded else { return }
        finalizedAt = .now
        voiceRoute = hasOpenHootTaskRequest ? "classified" : "empty"
        let drainID = UUID()
        finalDrainID = drainID
        // Stopping cancels old recovery waits, but retains the final transcript drain. The
        // whole drain gets two configured request timeouts, capped at 30 seconds.
        finalDrainDeadline = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.detector.sleep(min(self.config.detectorTimeout * 2000, 30_000))
            } catch {
                return
            }
            guard !Task.isCancelled, self.finalDrainID == drainID, !self.closing else { return }
            self.finalDrainID = nil
            self.invalidateDetection(preservingCompleted: false)
            if self.covered < self.assembler.sentences.count {
                self.detectorError = CoreProblem(
                    "detect.final_timeout", text: "收尾识别超时，未完成识别的转写已保留，请稍后重试")
                self.errorChanged(detectorError)
            }
        }
        repeat {
            let before = covered
            guard requestDetection() else { break }
            while detectionRequest != nil, finalDrainID == drainID, !closing {
                await withCheckedContinuation { drainWaiter = $0 }
            }
            if covered == before { break }
        } while covered < assembler.sentences.count && finalDrainID == drainID && !closing
        finalDrainDeadline?.cancel()
        finalDrainDeadline = nil
        finalDrainID = nil
        if covered < assembler.sentences.count, detectorError == nil, !closing,
            !openHootTaskDiscarded
        {
            detectorError = CoreProblem(
                "detect.final_incomplete", text: "最后一段转写未完成识别，内容已保留，请稍后重试")
            errorChanged(detectorError)
        }
    }

    func accept(_ tokens: [SpeechToken]) {
        if openHootTaskEndedAtPause { return }
        assembler.accept(tokens)
        conversation.hear(assembler, enabled: openHootTask != nil)
        transcriptChanged()
        let allWords = (assembler.sentences + assembler.tail).map(\.text).joined().filter {
            $0.isLetter || $0.isNumber
        }.lowercased()
        if allWords != lastWords {
            lastWords = allWords
            wordChangedAt = nowMS()
        }
        guard openHootTask != nil else {
            covered = assembler.sentences.count
            return
        }
        let endpointAt = tokens.lastIndex { $0.isEndpoint }
        let endpoint = endpointAt != nil
        updateWake(endpoint: endpoint)
        guard !openHootTaskHeld, wake.turn != nil, let endpointAt,
            wake.finishedAtEndpoint(after: Array(tokens[(endpointAt + 1)...]))
        else { return }
        // Stop listening before intent detection so later speech cannot reopen this request.
        publishWakeState()
        openHootTaskEndedAtPause = true
        listeningEnded()
    }
    private func updateWake(endpoint: Bool = false) {
        guard !closing, capture == "on" || capture == "starting" else { return }
        guard !assembler.tail.isEmpty || !assembler.sentences.isEmpty else { return }
        let waited = wake.turn != nil
        let announced = wake.update(
            assembler.sentences + assembler.tail, endpoint: endpoint, now: wakeTime)
        publishWakeState()
        if announced, let turn = wake.turn {
            heard(turn.id)
        }
        if waited, wake.turn == nil {
            listeningEnded()
        }
    }

    func tick() {
        guard openHootTask != nil else { return }
        if !closing, capture == "on" || capture == "starting" {
            if capture == "starting" {
                // Start the quiet limit only once the model is ready. The overall limit still applies.
                wake.relisten(now: wakeTime)
            }
            let waited = wake.turn != nil
            let announced = wake.tick(now: wakeTime)
            publishWakeState()
            if announced, let turn = wake.turn { heard(turn.id) }
            if waited, wake.turn == nil {
                listeningEnded()
            }
        }
    }

    private struct TaskRevision: Equatable {
        let id: String
        let revision: Int
    }
    private var ledgerRevisionSignature: [TaskRevision] {
        ledger.tasks.map { .init(id: $0.id, revision: $0.revision) }
    }
    /// What a spoken task asks for is work for the agent (owner 2026-12-01), unless the detector
    /// writes the result itself as a quick task (owner 2026-12-05): typed where the person writes
    /// (an input) or shown (an answer). A change to an earlier task becomes a new task, with the
    /// request in full, and every new task is the person's own (origin "user"); a display preference
    /// for a running task is dropped. Cancelling a task and answering an agent's question stay as
    /// they are. An input meant for a focus the `screen` shows takes no text is shown instead:
    /// nothing there would receive it.
    static func openHootTaskUpdates(_ updates: [TaskUpdate], screen: TaskScreen?) -> [TaskUpdate] {
        updates.compactMap { update in
            if update.presentationOnly == true { return nil }
            if update.kind == TaskUpdate.inputKind {
                guard screen?.focusEditable == false, let text = update.text else { return update }
                return TaskUpdate(
                    action: "create", id: nil, key: update.key, origin: "user", kind: "answer",
                    title: update.title, dispatchText: update.dispatchText,
                    instruction: update.instruction, quote: update.quote, repo: nil, answer: text)
            }
            // A quick result to read is shown as it is, never dispatched.
            if update.kind == "answer" { return update }
            guard update.action == "amend" else {
                guard update.action == "create", update.origin != "user" else { return update }
                return TaskUpdate(
                    action: "create", id: nil, key: update.key, origin: "user", kind: update.kind,
                    title: update.title, dispatchText: update.dispatchText,
                    instruction: update.instruction, quote: update.quote, repo: update.repo)
            }
            return TaskUpdate(
                action: "create", id: nil,
                key: "\(update.key)-\(UUID().uuidString.prefix(8).lowercased())", origin: "user",
                kind: update.kind, title: update.title,
                dispatchText: update.dispatchText, instruction: update.instruction,
                quote: update.quote, repo: update.repo)
        }
    }
    /// Every run's words, as `addressed` carries them.
    private static func spoken(_ speech: [Speech]) -> String? {
        let text = speech.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }
    func invalidateDetection(preservingCompleted: Bool = true) {
        detectionRequest = nil
        wakeDrain()
        detectorTask?.cancel()
        detectorTask = nil
        detector.cancel(preservingCompleted: preservingCompleted)
    }
    private func wakeDrain() {
        let waiter = drainWaiter
        drainWaiter = nil
        waiter?.resume()
    }
    @discardableResult
    private func requestDetection() -> Bool {
        guard let requestOpenHootTask = openHootTask?.id, !closing, !openHootTaskDiscarded,
            capture == "stopping", finalDrainID != nil, detectionRequest == nil, !lastWords.isEmpty,
            covered < assembler.sentences.count
        else { return false }
        let current = generation
        let through = min(covered + 24, assembler.sentences.count)
        let speech = assembler.sentences.enumerated().filter {
            $0.offset >= covered && $0.offset < through
        }
        .map {
            DetectionFrame.Sentence(
                n: $0.offset + 1, speech: $0.element,
                at: assembler.sentenceTimes.indices.contains($0.offset)
                    ? assembler.sentenceTimes[$0.offset] : nil)
        }
        conversation.synchronize(taskContexts(), captureID: captureID)
        let tail = through == assembler.sentences.count ? assembler.tail : []
        // Only words this request carries: a backlog past the window waits for the next one.
        let carried = Array(assembler.sentences.prefix(through)) + tail
        var trailing = DetectionFrame(
            unconfirmed: tail,
            paused: tail.isEmpty ? nil : true, meetingID: captureID,
            addressed: Self.spoken(carried))
        trailing.judgeFrom = covered + 1
        trailing.openHootTask = true
        let turns = originalTargets.filter { $0.turn != nil }.map(\.id)
        if !turns.isEmpty { trailing.steerableTaskIDs = turns }
        trailing.screen = openHootTaskScreen.map(Self.detectionScreen)
        let requestScreen = openHootTaskScreen
        let requestID = UUID()
        detectionRequest = (requestID, ledgerRevisionSignature)
        let request = conversation.history(through: through) + [trailing.at(nowMS())]
        let contextSentences = Array(assembler.sentences.prefix(through))
        let contextCaptureID = captureID
        let timing = RuntimeDiagnostics.DetectionTiming(
            requestID: requestID, transcriptAt: wordChangedAt, requestedAt: nowMS())
        detectorTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.detectionRequest?.id == requestID {
                    self.detectionRequest = nil
                    self.detectorTask = nil
                }
                self.wakeDrain()
            }
            // A stop or newer revision can withdraw this request before its queued task starts.
            await preparation?.value
            guard !Task.isCancelled, detectionRequest?.id == requestID else { return }
            do {
                let updates = try await RequestTrace.$captureID.withValue(captureID) {
                    try await detector.detect(messages: request, automaticRecovery: false)
                }
                guard !Task.isCancelled, generation == current, !closing,
                    detectionRequest?.id == requestID
                else {
                    if let id = detector.answeredRequestID {
                        detector.reportApplication(
                            requestID: id, updates: updates, applied: 0, rejected: 0,
                            tasks: [], elapsedMS: 0, superseded: true)
                    }
                    return
                }
                // The accepted answer is no longer an in-flight request. Its own ledger changes
                // must not invalidate this batch while external revisions invalidate pending work.
                // Validate every response shape before applying ledger updates.
                let shown = (openHootTask?.id == requestOpenHootTask ? openHootTaskScreen : nil) ?? requestScreen
                if let guidance = updates.first(where: { $0.action == "steer" }) {
                    voiceRoute = "classified-steer"
                    // A correction is exclusive. A conflicting create, guessed ID or synthetic
                    // quote never starts work. The executor receives only the original speech.
                    openHootTaskPlaced = true
                    let quote = TaskLedger.words(guidance.quote)
                    let target = originalTargets.first { $0.id == guidance.id && $0.turn != nil }
                    if updates.count == 1, covered == 0, through == assembler.sentences.count,
                        let target, guidance.origin == "user", !quote.isEmpty,
                        TaskLedger.words(openHootTaskWords) == quote
                    {
                        await guide(target, text: openHootTaskWords)
                    } else {
                        guidanceProblem(.unavailable)
                    }
                    guard generation == current, detectionRequest?.id == requestID else { return }
                    covered = assembler.sentences.count
                    if let id = detector.answeredRequestID {
                        let accepted = openHootTask?.dispatched == true
                        detector.reportApplication(
                            requestID: id, updates: updates, applied: accepted ? 1 : 0, rejected: accepted ? 0 : 1,
                            tasks: [], elapsedMS: 0, superseded: false)
                    }
                    return
                }
                let decoded = Self.openHootTaskUpdates(updates, screen: shown?.screen)
                if !decoded.isEmpty, openHootTask?.id == requestOpenHootTask {
                    openHootTaskPlaced = true
                }
                let input = decoded.first { $0.kind == TaskUpdate.inputKind }
                let taskUpdates = decoded.filter { $0.kind != TaskUpdate.inputKind }
                let batch = ledger.detectionBatch(taskUpdates)
                var acceptedTiming = timing
                acceptedTiming.providerRequestID = detector.answeredRequestID
                detectionRequest = nil
                detectorTask = nil
                let applyStarted = ContinuousClock.now
                var appliedCount = 0
                var rejectedCount = 0
                var taskLinks: [(id: String, revision: Int, action: String)] = []
                var rejections: [TaskUpdateRejection] = []
                var diagnosticIssues: [String] = []
                // The detector wrote the text itself: the App types it as dictation, and the
                // request is done without an agent (docs/design/core/behavior.md, 输入任务).
                if let input, let text = input.text,
                    openHootTask?.id == requestOpenHootTask
                {
                    typed(requestOpenHootTask, text)
                    openHootTask?.dispatched = true
                    appliedCount += 1
                }
                for update in taskUpdates {
                    let cancelTarget =
                        update.action == "cancel" ? ledger.resolveTarget(update) : nil
                    if update.action == "cancel",
                        let reason = cancellationEvidence.rejection(
                            quote: update.quote, speech: speech.map(\.text),
                            unconfirmed: tail.map(\.text), paused: true,
                            previousQuotes: cancelTarget?.quotes ?? [])
                    {
                        rejectedCount += 1
                        diagnosticIssues.append("\(update.title): \(reason)")
                        rejectedCancellations.append([
                            "taskId": (cancelTarget?.id ?? update.id) as Any? ?? NSNull(),
                            "reason": reason,
                            "at": nowMS(),
                        ])
                        rejectedCancellations = Array(rejectedCancellations.suffix(20))
                        continue
                    }
                    do {
                        let taskContext = TaskTranscriptContext(
                            meetingID: contextCaptureID, sentences: contextSentences,
                            provisional: tail, quote: update.quote)
                        let applied = try ledger.apply(
                            update, spoken: superseded ? nil : assembler.spoken(update.quote),
                            context: taskContext, batch: batch)
                        if !applied.isEmpty { appliedCount += 1 }
                        for effect in applied {
                            let id: String
                            switch effect {
                            case .start(let value), .restart(let value), .revisePresentation(let value),
                                .cancel(let value),
                                .reread(let value), .answered(let value), .continued(let value):
                                id = value
                            }
                            if let task = ledger.task(id) {
                                taskLinks.append(
                                    (id: id, revision: task.revision, action: update.action))
                            }
                        }
                        // The App sends the text first and the picture after it, so the latest
                        // screen of the same spoken task wins over the one the request was sent with.
                        for case .start(let id) in applied {
                            ledger.setScreen(screen(shown, for: id), for: id)
                        }
                        for case .restart(let id) in applied {
                            ledger.setScreen(screen(shown, for: id), for: id)
                        }
                        if !applied.isEmpty,
                            openHootTask?.id == requestOpenHootTask
                        {
                            openHootTask?.dispatched = true
                        }
                        effects(applied, acceptedTiming, requestOpenHootTask)
                    } catch let rejection as TaskUpdateRejection {
                        rejectedCount += 1
                        rejections.append(rejection)
                        diagnosticIssues.append("\(update.title): \(rejection.localizedDescription)")
                    }
                }
                if let id = acceptedTiming.providerRequestID {
                    let elapsed = applyStarted.duration(to: .now).components
                    detector.reportApplication(
                        requestID: id, updates: decoded, applied: appliedCount,
                        rejected: rejectedCount, tasks: taskLinks,
                        elapsedMS: max(
                            0,
                            Int(
                                elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
                            )),
                        superseded: false, issues: diagnosticIssues)
                }
                covered = through
                lastRequestFailed = false
                let nextError = rejections.first.map {
                    CoreProblem(
                        "detect.updates_skipped", ["count": String(rejections.count)],
                        text: "已跳过 \(rejections.count) 条无法应用的任务更新：\($0.localizedDescription)")
                }
                detectorError = nextError
                // Recovery notices can originate outside this workflow; success clears those too.
                errorChanged(detectorError)
            } catch {
                guard !Task.isCancelled, generation == current, !closing,
                    detectionRequest?.id == requestID
                else { return }
                let text = "任务识别失败：\(String(error.localizedDescription.prefix(160)))"
                // A coded failure (sign-in, budget, model response) replaces the generic code.
                detectorError =
                    CoreProblem.of(error).map { CoreProblem($0.code, $0.params, text: text) }
                    ?? CoreProblem("detect.failed", text: text)
                errorChanged(detectorError)
                lastRequestFailed = true
            }
        }
        return true
    }

}

extension DetectionWorkflow {
    private var liveTargets: [Target] {
        ledger.tasks.compactMap { task in
            guard task.status == "running" || task.deferred || task.blocker != nil else { return nil }
            return Target(
                id: task.id, revision: task.revision, turn: voiceExecutor?.steeringID(for: task),
                running: task.status == "running")
        }
    }

    private func guide(_ target: Target, text: String) async {
        openHootTaskPlaced = true
        guard !closing, !superseded, !openHootTaskDiscarded, !Task.isCancelled,
            let voiceExecutor, let turn = target.turn, let task = ledger.task(target.id),
            task.revision == target.revision, task.status == "running", task.allowsLocalConnectors,
            voiceExecutor.steeringID(for: task) == turn, text.utf8.count <= AppMessage.maximumSteerBytes
        else { return guidanceProblem(.unavailable) }
        deliveringGuidance = true
        defer { deliveringGuidance = false }
        let outcome = await voiceExecutor.steer(task, steeringID: turn, text: text, image: nil)
        guard !openHootTaskDiscarded, !closing, !Task.isCancelled else { return }
        if outcome == .accepted {
            guidedTaskID = target.id
            openHootTask?.dispatched = true
        } else {
            guidanceProblem(outcome)
        }
    }

    private func guidanceProblem(_ outcome: TaskSteerOutcome) {
        openHootTaskPlaced = true
        detectorError =
            outcome == .unconfirmed
            ? CoreProblem("detect.guidance_unconfirmed", text: "原任务是否收到改动尚不确定，请先检查任务进度。")
            : CoreProblem("detect.guidance_unavailable", text: "无法把改动交给原任务，请先检查任务进度。")
        errorChanged(detectorError)
    }

    /// The screen as the detector reads it: text only. The picture goes to the agent alone, so an
    /// input task is not slowed by it.
    static func detectionScreen(_ shown: OpenHootTaskScreen) -> DetectionFrame.Screen {
        DetectionFrame.Screen(
            app: shown.screen.app, window: shown.screen.window, focused: shown.screen.focused,
            selection: shown.screen.selection)
    }
}

/// What the App read in front when a spoken task started, and its JPEG picture of that window.
struct OpenHootTaskScreen {
    var screen: TaskScreen
    var image: Data?
}
