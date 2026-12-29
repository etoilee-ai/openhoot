import AppKit
import OpenHootClient
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

package struct MainWindowView: View {
    package let model: ActivityOverlayModel
    @Bindable var state: MainWindowState
    package let details: CaptureDetailStore
    package let inputDevices: AudioInputDevices
    package let hotkey: HotkeyMonitor
    package let recordActions: RecordActions
    package let speechModels: TranscriptionModels
    package let intentModels: IntentModels
    package let agents: InstalledAgents
    package let meter: LevelMeter
    package let toggleCapture: () -> Void
    package let openDebug: () -> Void
    let onboarding: OnboardingFlow
    package let permissions: SystemPermissions
    package let send: (AppMessage) -> Void
    package let finishOnboarding: () -> Void
    /// Home's dictation numbers; the App passes the one it counts into.
    package var openHootInputTally = OpenHootInputTally()
    /// 语音记录's dictations; the App passes the one it keeps.
    package var openHootInputHistory = OpenHootInputHistory()
    /// "Launch OpenHoot at login"; the App passes the one that reaches macOS.
    package var launchAtLogin = LaunchAtLoginModel()
    @Environment(AppUpdates.self) private var updates: AppUpdates?
    @State private var connecting: SubscriptionConnect?
    @State private var choosingModels = false
    @State private var recordHovered = false
    /// The content panel's height, which caps the listening block.
    @State private var panelHeight: CGFloat = 700
    /// The live transcript's own height; the listening block grows with it up to `liveHeight`.
    @State private var liveContentHeight: CGFloat = 0
    @AppStorage(AppPreferences.languageKey) private var language = AppPreferences.systemLanguage()
    @AppStorage(AppPreferences.microphoneKey) private var microphoneUID = ""
    @ReduceMotion private var reduceMotion
    private var latestTranscript: Transcript? {
        model.transcript == details.excludedTranscript ? nil : model.transcript
    }
    /// The current capture's tasks, under the sentences that dispatched or changed them.
    private var liveTasks: RecordTasks {
        RecordTasks(meetingID: details.detail?.captureID, tasks: model.allTasks)
    }

    /// The microphone records, or is starting or stopping.
    private var recording: Bool { model.captureControl != .start }
    /// Home shows a capture until what was said in it is worked out.
    private var captureActive: Bool { recording || model.understandingCapture }
    /// The current capture has transcript text: the stage folds away and the conversation takes over.
    private var heard: Bool {
        guard captureActive else { return false }
        if let detail = details.detail, detail.hasTranscript { return true }
        return latestTranscript?.text.isEmpty == false
    }
    private var stageAnimation: Animation? {
        reduceMotion ? nil : .timingCurve(0.3, 0.7, 0.2, 1, duration: 0.75)
    }
    /// The old words are gone before the sphere crosses them; the new ones wait until it has passed.
    private var wordsTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.35).delay(0.3)),
            removal: .opacity.animation(.easeOut(duration: 0.18)))
    }
    /// The listening block's most height: about seven sentences in a standard window, less in a
    /// short one, so the records below stay reachable.
    private var liveHeight: CGFloat { min(Self.maxLiveHeight, max(260, (panelHeight - 40) * 0.7)) }
    /// The listening block's title row: the small sphere's slot and its padding.
    private static let listeningRowHeight: CGFloat = 82
    private static let maxLiveHeight: CGFloat = 460

    package var body: some View {
        Group {
            if state.onboarding {
                OnboardingView(
                    flow: onboarding, model: model, hotkey: hotkey, meter: meter, permissions: permissions,
                    speechModels: speechModels, agents: agents, send: send,
                    choose: chooseAgent,
                    finish: finishOnboarding)
            } else {
                mainLayout
            }
        }
        .font(.system(size: 14)).foregroundStyle(MainTheme.text)
        .background(MainTheme.side).tint(MainTheme.accent)
        .environment(\.colorScheme, .light).ignoresSafeArea()
        .environment(\.locale, language.locale).environment(\.replyMeter, meter)
        .id(language)
        // Home and onboarding show speech readiness even after the picker closes.
        .task(id: state.visible ? speechModels.selectionCheckID : nil) {
            if state.visible { await speechModels.checkSelection() }
        }
        .task(id: state.visible && model.connected && (state.selection == .home || state.selection == .tasks)) {
            guard state.visible && model.connected && (state.selection == .home || state.selection == .tasks) else {
                details.markStale()
                return
            }
            await details.poll()
        }
    }

    var mainLayout: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(MainTheme.line).frame(width: 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                if !(state.selection == .tasks && taskFocus != nil) {
                    header
                }
                // While 「完成设置」 shows, it takes the idle stage's place; put away, the stage
                // comes back (owner 2026-12-07). A capture always shows it.
                if state.selection == .home && (captureActive || idleStage) {
                    stage.transition(.opacity)
                }
                switch state.selection {
                case .home, .records:
                    HistoryScrollView(state: state) {
                        if state.selection == .home {
                            home
                        } else {
                            records
                        }
                    }
                case .tasks:
                    // A new focus starts at the top of its page.
                    let asking = askingTask
                    HistoryScrollView(state: state, question: asking?.questionReference) { tasks }.id(taskFocus)
                    if let asking {
                        TaskReplyField(task: asking, model: model)
                            .id(asking.questionReference)
                            .frame(maxWidth: 880)
                            .padding(.horizontal, MainTheme.pageInset).padding(.top, 8).padding(.bottom, 28)
                            .frame(maxWidth: .infinity)
                    }
                case .settings:
                    ScrollViewReader { proxy in
                        settings.onChange(of: state.revealUpdates, initial: true) {
                            if state.revealUpdates {
                                proxy.scrollTo("app-updates", anchor: .center)
                                state.revealUpdates = false
                            }
                        }
                    }
                }
            }
            .overlayPreferenceValue(CaptureParticleAnchors.self) { anchors in
                GeometryReader { proxy in
                    if state.selection == .home, let stage = anchors[.stage] {
                        CaptureParticles(
                            gathered: captureActive, compact: heard,
                            // The meter also follows the microphone of a spoken reply.
                            meter: model.understandingCapture ? nil : meter,
                            active: state.visible, stage: proxy[stage],
                            slot: anchors[.slot].map { proxy[$0] })
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                panelHeight = $0
            }
            .onChange(of: captureActive) { _, active in
                if active {
                    state.liveTranscriptOpen = false
                    liveContentHeight = 0
                }
            }
            // The next recording can start while the previous one is still being worked out.
            .onChange(of: details.captureStartedAt) { _, start in
                if start != nil {
                    state.liveTranscriptOpen = false
                    liveContentHeight = 0
                }
            }
            .background(MainTheme.panel)
        }
        .overlay {
            if state.visible, let dialog = recordActions.dialog {
                RecordDeletionView(recordActions: recordActions, dialog: dialog)
            } else if let connecting {
                subscriptionConnect(connecting)
            }
        }
        .animation(stageAnimation, value: captureActive)
        .animation(stageAnimation, value: idleStage)
    }

    private var idleStage: Bool {
        guard let setup = homeSetup else { return false }
        return !HomeOverview.showsCard(setup, state: state)
    }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch state.settingsPage {
                case .transcription:
                    TranscriptionModelSettings(models: speechModels)
                case .intentDetection:
                    IntentModelSettingsView(models: intentModels)
                case .taskExecution:
                    TaskModelSettingsView(overlay: model, fetchCatalog: intentModels.fetchCatalog, send: send)
                case .subscription:
                    SubscriptionSettingsView(
                        snapshot: model.currentExecutors, traces: agents.found,
                        inUse: subscriptionInUse, use: useSubscription,
                        connect: { connecting = .select($0) }
                    )
                    // Discover local installations here. Check the CLI only when connecting.
                    .onAppear { agents.refresh() }
                case .main:
                    MainSettingsView(
                        model: model, inputDevices: inputDevices, hotkey: hotkey,
                        speechModels: speechModels, intentModels: intentModels, openDebug: openDebug,
                        permissions: permissions,
                        launchAtLogin: launchAtLogin, openPage: { state.settingsPage = $0 })
                }
            }
            .frame(maxWidth: 880, alignment: .leading)
            .padding(.horizontal, MainTheme.pageInset).padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    // Keep the sidebar aligned with the navigation icons, without the Dock tile or Preview badge.
    private static let brandMark: NSImage =
        DesktopRuntime.brandMarkURL.flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Image(nsImage: Self.brandMark)
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(width: 28, height: 28).accessibilityHidden(true)
                Text("OpenHoot").font(.system(size: 16, weight: .bold))
            }.padding(.horizontal, 10).padding(.bottom, 16).padding(.top, 50)
            // In a short window the task list and the sections below it scroll; the list itself
            // keeps the height of one page.
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(MainSection.sidebar) { section in
                        navigation(section)
                        if section == .tasks && state.taskListOpen && hasTaskList {
                            TaskSidebarList(
                                model: model, state: state, focus: taskFocus)
                        }
                    }
                }
                .padding(.bottom, 20)
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            if let updates { AppUpdateCard(updates: updates) }
            navigation(.settings)
        }
        .padding(.horizontal, 12).padding(.bottom, 14).frame(width: 216)
    }

    private func navigation(_ section: MainSection) -> some View {
        // While the list shows under 任务, its rows say what runs and what asks.
        let listed = section == .tasks && state.taskListOpen && hasTaskList
        return Button {
            if section == .tasks { state.openTasks() } else { state.selection = section }
            // Settings opens on its main page, also from one of its own pages.
            if section == .settings { state.settingsPage = .main }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: section.symbol).font(
                    .system(size: 16)
                )
                .frame(width: 28)
                Text(section.title).font(
                    .system(size: 14, weight: state.selection == section ? .semibold : .regular))
                Spacer()
                if section == .settings, updates?.readyVersion != nil {
                    Circle().fill(MainTheme.accent).frame(width: 7, height: 7)
                        .accessibilityLabel(L10n.text("新版本已准备好", "A new version is ready"))
                }
                let running = model.tasks.filter { $0.status == .running }.count
                if section == .tasks && !listed && running > 0 {
                    Text("\(running)").font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20)
                        .background(MainTheme.runningSoft, in: Capsule()).foregroundStyle(
                            MainTheme.running
                        )
                        .accessibilityLabel(L10n.text("\(running) 个进行中", "\(running) running"))
                }
                // Questions wait for the person; tasks that continue on their own are not counted.
                let asking = model.tasks.filter { $0.status == .asking }.count
                if section == .tasks && !listed && asking > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "questionmark").font(.system(size: 9, weight: .bold))
                        Text("\(asking)").font(.system(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20)
                    .background(MainTheme.accentSoft, in: Capsule())
                    .foregroundStyle(MainTheme.accent)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        L10n.text("\(asking) 个等你回复", "\(asking) need your reply"))
                }
                if section == .tasks && hasTaskList {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(MainTheme.muted)
                        .rotationEffect(.degrees(state.taskListOpen ? 90 : 0))
                        .animation(
                            reduceMotion ? nil : .easeOut(duration: 0.15), value: state.taskListOpen
                        )
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10).frame(height: 38).contentShape(Rectangle())
        }
        .buttonStyle(MainNavigationStyle(selected: state.selection == section))
        .accessibilityValue(state.selection == section ? L10n.text("已选中", "Selected") : "")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            if state.selection == .home {
                // Nothing sits above the stage: once words arrive, its own title row holds the
                // small sphere, the time and Stop.
                if let action = model.problemAction {
                    Button(action.label, action: action.run).buttonStyle(MainButtonStyle())
                }
            } else if state.selection == .settings && state.settingsPage != .main {
                SettingsBreadcrumb(title: state.settingsPage.title) { state.settingsPage = .main }
            } else {
                Text(state.selection.title).font(.system(size: 18, weight: .bold))
            }
        }
        .frame(maxWidth: 880, alignment: .leading)
        .padding(.horizontal, MainTheme.pageInset).padding(.top, state.selection == .home ? 24 : 32)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    /// The listening block's title row: the small sphere settles into the round slot.
    private var listening: some View {
        HStack(spacing: 14) {
            Circle().fill(MainTheme.stage).overlay(Circle().strokeBorder(MainTheme.line))
                .frame(width: 56, height: 56)
                .anchorPreference(key: CaptureParticleAnchors.self, value: .bounds) {
                    [.slot: $0]
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    Text(listeningLabel).font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(MainTheme.text)
                    elapsed.font(.system(size: 14))
                }
                if let captureSource {
                    Text(captureSource).font(.system(size: 13)).foregroundStyle(MainTheme.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            // Viewing the whole transcript folds the block to this row, so the words say where the
            // transcript goes rather than what the block does.
            Button(
                state.liveTranscriptOpen
                    ? L10n.text("回到实时", "Back to live")
                    : L10n.text("查看全文", "View full transcript")
            ) { state.liveTranscriptOpen.toggle() }
            .buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
            captureButton.hidden()
        }
    }

    /// The capture stage: the particle field while idle, the large sphere while listening. Once
    /// words arrive it becomes the listening block in the same place, at a fixed height: the
    /// small sphere in its title row and the transcript under it, newest at the bottom.
    private var stage: some View {
        ZStack {
            MainTheme.stage.overlay { CaptureParticles.stageGlow.opacity(heard ? 0 : 1) }
            if heard {
                VStack(spacing: 0) {
                    listening.padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 16)
                        .frame(height: Self.listeningRowHeight)
                    if !state.liveTranscriptOpen {
                        LiveTranscript(
                            sentences: details.detail?.sentences.count ?? 0,
                            veil: min(140, (liveHeight - Self.listeningRowHeight) * 0.4),
                            maximumContentHeight: Self.maxLiveHeight - Self.listeningRowHeight,
                            contentHeight: $liveContentHeight
                        ) { transcript }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(wordsTransition)
            } else {
                stageWords.transition(wordsTransition)
            }
        }
        // One button over both forms, so it stays still while the words around it change.
        // Start runs Voice Assistant, so it waits for a subscription; Stop always stays.
        .overlay(alignment: .topTrailing) {
            if recording || assistantAvailable {
                captureButton.padding(.top, 16).padding(.trailing, 22)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: stageHeight)
        // Added to the slot its title row reports, which a plain anchor preference would replace.
        .transformAnchorPreference(key: CaptureParticleAnchors.self, value: .bounds) {
            $0[.stage] = $1
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14).strokeBorder(MainTheme.line).opacity(heard ? 1 : 0)
        )
        .overlay(alignment: .bottomTrailing) {
            if heard && !state.liveTranscriptOpen { copyTranscript.padding(14) }
        }
        .onHover { recordHovered = $0 }
        .frame(maxWidth: 880)
        .padding(.horizontal, MainTheme.pageInset).padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .animation(stageAnimation, value: heard)
        .animation(stageAnimation, value: state.liveTranscriptOpen)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: liveContentHeight)
    }

    /// The stage before any words; lower in a short window, so both shortcuts below stay in view.
    private var idleStageHeight: CGFloat { panelHeight > 0 && panelHeight < 640 ? 240 : 330 }

    /// Idle or before any words, the stage; then the listening block, never lower than the stage so
    /// nothing below it moves when the first words arrive, and as tall as its transcript until it
    /// reaches `liveHeight`, where the transcript scrolls inside it.
    private var stageHeight: CGFloat {
        guard heard else { return idleStageHeight }
        if state.liveTranscriptOpen { return Self.listeningRowHeight }
        return max(idleStageHeight, min(liveHeight, Self.listeningRowHeight + liveContentHeight))
    }

    /// The stage before any words: whether it is ready or listening, and Start or Stop.
    private var stageWords: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Idle, the stage says one thing: it is ready. Start shows the shortcut on hover.
            HStack(spacing: 6) {
                // Listening, the title below says so; only the time stands here.
                if captureActive {
                    elapsed
                } else {
                    stageNotice
                }
                Spacer(minLength: 0)
                captureButton.hidden()
            }
            .font(.system(size: 13)).foregroundStyle(MainTheme.muted)
            Spacer(minLength: 0)
            Text(captureActive ? listeningLabel : L10n.text("随时可以开始", "Ready when you are"))
                .font(.system(size: 20, weight: .semibold)).tracking(-0.3).foregroundStyle(MainTheme.text)
            if captureActive {
                Text(
                    captureSource
                        ?? L10n.text(
                            "有人说话后，转写会立刻出现。", "The transcript appears as soon as someone speaks.")
                )
                .font(.system(size: 13)).foregroundStyle(MainTheme.muted)
            } else if !assistantAvailable {
                Text(HomeSetup.dictationHint).font(.system(size: 13)).foregroundStyle(MainTheme.muted)
            }
        }
        .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 18)
    }

    private var assistantAvailable: Bool { homeSetup?.assistantNeeds == nil }

    private var captureButton: some View {
        CaptureButton(
            active: recording,
            unavailable: !model.connected || model.captureControl == .stopping,
            shortcut: model.captureShortcut?.text, action: toggleCapture)
    }

    @ViewBuilder private var elapsed: some View {
        if model.connected, let start = details.captureStartedAt {
            if let end = details.captureEndedAt {
                Text(duration(end.timeIntervalSince(start))).monospacedDigit()
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(duration(context.date.timeIntervalSince(start))).monospacedDigit()
                }
            }
        }
    }

    /// The microphone in use, or that nothing is recorded any more.
    private var captureSource: String? {
        if model.understandingCapture { return L10n.text("录音已结束", "Recording ended") }
        return try? inputDevices.snapshot.selectedDevice(uid: microphoneUID).name
    }

    private var listeningLabel: String {
        if model.understandingCapture {
            return model.dictating
                ? L10n.text("正在整理文字", "Finishing")
                : L10n.text("正在理解你说的话", "Thinking")
        }
        if model.captureControl == .stopping { return L10n.text("正在停止", "Stopping") }
        return model.core.capture == .on ? L10n.text("正在听", "Listening") : L10n.text("正在开始", "Starting")
    }

    /// What stops a capture from starting, said on the stage only while it is true.
    @ViewBuilder private var stageNotice: some View {
        if !model.connected {
            Text(L10n.text("连接中…", "Connecting…"))
        } else if model.captureShortcut == nil && assistantAvailable {
            Text(model.startHint).foregroundStyle(MainTheme.danger)
        }
    }

    /// Home (owner 2026-12-02): the stage above, the capture under way, then the numbers and the
    /// shortcut.
    @ViewBuilder private var home: some View {
        if captureActive && heard && (state.liveTranscriptOpen || !liveTasks.unplaced.isEmpty) {
            // What is being said lives in the listening block above; opened, it reads as the page.
            // In the block, Copy sits in the block's own corner, and without tasks nothing stands here,
            // so the numbers below keep their place when the first words arrive.
            VStack(alignment: .leading, spacing: 12) {
                if state.liveTranscriptOpen {
                    transcript
                    HStack {
                        Spacer()
                        copyTranscript
                    }
                }
                linkedTasks
            }
            .padding(.top, 6)
            .onHover { recordHovered = $0 }
            .id("current-transcript")
            .transition(.opacity)
        }
        HomeOverview(
            hotkey: hotkey, tally: openHootInputTally, openHootTasks: OpenHootHistory.entries(model.allTasks).count,
            setup: homeSetup, state: state, act: setupAction
        )
        .modifier(PermissionRefresh(permissions: permissions, kinds: PermissionsSection.all))
        .sheet(isPresented: $choosingModels) {
            OnboardingModelPicker(models: speechModels)
        }
    }

    private var homeSetup: HomeSetup? {
        guard permissions.known else { return nil }
        return HomeSetup(
            model: speechModels.setupStatus, taskModelReady: speechModels.captureNotice(forDictation: false) == nil,
            missing: PermissionKind.requiredForDictation.filter { permissions.status($0) != .granted }.map(\.title),
            screenRecordingMissing: permissions.status(.screenRecording) != .granted,
            reopen: permissions.awaitingReopen.contains(.screenRecording),
            snapshot: model.currentExecutors, intent: intentModels.agent)
    }

    private func setupAction(_ action: HomeSetup.Action) {
        switch action {
        case .startModel: speechModels.startSetup()
        case .chooseModel: choosingModels = true
        case .allowPermissions:
            guard !permissions.statuses.values.contains(.asking),
                let kind = PermissionsSection.all.first(where: {
                    permissions.status($0) != .granted && !permissions.awaitingReopen.contains($0)
                })
            else { return }
            if permissions.status(kind) == .waiting {
                permissions.openSettings(kind)
                return
            }
            Task { await permissions.request(kind, surface: "home") }
        case .reopen: permissions.reopen()
        case .connect:
            agents.refresh()
            if AgentSetup.needsCheck(model.currentExecutors) { send(.executorsCheck(nil)) }
            connecting = .choosing
        case .signIn(let id): connecting = .signIn(id)
        }
    }

    /// Choosing a subscription sets both roles. Their model settings can then be changed independently.
    private func chooseAgent(_ id: ExecutorsSnapshot.ID) {
        send(.executorPrefer(id))
        intentModels.select(id)
    }

    /// 「改用」: spoken tasks use it from now on, and one not checked since the core started is
    /// checked, as switching an agent on always did.
    private func useSubscription(_ id: ExecutorsSnapshot.ID) {
        guard let executor = model.currentExecutors?.executors.first(where: { $0.id == id }),
            executor.state == .ready || (executor.state == .unchecked && executor.saved)
        else { return }
        chooseAgent(id)
        if executor.state == .unchecked {
            send(.executorsCheck(id))
        }
    }

    /// The subscription spoken tasks use, as Home's 「完成设置」 counts it.
    private var subscriptionInUse: ExecutorsSnapshot.ID? {
        intentModels.agent ?? model.currentExecutors?.preferred
    }

    @ViewBuilder private func subscriptionConnect(_ step: SubscriptionConnect) -> some View {
        switch step {
        case .choosing:
            SubscriptionSheet(
                rows: AgentSubscription.all(model.currentExecutors, traces: agents.found),
                cancel: { connecting = nil },
                connect: { id in
                    if model.readySubscription(id) != nil {
                        chooseAgent(id)
                        connecting = nil
                    } else {
                        connecting = .select(id)
                    }
                })
        case .select(let id), .signIn(let id):
            // A failed or cancelled connection leaves the previous choice intact.
            AgentConnectDialog(
                id: id, model: model, send: send,
                close: { connecting = nil }, later: { connecting = nil },
                connected: { _ in
                    guard connecting == step else { return }
                    if let selected = step.selectionOnSuccess {
                        chooseAgent(selected)
                    }
                    connecting = nil
                }
            )
            .id(id)
            .id(model.executorSessionID)
        }
    }

    @ViewBuilder private var records: some View {
        let entries = OpenHootHistory.entries(model.allTasks, inputs: openHootInputHistory.items)
        if entries.isEmpty {
            MainEmptyState(
                title: L10n.text("还没有语音记录", "Nothing here yet"), symbol: "waveform",
                text: (model.captureShortcut.map {
                    L10n.text("\($0.text)，", "\($0.text) and ")
                } ?? L10n.text("在首页点开始，", "Use Start on Home and "))
                    + L10n.text(
                        "告诉语音助手你想做什么。", "tell Voice Assistant what you need.")
            ) { EmptyView() }
        }
        OpenHootHistoryList(
            entries: entries,
            openTask: {
                model.onTaskDetailOpened?("main_window")
                state.revealTask($0)
            })
    }

    private var copyTranscript: some View {
        CopyTextButton(
            text: { transcriptText }, isEmpty: details.detail?.hasTranscript != true && latestTranscript == nil,
            title: L10n.text("复制转写", "Copy transcript"),
            compact: true,
            visible: recordHovered)
    }

    @ViewBuilder private var linkedTasks: some View {
        let linked = liveTasks.unplaced
        if !linked.isEmpty {
            Divider()
            Text(
                L10n.text(
                    "未对应到句子的任务 · \(linked.count)",
                    "Tasks without a matching sentence · \(linked.count)")
            )
            .font(.caption).foregroundStyle(.secondary)
            ForEach(linked) { task in
                MainTaskCard(
                    task: task, model: model, state: state, details: details,
                    embedded: true, recordActions: recordActions, placement: "live", sourceLink: true)
            }
        }
    }

    private var transcriptText: String {
        if let detail = details.detail, detail.hasTranscript { return detail.text }
        guard let latest = latestTranscript else { return "" }
        return CaptureDetail.Sentence(speaker: latest.speaker, text: latest.text).labeledText
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let seconds = max(0, Int(seconds))
        return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
    }

    @ViewBuilder private var transcript: some View {
        if let detail = details.detail, detail.hasTranscript {
            if details.stale {
                MainNotice(
                    text: L10n.text(
                        "完整转写暂未更新，以下为上次收到的内容。",
                        "The full transcript has not updated. Showing the last received content."),
                    symbol: "clock")
            }
            let colors = speakerColors(detail)
            let includesSystemSpeech = detail.includesSystemSpeech
            let placed = liveTasks
            ForEach(detail.sentences.indices, id: \.self) { index in
                let sentence = detail.sentences[index]
                sentenceView(
                    sentence, id: "confirmed:\(index)",
                    source: detail.captureID.flatMap { id in
                        sentence.n.map { SentenceRef(meetingID: id, n: $0) }
                    }, rows: placed.rows(at: sentence.n), provisional: false,
                    color: speakerColor(sentence.speaker, in: colors), includesSystemSpeech: includesSystemSpeech)
            }
            ForEach(detail.tail.indices, id: \.self) { index in
                let sentence = detail.tail[index]
                sentenceView(
                    sentence, id: "provisional:\(index)", source: nil, rows: [], provisional: true,
                    color: speakerColor(sentence.speaker, in: colors), includesSystemSpeech: includesSystemSpeech)
            }
            // Words still provisional at dispatch: shown here until their sentence is confirmed.
            let pending = placed.rows(after: detail.sentences.compactMap(\.n).max() ?? 0)
            ForEach(pending) { row in taskRow(row, placement: "live:pending") }
        } else if let latest = latestTranscript, !latest.text.isEmpty {
            Text(L10n.text("最近收到的一条转写", "Latest received transcript")).font(.caption)
                .foregroundStyle(
                    .secondary)
            sentenceView(
                .init(speaker: latest.speaker, text: latest.text), id: "latest", source: nil,
                rows: [], provisional: !latest.final, color: speakerColor(latest.speaker, in: nil))
            Text(Date(timeIntervalSince1970: latest.at / 1000), style: .time).font(.caption)
                .foregroundStyle(.tertiary)
        } else {
            Text(L10n.text("正在听，收到语音转写后会显示在这里。", "Listening. Transcribed speech will appear here."))
                .foregroundStyle(.secondary)
        }
        if details.unavailable {
            MainNotice(
                text: L10n.text("完整转写暂不可用，正在重试。", "Full transcript unavailable. Retrying."),
                symbol: "text.bubble")
        }
    }

    private func taskRow(_ row: RecordTasks.Row, placement: String) -> some View {
        MainTaskCard(
            task: row.task, model: model, state: state, details: details, embedded: true,
            recordActions: recordActions, amended: row.amended, placement: placement, sourceLink: false)
    }

    private func sentenceView(
        _ sentence: CaptureDetail.Sentence, id: String, source: SentenceRef?,
        rows: [RecordTasks.Row], provisional: Bool, color: Color, includesSystemSpeech: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // Words still being revised are told by their lighter text, not by a label.
            if let label = sentence.speakerLabel(includesSystemSpeech: includesSystemSpeech) {
                Text(label).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(color)
            }
            Text(sentence.text).font(.system(size: 15)).lineSpacing(7).textSelection(.enabled)
                .foregroundStyle(provisional ? .secondary : .primary)
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(rows) { row in
                        taskRow(row, placement: source.map { "live:\($0.n)" } ?? "live")
                    }
                }.padding(.top, 6)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            source != nil && state.highlightedSource == source ? MainTheme.accentSoft : .clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        // A numbered sentence is a scroll target for "view in record".
        .id(source.map(AnyHashable.init) ?? AnyHashable(id))
    }

    /// A speaker keeps the colour of their first appearance in this record. Built once per
    /// transcript update; speakers beyond the palette are left out and read as muted.
    private func speakerColors(_ detail: CaptureDetail) -> [String: Color] {
        var colors: [String: Color] = [:]
        var seen = 0
        for sentences in [detail.sentences, detail.tail] {
            for sentence in sentences {
                guard let id = sentence.speaker, !id.isEmpty, colors[id] == nil else { continue }
                if seen >= MainTheme.speakers.count { return colors }
                colors[id] = MainTheme.speakers[seen]
                seen += 1
            }
        }
        return colors
    }

    /// Without a full transcript yet, the only speaker heard takes the first colour.
    private func speakerColor(_ speaker: String?, in colors: [String: Color]?) -> Color {
        guard let speaker, !speaker.isEmpty else { return MainTheme.muted }
        guard let colors, !colors.isEmpty else { return MainTheme.speakers.first ?? MainTheme.muted }
        return colors[speaker] ?? MainTheme.muted
    }

    private var hasTaskList: Bool {
        !TaskList.listed(model.allTasks).isEmpty
    }

    /// What the tasks page shows: the task last opened while it is still there, otherwise the one
    /// that most needs the person.
    private var taskFocus: TaskFocus? {
        TaskList.focus(
            state.taskFocus, tasks: model.allTasks)
    }

    /// The task on the page while it waits for an answer this Mac can give.
    private var askingTask: TaskSnapshot? {
        guard case .task(let id)? = taskFocus,
            let task = model.allTasks.first(where: { $0.id == id }),
            MainTaskCard.asks(task), task.ask != nil, ActivityOverlayModel.canReply(task)
        else { return nil }
        return task
    }

    /// Display the focused task or the empty state.
    @ViewBuilder private var tasks: some View {
        let focus = taskFocus
        Group {
            switch focus {
            case .task(let id)?:
                if let task = model.allTasks.first(where: { $0.id == id }) {
                    MainTaskCard(
                        task: task, model: model, state: state, details: details, embedded: false,
                        recordActions: recordActions, page: true)
                }
            case nil:
                MainEmptyState(
                    title: L10n.text("还没有任务", "No tasks yet"), symbol: "checkmark.circle",
                    text: L10n.text(
                        "告诉语音助手你想做什么。任务进展和结果会显示在这里。",
                        "Tell Voice Assistant what you’d like done. Task progress and results will appear here."
                    )
                ) {
                    Button(L10n.text("去首页", "Go to Home")) { state.selection = .home }
                        .buttonStyle(MainButtonStyle())
                }
            }
        }
        .task(id: focus) {
            // The page keeps what it opened, and the list shows it.
            if state.taskFocus != focus { state.taskFocus = focus }
        }
    }
}

