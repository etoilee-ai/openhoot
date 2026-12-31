import AppKit
import Observation
import OpenHootClient
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

package enum MainSection: String, CaseIterable, Identifiable {
    case home, insights, records, tasks, dictionary, meetings, settings

    package var id: Self { self }
    package var title: String {
        switch self {
        case .home: L10n.text("首页", "Home")
        case .insights: L10n.text("统计", "Insights")
        case .records: L10n.text("语音记录", "History")
        case .tasks: L10n.text("任务", "Tasks")
        case .dictionary: L10n.text("词典", "Dictionary")
        case .meetings: L10n.text("会议", "Meetings")
        case .settings: L10n.text("设置", "Settings")
        }
    }
}

/// Settings, and the AI models rows that unfold in place on it.
package enum SettingsPage {
    case main, subscription, transcription, intentDetection, taskExecution, updates, meetingReminders

    @MainActor package static func microphoneRecoveryAction(
        for reason: AudioInputError?, show: @escaping @MainActor (SettingsPage) -> Void
    ) -> ActivityOverlayModel.IslandAction? {
        guard reason == .silent else { return nil }
        return .init(label: AppText("麦克风设置", "Microphone Settings")) { show(.main) }
    }
}

/// The task the tasks page shows in full.
package enum TaskFocus: Hashable, Sendable {
    case task(String)
}

/// Navigation belongs to the retained window, not to a transient page or the core connection.
@MainActor @Observable
package final class MainWindowState {
    /// The window opens on Home.
    package var selection: MainSection = .home {
        didSet {
            if selection != .settings { revealSettings = nil }
        }
    }
    /// The days Insights sums up; each visit starts with a week.
    var insightsRange = InsightsOverview.Range.week
    /// The AI models rows unfolded on Settings.
    var openSettings: Set<SettingsPage> = []
    /// The row a notice or a menu asked for; cleared once it is in view.
    var revealSettings: SettingsPage?
    /// The first-run steps replace the window's content until they are finished.
    package var onboarding = false
    package var visible = false
    /// While capturing, the whole transcript takes the page over from the bars and the newest two
    /// lines. Each capture starts without it.
    package var liveTranscriptOpen = false
    /// The whole transcript follows the newest words, unless it was opened to show one sentence.
    package var liveTranscriptFollows = true
    /// Restore the last open task when possible. Otherwise use `TaskList.focus`.
    package var taskFocus: TaskFocus?
    /// The record chosen in History; without it, the newest shows.
    package var historyFocus: String?
    /// Which records History lists.
    package var historyFilter = HistoryFilter()
    package var expandedTasks: Set<String> = []
    package var expandedSteps: Set<String> = []
    /// The sentence a "view in record" link last revealed; cleared after it has been shown.
    package var highlightedSource: SentenceRef?

    /// Only the “All set” acknowledgement is optional. Outstanding setup actions always appear.
    private let defaults: UserDefaults
    private(set) var setupCompletionPending = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func noteSetupRequirement() {
        setupCompletionPending = !defaults.bool(forKey: AppPreferences.homeSetupDismissedKey)
    }

    func dismissSetupCompletion() {
        defaults.set(true, forKey: AppPreferences.homeSetupDismissedKey)
        setupCompletionPending = false
    }

    func showSettings(_ page: SettingsPage) {
        selection = .settings
        switch page {
        case .main: openSettings = []
        case .updates, .meetingReminders: break
        default: openSettings.insert(page)
        }
        revealSettings = page
    }

    package func reveal(_ source: SentenceRef) {
        selection = .home
        liveTranscriptOpen = true
        liveTranscriptFollows = false
        highlightedSource = source
    }

    /// Opens a task on the tasks page, as History's "View task" does.
    package func revealTask(_ id: String) {
        selection = .tasks
        taskFocus = .task(id)
    }
}

