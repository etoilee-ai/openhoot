import AppKit
import OpenHootContracts
import OpenHootModelLibrary
import SwiftUI
import XCTest

@testable import OpenHootClient
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
final class SettingsPageTests: XCTestCase {
    private var home: URL!
    private var defaults: UserDefaults!
    private var arguments: [String: Any] = [:]
    private var suite = ""

    override func setUp() async throws {
        _ = NSApplication.shared
        home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        suite = "openhoot.settings.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    }

    override func tearDown() async throws {
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: home)
    }

    /// Overrides the language in memory only.
    private func speak(_ language: AppLanguage) {
        var localized = arguments
        localized[AppPreferences.languageKey] = language.rawValue
        UserDefaults.standard.setVolatileDomain(localized, forName: UserDefaults.argumentDomain)
    }

    // MARK: The page

    func testEveryPartAtTheWindowsUsualAndSmallestWidth() async throws {
        for (language, width) in [(AppLanguage.english, 1040), (.chinese, 1040), (.english, 880), (.chinese, 880)] {
            speak(language)
            let host = try host(await page(), width: CGFloat(width))
            try await waitForLayout(in: host) { accessibilityNode("update-check", in: host) != nil }
            for id in [
                "speaking.voice", "speaking.bottom", "speaking.cursor", "speaking.play", "dictation.proofreading",
                "dictation.keepRecordings", "app-icon.original", "app-icon.arc", "usage.sharing",
            ] {
                XCTAssertNotNil(accessibilityNode(id, in: host), id)
            }
            try renderPreview("settings-\(language.rawValue)-\(width)", in: host)
        }
    }

    func testWhatNeedsAttentionIsSaidOnThePage() async throws {
        for language in AppLanguage.allCases {
            speak(language)
            let permissions = await permissions([.microphone: .denied])
            permissions.openSettings(.accessibility)
            permissions.openSettings(.screenRecording)
            let updates = AppUpdates(currentVersion: "2027.1.4")
            updates.fail(AppText("无法连接更新服务器", "Could not connect to the update server"))
            let models = IntentModels(home: home)
            models.select(.claude)
            // Nothing is connected, no agent has reported, no microphone is there and no key is free.
            let host = try host(
                await page(
                    connected: false, inputs: .init(devices: [], defaultID: nil), permissions: permissions,
                    intentModels: models, updates: updates),
                width: 880)
            let repair = "permissions.screenRecording.repair"
            try await waitForLayout(in: host) { accessibilityNode(repair, in: host) != nil }
            let shown = texts(host)
            for text in [
                L10n.text("没有可用的系统默认输入设备", "No system default input is available"),
                L10n.text("正在连接核心…", "Connecting to the core…"),
                L10n.text("等你在系统设置里打开", "Waiting for System Settings"),
                L10n.text("无法连接更新服务器", "Could not connect to the update server"),
            ] {
                XCTAssertTrue(shown.contains { $0.contains(text) }, text)
            }
            try renderPreview("settings-attention-\(language.rawValue)", in: host)
        }
    }

    func testALongSentenceGoesUnderTheName() throws {
        func height(_ value: String) throws -> CGFloat {
            try host(SettingsLinkRow("Agent tasks", value: value) {}.frame(width: 480), width: 480).fittingSize.height
        }
        let short = try height("Codex default")
        XCTAssertEqual(short, 48, accuracy: 1)
        XCTAssertGreaterThan(
            try height("The saved choice of agent could not be read. Quit OpenHoot, check the file and open it again."),
            short + 16)
    }