package struct MainNotice: View {
    package let text: String
    package let symbol: String
    package var body: some View {
        Label(text, systemImage: symbol).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

package struct MainEmptyState<Action: View>: View {
    package let title: String
    package let symbol: String
    package let text: String
    @ViewBuilder let action: () -> Action
    package var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(.secondary)
                .frame(width: 52, height: 52).background(MainTheme.soft, in: Circle())
            Text(title).font(.system(size: 16, weight: .bold)).padding(.top, 6)
            Text(text).font(.system(size: 13.5)).foregroundStyle(MainTheme.muted).lineSpacing(6)
                .frame(
                    maxWidth: 420)
            action().padding(.top, 4)
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 48).padding(
            .bottom, 32)
    }
}

/// The interface language, reachable before Settings is: through onboarding.
struct LanguageMenu: View {
    static let height: CGFloat = 30
    @AppStorage(AppPreferences.languageKey) private var language = AppPreferences.systemLanguage()

    var body: some View {
        Menu {
            ForEach(AppLanguage.allCases) { option in
                Button {
                    language = option
                } label: {
                    if option == language {
                        Label(option.name, systemImage: "checkmark")
                    } else {
                        Text(option.name)
                    }
                }
            }
        } label: {
            Label(language.name, systemImage: "globe").font(.system(size: 12.5))
                .foregroundStyle(MainTheme.muted)
        }
        // The window tints controls with the accent; this one stays as quiet as the step labels.
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(MainTheme.muted)
        .padding(.horizontal, 10).frame(height: Self.height)
        .contentShape(Rectangle())
        .accessibilityLabel(L10n.text("界面语言", "Interface language"))
    }
}

