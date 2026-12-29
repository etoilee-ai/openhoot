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
    /// What dictation keeps; the App passes the ones it writes to.
    package var records = DictationStores()
    /// "Launch OpenHoot at login"; the App passes the one that reaches macOS.
    package var launchAtLogin = LaunchAtLoginModel()
    @Environment(AppUpdates.self) private var updates: AppUpdates?
    @State var connecting: SubscriptionConnect?
    @State var choosingModels = false
    @AppStorage(AppPreferences.languageKey) private var language = AppPreferences.systemLanguage()
    @AppStorage(AppPreferences.microphoneKey) var microphoneUID = ""
    @ReduceMotion var reduceMotion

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
        .background(MainTheme.panel).tint(MainTheme.accent)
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
        VStack(spacing: 0) {
            MainTopBar(model: model, state: state)
            Group {
                switch state.selection {
                case .home: homePage
                case .insights: InsightsPage(records: records, state: state)
                case .records: HistoryPage(records: records, model: model, state: state)
                case .tasks:
                    TasksPage(
                        model: model, state: state, details: details, recordActions: recordActions, hotkey: hotkey)
                case .dictionary: DictionaryPage(records: records, state: state)
                case .settings: settingsPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if let updates { AppUpdateCard(updates: updates) }
        }
        .onChange(of: captureActive) { _, active in
            if active { state.liveTranscriptOpen = false }
        }
        // The next recording can start while the previous one is still being worked out.
        .onChange(of: details.captureStartedAt) { _, start in
            if start != nil { state.liveTranscriptOpen = false }
        }
        .background(MainTheme.panel)
        .overlay {
            if state.visible, let dialog = recordActions.dialog {
                RecordDeletionView(recordActions: recordActions, dialog: dialog)
            } else if let connecting {
                subscriptionConnect(connecting)
            }
        }
    }

    /// Choosing a subscription sets both roles. Their model settings can then be changed independently.
    func chooseAgent(_ id: ExecutorsSnapshot.ID) {
        send(.executorPrefer(id))
        intentModels.select(id)
    }

    /// 「改用」: spoken tasks use it from now on, and one not checked since the core started is
    /// checked, as switching an agent on always did.
    func useSubscription(_ id: ExecutorsSnapshot.ID) {
        guard let executor = model.currentExecutors?.executors.first(where: { $0.id == id }),
            executor.state == .ready || (executor.state == .unchecked && executor.saved)
        else { return }
        chooseAgent(id)
        if executor.state == .unchecked {
            send(.executorsCheck(id))
        }
    }

    /// The subscription spoken tasks use, as Home's 「完成设置」 counts it.
    var subscriptionInUse: ExecutorsSnapshot.ID? {
        intentModels.agent ?? model.currentExecutors?.preferred
    }

    @ViewBuilder func subscriptionConnect(_ step: SubscriptionConnect) -> some View {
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
}
