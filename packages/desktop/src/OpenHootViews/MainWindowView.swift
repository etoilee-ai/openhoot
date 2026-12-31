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
    let meetings: MeetingWindows
    package let speechModels: TranscriptionModels
    package let intentModels: IntentModels
    package let agents: InstalledAgents
    package let meter: LevelMeter
    package let stopCapture: () -> Void
    package let openDebug: () -> Void
    let onboarding: OnboardingFlow
    package let permissions: SystemPermissions
    package let send: (AppMessage) -> Void
    package let finishOnboarding: () -> Void
    /// Home's dictation numbers; the App passes the one it counts into.
    package var openHootInputTally = OpenHootInputTally()
    /// 语音记录's dictations; the App passes the one it keeps.
    package var openHootInputHistory = OpenHootInputHistory()
    /// The recordings of those dictations; without them nothing plays.
    var dictationRecordings: DictationRecordings?
    let dictionaryModel: DictionaryModel
    /// Insights' counts; the App passes the one it keeps.
    package var openHootInsights = OpenHootInsights()
    /// "Launch OpenHoot at login"; the App passes the one that reaches macOS.
    package var launchAtLogin = LaunchAtLoginModel()
    @Environment(AppUpdates.self) private var updates: AppUpdates?
    @State private var connecting: SubscriptionConnect?
    @State private var choosingModels = false
    @State private var insightsUsage = DictionaryUsage()
    @State private var updateOpen = true
    /// The window's content, which sets the margins and the stage's height.
    @State private var panel = CGSize(width: 1040, height: 720)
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
    /// The current capture has transcript text: its newest lines show under the bars.
    private var heard: Bool {
        guard captureActive else { return false }
        if let detail = details.detail, detail.hasTranscript { return true }
        return latestTranscript?.text.isEmpty == false
    }
    private var stageAnimation: Animation? {
        reduceMotion ? nil : .timingCurve(0.3, 0.7, 0.2, 1, duration: 0.75)
    }
    /// The old page is gone before the new one shows.
    private var wordsTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.35).delay(0.3)),
            removal: .opacity.animation(.easeOut(duration: 0.18)))
    }
    private var side: CGFloat { MainTheme.side(in: panel.width) }
    private var narrow: Bool { panel.width < 960 }
    private var tight: Bool { panel.height < 640 }
    /// The whole transcript takes the page over from the stage and the shortcuts, only when asked to.
    private var transcribing: Bool { heard && state.liveTranscriptOpen }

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
        .background(state.onboarding ? MainTheme.side : MainTheme.panel).tint(MainTheme.accent)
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
        VStack(alignment: .leading, spacing: 0) {
            MainNavigationBar(
                model: model, state: state, updates: updates, narrow: narrow, updateOpen: $updateOpen,
                stopCapture: stopCapture
            )
            .padding(.horizontal, side)
            if state.selection != .meetings { header.padding(.horizontal, side) }
            switch state.selection {
            case .home: home
            case .insights: insights.padding(.top, MainTheme.sectionGap)
            case .records: VStack(spacing: 0) { records }.padding(.top, MainTheme.sectionGap)
            case .tasks: tasks.padding(.top, MainTheme.sectionGap)
            case .dictionary:
                DictionaryView(model: dictionaryModel, visible: state.visible, history: openHootInputHistory)
                    .padding(.horizontal, side)
            case .meetings: MeetingHub(windows: meetings)
            case .settings:
                ScrollViewReader { proxy in
                    settings.task(id: state.revealSettings) {
                        guard let page = state.revealSettings else { return }
                        // Let an unfolded row lay out before scrolling to it.
                        if state.openSettings.contains(page) {
                            try? await Task.sleep(for: .milliseconds(50))
                        }
                        guard !Task.isCancelled, state.revealSettings == page else { return }
                        proxy.scrollTo(page, anchor: page == .updates ? .center : .top)
                        state.revealSettings = nil
                    }
                }
                .padding(.top, MainTheme.sectionGap)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Home and Settings already refresh their permission controls on activation.
            if state.selection != .home && state.selection != .settings {
                permissions.refresh(checkForReopen: false)
            }
        }
        .overlayPreferenceValue(CaptureParticleStage.self) { anchor in
            GeometryReader { proxy in
                if state.selection == .home, let anchor {
                    let stage = proxy[anchor]
                    CaptureParticles(
                        // With words under them the bars rest as a row of dots instead of flying off.
                        gathered: recording && !model.understandingCapture || heard, row: heard,
                        thinking: model.understandingCapture,
                        // The meter also follows the microphone of a spoken reply.
                        meter: model.understandingCapture ? nil : meter,
                        active: state.visible, stage: stage, wave: stageLayout.wave(in: stage, side: side)
                    )
                    .transition(.opacity)
                }
            }
        }
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            panel = $0
        }
        .onChange(of: captureActive) { _, active in
            if active { state.liveTranscriptOpen = false }
        }
        // The next recording can start while the previous one is still being worked out.
        .onChange(of: details.captureStartedAt) { _, start in
            if start != nil { state.liveTranscriptOpen = false }
        }
        .overlay(alignment: .topTrailing) {
            if updateOpen, let updates {
                AppUpdateCard(updates: updates)
                    .padding(.top, MainNavigationBar.height + 4).padding(.trailing, side)
            }
        }
        .onChange(of: updates?.readyVersion) { updateOpen = true }
        .background(MainTheme.panel)
        .overlay {
            if state.visible, let dialog = recordActions.dialog {
                RecordDeletionView(recordActions: recordActions, dialog: dialog)
            } else if let connecting {
                subscriptionConnect(connecting)
            }
        }
        .animation(stageAnimation, value: captureActive)
        .animation(stageAnimation, value: idleStage)
        .animation(stageAnimation, value: heard)
        .animation(stageAnimation, value: transcribing)
    }

    private var idleStage: Bool {
        guard let setup = homeSetup else { return false }
        return !HomeOverview.showsCard(setup, state: state)
    }

    /// 「完成设置」 takes the idle stage's place while it shows; a capture always has its stage.
    private var shownSetup: HomeSetup? {
        guard !captureActive, let setup = homeSetup, HomeOverview.showsCard(setup, state: state) else { return nil }
        return setup
    }

    static func captureBusy(_ model: ActivityOverlayModel, meetings: MeetingWindows) -> Bool {
        model.capturing || model.core.capture != .off || meetings.summaries.recording
    }

    private var insights: some View {
        let width = max(0, panel.width - 2 * side)
        return ScrollView {
            // A time of today shows once it begins.
            TimelineView(.everyMinute) { context in
                let dictionary = dictionaryModel.dictionary
                let snapshot = DictionaryUsage.Snapshot(
                    entries: dictionary.loadError == nil ? dictionary.entries : [],
                    history: openHootInputHistory.items, range: state.insightsRange, now: context.date)
                InsightsView(
                    overview: openHootInsights.overview(
                        state.insightsRange, columns: InsightsGrid.columns(in: width), now: context.date),
                    dictionary: insightsUsage.ranking(in: snapshot.entries),
                    dictionaryError: dictionary.loadError?.message.text, narrow: width < InsightsView.fullSizeWidth
                )
                .task(id: snapshot) { await insightsUsage.refresh(snapshot) }
            }
            .frame(width: width, alignment: .leading)
            .padding(.leading, side).padding(.bottom, MainTheme.pageBottom)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { HistoryScrollBar() }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var settings: some View {
        ScrollView {
            MainSettingsView(
                model: model, captureBusy: Self.captureBusy(model, meetings: meetings), inputDevices: inputDevices,
                hotkey: hotkey,
                speechModels: speechModels, intentModels: intentModels, openDebug: openDebug,
                permissions: permissions, launchAtLogin: launchAtLogin, recordActions: recordActions,
                open: Binding(get: { state.openSettings }, set: { state.openSettings = $0 }),
                details: settingsDetails
            )
            // The width comes from the window: a mouse's scroll bar must not move the right edge.
            .frame(width: max(0, panel.width - 2 * side), alignment: .leading)
            .padding(.leading, side).padding(.bottom, MainTheme.pageBottom)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { HistoryScrollBar() }
        }
    }

    /// What an AI models row unfolds.
    @ViewBuilder private func settingsDetails(_ page: SettingsPage) -> some View {
        switch page {
        case .main, .updates, .meetingReminders: EmptyView()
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
        }
    }

    /// Home sets its title larger while the stage is under it.
    private var headline: Bool { state.selection == .home && !transcribing && (captureActive || idleStage) }

    @ViewBuilder private var header: some View {
        if headline {
            HomeHeadline(compact: compactStage, sentence: !captureActive && openHootInputTally.words == 0) {
                homeTitle
            } note: {
                headlineNote
            } action: {
                if heard { openTranscript }
                problemButton
            }
        } else {
            pageHeader
        }
    }

    private var pageHeader: some View {
        MainPageHeader {
            if state.selection == .home {
                homeTitle
            } else {
                Text(state.selection.title).onPageEdge(state.selection.title, size: titleSize)
            }
        } accessory: {
            if state.selection == .home { homeNote }
            if state.selection == .insights { InsightsRangePicker(state: state) }
        }
        .overlay(alignment: .bottom) {
            if state.selection == .records, !historyEntries.isEmpty {
                // Its words sit on the line the other pages' notes do.
                HistoryControls(entries: historyEntries, state: state, narrow: narrow).padding(.bottom, 4.5)
            }
        }
    }

    private var titleSize: CGFloat {
        headline
            ? HomeHeadline<EmptyView, EmptyView, EmptyView>.size(compact: compactStage)
            : MainPageHeader<EmptyView, EmptyView>.size
    }

    @ViewBuilder private var homeTitle: some View {
        if captureActive {
            if model.understandingCapture {
                // The length moves beside the title: a time here reads as a recording that goes on.
                WorkingText(text: listeningLabel, active: state.visible)
                    .onPageEdge(listeningLabel, size: titleSize)
            } else {
                HStack(spacing: headline ? 20 : 12) {
                    Text(listeningLabel)
                    elapsed.foregroundStyle(MainTheme.muted)
                }
            }
        } else if let setup = shownSetup {
            Text(setup.complete ? L10n.text("都设置好了", "All set") : L10n.text("完成设置", "Finish setting up"))
        } else if openHootInputTally.words > 0 {
            HomeWords(words: openHootInputTally.words, compact: compactStage)
        } else {
            Text(L10n.text("随时可以开始", "Ready when you are"))
        }
    }

    /// Under the large title: the microphone while capturing, what stops a capture from starting, or
    /// the rest of the numbers.
    @ViewBuilder private var headlineNote: some View {
        let tasks = OpenHootHistory.entries(model.allTasks).count
        if captureActive && details.unavailable {
            Label(
                L10n.text("完整转写暂不可用，正在重试。", "Full transcript unavailable. Retrying."),
                systemImage: "text.bubble")
        } else if captureActive {
            captureNote
        } else if !model.connected {
            Text(L10n.text("连接中…", "Connecting…"))
        } else if model.captureShortcut == nil && homeSetup?.subscription.done == true {
            Text(model.startHint).foregroundStyle(MainTheme.danger)
        } else if tasks > 0 || openHootInputTally.savedMinutes > 0 {
            HomeSummary(openHootTasks: tasks, savedMinutes: openHootInputTally.savedMinutes)
        } else if homeSetup?.assistantNeeds != nil {
            Text(HomeSetup.dictationHint)
        }
    }

    private var captureNote: some View {
        Text(
            captureSource
                ?? L10n.text("有人说话后，转写会立刻出现。", "The transcript appears as soon as someone speaks."))
    }

    @ViewBuilder private var problemButton: some View {
        if let action = model.problemAction {
            Button(action.label, action: action.run).buttonStyle(MainButtonStyle())
        }
    }

    /// Beside Home's smaller title: the microphone, or what is left to set up.
    private var homeNote: some View {
        HStack(spacing: MainTheme.rowInset) {
            if captureActive {
                captureNote
            } else if let setup = shownSetup, !setup.complete {
                Text(L10n.text("还差 \(setup.remaining) 项", "\(setup.remaining) left"))
            }
            problemButton
        }
        .frame(minHeight: transcribing ? 20 : nil)
    }

    private var openTranscript: some View {
        Button(L10n.text("查看全文", "View full transcript")) {
            state.liveTranscriptFollows = true
            state.liveTranscriptOpen = true
        }
        .buttonStyle(.plain).font(.system(size: 14, weight: .medium)).foregroundStyle(MainTheme.muted)
    }

    /// The stage, over the window's whole width: lower in a short window, so both
    /// shortcuts below stay in view.
    private var stageHeight: CGFloat { min(400, max(136, panel.height - (compactStage ? 384 : 448))) }
    private var compactStage: Bool { narrow || tight }
    private static let stageTop: CGFloat = 8
    private var stageLayout: LiveStageLayout { LiveStageLayout(stageHeight: stageHeight) }

    @ViewBuilder private var elapsed: some View {
        if model.connected, let start = details.captureStartedAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(Self.duration((details.captureEndedAt ?? context.date).timeIntervalSince(start)))
                    .monospacedDigit()
            }
        }
    }

    /// The microphone in use, or the length of the recording that has ended.
    private var captureSource: String? {
        if model.understandingCapture {
            guard let start = details.captureStartedAt, let end = details.captureEndedAt else {
                return L10n.text("录音已结束", "Recording ended")
            }
            let length = Self.duration(end.timeIntervalSince(start))
            return L10n.text("已录 \(length)", "Recorded \(length)")
        }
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

    /// Home (owner 2026-12-02): the stage above, then the numbers and the shortcuts. It keeps this
    /// layout while words arrive; the whole transcript is a page of its own.
    private var home: some View {
        VStack(spacing: 0) {
            if transcribing {
                liveTranscript.transition(wordsTransition)
            } else {
                if captureActive || idleStage {
                    Color.clear.frame(height: Self.stageTop + stageHeight)
                        .overlay(alignment: .top) {
                            if heard { liveStage.padding(.top, Self.stageTop + stageLayout.words) }
                        }
                } else {
                    MainPageRule().padding(.horizontal, side).padding(.top, MainTheme.sectionGap).opacity(
                        shownSetup == nil ? 0 : 1)
                }
                HistoryScrollView(state: state) {
                    HomeOverview(
                        hotkey: hotkey, tally: openHootInputTally,
                        openHootTasks: OpenHootHistory.entries(model.allTasks).count,
                        setup: homeSetup, state: state, act: setupAction, tight: tight
                    )
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(alignment: .top) {
            // The particles keep this place while the page over it changes.
            if (captureActive || idleStage) && !transcribing {
                Color.clear
                    // The glow belongs to the field and the sphere.
                    .overlay {
                        CaptureParticles.stageGlow(height: stageHeight)
                            .opacity(heard ? 0 : 1)
                    }
                    .frame(height: stageHeight)
                    .anchorPreference(key: CaptureParticleStage.self, value: .bounds) { $0 }
                    .padding(.top, Self.stageTop)
            }
        }
        .modifier(PermissionRefresh(permissions: permissions, kinds: PermissionsSection.all))
        .sheet(isPresented: $choosingModels) {
            OnboardingModelPicker(models: speechModels)
        }
    }

    /// Under the bars: the newest two lines, and the newest task they started.
    private var liveStage: some View {
        VStack(alignment: .leading, spacing: 8) {
            LiveWords(sentences: liveSentences, layout: stageLayout, width: panel.width - 2 * side)
            if let task = liveTasks.tasks.last {
                LiveTaskLine(task: task) {
                    model.onTaskDetailOpened?("main_window")
                    state.revealTask(task.id)
                }
            }
        }
        .padding(.horizontal, side)
        // The sphere makes room first.
        .transition(
            reduceMotion
                ? .opacity
                : .asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: 0.35).delay(0.4)),
                    removal: .opacity.animation(.easeOut(duration: 0.18))))
    }

    private var liveSentences: [LiveWords.Sentence] {
        if let detail = details.detail, detail.hasTranscript {
            let confirmed = detail.sentences.count
            let shown = max(0, confirmed + detail.tail.count - LiveWords.kept)
            return (shown..<confirmed + detail.tail.count).map { index in
                let provisional = index >= confirmed
                let sentence = provisional ? detail.tail[index - confirmed] : detail.sentences[index]
                return .init(index: index, text: sentence.text, provisional: provisional)
            }
        }
        guard let latest = latestTranscript, !latest.text.isEmpty else { return [] }
        return [.init(index: 0, text: latest.text, provisional: !latest.final)]
    }

    /// Everything said so far, as a page. It follows the newest words, or stays at the sentence it
    /// was opened to show.
    private var liveTranscript: some View {
        VStack(spacing: 0) {
            MainPageRule().padding(.horizontal, side)
            if !state.liveTranscriptFollows {
                HistoryScrollView(state: state) {
                    VStack(alignment: .leading, spacing: 0) {
                        transcript
                        linkedTasks
                    }
                    .padding(.top, MainTheme.cardInset).id("current-transcript")
                }
            } else {
                LiveTranscript(sentences: details.detail?.sentences.count ?? 0) {
                    transcript
                    linkedTasks
                }
                .padding(.horizontal, side)
            }
            HStack {
                Button(L10n.text("回到实时", "Back to live")) { state.liveTranscriptOpen = false }
                    .buttonStyle(.plain).font(.system(size: 14, weight: .medium)).foregroundStyle(MainTheme.muted)
                Spacer(minLength: 12)
                copyTranscript
            }
            .frame(height: MainTheme.actionBarHeight)
            .overlay(alignment: .top) {
                Rectangle().fill(MainTheme.line).frame(height: 1).accessibilityHidden(true)
            }
            .padding(.horizontal, side)
        }
        .padding(.top, MainTheme.sectionGap)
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

    private var historyEntries: [OpenHootHistory.Entry] {
        OpenHootHistory.entries(model.allTasks, inputs: openHootInputHistory.items)
    }

    @ViewBuilder private var records: some View {
        let entries = historyEntries
        if entries.isEmpty {
            MainPageRule().padding(.horizontal, side)
            MainEmptyState(
                title: L10n.text("还没有语音记录", "Nothing here yet"), symbol: "waveform",
                text: L10n.text(
                    "语音输入的文字和交给语音助手的请求会显示在这里。",
                    "Your dictations and Voice Assistant requests will appear here.")
            ) { EmptyView() }
        } else {
            OpenHootHistoryView(
                entries: entries, state: state, side: side, narrow: narrow, capturing: recording || model.dictating,
                recordActions: recordActions, tasks: model.allTasks, dictionary: dictionaryModel.dictionary,
                recordings: dictationRecordings,
                openTask: {
                    model.onTaskDetailOpened?("main_window")
                    state.revealTask($0)
                })
        }
    }

    private var copyTranscript: some View {
        CopyTextButton(
            text: { transcriptText }, isEmpty: details.detail?.hasTranscript != true && latestTranscript == nil,
            title: L10n.text("复制转写", "Copy transcript"))
    }

    @ViewBuilder private var linkedTasks: some View {
        let linked = liveTasks.unplaced
        if !linked.isEmpty {
            Text(
                L10n.text(
                    "未对应到句子的任务 · \(linked.count)",
                    "Tasks without a matching sentence · \(linked.count)")
            )
            .font(.system(size: 13)).foregroundStyle(MainTheme.muted).padding(.top, 20).padding(.bottom, 8)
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

    /// 0:24, or 1:02:03 from an hour on.
    static func duration(_ seconds: TimeInterval) -> String {
        let seconds = max(0, Int(seconds))
        let clock = String(format: "%d:%02d", (seconds % 3600) / 60, seconds % 60)
        return seconds < 3600
            ? clock : String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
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
            Text(sentence.text).font(.system(size: 20, weight: .medium)).tracking(-0.2).lineSpacing(7).textSelection(
                .enabled
            )
            .foregroundStyle(provisional ? .secondary : .primary)
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        taskRow(row, placement: source.map { "live:\($0.n)" } ?? "live")
                    }
                }.padding(.top, 10)
            }
        }
        .padding(.vertical, 9)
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

    /// The tasks by day beside the focused one, or the empty state.
    @ViewBuilder private var tasks: some View {
        let focus = taskFocus
        Group {
            if case .task(let id)? = focus, let task = model.allTasks.first(where: { $0.id == id }) {
                // A cancelled task can open from History even when there are no list rows.
                let listed = TaskList.listed(model.allTasks)
                MainSplit(side: side, showsList: !listed.isEmpty) {
                    MainDayList(
                        items: listed, selection: id, at: \.startedAt, title: \.title,
                        accessibility: L10n.text("任务列表", "Task list"),
                        open: {
                            model.onTaskDetailOpened?("main_window")
                            state.taskFocus = .task($0)
                        }
                    ) { task in
                        let look = TaskStatusLook(task: task)
                        Text(look.word).fontWeight(.semibold).foregroundStyle(look.tone)
                        recordTime(task.startedAt)
                    }
                } detail: {
                    taskPage(task, gutter: listed.isEmpty ? 0 : MainTheme.sectionGap)
                }
            } else {
                VStack(spacing: 0) {
                    MainPageRule().padding(.horizontal, side)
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
        }
        .task(id: focus) {
            // The page keeps what it opened, and the list shows it.
            if state.taskFocus != focus { state.taskFocus = focus }
        }
    }

    private func taskPage(_ task: TaskSnapshot, gutter: CGFloat) -> some View {
        let asking = askingTask
        return VStack(spacing: 0) {
            // A new focus starts at the top of its page.
            HistoryScrollView(
                state: state, question: asking?.questionReference, leading: gutter, trailing: side
            ) {
                MainTaskCard(
                    task: task, model: model, state: state, details: details, embedded: false,
                    recordActions: recordActions, page: true)
            }
            .id(taskFocus)
            if let asking {
                TaskReplyField(task: asking, model: model)
                    .id(asking.questionReference)
                    .padding(.leading, gutter).padding(.trailing, side).padding(.top, 8).padding(
                        .bottom, MainTheme.pageBottom)
            }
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
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(.secondary)
                .frame(width: 52, height: 52).background(MainTheme.soft, in: Circle())
            Text(title).font(.system(size: 16, weight: .bold)).padding(.top, 8)
            Text(text).font(.system(size: 13.5)).foregroundStyle(MainTheme.muted).lineSpacing(6)
                .frame(
                    maxWidth: 420)
            action().padding(.top, 8)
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

/// The transcript of the capture under way. The first words start under the title, and the newest
/// stay in view as more arrive; the oldest lines above fade under a veil of the page's colour. Reading back up stops the following, and new sentences are counted on a
/// button that returns to the newest.
private struct LiveTranscript<Content: View>: View {
    /// Confirmed sentences so far, to count the ones that arrive while reading back.
    let sentences: Int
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
                .padding(.top, 20)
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
                _, _ in
                // After this layout pass: a scroll asked for during it is dropped.
                if following { Task { @MainActor in showNewest(proxy) } }
            }
            .overlay(alignment: .top) {
                // Light enough that the oldest line still reads faintly under it.
                LinearGradient(
                    stops: [
                        .init(color: MainTheme.panel.opacity(0.72), location: 0),
                        .init(color: MainTheme.panel.opacity(0.42), location: 0.4),
                        .init(color: MainTheme.panel.opacity(0), location: 1),
                    ], startPoint: .top, endPoint: .bottom
                )
                .frame(height: 96).opacity(above ? 1 : 0).allowsHitTesting(false)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: above)
            }
            .overlay(alignment: .bottom) {
                if !following {
                    ZStack(alignment: .bottom) {
                        LinearGradient(
                            colors: [MainTheme.panel.opacity(0), MainTheme.panel],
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