    /// Every state of a permission, in the narrowest column the window has.
    func testPermissionsInEveryState() async throws {
        for language in AppLanguage.allCases {
            speak(language)
            // A prompt that is never answered here, and a check that ends with the test.
            let checking = DispatchSemaphore(value: 0)
            let asking = SystemPermissions(
                openURL: { _ in true },
                screenRecordingInNewLaunch: {
                    checking.wait()
                    return nil
                },
                requestMicrophone: {
                    try? await Task.sleep(for: .seconds(60))
                    return false
                }, readStatuses: { [:] })
            let requests = [PermissionKind.microphone, .screenRecording].map { kind in
                Task { await asking.request(kind) }
            }
            let reopen = SystemPermissions(
                openURL: { _ in true }, screenRecordingInNewLaunch: { true }, requestMicrophone: { false },
                readStatuses: { [.microphone: .denied] })
            await reopen.refresh().value
            reopen.openSettings(.accessibility)
            let unavailable = await permissions([.microphone: .granted])
            unavailable.openSettings(.microphone)
            unavailable.applyScreenRecordingRepairFailure(.resetFailed)
            let states = [await permissions([:]), asking, reopen, unavailable, await permissions()]
            let host = try host(
                VStack(spacing: 24) {
                    ForEach(states.indices, id: \.self) { index in
                        PermissionsSection(permissions: states[index], surface: "settings").settingsRows()
                    }
                }.padding(.vertical, 24), width: 576)
            let said = [
                L10n.text("允许使用麦克风", "Allow microphone"), L10n.text("等你在弹窗里选择", "Waiting for your answer"),
                L10n.text("正在检查录屏权限…", "Checking screen recording access…"),
                L10n.text("打开系统设置", "Open System Settings"), L10n.text("等你在系统设置里打开", "Waiting for System Settings"),
                L10n.text("已打开，重新打开 ", "On. Reopen "), L10n.text("重新申请权限…", "Request again…"),
                L10n.text("无法重置录屏权限", "Couldn’t reset screen recording access"), L10n.text("已开启", "On"),
            ]
            try await waitForLayout(in: host) {
                let shown = texts(host)
                return said.allSatisfy { text in shown.contains { $0.contains(text) } }
            }
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            try renderPreview("settings-permissions-\(language.rawValue)", in: host)
            for request in requests { request.cancel() }
            checking.signal()
        }
    }

    // MARK: While you speak

    func testChoosingADisplaySavesItAndKeepsTheEarlierSwitchUntilThen() async throws {
        speak(.english)
        defaults.set(true, forKey: AppPreferences.capsuleLiveTextKey)
        let host = try host(SpeakingDisplaySetting(defaults: defaults), width: 736)
        func selected(_ display: AppPreferences.SpeakingDisplay) -> Bool {
            accessibilityNode("speaking.\(display.rawValue)", in: host)?.isAccessibilitySelected?() == true
        }
        try await waitForLayout(in: host) { selected(.bottom) }
        XCTAssertFalse(selected(.voice))
        for display in [AppPreferences.SpeakingDisplay.cursor, .voice] {
            try press("speaking.\(display.rawValue)", in: host)
            try await waitForLayout(in: host) { selected(display) }
            XCTAssertEqual(AppPreferences.speakingDisplay(in: defaults), display)
            XCTAssertFalse(selected(.bottom))
        }
    }

    func testTheExampleSaysOneSentenceAndEndsWritten() {
        var step = SpeakingExample.first
        var seconds: [Double] = []
        var elapsed = Duration.zero
        while let lasts = step.lasts, let next = step.next {
            elapsed += lasts
            seconds.append(elapsed / .seconds(1))
            step = next
        }
        XCTAssertEqual(step, .written)
        for (at, expected) in zip(seconds, [0.6, 1.25, 2.45, 3.9]) { XCTAssertEqual(at, expected, accuracy: 0.001) }
        XCTAssertNil(SpeakingExample.written.next)

        for language in AppLanguage.allCases {
            speak(language)
            let whole = SpeakingExample.written.words.firm
            for step in [SpeakingExample.first, .more, .heard, .checking] {
                XCTAssertTrue(whole.hasPrefix(step.words.firm + step.words.loose))
            }
            // Without words on screen, none of them can be gray.
            XCTAssertNotEqual(SpeakingExample.first.note(.voice), SpeakingExample.first.note(.cursor))
            XCTAssertEqual(SpeakingExample.written.note(.voice), SpeakingExample.written.note(.cursor))
        }
        speak(.english)
        XCTAssertEqual(
            SpeakingExample.before + SpeakingExample.written.words.firm + SpeakingExample.after,
            "Please move the meeting to Friday and let the team know.")
    }

