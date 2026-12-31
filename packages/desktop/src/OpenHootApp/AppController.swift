import AppKit
import Carbon.HIToolbox
import OpenHootClient
import OpenHootConfiguration
import OpenHootConnectors
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import OpenHootTelemetry
import OpenHootViews

/// Wires hotkey, microphone, sounds and the core connection to the island model.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    var onWillTerminate: (() -> Void)?
    private static let defaultPort = 47_601
    static let startAcknowledgeTimeout = 6.0
    /// How long the island waits at launch for OpenHoot to be ready before it stops saying so.
    private static let launchTimeout = 15.0

    let meter = LevelMeter()
    let sounds = Sounds()
    /// Dictation's bar at the bottom of the screen.
    let dictation = DictationModel(announce: CopyFeedback.announce)
    let corrections = DictationReviewController()
    let astraReview = AstraDictationReview()
    /// Shared across captures. Nil once termination starts so late notifications cannot rewarm the workers.
    private var reviewResidentsEnabled: Bool? = false
    private(set) lazy var dictationArchive = PreviewDictationArchive(home: openHootHome)
    /// The recordings behind History, kept and removed with its dictations.
    private(set) lazy var dictationRecordings = DictationRecordings(home: openHootHome)
    /// The current dictation's words before polish, until its text is delivered.
    var dictationSpoken: (id: String, text: String)?
    private(set) lazy var contextDiagnostics = ContextDiagnostics(home: openHootHome)
    private(set) lazy var proofreadingDictionary = ProofreadingDictionary(home: openHootHome)
    var pendingDictionaryLearning = [String: DictionaryLearning]()
    var astraCaptureID: String?
    var reviewDraftPID: pid_t?
    /// Home's dictation numbers, counted on this Mac.
    let openHootInputTally = OpenHootInputTally()
    private let usageSharing = UsageSharing()
    let appUpdates = AppUpdateService()
    /// 语音记录's dictations, kept in OPENHOOT_HOME on this Mac.
    private(set) lazy var openHootInputHistory = loadOpenHootInputHistory()
    /// The counts behind Insights, kept beside them.
    private(set) lazy var openHootInsights = loadOpenHootInsights()
    /// Expires old dictations and Insights app identifiers while OpenHoot runs.
    var openHootInputExpiry: Task<Void, Never>?
    private var dictationBar: DictationBarController?
    /// Whether a capture is on, spoken task or dictation; only a spoken task reaches the island.
    var capturing = false
    /// The capture on is dictation.
    var dictating = false {
        didSet { model.dictating = dictating }
    }
    /// What the presses of the shortcut do.
    var shortcutGesture = ShortcutCapture<CaptureOrigin>()
    /// A double tap's second tap turned dictation into a spoken task and finished its start
    /// sound: the wake that follows sounds nothing.
    var startSounded = false
    /// Follows one non-sensitive dictation through recognition and text insertion.
    var dictationAttempt: OpenHootInputTally.Attempt?
    /// Ends a dictation whose last words never arrive.
    var dictationDeadline: Task<Void, Never>?
    var dictationRecognitionTimeout: Duration = .seconds(15)
    /// Keep the privacy decision through microphone shutdown and final recognition.
    var privateDictationID: String?
    /// A double press keeps the first press's destination when dictation becomes a spoken task.
    var captureOrigin: CaptureOrigin?
    var inlineDictation: InlineDictation?
    let inlineCleanup = InlineDictation.Cleanup()
    private var waitingForDraftCleanup = false
    var localVocabularyTarget: (id: String, origin: CaptureOrigin)?
    /// A spoken task can observe Escape in other apps with Accessibility permission.
    var escapeMonitor: Any?
    let hotkey = HotkeyMonitor()
    let connectorActions = ConnectorActionQueue()
    /// Listens for a spoken reply to the card on the island; the capsule's waveform follows it.
    private(set) lazy var spokenReply = SpokenReplyListener(meter: meter, microphone: microphone)
    /// The Computer Use confirmation in sight on the island, which comes before a question.
    private(set) var visibleReview: UUID?
    private(set) lazy var speechModels = TranscriptionModels(
        home: OpenHootEnvironment.modelHome(ProcessInfo.processInfo.environment, home: openHootHome))
    private(set) lazy var intentModels = IntentModels(home: openHootHome)
    private let computerUsePresence = ComputerUsePresence()
    private(set) lazy var connectors = ConnectorLibrary(presence: computerUsePresence)
    /// This launch is still on show. Once onboarding is done, OpenHoot launches onto the island alone,
    /// until it is ready or the user opens the main window.
    private var launching = false
    private var launchDeadline: Task<Void, Never>?
    /// macOS activates an App it has just launched; a launch onto the island gives that focus back.
    private var returnFocusOnActivation = false
    private(set) var model: ActivityOverlayModel!
    let recordActions = RecordActions()
    private var panel: ActivityOverlayController!
    private(set) var mainWindow: MainWindowController!
    private(set) var resultWindows: ResultPageWindowController!
    private(set) var client: CoreClient!
    /// Nil when the app only attaches to a core someone else runs (`OPENHOOT_CORE_PORT`).
    private(set) var coreProcess: CoreProcess?
    /// The selected microphone source for capture, practice and replies.
    var microphone = AudioInputCoordinator(nil)
    var meetingAudio: MeetingAudio?
    private var pendingMeetingLink: URL?
    lazy var meetings = MeetingWindows(files: MeetingFiles(home: openHootHome), input: self) { [weak self] in
        self?.mainWindow.showMeetings()
    }
    private var callDetection: Task<Void, Never>?
    private var sleeping = false
    private lazy var reminders = MeetingReminderController(
        windows: meetings,
        available: { [weak self] in
            guard let self else { return false }
            return !mainWindow.showsOnboarding && coreConnected && !sleeping
                && !capturing && captureAudio == nil && practiceAudio == nil && meetingAudio == nil
                && !hotkey.recording && spokenReply.card == nil
                && MeetingReminder.canShow(overlay: model, dictation: dictation)
                && microphone.isPhysicalMicrophone && speechModels.captureNotice(forDictation: true) == nil
        }, settings: { [weak self] in self?.mainWindow.showSettings(.meetingReminders) })
    var captureAudio: CaptureAudioSession?
    var practiceAudio: CaptureAudioSession?
    var systemDictationAudio: SystemDictationAudio?
    private var corePort = AppController.defaultPort
    var resolvedCorePort: Int? {
        coreProcess == nil ? corePort : coreProcess?.listeningPort
    }

    var connectionProblem: AppText?
    var captureProblem: AppText?
    var captureProblemAction: ActivityOverlayModel.IslandAction?
    var failedAttempts = 0
    /// Identifies the current start request, so a late permission answer or timeout of an older one is ignored.
    var captureGeneration = 0
    /// The capture whose spoken task read the front window: the island's eyes stay while its capsule
    /// is up.
    var screenReadGeneration: Int?
    var taskInputTargets = TaskInputTargets()
    /// The latest spoken task's wake: what its dispatch, input and end carry, so the capsule turning
    /// for its request knows what came of it.
    var openHootTaskWake: String?
    /// The spoken task whose input text is being typed: Esc no longer stops it.
    var typingOpenHootTaskInput: String?
    /// Until the app sends openHootTaskStart, remember whether the initiating shortcut is held.
    var holdOnTaskStart: Bool?
    var coreAcknowledgedCapture = false
    /// A late state of the discarded dictation must not acknowledge or end the spoken task.
    var awaitingHandoffWake = false
    private var terminationSignals: [DispatchSourceSignal] = []
    private var languageObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    var menuLanguage = AppPreferences.language()
    /// Local runtime log (`<home>/logs/app`).
    private(set) var runtimeLog: RuntimeLog!
    /// The core WebSocket is up.
    var coreConnected = false
    private(set) var sentinel: SessionSentinel!
    /// Records crashes MetricKit delivers from earlier runs of this App.
    private var crashDiagnostics: CrashDiagnosticsSubscriber?
    private let launchedAt = Date()
    var disconnectedAt: Date?
    var resourceSampling: Task<Void, Never>?

    /// Same data directory as the core it starts.
    var openHootHome: URL {
        ProcessInfo.processInfo.environment["OPENHOOT_HOME"].map {
            URL(fileURLWithPath: $0)
        } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".openhoot")
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.count == 1, let url = urls.first, MeetingLink.noteID(from: url) != nil else { return }
        // Launch Services can deliver the URL before the workspace has been created.
        pendingMeetingLink = url
        if openPendingMeeting() { endLaunch(ready: false) }
    }

    private func openPendingMeeting() -> Bool {
        guard let url = pendingMeetingLink, let mainWindow, !mainWindow.showsOnboarding else { return false }
        pendingMeetingLink = nil
        return meetings.openLink(url)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let environment = ProcessInfo.processInfo.environment
        let appSessionID = UUID().uuidString.lowercased()
        let previousSessionID = startRuntimeLog(appSessionID: appSessionID, environment: environment)
        // MetricKit may immediately deliver a previous crash to the local runtime log.
        crashDiagnostics = CrashDiagnosticsSubscriber(home: openHootHome, log: runtimeLog) { [weak self] start in
            Task { @MainActor in self?.usageSharing.crash(periodStarted: start) }
        }
        crashDiagnostics?.start()
        let forcePill = environment["OPENHOOT_FORCE_PILL"] == "1"
        let forceReduceMotion = environment["OPENHOOT_REDUCE_MOTION"] == "1"
        resultWindows = ResultPageWindowController(
            reduceMotion: {
                forceReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            },
            makeLoader: { [weak self] task in
                guard let client = self?.client else { throw URLError(.notConnectedToInternet) }
                return RemoteResultPage(client: client, task: task)
            })
        resultWindows.prepareTransitions()
        let screen = NSScreen.main ?? NSScreen.screens[0]
        model = ActivityOverlayModel(geometry: .of(screen, forcePill: forcePill))
        usageSharing.onChange = { [weak self] listener in
            self?.openHootInputTally.onUsage = listener
            self?.speechModels.onUsage = listener
            self?.model.onTaskUsage = listener
        }
        usageSharing.start(sessionID: appSessionID, previousSessionID: previousSessionID)
        model.onCue = { [sounds] cue in sounds.play(cue) }
        model.onWake = { [weak self] in
            guard let self else { return }
            // A double tap has sounded its start already, tap by tap.
            if self.startSounded {
                self.startSounded = false
            } else {
                self.sounds.play(.wake)
            }
        }
        model.onRequestEnd = { [sounds] in sounds.play(.end) }
        model.onCancel = { [weak self] id in
            guard let self, !self.resultWindows.cancel(id) else { return }
            self.client.send(.taskCancel(id: id))
        }
        model.onReply = { [weak self] in self?.client.send($0) }
        model.onOpenSession = { [weak self] in self?.client.send($0) }
        resultWindows.onUpdate = { [weak self] message, phases in
            guard let self else { return }
            self.model.resultPhases = phases
            self.model.apply(message)
            self.computerUsePresence.tasksRunning(self.model.tasks.contains { $0.status == .running })
        }
        resultWindows.onPhasesChanged = { [weak self] phases in
            self?.model.resultPhases = phases
        }
        model.onShowResult = { [weak self] task in self?.resultWindows.show(task, byUser: true) }
        resultWindows.onPageReady = { [weak self] task in
            self?.model.inform(
                AppText("结果页已生成：\(task.title)", "Result page ready: \(task.title)"),
                action: .init(label: AppText("查看", "View")) { [weak self] in
                    self?.resultWindows.show(task, byUser: true)
                })
        }
        resultWindows.aperture = { [weak self] in
            guard let geometry = self?.model?.geometry else { return nil }
            return CGRect(
                x: geometry.centerX - geometry.notchWidth / 2,
                y: geometry.topY - geometry.topInset - geometry.rowHeight,
                width: geometry.notchWidth, height: 2)
        }

        switch environment["OPENHOOT_NO_MIC"] {
        case "1": break
        case "tone": microphone = AudioInputCoordinator(ToneSource())
        default:
            let physical = MicrophoneSource(log: runtimeLog)
            physical.onAudioEvent = { [weak self] event in
                Task { @MainActor in
                    guard let self, self.capturing else { return }
                    self.client.send(.captureAudioEvent(event))
                }
            }
            microphone = AudioInputCoordinator(physical)
        }

        spokenReply.send = { [weak self] in self?.client.send($0) }
        spokenReply.onState = { [weak self] state in
            guard let self else { return }
            // The card shows that OpenHoot listens; the capsule does not.
            self.connectorActions.replyState = state
            self.model.questionListening = ReplyListening(state)
        }
        spokenReply.onDecision = { [weak self] decision, heard, card in
            switch card {
            case .confirmation(let id):
                self?.connectorActions.handle(decision, heard: heard, for: id)
            case .question(let question):
                self?.model.answer(question, decision, heard: heard)
            }
        }
        connectorActions.onVisible = { [weak self] id in
            self?.visibleReview = id
            self?.updateReplyCard()
        }
        connectorActions.onAsk = { [sounds] in sounds.play(Sounds.Sound.asking) }
        connectorActions.onListenAgain = { [weak self] in self?.spokenReply.listenAgain() }
        model.onQuestionCard = { [weak self] _ in self?.updateReplyCard() }
        model.onListenAgain = { [weak self] in self?.spokenReply.listenAgain() }
        model.onStopListening = { [weak self] in self?.spokenReply.stopListening() }

        panel = ActivityOverlayController(
            model: model, meter: meter, forcePill: forcePill, forceReduceMotion: forceReduceMotion,
            actions: connectorActions)
        panel.menu = { [weak self] in self?.hiddenMenu() ?? NSMenu() }
        dictationBar = DictationBarController(model: dictation, meter: meter)
        followCapsule()

        // `OPENHOOT_CORE_PORT` only attaches. `OPENHOOT_PORT` is the core's own setting, which a core started
        // from here inherits, so both sides move to that port together.
        let attachOnlyPort = environment["OPENHOOT_CORE_PORT"].flatMap(Int.init)
        let defaultPort = Self.defaultPort
        corePort = attachOnlyPort ?? environment["OPENHOOT_PORT"].flatMap(Int.init) ?? defaultPort
        if attachOnlyPort == nil {
            coreProcess = CoreProcess(
                port: corePort, environment: environment, log: runtimeLog, appSessionID: appSessionID)
        }
        client = CoreClient(
            port: corePort, localToken: coreProcess?.localToken,
            resolvePort: { [weak self] in self?.resolvedCorePort })
        speechModels.onSelectionChanged = { [weak self] in
            self?.updateSpokenReplyConnection()
            self?.client.send(.dictationModelsChanged)
        }
        intentModels.onChange = { [weak self] in
            self?.client.send(.intentModelChanged)
        }
        intentModels.fetchCatalog = client.intentModels
        connectors.onBindings = { [weak self] in self?.coreProcess?.updateConnectors($0) }
        if let computerUse = connectors.computerUse {
            let id = computerUse.id
            computerUse.review = { [connectorActions] in
                await connectorActions.confirm($0, connector: id)
            }
            computerUse.dismiss = { [connectorActions] in connectorActions.dismiss(id) }
        }
        computerUsePresence.pointer = ComputerUsePointer()
        computerUsePresence.onActivity = { [weak self] activity in
            self?.model.setComputerUse(
                activity.map {
                    switch $0 {
                    case .looking(let app): .looking(app: app)
                    case .acting(let app): .acting(app: app)
                    case .waiting: .waiting
                    }
                })
        }
        recordActions.send = { [weak self] in self?.client.send($0) }
        connectFeedback()
        model.onOpenMainWindow = { [weak self] in self?.showMainWindow() }
        client.onMessage = { [weak self] message in self?.received(message) }
        client.onConnectionChange = { [weak self] connected in self?.connectionChanged(connected) }
        client.onUnreachable = { [weak self] in self?.coreUnreachable() }

        let launchAtLogin = LaunchAtLoginModel(
            (
                read: {
                    switch LoginItem.status {
                    case .on: .on
                    case .off: .off
                    case .requiresApproval: .requiresApproval
                    case .unavailable: .unavailable
                    }
                },
                write: { try LoginItem.set($0) }
            ))
        if Bundle.main.bundleURL.pathExtension == "app" {
            launchAtLogin.applyFirstLaunchDefault()
        }

        recordActions.deleteDictation = { [weak self] in self?.deleteDictation($0) }
        recordActions.chooseRetention = { [weak self] in self?.chooseRetention($0) }
        recordActions.applyRetention = { [weak self] in self?.applyRetention($0) }
        recordActions.openReport = { [weak self] in self?.openProblemReport() }
        mainWindow = MainWindowController(
            model: model, meter: meter, hotkey: hotkey, port: corePort,
            recordActions: recordActions, meetings: meetings, speechModels: speechModels, intentModels: intentModels,
            openHootInputTally: openHootInputTally, openHootInputHistory: openHootInputHistory,
            dictationRecordings: dictationRecordings,
            proofreadingDictionary: self.proofreadingDictionary,
            openHootInsights: openHootInsights,
            usageSharing: usageSharing, updates: appUpdates.updates, launchAtLogin: launchAtLogin,
            stopCapture: { [weak self] in
                // The recording may have ended between displaying Stop and receiving the click.
                guard let self, self.model.captureControl != .start else { return }
                self.toggleCapture()
            },
            openDebug: { [weak self] in self?.menuOpenDebugPage() },
            send: { [weak self] in self?.client.send($0) },
            resolvePort: { [weak self] in self?.resolvedCorePort })
        mainWindow.onboardingFlow.onListeningChanged = { [weak self] in self?.practiceListening($0) }
        appUpdates.start()
        installApplicationMenu()
        languageObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateCallDetection()
                if !AppPreferences.mayExtractVisibleBody() { self.cancelDictionaryLearning() }
                if self.astraCaptureID != nil,
                    !AppPreferences.proofreadingEnabled()
                        || (self.astraReview.usingParallelReview
                            && !AppPreferences.parallelProofreadingRequested())
                {
                    self.cancelAstraReview()
                } else if self.astraCaptureID != nil, !AppPreferences.mayReviewWithLuna() {
                    if self.astraReview.usingParallelReview {
                        self.cancelAstraReview()
                    } else {
                        self.astraReview.cancelLuna()
                    }
                }
                self.refreshReviewResidents()
                guard self.menuLanguage != AppPreferences.language() else { return }
                self.installApplicationMenu()
            }
        }
        // Waking from sleep is a checkpoint for waiting tasks: the person is likely back at this
        // Mac, so due questions can be put.
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(willSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(prepareInlineEditor(_:)), name: NSWorkspace.didActivateApplicationNotification,
            object: nil)
        prepareInlineEditor(nil)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.client.send(.systemWoke)
                self?.sleeping = false
                self?.updateCallDetection()
            }
        }
        hotkey.hasCapture = { [weak self] in self?.captureAudio != nil }
        hotkey.onPress = { [weak self] in self?.shortcutPressed($0, trigger: $1) }
        hotkey.onChange = { [weak self] in self?.captureShortcutChanged() }
        captureShortcutChanged()
        quitOnTerminationSignals()
        if coreProcess != nil { connectors.activate() }
        start()
    }

    /// OpenHoot has no account: the workspace, core connection and shortcut start with the App. Until
    /// onboarding is done the main window comes forward with it, like any App just opened; after,
    /// a launch opens onto the island alone.
    func start() {
        let onboarding = !AppPreferences.onboardingCompleted()
        speechModels.prepareForLaunch(onboarding: onboarding)
        // Decide the window's content before anything else can draw it.
        mainWindow.start(onboarding: onboarding) { [weak self] in
            if onboarding {
                self?.installApplicationMenu()
                _ = self?.openPendingMeeting()
            }
            // A pending question may listen for an answer only after shortcut practice is over.
            self?.updateIdleReplyInput()
            self?.updateCallDetection()
        }
        client.start()
        hotkey.start()
        captureShortcutChanged()
        updateSpokenReplyConnection()
        panel.show()
        if onboarding {
            mainWindow.show(forceFront: true)
        } else if !openPendingMeeting() {
            launching = true
            launchOnIsland()
        }
    }

    @objc private func prepareInlineEditor(_ notification: Notification?) {
        if AppPreferences.inlineDictationEnabled { InlineDictation.prepareFrontmostEditor() }
    }

    @objc private func willSleep(_ notification: Notification) {
        sleeping = true
        updateCallDetection()
    }

    private func updateCallDetection() {
        let enabled = !sleeping && !mainWindow.showsOnboarding && AppPreferences.detectCalls()
        guard enabled != (callDetection != nil) else { return }
        guard enabled else {
            callDetection?.cancel()
            callDetection = nil
            if sleeping { reminders.sleep() } else { reminders.disable() }
            return
        }
        // Re-enumerate on a utility executor so device changes and coreaudiod restarts
        // need no persistent per-process listeners. Discard in-flight results after disabling.
        callDetection = Task(priority: .utility) { [weak self, detector = CallDetector()] in
            while !Task.isCancelled, self != nil {
                let owners = await detector.activeApplications()
                guard !Task.isCancelled else { return }
                self?.reminders.sample(owners)
                do { try await Task.sleep(for: .milliseconds(1500), tolerance: .milliseconds(250)) } catch { return }
            }
        }
    }

    private func connectFeedback() {
        let rate: (TaskSnapshot, TaskFeedbackChoice) -> Void = { [weak self] task, choice in
            guard let self, let revision = task.revision else { return }
            self.client.send(.taskFeedback(id: task.id, revision: revision, choice))
        }
        model.onFeedback = rate
        resultWindows.onFeedback = rate
    }

    /// The island opens and shows the launch while the core starts. The main window waits until the
    /// user opens it, and focus goes back to the App the user was in.
    private func launchOnIsland() {
        model.beginLaunch()
        panel.show()
        if NSApp.isActive { returnFocus() } else { returnFocusOnActivation = true }
        launchDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.launchTimeout))
            guard !Task.isCancelled else { return }
            self?.launchTimedOut()
        }
    }

    /// The launch is over once capture can start: the local core connected.
    func finishLaunchIfReady() {
        guard launching, model.connected else { return }
        // A capture asked for during the launch has just started and says enough by itself.
        endLaunch(ready: !capturing && model.hint == nil)
    }

    func endLaunch(ready: Bool) {
        guard launching else { return }
        launching = false
        returnFocusOnActivation = false
        launchDeadline?.cancel()
        launchDeadline = nil
        model.finishLaunch(ready: ready)
    }

    /// Only a core that never connected keeps a launch this long, and `coreUnreachable` reports that.
    private func launchTimedOut() {
        guard launching else { return }
        endLaunch(ready: false)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard returnFocusOnActivation else { return }
        returnFocusOnActivation = false
        returnFocus()
    }

    /// AppKit hands focus to the App the user was in; the nonactivating island stays on screen.
    private func returnFocus() {
        guard NSApp.isActive,
            !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeKey })
        else { return }
        NSApp.hide(nil)
        NSApp.unhideWithoutActivation()
    }

    /// Starts the App's runtime log and records how the previous run ended.
    private func startRuntimeLog(appSessionID: String, environment: [String: String]) -> String? {
        let home = openHootHome
        // Without an earlier logs folder there is no record of how the previous run ended.
        let hasHistory = FileManager.default.fileExists(
            atPath: home.appendingPathComponent("logs").path)
        runtimeLog = RuntimeLog(
            home: home, process: .app, appSessionID: appSessionID, runID: nil,
            limitBytes: RuntimeLog.limitBytes(environment), devConsole: DesktopLaunch.devConsole)
        sentinel = SessionSentinel(home: home)
        let info = DesktopRuntime.info
        let previous = sentinel.begin(appSessionID: appSessionID, version: info?.build?.version)
        let previousExit = !hasHistory ? "unknown" : previous == nil ? "clean" : "unclean"
        var launch: [String: LogValue] = ["previous_exit": .token(previousExit)]
        if let environment = info?.environment.rawValue { launch["environment"] = .token(environment) }
        if let version = info?.build?.version { launch["version"] = .token(version) }
        if let number = info?.build?.buildNumber { launch["build"] = .token(number) }
        if let commit = info?.build?.commitSha { launch["commit"] = .token(commit) }
        runtimeLog.record(.appLaunched, launch)
        if let previous {
            var details: [String: LogValue] = [
                "last_state": .token(previous.state),
                "uptime_ms": .int(Int(max(0, previous.updatedAt - previous.startedAt))),
                "previous_session": .token(previous.appSessionID),
            ]
            if let version = previous.version { details["previous_version"] = .token(version) }
            runtimeLog.record(.appUncleanExitDetected, details)
        }
        return previous?.appSessionID
    }

    func refreshReviewResidents() {
        guard let previous = reviewResidentsEnabled else { return }
        let enabled =
            model.codexConnected && AppPreferences.parallelProofreadingRequested()
            && AppPreferences.mayReviewWithLuna()
        guard previous != enabled else { return }
        reviewResidentsEnabled = enabled
        WordReviewResidents.configure(enabled: enabled)
    }

    private func captureShortcutChanged() {
        model.captureShortcut = hotkey.problem(for: .openHootTask) == nil ? hotkey.openHootTaskGesture : nil
    }

    /// AppKit can enter a nested run loop to wait for the main actor to finish a draft.
    /// Let the dispatch handler return before beginning termination.
    nonisolated static func requestQuit() {
        RunLoop.main.perform {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
    }

    /// A terminal's termination signal must also stop the core that this app owns.
    private func quitOnTerminationSignals() {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { Self.requestQuit() }
            source.resume()
            terminationSignals.append(source)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !waitingForDraftCleanup else { return .terminateLater }
        let result = meetings.prepareToQuit { [self] saved in
            guard saved else { return sender.reply(toApplicationShouldTerminate: false) }
            if finishQuit(sender) == .terminateNow { sender.reply(toApplicationShouldTerminate: true) }
        }
        return result == .terminateNow ? finishQuit(sender) : result
    }

    /// Only discard a live draft after meeting saves can no longer cancel the quit.
    private func finishQuit(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if inlineDictation != nil { cancelDictation() }
        guard let pending = inlineCleanup.pending else {
            AppRelaunch.handleSettingsQuit()
            return .terminateNow
        }
        waitingForDraftCleanup = true
        Task {
            await pending.value
            AppRelaunch.handleSettingsQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        callDetection?.cancel()
        reminders.sleep()
        reviewResidentsEnabled = nil
        cancelAstraReview()
        cancelDictionaryLearning()
        WordReviewResidents.shutdown()
        onWillTerminate?()
        connectors.setAccount(nil)
        connectorActions.dismiss()
        if let languageObserver { NotificationCenter.default.removeObserver(languageObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        stopSystemDictationAudio(deliverTail: false)
        mainWindow.onboardingFlow.stopPractice()
        captureAudio?.stop()
        spokenReply.connected = false
        client.stop()
        // The core needs a few seconds to end a running capture and its executors. Waiting here, with the
        // island already gone, keeps "the app has quit" and "the port is free again" the same moment.
        panel.hide()
        mainWindow.hide()
        resultWindows.stop()
        coreProcess?.stop(waitingUpTo: 12)
        runtimeLog.record(
            .appStopped, ["uptime_ms": .int(Int(Date().timeIntervalSince(launchedAt) * 1000))])
        sentinel.end()
        runtimeLog.flush()
        DesktopLaunch.devConsole?.reportExit(.stopped)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The island always counts as a visible window, so a Dock click opens the main window regardless.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool)
        -> Bool
    {
        // A simultaneous duplicate can request activation before launch has built the first window.
        guard mainWindow != nil else { return false }
        showMainWindow()
        return false
    }

    /// Shared with the future island-to-window transition.
    /// Opening the window during a launch ends the launch on the island.
    @objc func showMainWindow() {
        endLaunch(ready: false)
        mainWindow.show()
    }
}