/// The transcript of the capture under way, inside the listening block. The first words start under
/// the title row, and the newest stay in view as more arrive; the oldest lines above fade under a
/// veil of the block's own colour. Reading back up stops the following, and new sentences are counted on a
/// button that returns to the newest.
private struct LiveTranscript<Content: View>: View {
    /// Confirmed sentences so far, to count the ones that arrive while reading back.
    let sentences: Int
    /// The height of the veil over the oldest lines.
    let veil: CGFloat
    /// Maximum space the block can give the transcript beneath the listening row.
    let maximumContentHeight: CGFloat
    /// Measured transcript height, capped at `maximumContentHeight`.
    @Binding var contentHeight: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var following = true
    /// Sentences when following stopped.
    @State private var seen = 0
    @State private var above = false
    @State private var reading = false
    @ReduceMotion private var reduceMotion

    private struct Edges: Equatable {
        var above: Bool
        var atBottom: Bool
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    content()
                    Color.clear.frame(height: 15).id(Self.newest)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
            }
            .scrollIndicators(.never)
            // Short, it starts under the title row; opened, it starts at the newest line.
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            // Only the reader moves it away from the bottom; following new lines does not count.
            .onScrollPhaseChange { _, phase in
                reading = phase == .interacting || phase == .tracking || phase == .decelerating
            }
            .onScrollGeometryChange(for: Edges.self) { geometry in
                Edges(
                    above: geometry.visibleRect.minY > 2,
                    atBottom: geometry.visibleRect.maxY >= geometry.contentSize.height - 6)
            } action: { _, edges in
                above = edges.above
                if edges.atBottom {
                    following = true
                } else if reading, following {
                    following = false
                    seen = sentences
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentSize.height
            } action: {
                _, height in
                contentHeight = min(height, maximumContentHeight)
                // After this layout pass: a scroll asked for during it is dropped.
                if following { Task { @MainActor in showNewest(proxy) } }
            }
            .overlay(alignment: .top) {
                // Light enough that the oldest line still reads faintly under it.
                LinearGradient(
                    stops: [
                        .init(color: MainTheme.stage.opacity(0.72), location: 0),
                        .init(color: MainTheme.stage.opacity(0.42), location: 0.4),
                        .init(color: MainTheme.stage.opacity(0), location: 1),
                    ], startPoint: .top, endPoint: .bottom
                )
                .frame(height: veil).opacity(above ? 1 : 0).allowsHitTesting(false)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: above)
            }
            .overlay(alignment: .bottom) {
                if !following {
                    ZStack(alignment: .bottom) {
                        LinearGradient(
                            colors: [MainTheme.stage.opacity(0), MainTheme.stage],
                            startPoint: .top, endPoint: .bottom
                        )
                        .frame(height: 56).allowsHitTesting(false)
                        Button {
                            showNewest(proxy)
                        } label: {
                            Label(newestTitle, systemImage: "arrow.down").font(.system(size: 12.5))
                                .padding(.horizontal, 14).frame(height: 30)
                                .background(MainTheme.side, in: Capsule())
                                .overlay(Capsule().strokeBorder(MainTheme.strongLine))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain).padding(.bottom, 12)
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: following)
        }
    }