    func testTheExamplePlaysInTheChosenDisplayAndCloses() async throws {
        for language in AppLanguage.allCases {
            speak(language)
            for display in AppPreferences.SpeakingDisplay.allCases {
                AppPreferences.setSpeakingDisplay(display, in: defaults)
                let host = try host(
                    SpeakingDisplaySetting(defaults: defaults), width: language == .english ? 736 : 576)
                let height = host.fittingSize.height
                try press("speaking.play", in: host)
                try await waitForLayout(in: host) { host.fittingSize.height > height }
                host.setFrameSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                XCTAssertTrue(texts(host).contains { $0.contains(SpeakingExample.first.title) })
                try renderPreview("speaking-\(display.rawValue)-\(language.rawValue)", in: host)
                try press("speaking.close", in: host)
                try await waitForLayout(in: host) { accessibilityNode("speaking.close", in: host) == nil }
            }
        }
    }

    func testKeepingRecordingsIsOffUntilSwitchedOn() async throws {
        speak(.english)
        let host = try host(await page(), width: 1040)
        let id = "dictation.keepRecordings"
        try await waitForLayout(in: host) { accessibilityNode(id, in: host) != nil }
        XCTAssertFalse(AppPreferences.keepsRecordings(in: defaults))
        try press(id, in: host)
        XCTAssertTrue(AppPreferences.keepsRecordings(in: defaults))
        try await waitForLayout(in: host) {
            let value: Any? = accessibilityNode(id, in: host)?.accessibilityValue?()
            return (value as? NSNumber)?.boolValue == true
        }
        try press(id, in: host)
        XCTAssertFalse(AppPreferences.keepsRecordings(in: defaults))
    }

    // MARK: The pages behind AI models

    func testSubscriptionPage() async throws {
        for language in AppLanguage.allCases {
            speak(language)
            let host = try host(
                subpage(.subscription) {
                    SubscriptionSettingsView(
                        snapshot: Self.agents, traces: [:], inUse: .codex, use: { _ in }, connect: { _ in })
                }, width: 880)
            XCTAssertTrue(texts(host).contains { $0.contains(L10n.text("正在使用", "In use")) })
            try renderPreview("settings-subscription-\(language.rawValue)", in: host)
        }
    }

    func testModelPages() async throws {
        for language in AppLanguage.allCases {
            speak(language)
            let speech = try host(
                subpage(.transcription) { TranscriptionModelSettings(models: speechModels()) }, width: 880,
                height: 1400)
            try press("dictation.advanced", in: speech)
            try await waitForLayout(in: speech) { accessibilityNode("dictation.polishModel", in: speech) != nil }
            try renderPreview("settings-dictation-\(language.rawValue)", in: speech)

            let models = IntentModels(home: home)
            models.select(.codex)
            models.fetchCatalog = { _, _ in [.init(id: "default", name: "Default")] }
            let intent = try host(subpage(.intentDetection) { IntentModelSettingsView(models: models) }, width: 880)
            try await waitForLayout(in: intent) { accessibilityNode("agentModel.effort", in: intent) != nil }
            try renderPreview("settings-intent-\(language.rawValue)", in: intent)

            let changed = ExecutorsSnapshot(
                preferred: .claude,
                executors: [
                    .init(
                        id: .claude, state: .ready,
                        taskModel: .init(
                            defaultModel: "sonnet", selected: "opus", defaultEffort: "default",
                            tuning: .init(effort: "high")))
                ], storageError: "The saved choice of agent could not be written.")
            let tasks = try host(
                subpage(.taskExecution) {
                    TaskModelSettingsView(
                        overlay: overlay(agents: changed), fetchCatalog: { _, _ in [.init(id: "opus", name: "Opus")] },
                        send: { _ in })
                }, width: 880)
            try await waitForLayout(in: tasks) { accessibilityNode("taskModel.restore", in: tasks) != nil }
            XCTAssertTrue(texts(tasks).contains { $0.contains("could not be written") })
            try renderPreview("settings-tasks-\(language.rawValue)", in: tasks)
        }
    }

