import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport
import OpenHootTelemetry

/// Coordinates client commands, the active capture, and tasks still finishing after capture stops.
/// Client-visible updates and capture ownership are serialized on the main actor.
@MainActor
package final class CoreEngine {
    let openHootTasksEnabled: Bool
    let executorSetup: (any ExecutorSetting)?
    let config: Configuration
    let runtimeInfo: RuntimeInfo?
    let cancellationEvidence: CancellationEvidence
    /// Tidies dictation's transcript before the App types it; nil types it as it is.
    let dictationFactory: (@MainActor (_ sensitive: Bool, _ systemAudio: Bool) throws -> DictationCapture?)?
    let polishDictation: PolishDictation
    /// How many ended tasks stay on the live list once their capture is off, the last to end first,
    /// so the person can follow up on them by voice; older ones are archived.
    /// Zero archives every ended task when its capture stops.
    let followUpTasks: Int
    /// Reports model availability and usage for diagnostics.
    let detector: any TaskDetecting
    /// Serves the newest capture's detection; replaced while a finishing capture still owns it.
    var liveDetector: any TaskDetecting
    let makeDetector: @MainActor () throws -> any TaskDetecting
    let diagnostics = RuntimeDiagnostics()
    let pages: ResultPageWorkflow
    let context: CaptureContextWorkflow
    let taskRepository: any TaskRepository
    let runner: any TaskExecuting
    private lazy var results = TaskResultWorkflow(
        ledger: ledger, repository: taskRepository,
        publish: { [weak self] in self?.broadcast($0) },
        errorChanged: { [weak self] in self?.publishState() })
    let makeStream: @MainActor (String) throws -> any TranscriptionStream
    package var prepareIntentModel: () -> Void = {}
    package var quickTextReady: () -> Bool = { false }
    package var prepareDictationModels: () -> Void = {}
    package var intentModelCatalogUpdate: ((ExecutorsSnapshot.ID, UUID) async throws -> IntentModelCatalogUpdate)?
    package var listIntentModels: ((ExecutorsSnapshot.ID) async throws -> [IntentModelOption])?
    private let shutdownModels: @MainActor () async -> Void
    package var makeReviewTranscriber: (() throws -> ReviewSpeechSession.Transcribe?)?
    /// A model that hears an idle reply while it is spoken; nil when replies are heard only whole.
    package var makeReplyTranscription: (() throws -> ReviewSpeechSession.OpenTranscription?)?
    /// Classifies explicit approvals and built-in waiting controls when a model is available.
    package var openReplyJudge: (() throws -> SpokenReplyJudge)?
    package var makeMeetingStream: (@MainActor () throws -> any TranscriptionStream)?
    package var generateMeeting: (@MainActor (MeetingGenerationRequest) async throws -> MeetingGenerationResult)?
    var meeting: MeetingSession?
    var meetingGenerations: [UUID: MeetingGeneration] = [:]
    var speechReview: ReviewSpeechSession?
    package let ledger = TaskLedger()
    let clients = CoreSubscriptions()
    var pendingStart: (request: UUID, client: UUID, dictationID: String?)?
    /// What was on the Mac's screen for a spoken task whose capture has not started yet.
    var pendingScreen: OpenHootTaskScreen?
    /// The shortcut was held before the spoken task's capture started.
    var pendingHold = false
    /// The newest capture, kept after it ends for the trace and the capture detail.
    var active: CaptureRun?
    /// Stopped captures still finishing their transcript and final detection.
    var finishing: [CaptureRun] = []
    var runs: [CaptureRun] {
        guard let active, !finishing.contains(where: { $0 === active }) else { return finishing }
        return finishing + [active]
    }
    var capture: String { active?.phase.rawValue ?? "off" }
    var captureIssue: CaptureProblem?
    /// A problem a stopped capture reports while it finishes behind a newer one.
    var previousCaptureError: CoreProblem?
    var detectorError: CoreProblem?
    var taskStorageError: CoreProblem?
    private static let taskUnsaved = CoreProblem("storage.task_unsaved", text: "任务状态尚未保存，请检查本机存储")
    var archiveError: CoreProblem?
    /// The last delete storage refused; the records it named are all still here.
    var deleteError: CoreProblem?
    var transcript: Transcript?
    private(set) var startedAt = Date()
    private(set) var closing = false
    var diagnosticVersion: UInt64 = 0
    private(set) lazy var executions = ExecutionWorkflow(
        maxConcurrent: config.maxExecutors, ledger: ledger, executor: runner,
        repository: taskRepository,
        diagnostics: diagnostics, telemetry: telemetry,
        context: { [weak self] task in
            guard let self else { throw CoreFailure("Core is unavailable") }
            // With follow-ups the agent also sees the live list: a follow-up's agent reads what the
            // task it follows up on asked and found.
            return try self.context.executionContext(
                task, alsoShowing: self.followUpTasks > 0 ? self.ledger.tasks : [])
        },
        publish: { [weak self] in self?.broadcast($0) },
        settled: { [weak self] in self?.archiveFinishedTasks() },
        completed: { [weak self] task in
            self?.results.submit(task)
        })
    /// Wakes waiting tasks.
    private(set) lazy var wakeups = TaskWakeups(
        ledger: ledger,
        handle: { [weak self] effects in
            guard let self, !self.closing else { return }
            self.handle(effects)
            self.archiveFinishedTasks()
        },
        asked: { [weak self] id in self?.broadcast(.cue(.asking, taskId: id)) })
    static let openHootTaskResultNotes = 2
    let runID = RequestTrace.runID
    let telemetry: CoreTelemetry
    package var requestJournalHome: URL { config.home }

    package init(
        config: Configuration,
        detector: any TaskDetecting,
        makeDetector: @escaping @MainActor () throws -> any TaskDetecting,
        executor: any TaskExecuting,
        streamFactory: @escaping @MainActor (String) throws -> any TranscriptionStream,
        shutdownModels: @escaping @MainActor () async -> Void = {},
        cancellationEvidence: CancellationEvidence,
        taskRepository: any TaskRepository,
        contextRepository: any CaptureContextRepository,
        pageRepository: any ResultPageRepository,
        runtimeInfo: RuntimeInfo? = nil,
        telemetry: CoreTelemetry = .disabled,
        dictationFactory: (
            @MainActor (_ sensitive: Bool, _ systemAudio: Bool) throws -> DictationCapture?
        )? = nil,
        polishDictation: @escaping PolishDictation = { _ in nil },
        openHootTasksEnabled: Bool = true,
        executorSetup: (any ExecutorSetting)? = nil,
        followUpTasks: Int = 0
    ) throws {
        self.openHootTasksEnabled = openHootTasksEnabled
        self.executorSetup = executorSetup
        self.followUpTasks = followUpTasks
        pages = ResultPageWorkflow(repository: pageRepository)
        self.dictationFactory = dictationFactory
        self.polishDictation = polishDictation
        self.config = config
        self.runtimeInfo = runtimeInfo
        self.telemetry = telemetry
        telemetry.started(runtimeInfo: runtimeInfo, runID: RequestTrace.runID)
        RequestTrace.record(
            home: config.home, environment: config.environment, name: "core-start",
            payload: RequestTrace.status(home: config.home, environment: config.environment)
                .merging(["runtimeInfo": RuntimeMetadata.json(runtimeInfo)]) { _, new in new })
        self.cancellationEvidence = cancellationEvidence
        self.detector = detector
        liveDetector = detector
        self.makeDetector = makeDetector
        self.runner = executor
        self.makeStream = streamFactory
        self.shutdownModels = shutdownModels
        context = CaptureContextWorkflow(repository: contextRepository)
        self.taskRepository = taskRepository
        diagnostics.onExecution = { row in
            RequestTrace.record(
                home: config.home, environment: config.environment, name: "execution-timing",
                payload: row)
        }
        do {
            ledger.restore(try taskRepository.loadTasks())
            context.restore(ledger.history)
        } catch {
            detectorError = CoreProblem(
                "storage.task_history_unreadable", text: "任务历史无法读取，已有数据已保留")
        }
        ledger.onTask = { [weak self] task in
            guard let self else { return }
            let previousStorageError = self.taskStorageError
            do {
                try self.taskRepository.save(task)
                self.taskStorageError = nil
            } catch {
                self.taskStorageError = Self.taskUnsaved
            }
            if previousStorageError != self.taskStorageError { self.publishState() }
            self.broadcast(
                task.archived == true
                    ? .taskArchived(self.wire(task)) : .task(self.wire(task)))
            let contextError = self.context.error
            self.context.taskChanged(task)
            if contextError != self.context.error { self.publishState() }
            for run in self.runs { run.detection.ledgerChanged(task) }
            self.wakeups.changed()
        }
        executorSetup?.onChange = { [weak self] report in
            let snapshot = WireMapping.executors(report)
            self?.cancelMeetingGenerations(except: snapshot.meetingAgent)
            self?.broadcast(.executors(snapshot))
        }
    }

    var state: CoreState {
        let messages: [CoreProblem?] = [
            captureIssue?.active, detectorError, taskStorageError, archiveError, deleteError,
            previousCaptureError,
            pages.loadError, context.error, results.error,
        ]
        // `error` is the `；`-joined text older Apps read; `problems` lists the same notices in order.
        let problems = messages.compactMap { $0 }
        let errors = problems.map { $0.legacyText.replacingOccurrences(of: "；", with: "，") }
            .joined(separator: "；")
        // Older clients require the neutral network fields even for offline capture.
        var value = CoreState(
            capture: .init(rawValue: capture)!, network: .good, lagMs: 0,
            error: errors.isEmpty ? nil : errors, source: .microphone,
            wakeID: active?.detection.wakeID)
        value.problems = problems
        if active?.detection.requestHeard == true { value.requestHeard = true }
        if makeMeetingStream != nil { value.supportsMeeting = true }
        if generateMeeting != nil && openHootTasksEnabled { value.supportsMeetingGeneration = true }
        if dictationFactory != nil { value.supportsSystemAudioDictation = true }
        return value
    }
    func publishState() { broadcast(.state(state)) }
    func broadcast(_ event: CoreMessage) {
        diagnosticVersion &+= 1
        switch event {
        case .task(let task), .taskArchived(let task):
            if var body = try? jsonObject(JSONEncoder().encode(event)) {
                body["taskID"] = task.id
                body["revision"] = task.revision
                body["state"] = task.status.rawValue
                body["captureIDs"] =
                    (ledger.tasks + ledger.history).first(where: {
                        $0.id == task.id && $0.revision == task.revision
                    })?
                    .contexts?.map(\.meetingID) ?? []
                RequestTrace.record(
                    home: config.home, environment: config.environment, name: "task-state",
                    payload: body)
            }
        default: break
        }
        clients.broadcast(event)
    }
    package func subscribe(id: UUID, send: @escaping @Sendable (CoreMessage) -> Void) {
        guard !closing else { return }
        // Subscription registration and snapshot emission are one actor-isolated operation.
        clients.register(id, send)
        let tasks = [ledger.tasks, ledger.history].joined()
        let savedQuote = taskRepository.makeQuoteLookup(for: tasks.lazy.flatMap(\.sources))
        func snapshot(_ task: TaskRecord) -> TaskSnapshot {
            WireMapping.task(task, savedQuote: savedQuote)
        }
        send(
            .snapshot(
                state: state, transcript: transcript, tasks: ledger.tasks.map(snapshot)))
        for task in ledger.history { send(.taskArchived(WireMapping.history(task, savedQuote: savedQuote))) }
        for task in ledger.tasks {
            // A failed read is recorded in diagnostics. Keep replaying the other saved pages.
            if let page = try? pages.savedPage(for: task) { send(.page(WireMapping.page(page))) }
        }
        if let executorSetup { send(.executors(WireMapping.executors(executorSetup.report))) }
    }
    func wire(_ task: TaskRecord) -> TaskSnapshot {
        // Fill gaps only in the app's copy. The ledger and saved task revisions stay unchanged.
        WireMapping.task(task, savedQuote: taskRepository.makeQuoteLookup(for: task.sources))
    }

    package func disconnect(id: UUID) {
        cancelMeetingGenerations(owner: id)
        if speechReview?.owner == id { stopSpeechReview() }
        if let meeting, meeting.owner == id {
            self.meeting = nil
            meeting.stream.close()
        }
        clients.disconnect(id)
        if pendingStart?.client == id { pendingStart = nil }
        if let run = active, run.capturing, run.owner == id { stopCapture(reason: "disconnect") }
    }

    package func shutdown() async {
        guard !closing else { return }
        stopSpeechReview()
        closing = true
        cancelMeetingGenerations()
        executions.beginShutdown()
        pendingStart = nil
        let runs = self.runs
        for run in runs {
            run.timer?.cancel()
            run.timer = nil
        }
        wakeups.shutdown()
        for run in runs { run.detection.shutdown() }
        // Preserve already confirmed words before any suspension lets a pending stop resume.
        for run in runs { finishTranscript(run, publish: false) }
        // A capture still recording, or finishing after a stop, is logged before its stream closes.
        for run in runs {
            Self.logStopped(run, reason: run.telemetry.stopReason ?? "quit")
        }
        for run in runs {
            run.polishing?.cancel()
            await run.stream?.shutdown()
        }
        for run in runs { run.stream = nil }
        if let meeting {
            self.meeting = nil
            await meeting.stream.shutdown()
        }
        await shutdownModels()
        await executorSetup?.shutdown()
        await executions.shutdown()
        RequestTrace.record(
            home: config.home, environment: config.environment, name: "core-shutdown",
            payload: RequestTrace.status(home: config.home, environment: config.environment))
        telemetry.log.record(
            .coreStopped, ["uptime_ms": .int(Int(Date().timeIntervalSince(startedAt) * 1000))])
        telemetry.flush()
        clients.close()
    }
}