    private static var newest: String { "live-transcript-newest" }

    private var newestTitle: String {
        let unseen = max(0, sentences - seen)
        return unseen > 0
            ? L10n.text("\(unseen) 句新内容", "\(unseen) new") : L10n.text("回到最新", "Jump to latest")
    }

    private func showNewest(_ proxy: ScrollViewProxy) {
        following = true
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
            proxy.scrollTo(Self.newest, anchor: .bottom)
        }
    }
}

/// Start or Stop. The shortcut that does the same from any app shows beside the label while the
/// pointer rests on the button, and not otherwise: someone who presses the key never needs it.
private struct CaptureButton: View {
    let active: Bool
    let unavailable: Bool
    let shortcut: String?
    let action: () -> Void
    @State private var hovering = false
    /// Start takes Stop's place, so a second press of Stop must not begin a recording.
    @State private var stoppedAt: Date?
    @ReduceMotion private var reduceMotion

    var body: some View {
        Button {
            if !active, let stoppedAt, Date().timeIntervalSince(stoppedAt) < 0.8 { return }
            action()
        } label: {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: active ? 3 : 4.5)
                    .fill(active ? MainTheme.stop : MainTheme.brandBright)
                    .frame(width: 9, height: 9)
                Text(active ? L10n.text("停止", "Stop") : L10n.text("开始", "Start"))
                if hovering, !unavailable, let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(MainTheme.muted).lineLimit(1).fixedSize()
                        .padding(.horizontal, 7).frame(height: 22)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6).strokeBorder(MainTheme.strongLine)
                        )
                        .padding(.leading, 2).padding(.trailing, -6)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(CapturePillStyle()).focusEffectDisabled().disabled(unavailable)
        .opacity(unavailable ? 0.5 : 1)
        .onHover { hovering = $0 }
        .onChange(of: active) { _, active in stoppedAt = active ? nil : Date() }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hovering)
        // The shortcut is still announced to people who cannot hover.
        .accessibilityHint(shortcut.map { L10n.text("快捷键：\($0)", "Shortcut: \($0)") } ?? "")
    }
}

extension View {
    package func mainCard(tinted: Bool = false) -> some View {
        background(
            tinted ? MainTheme.soft : MainTheme.panel,
            in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MainTheme.line))
    }
}
/// Connecting an AI subscription from Home or Settings, one step at a time.
enum SubscriptionConnect: Equatable {
    /// The subscription list.
    case choosing
    /// An explicit subscription choice sets both roles after the connection succeeds.
    case select(ExecutorsSnapshot.ID)
    /// Home can ask to renew just one of two independently configured agents.
    case signIn(ExecutorsSnapshot.ID)

    var selectionOnSuccess: ExecutorsSnapshot.ID? {
        guard case .select(let id) = self else { return nil }
        return id
    }
}