    // MARK: In the window

    func testAPageOpensAtItsTopAndGoesBackToWhereItWasOpened() async throws {
        speak(.english)
        let state = MainWindowState()
        state.visible = true
        state.selection = .settings
        let host = try host(await window(state), width: 1040, height: 720)
        func offset() -> CGFloat {
            scrollView(in: host)?.contentView.bounds.minY ?? -1
        }
        try await waitForLayout(in: host) { offset() == 0 }
        try renderPreview("settings-window", in: host)

        state.revealUpdates = true
        try await waitForLayout(in: host) { offset() > 600 }
        XCTAssertFalse(state.revealUpdates)

        // Where the back button is drawn: the offscreen tree leaves out what scrolls.
        let back = NSPoint(x: MainTheme.pageInset + 20, y: MainTopBar.height + PageMetrics.top + 10)
        func backButton() -> AnyObject? {
            let node = control(at: back, in: host)
            return node?.accessibilityIdentifier?() == "settings.back" ? node : nil
        }
        state.settingsPage = .intentDetection
        try await waitForLayout(in: host) { offset() == 0 && backButton() != nil }
        try renderPreview("settings-window-intent", in: host)
        XCTAssertEqual(try XCTUnwrap(backButton()).accessibilityPerformPress?(), true)
        XCTAssertEqual(state.settingsPage, .main)
        try await waitForLayout(in: host) { offset() > 300 }
        XCTAssertNil(backButton())
        try renderPreview("settings-window-back", in: host)

        // Check for Updates in the menu, while one of the pages is open.
        state.settingsPage = .subscription
        try await waitForLayout(in: host) { offset() == 0 && backButton() != nil }
        state.revealUpdates = true
        state.settingsPage = .main
        try await waitForLayout(in: host) { offset() > 600 }
        XCTAssertFalse(state.revealUpdates)
        try renderPreview("settings-window-updates", in: host)

        // From the top bar, Settings opens at its top.
        state.settingsPage = .subscription
        try await waitForLayout(in: host) { offset() == 0 && backButton() != nil }
        state.open(.settings)
        try await waitForLayout(in: host) { offset() == 0 && backButton() == nil }
    }

    // MARK: Synthetic parts

    private static let agents = ExecutorsSnapshot(
        preferred: .codex,
        executors: [
            .init(id: .codex, state: .ready, taskModel: .init(defaultModel: "default")),
            .init(id: .claude, state: .signedOut, taskModel: .init(defaultModel: "sonnet")),
        ])

    private static let microphones = AudioInputSnapshot(
        devices: [
            .init(uid: "built-in", objectID: 1, name: "MacBook Pro Microphone"),
            .init(uid: "desk", objectID: 2, name: "Desk Microphone"),
        ], defaultID: 1)

    private func overlay(connected: Bool = true, agents: ExecutorsSnapshot = agents) -> ActivityOverlayModel {
        let model = ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        model.setConnected(connected)
        if connected { model.apply(.executors(agents)) }
        return model
    }

    private func permissions(
        _ read: [PermissionKind: PermissionStatus] = [
            .microphone: .granted, .accessibility: .granted, .screenRecording: .granted,
        ]
    ) async -> SystemPermissions {
        let permissions = SystemPermissions(
            openURL: { _ in true }, screenRecordingInNewLaunch: { nil }, requestMicrophone: { false },
            readStatuses: { read })
        await permissions.refresh(checkForReopen: false).value
        return permissions
    }