/// Pure screen geometry, also exercised with synthetic multi-display arrangements in offline tests.
package enum MainWindowPlacement {
    /// Below this the navigation bar and the shortcut cards no longer fit.
    package static let minimum = CGSize(width: 800, height: 560)

    package static func allowed(_ size: CGSize) -> CGSize {
        CGSize(width: max(size.width, minimum.width), height: max(size.height, minimum.height))
    }

    /// A window saved smaller than the minimum grows from its top left corner.
    package static func enlarged(_ frame: CGRect) -> CGRect {
        let size = allowed(frame.size)
        return CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
    }

    package static func centered(size: CGSize, in visibleFrame: CGRect) -> CGRect {
        let size = CGSize(
            width: min(size.width, visibleFrame.width),
            height: min(size.height, visibleFrame.height))
        return CGRect(
            x: visibleFrame.midX - size.width / 2, y: visibleFrame.midY - size.height / 2,
            width: size.width, height: size.height)
    }

    /// Preserve user placement, including spanning displays or extending behind the Dock, while the
    /// window buttons and a draggable titlebar area remain reachable. Recover only inaccessible controls.
    package static func recovered(_ frame: CGRect, screens: [CGRect], preferred: CGRect) -> CGRect {
        let controls = CGRect(x: frame.minX + 12, y: frame.maxY - 40, width: 160, height: 40)
        if screens.contains(where: { $0.contains(controls) }) { return frame }
        let overlapping = screens.max { lhs, rhs in
            area(frame.intersection(lhs)) < area(frame.intersection(rhs))
        }
        guard let target = overlapping, area(frame.intersection(target)) > 0 else {
            return centered(size: frame.size, in: preferred)
        }
        let width = min(frame.width, target.width)
        let height = min(frame.height, target.height)
        return CGRect(
            x: min(max(frame.minX, target.minX), target.maxX - width),
            y: min(max(frame.minY, target.minY), target.maxY - height), width: width, height: height
        )
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }
}

/// Use the configured bindings with their own gesture state. A delayed release or a pending
/// single tap from practice must never reach a real recording.
@MainActor
struct PracticeShortcut {
    private var gesture = ShortcutGesture()
    private var pending: Set<ShortcutGesture.Trigger> = []

    /// The monitor can mark a press as the second tap even after an entire page disappeared.
    /// Wait for a fresh press of that binding before passing anything to the real gesture.
    mutating func blocksCapture(
        _ press: ShortcutPress, trigger: ShortcutGesture.Trigger, onboarding: Bool
    ) -> Bool {
        if onboarding {
            pending.insert(trigger)
            return true
        }
        if press == .down(second: false) { pending.remove(trigger) }
        return pending.contains(trigger)
    }

    mutating func resetGesture() { gesture = ShortcutGesture() }

    mutating func toggle(
        _ press: ShortcutPress, trigger: ShortcutGesture.Trigger, flow: OnboardingFlow,
        canStart: () -> Bool = { true }
    ) -> OnboardingFlow.Practice? {
        guard let practice = flow.practice else { return nil }
        // A permission prompt can stop practice synchronously. The physical press still counts
        // until release, cancellation or loss of focus, even when listening never starts.
        defer {
            switch press {
            case .down(let second): flow.pressed(second: second)
            case .up, .joined: flow.releaseShortcut()
            case .held, .singleTapConfirmed: break
            }
        }
        let task = practice == .openHootTask
        let listening: ShortcutGesture.Listening? = flow.listening ? (task ? .openHootTask : .openHootInput) : nil
        guard let use = gesture.use(press, listening: listening, trigger: trigger) else { return nil }
        if flow.listening {
            switch use {
            case .finish: return practice
            case .discard, .upgradeToOpenHootTask: flow.stopPractice()
            default: break
            }
            return nil
        }
        guard use == (task ? .startOpenHootTask : .startOpenHootInput), canStart() else { return nil }
        return practice
    }
}

