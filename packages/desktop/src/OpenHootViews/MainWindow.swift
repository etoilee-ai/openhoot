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
    case home, records, tasks, settings

    /// Visible sections above the separate Settings button.
    package static let sidebar: [MainSection] = [.home, .records, .tasks]

    package var id: Self { self }
    package var title: String {
        switch self {
        case .home: L10n.text("首页", "Home")
        case .records: L10n.text("语音记录", "History")
        case .tasks: L10n.text("任务", "Tasks")
        case .settings: L10n.text("设置", "Settings")
        }
    }
    package var symbol: String {
        switch self {
        case .home: "house"
        case .records: "waveform"
        case .tasks: "checkmark.circle"
        case .settings: "gearshape"
        }
    }
}

/// Settings and local model selection.
package enum SettingsPage {
    case main, subscription, transcription, intentDetection, taskExecution

    @MainActor package static func microphoneRecoveryAction(
        for reason: AudioInputError?, show: @escaping @MainActor (SettingsPage) -> Void
    ) -> ActivityOverlayModel.IslandAction? {
        guard reason == .silent else { return nil }
        return .init(label: AppText("麦克风设置", "Microphone Settings")) { show(.main) }
    }

    var title: String {
        switch self {
        case .main: L10n.text("设置", "Settings")
        case .transcription: TranscriptionModelSettings.title
        case .subscription: SubscriptionSettingsView.title
        case .intentDetection: IntentModelSettingsView.title
        case .taskExecution: TaskModelSettingsView.title
        }
    }
}

/// What the tasks page shows on the right.
package enum TaskFocus: Hashable, Sendable {
    case task(String)
}

/// Navigation belongs to the retained window, not to a transient page or the core connection.
@MainActor @Observable
package final class MainWindowState {
    /// The window opens on Home, where capture starts (owner 2026-12-02). Another page folds the
    /// task list (owner 2026-12-04).
    package var selection: MainSection = .home {
        didSet { if selection != .tasks { foldTasks() } }
    }
    package var settingsPage = SettingsPage.main
    var revealUpdates = false
    /// The first-run steps replace the window's content until they are finished.
    package var onboarding = false
    package var visible = false
    /// While capturing, the transcript reads as the page instead of in the fixed-height listening
    /// block. Each capture starts in the block.
    package var liveTranscriptOpen = false
    /// Restore the last open task when possible. Otherwise use `TaskList.focus`.
    package var taskFocus: TaskFocus?
    /// The tasks listed under 任务 in the sidebar: folded until 任务 is clicked, and again once
    /// another page is chosen or the window closes (owner 2026-12-04).
    package var taskListOpen = false
    /// How many tasks the open list shows: a page, and another page for each 更多.
    package var taskListShown = TaskList.page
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

    package func reveal(_ source: SentenceRef) {
        selection = .home
        liveTranscriptOpen = true
        highlightedSource = source
    }

    /// Opens a task on the tasks page with the list shown, as History's "View task" does.
    package func revealTask(_ id: String) {
        selection = .tasks
        taskListOpen = true
        taskFocus = .task(id)
    }

    /// 任务 in the sidebar: from another page it opens the tasks page with the list shown; on the
    /// tasks page it shows or hides the list and the page stays.
    package func openTasks() {
        if selection == .tasks {
            if taskListOpen { foldTasks() } else { taskListOpen = true }
        } else {
            selection = .tasks
            taskListOpen = true
        }
    }

    /// 收起 under the list, or 任务 on the tasks page: the list folds, and opens again at one page.
    package func foldTasks() {
        taskListOpen = false
        taskListShown = TaskList.page
    }
}

/// Pure screen geometry, also exercised with synthetic multi-display arrangements in offline tests.
package enum MainWindowPlacement {
    /// Below this the sidebar's tasks and the page titles no longer fit.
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
    private let intentModels: IntentModels
    private let agents = InstalledAgents()
    private let speechModels: TranscriptionModels
    private let openHootInputTally: OpenHootInputTally
    private let openHootInputHistory: OpenHootInputHistory
    private let usageSharing: UsageSharing
    private let updates: AppUpdates
    private let launchAtLogin: LaunchAtLoginModel
    private var window: NSWindow?
    package let details: CaptureDetailStore
    private let meter: LevelMeter
    private let toggleCapture: () -> Void
    private let openDebug: () -> Void
    private let send: (AppMessage) -> Void

    package init(
        model: ActivityOverlayModel, meter: LevelMeter, hotkey: HotkeyMonitor, port: Int,
        recordActions: RecordActions,
        speechModels: TranscriptionModels, intentModels: IntentModels,
        openHootInputTally: OpenHootInputTally, openHootInputHistory: OpenHootInputHistory,
        usageSharing: UsageSharing, updates: AppUpdates, launchAtLogin: LaunchAtLoginModel,
        toggleCapture: @escaping () -> Void, openDebug: @escaping () -> Void,
        send: @escaping (AppMessage) -> Void, resolvePort: (() -> Int?)? = nil
    ) {
        self.model = model
        self.meter = meter
        self.hotkey = hotkey
        self.recordActions = recordActions
        self.speechModels = speechModels
        self.intentModels = intentModels
        self.openHootInputTally = openHootInputTally
        self.openHootInputHistory = openHootInputHistory
        self.usageSharing = usageSharing
        self.updates = updates
        self.launchAtLogin = launchAtLogin
        details = CaptureDetailStore(port: port, resolvePort: resolvePort)
        self.toggleCapture = toggleCapture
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
        // With keyboard navigation enabled, AppKit focuses the first sidebar button on open.
        if opening { window.makeFirstResponder(nil) }
        state.visible = true
    }

    /// On screen, not minimised.
    package var visible: Bool { state.visible && window?.isVisible == true && window?.isMiniaturized == false }

    package func showHome() {
        state.selection = .home
        show()
    }

    /// A previous denial cannot trigger another macOS microphone prompt.
    package func openMicrophoneSettings() {
        if !permissions.openSettings(.microphone) { showSettings(.main) }
    }

    package func showUpdates() {
        state.revealUpdates = true
        showSettings(.main)
    }

    package func showSettings(_ page: SettingsPage) {
        state.selection = .settings
        state.settingsPage = page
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
        // The window opens again with the task list folded.
        state.foldTasks()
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
        window.backgroundColor = NSColor(MainTheme.side)
        window.delegate = self
        window.identifier = NSUserInterfaceItemIdentifier("openhoot-main-window")
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = MainWindowPlacement.minimum
        let host = NSHostingView(
            rootView: MainWindowView(
                model: model, state: state, details: details, inputDevices: inputDevices,
                hotkey: hotkey,
                recordActions: recordActions, speechModels: speechModels,
                intentModels: intentModels, agents: agents, meter: meter,
                toggleCapture: toggleCapture,
                openDebug: openDebug, onboarding: onboardingFlow, permissions: permissions,
                send: send,
                finishOnboarding: { [weak self] in self?.finishOnboarding() },
                openHootInputTally: openHootInputTally, openHootInputHistory: openHootInputHistory,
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