    private func speechModels() -> TranscriptionModels {
        TranscriptionModels(
            library: SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"]))
    }

    private func intentModels() -> IntentModels {
        let models = IntentModels(home: home)
        models.select(.codex)
        return models
    }

    private func latest() -> AppUpdates {
        let updates = AppUpdates(currentVersion: "2027.1.4")
        updates.onCheck = {}
        updates.check()
        updates.finishChecking()
        return updates
    }

    private func page(
        connected: Bool = true, inputs: AudioInputSnapshot? = nil, permissions: SystemPermissions? = nil,
        intentModels: IntentModels? = nil, updates: AppUpdates? = nil
    ) async throws -> some View {
        let sharing = try UsageSharingTests.previewSharing(defaults: defaults)
        let granted = await self.permissions()
        return VStack(alignment: .leading, spacing: PageMetrics.titleGap) {
            PageHeader(title: MainSection.settings.title)
            MainSettingsView(
                model: overlay(connected: connected), inputs: inputs ?? Self.microphones,
                hotkey: HotkeyMonitor(defaults: defaults), speechModels: speechModels(),
                intentModels: intentModels ?? self.intentModels(), openDebug: {},
                permissions: permissions ?? granted,
                launchAtLogin: LaunchAtLoginModel((read: { .on }, write: { _ in })), openPage: { _ in })
        }
        .padding(.horizontal, MainTheme.pageInset).padding(.vertical, PageMetrics.top)
        .environment(updates ?? latest()).environment(sharing)
    }

    private func subpage(_ page: SettingsPage, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: PageMetrics.titleGap) {
            SettingsBreadcrumb(title: page.title) {}
            content()
        }
        .padding(.horizontal, MainTheme.pageInset).padding(.vertical, PageMetrics.top)
    }

    private func window(_ state: MainWindowState) async -> some View {
        MainWindowView(
            model: overlay(), state: state, details: CaptureDetailStore(port: 1), inputDevices: AudioInputDevices(),
            hotkey: HotkeyMonitor(defaults: defaults), recordActions: RecordActions(), speechModels: speechModels(),
            intentModels: intentModels(), agents: InstalledAgents(home: home, application: { _ in nil }),
            meter: LevelMeter(), toggleCapture: {}, openDebug: {}, onboarding: OnboardingFlow(),
            permissions: await permissions(), send: { _ in }, finishOnboarding: {}
        )
        .environment(latest())
    }

    private var windows: [NSWindow] = []

    /// The view in a window that is never shown, as high as its content unless a height is given.
    private func host(_ view: some View, width: CGFloat, height: CGFloat? = nil) throws -> NSHostingView<AnyView> {
        let host = NSHostingView(
            rootView: AnyView(
                view.frame(width: width, height: height, alignment: .top).fixedSize(
                    horizontal: false, vertical: height == nil
                )
                .font(.system(size: 14)).foregroundStyle(MainTheme.text).background(MainTheme.panel)
                .tint(MainTheme.accent).defaultAppStorage(defaults).environment(\.colorScheme, .light)
                .environment(\.forceReduceMotion, true).environment(\.accessibilityEnabled, true)))
        host.appearance = NSAppearance(named: .aqua)
        host.sizingOptions = height == nil ? [.intrinsicContentSize] : []
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: .init(width: width, height: height ?? host.fittingSize.height)),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        windows.append(window)
        addTeardownBlock { @MainActor in window.contentView = nil }
        return host
    }

    private func press(_ id: String, in host: NSView) throws {
        XCTAssertEqual(try XCTUnwrap(accessibilityNode(id, in: host), id).accessibilityPerformPress?(), true)
    }

    /// The control drawn at a point, counted from the top left.
    private func control(at point: NSPoint, in host: NSView) -> AnyObject? {
        guard let window = host.window else { return nil }
        return host.accessibilityHitTest(window.convertPoint(toScreen: host.convert(point, to: nil))) as AnyObject?
    }

    private func texts(_ node: AnyObject) -> [String] {
        let label: String? = node.accessibilityLabel?()
        let value: Any? = node.accessibilityValue?()
        return [label, value as? String].compactMap { $0 }
            + (node.accessibilityChildren?() ?? []).flatMap { texts($0 as AnyObject) }
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }
}