/// The only owner of the main window. Closing it never tears down the shared capture state.
@MainActor
package final class MainWindowController: NSObject, NSWindowDelegate {
    package static var editingCommands: [(String, Selector, String)] {
        [
            (L10n.text("复制", "Copy"), #selector(NSText.copy(_:)), "c"),
            (L10n.text("粘贴", "Paste"), #selector(NSText.paste(_:)), "v"),
            (L10n.text("全选", "Select All"), #selector(NSText.selectAll(_:)), "a"),
        ]
    }

    private let model: ActivityOverlayModel
    private let state = MainWindowState()
    private let inputDevices = AudioInputDevices()
    private let hotkey: HotkeyMonitor
    private let permissions = SystemPermissions()
    package let onboardingFlow = OnboardingFlow()
    private var practiceShortcut = PracticeShortcut()
    private var workspaceReady: (() -> Void)?
    /// Drag the running copy of OpenHoot into a privacy list in System Settings.
    private let dragGuide = PermissionDragGuide()
    private let recordActions: RecordActions
    private let meetings: MeetingWindows
    private let intentModels: IntentModels
    private let agents = InstalledAgents()
    private let speechModels: TranscriptionModels
    private let openHootInputTally: OpenHootInputTally
    private let openHootInputHistory: OpenHootInputHistory
    private let dictationRecordings: DictationRecordings
    private let dictionaryModel: DictionaryModel
    private let openHootInsights: OpenHootInsights
    private let usageSharing: UsageSharing
    private let updates: AppUpdates
    private let launchAtLogin: LaunchAtLoginModel
    private var window: NSWindow?
    package let details: CaptureDetailStore
    private let meter: LevelMeter
    private let stopCapture: () -> Void
    private let openDebug: () -> Void
    private let send: (AppMessage) -> Void

    package init(
        model: ActivityOverlayModel, meter: LevelMeter, hotkey: HotkeyMonitor, port: Int,
        recordActions: RecordActions, meetings: MeetingWindows,
        speechModels: TranscriptionModels, intentModels: IntentModels,
        openHootInputTally: OpenHootInputTally, openHootInputHistory: OpenHootInputHistory,
        dictationRecordings: DictationRecordings, proofreadingDictionary: ProofreadingDictionary,
        openHootInsights: OpenHootInsights,
        usageSharing: UsageSharing, updates: AppUpdates, launchAtLogin: LaunchAtLoginModel,
        stopCapture: @escaping () -> Void, openDebug: @escaping () -> Void,
        send: @escaping (AppMessage) -> Void, resolvePort: (() -> Int?)? = nil
    ) {
        self.model = model
        self.meter = meter
        self.hotkey = hotkey
        self.recordActions = recordActions
        self.meetings = meetings
        self.speechModels = speechModels
        self.intentModels = intentModels
        self.openHootInputTally = openHootInputTally
        self.openHootInputHistory = openHootInputHistory
        self.dictationRecordings = dictationRecordings
        dictionaryModel = DictionaryModel(dictionary: proofreadingDictionary)
        self.openHootInsights = openHootInsights
        self.usageSharing = usageSharing
        self.updates = updates
        self.launchAtLogin = launchAtLogin
        details = CaptureDetailStore(port: port, resolvePort: resolvePort)
        self.stopCapture = stopCapture
        self.openDebug = openDebug
        self.send = send
        super.init()
        permissions.onSettingsOpened = { [weak self] kind in
            guard let self else { return }
            self.dragGuide.show(for: kind, permissions: self.permissions) { [weak self] in self?.show() }
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// `forceFront` is for windows the user asked for, or a launch into onboarding. Without it the
    /// window appears like any background App's, never taking focus from the App the user is in.
    package func show(forceFront: Bool = true) {
        guard let screen = preferredScreen else { return }
        let window = window ?? makeWindow(on: screen)
        recoverPlacement(window, preferred: screen)
        let opening = !window.isVisible && !window.isMiniaturized
        if window.isMiniaturized { window.deminiaturize(nil) }
        if forceFront { NSApp.activate() }
        window.makeKeyAndOrderFront(nil)
        // Activation is asynchronous; only requested reveals override other apps' ordering.
        if forceFront { window.orderFrontRegardless() }
        // With keyboard navigation enabled, AppKit focuses the first navigation button on open.
        if opening { window.makeFirstResponder(nil) }
        state.visible = true
    }

    /// On screen, not minimised.
    package var visible: Bool { state.visible && window?.isVisible == true && window?.isMiniaturized == false }

    package func showMeetings() {
        state.selection = .meetings
        show()
    }

    package func showHome() {
        state.selection = .home
        show()
    }

    /// A previous denial cannot trigger another macOS microphone prompt.
    package func openMicrophoneSettings() {
        if !permissions.openSettings(.microphone) { showSettings(.main) }
    }

    package func showUpdates() {
        showSettings(.updates)
    }

    package func showSettings(_ page: SettingsPage) {
        state.showSettings(page)
        show()
    }

    package func hide() {
        windowHidden()
        window?.orderOut(nil)
    }

    /// Decides at launch, before the window first draws, between the first-run steps and the workspace.
    package func start(onboarding firstRun: Bool, ready: @escaping () -> Void) {
        state.onboarding = firstRun
        if firstRun {
            workspaceReady = ready
            onboardingFlow.resume(at: AppPreferences.onboardingStep())
            onboardingFlow.onStepChanged = { [weak self] step in
                self?.dragGuide.dismiss()
                self?.practiceShortcut.resetGesture()
                AppPreferences.saveOnboardingStep(step)
            }
        } else {
            ready()
        }
    }

    /// The first-run steps fill the window.
    package var showsOnboarding: Bool { state.onboarding }

    package func blocksCapture(_ press: ShortcutPress, trigger: ShortcutGesture.Trigger) -> Bool {
        practiceShortcut.blocksCapture(press, trigger: trigger, onboarding: showsOnboarding)
    }

    /// Only the foreground practice page accepts its shortcut. Setup and hidden windows absorb it.
    package func practiceToggle(
        _ press: ShortcutPress, trigger: ShortcutGesture.Trigger
    ) -> OnboardingFlow.Practice? {
        guard showsOnboarding, visible, window?.isKeyWindow == true, !hotkey.recording,
            let practice = onboardingFlow.practice
        else { return nil }
        let purpose: ShortcutPurpose = practice == .openHootTask ? .openHootTask : .openHootInput
        guard hotkey.shortcuts.trigger(for: hotkey.shortcuts[purpose].physical) == trigger else { return nil }
        return practiceShortcut.toggle(press, trigger: trigger, flow: onboardingFlow) {
            PracticePermissions.canPractice(onboardingFlow, permissions)
        }
    }

    private func finishOnboarding() {
        guard state.onboarding, onboardingFlow.isLastStep, permissions.known,
            onboardingFlow.isSetUp(granted: PracticePermissions.granted(permissions))
        else { return }
        onboardingFlow.stopPractice()
        onboardingFlow.onStepChanged = nil
        AppPreferences.completeOnboarding()
        usageSharing.record(.onboarding(modelReady: speechModels.dictationRecognizer != nil))
        state.onboarding = false
        state.selection = .home
        workspaceReady?()
        workspaceReady = nil
    }
    package func windowWillClose(_ notification: Notification) {
        windowHidden()
        details.markStale()
    }
    package func windowDidMiniaturize(_ notification: Notification) { windowHidden() }
    package func windowDidDeminiaturize(_ notification: Notification) { state.visible = true }
    package func windowDidResize(_ notification: Notification) { positionWindowButtons() }

    /// AppKit clears `contentMinSize` when the window with this hosting view first appears, so the
    /// minimum is also kept here.
    package func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        MainWindowPlacement.allowed(frameSize)
    }

    package func windowDidResignKey(_ notification: Notification) { endPractice() }

    private func windowHidden() {
        state.visible = false
        model.stopListening(to: model.voiceQuestion)
        if state.onboarding {
            dragGuide.dismiss()
            onboardingFlow.cancelPermissionRequest()
        }
        endPractice()
    }

    private func endPractice() {
        guard state.onboarding else { return }
        practiceShortcut.resetGesture()
        onboardingFlow.stopPractice()
        hotkey.cancelRecording()
    }

    private func positionWindowButtons() {
        for (index, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .enumerated()
        {
            guard let button = window?.standardWindowButton(kind), let parent = button.superview
            else {
                continue
            }
            button.setFrameOrigin(
                NSPoint(x: CGFloat(18 + index * 20), y: parent.bounds.height - 28))
        }
    }

    private var preferredScreen: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func makeWindow(on screen: NSScreen) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "OpenHoot"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(MainTheme.panel)
        window.delegate = self
        window.identifier = NSUserInterfaceItemIdentifier("openhoot-main-window")
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = MainWindowPlacement.minimum
        let host = NSHostingView(
            rootView: MainWindowView(
                model: model, state: state, details: details, inputDevices: inputDevices,
                hotkey: hotkey,
                recordActions: recordActions, meetings: meetings, speechModels: speechModels,
                intentModels: intentModels, agents: agents, meter: meter,
                stopCapture: stopCapture,
                openDebug: openDebug, onboarding: onboardingFlow, permissions: permissions,
                send: send,
                finishOnboarding: { [weak self] in self?.finishOnboarding() },
                openHootInputTally: openHootInputTally, openHootInputHistory: openHootInputHistory,
                dictationRecordings: dictationRecordings, dictionaryModel: dictionaryModel,
                openHootInsights: openHootInsights,
                launchAtLogin: launchAtLogin
            ).environment(usageSharing).environment(updates))
        host.sizingOptions = []
        window.contentView = host
        if !window.setFrameUsingName("openhoot.mainWindow") {
            window.setFrame(
                MainWindowPlacement.centered(size: window.frame.size, in: screen.visibleFrame),
                display: false)
        }
        window.setFrameAutosaveName("openhoot.mainWindow")
        self.window = window
        positionWindowButtons()
        return window
    }

    @objc private func screensChanged() {
        guard let window, !window.styleMask.contains(.fullScreen), let screen = preferredScreen
        else {
            return
        }
        recoverPlacement(window, preferred: screen)
    }

    private func recoverPlacement(_ window: NSWindow, preferred: NSScreen) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        let frame = MainWindowPlacement.recovered(
            MainWindowPlacement.enlarged(window.frame), screens: NSScreen.screens.map(\.visibleFrame),
            preferred: preferred.visibleFrame
        )
        if window.frame != frame { window.setFrame(frame, display: window.isVisible) }
    }
}
