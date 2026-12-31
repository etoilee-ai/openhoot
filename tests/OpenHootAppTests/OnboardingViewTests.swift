import AppKit
import SwiftUI
import Synchronization
import XCTest

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootModelLibrary
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
final class OnboardingViewTests: XCTestCase {
    private static let wide = CGSize(width: 1080, height: 740)
    private static let minimum = CGSize(width: 800, height: 560)

    /// Keep both the current process and the new-launch probe independent of the host Mac.
    private final class PermissionReadings: Sendable {
        let enabled = Mutex<[PermissionKind]>([])
        let afterReopen = Mutex(false)
        let opened = Mutex<[URL]>([])
        let afterNextSnapshot = Mutex<(@Sendable () -> Void)?>(nil)

        @MainActor func makePermissions() -> SystemPermissions {
            SystemPermissions(
                openURL: { url in
                    self.opened.withLock { $0.append(url) }
                    return true
                },
                screenRecordingInNewLaunch: { self.afterReopen.withLock { $0 } },
                requestMicrophone: {
                    self.enabled.withLock { $0.append(.microphone) }
                    return true
                },
                readStatuses: {
                    let snapshot = self.enabled.withLock { granted in
                        Dictionary(
                            uniqueKeysWithValues: PermissionKind.allCases.map {
                                ($0, granted.contains($0) ? PermissionStatus.granted : .notAsked)
                            })
                    }
                    let afterSnapshot = self.afterNextSnapshot.withLock { callback in
                        defer { callback = nil }
                        return callback
                    }
                    afterSnapshot?()
                    return snapshot
                })
        }
    }

    private func assertCannotAdvance(in host: NSView) {
        XCTAssertNil(accessibilityNode("onboarding.next", in: host))
        XCTAssertNil(accessibilityNode("onboarding.later", in: host))
    }

    func testModelProgressIsReadOnly() throws {
        let host = NSHostingView(
            rootView: OnboardingModelProgress(status: .downloading(47))
                .frame(width: 240, height: 40).background(MainTheme.panel)
                .environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: host.fittingSize),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let progress = try XCTUnwrap(accessibilityNode("onboarding.models", in: host))
        let label: String? = progress.accessibilityLabel?()
        let value: Any? = progress.accessibilityValue?()
        XCTAssertTrue([label, value as? String].compactMap { $0 }.contains { $0.contains("47%") })
        XCTAssertNotEqual(progress.accessibilityRole?(), .button)
        XCTAssertNotEqual(progress.accessibilityPerformPress?(), true)
        if ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil {
            try renderPreview("setup-model-progress", in: host)
        }
    }

    func testWideLanguage() async throws {
        try await visitSteps(size: Self.wide, only: .language)
    }

    func testWideDictation() async throws {
        try await visitSteps(size: Self.wide, only: .openHootInput)
    }

    func testWideVoiceAssistant() async throws {
        try await visitSteps(size: Self.wide, only: .openHootTask)
    }

    func testWideDeferredSetup() async throws {
        try await visitSteps(size: Self.wide, only: .setup)
    }

    func testWideSharingChoiceSurvivesBack() async throws {
        try await visitSteps(size: Self.wide, only: .setup, revisitSubscription: true)
    }

    func testChineseLanguage() async throws {
        try await visitSteps(size: Self.wide, language: .chinese, only: .language)
    }

    func testChineseDictation() async throws {
        try await visitSteps(size: Self.wide, language: .chinese, only: .openHootInput)
    }

    func testChineseVoiceAssistant() async throws {
        try await visitSteps(size: Self.wide, language: .chinese, only: .openHootTask)
    }

    func testChineseDeferredSetup() async throws {
        try await visitSteps(size: Self.wide, language: .chinese, only: .setup)
    }

    func testChineseSharingChoiceSurvivesBack() async throws {
        try await visitSteps(size: Self.wide, language: .chinese, only: .setup, revisitSubscription: true)
    }

    func testMinimumWindowStepsAndDeferredSetup() async throws {
        try await visitSteps(size: Self.minimum)
    }

    func testMinimumChineseLanguage() async throws {
        try await visitSteps(size: Self.minimum, language: .chinese, only: .language)
    }

    func testMinimumChineseDictation() async throws {
        try await visitSteps(size: Self.minimum, language: .chinese, only: .openHootInput)
    }

    func testMinimumChineseVoiceAssistant() async throws {
        try await visitSteps(size: Self.minimum, language: .chinese, only: .openHootTask)
    }

    func testMinimumChineseDeferredSetup() async throws {
        try await visitSteps(size: Self.minimum, language: .chinese, only: .setup)
    }

    func testLanguageStepSwitchesAnActiveDownloadOnlyOnNext() async throws {
        let suite = "openhoot.language.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.appending(path: suite)
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let session = ModelDownloadFixture.session([.init("a", finish: false), .init("", status: 503)])
        defer {
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let models = TranscriptionModels(library: library, session: session)
        models.prepareForLaunch(onboarding: true, defaults: defaults)
        let flow = OnboardingFlow()
        let readings = PermissionReadings()
        let permissions = readings.makePermissions()
        let view = OnboardingView(
            flow: flow, model: readyModel(), hotkey: HotkeyMonitor(defaults: defaults), meter: LevelMeter(),
            permissions: permissions, speechModels: models,
            agents: InstalledAgents(home: home, application: { _ in nil }),
            send: { _ in XCTFail() }, choose: { _ in XCTFail() }, finish: { _ in XCTFail() }
        )
        .environment(\.forceReduceMotion, true).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.wide), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func press(_ id: String) throws {
            let button = try XCTUnwrap(accessibilityNode("onboarding." + id, in: host))
            XCTAssertEqual(button.accessibilityPerformPress?(), true)
        }
        try await waitForLayout(in: host) {
            ModelDownloadFixture.requests.count == 1 && accessibilityNode("onboarding.models", in: host) != nil
        }
        try press("language.zh")
        try await waitForLayout(in: host) { models.onboardingLanguage == .chinese }
        XCTAssertEqual(permissions.status(.microphone), .notAsked)
        XCTAssertTrue(readings.opened.withLock { $0.isEmpty })
        XCTAssertTrue(readings.enabled.withLock { $0.isEmpty })
        XCTAssertEqual(models.busyID, LocalSpeechModel.parakeetEnglishQ4)
        XCTAssertEqual(try library.dictationSettings().language, .english)
        if ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil {
            try renderPreview("setup-language-draft", in: host)
        }
        try press("next")
        try await waitForLayout(in: host) {
            models.failedID == LocalSpeechModel.qwen17Q4 && accessibilityNode("onboarding.authorize", in: host) != nil
        }
        XCTAssertEqual(try library.dictationSettings().language, .chinese)
        XCTAssertEqual(flow.practice, .openHootInput)
        XCTAssertEqual(permissions.status(.microphone), .notAsked)
        try press("back")
        try await waitForLayout(in: host) { accessibilityNode("onboarding.language.zh", in: host) != nil }
        XCTAssertNil(models.onboardingLanguage)
        XCTAssertEqual(models.dictation.language, .chinese)
        try press("next")
        XCTAssertEqual(ModelDownloadFixture.requests.count, 2)
        XCTAssertNil(models.busyID)
    }

    // Wait for the real key highlight separately from permission checks and setup.
    func testWideShortcutFeedback() async throws {
        try await visitSteps(size: Self.wide, practiceKey: .standard)
    }

    func testChineseShortcutFeedback() async throws {
        try await visitSteps(size: Self.wide, language: .chinese, practiceKey: .standard)
    }

    func testMinimumWindowShortcutFeedback() async throws {
        try await visitSteps(size: Self.minimum, practiceKey: .standard)
    }

    private static let ready = ExecutorsSnapshot(preferred: .codex, executors: [.init(id: .codex, state: .ready)])

    private func readyModel() -> ActivityOverlayModel {
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        model.setConnected(true)
        model.apply(.executors(Self.ready))
        return model
    }

    func testReadySubscriptionRequiresContinuousReadiness() throws {
        let model = readyModel()
        let original = try XCTUnwrap(model.readySubscription(.codex))
        model.apply(.executors(Self.ready))
        XCTAssertEqual(model.readySubscription(.codex), original)
        model.apply(.executors(.init(preferred: .codex, executors: [.init(id: .codex, state: .checking)])))
        XCTAssertNil(model.readySubscription(.codex))
        model.apply(.executors(Self.ready))
        XCTAssertNotEqual(try XCTUnwrap(model.readySubscription(.codex)), original)
    }

    func testOnlyVisibleConnectDialogFinishesAfterSuccess() async throws {
        var completions: [Int] = []
        func dialog(_ visit: Int, model: ActivityOverlayModel) -> some View {
            AgentConnectDialog(
                id: .codex, model: model,
                send: { _ in XCTFail("Already signed in") }, close: {}, later: {},
                connected: { ready in
                    XCTAssertEqual(ready, model.readySubscription(.codex))
                    completions.append(visit)
                }
            )
            .id(visit)
            .environment(\.forceReduceMotion, true).environment(\.accessibilityEnabled, true)
        }
        func showsSuccess(_ node: AnyObject) -> Bool {
            if node.accessibilityLabel?() == L10n.text("已连接", "Connected") { return true }
            return (node.accessibilityChildren?() ?? []).contains { showsSuccess($0 as AnyObject) }
        }
        let host = NSHostingView(rootView: dialog(1, model: readyModel()))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.wide), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await waitForLayout(in: host) { showsSuccess(host) }
        XCTAssertTrue(completions.isEmpty)
        // Reopen the same agent before the first success animation finishes.
        let model = readyModel()
        host.rootView = dialog(2, model: model)
        try await waitForLayout(in: host) { showsSuccess(host) }
        model.setConnected(false)
        try await waitForLayout(in: host) { !showsSuccess(host) }
        // Reconnecting retains the previous agent list until the new helper reports in.
        model.setConnected(true)
        XCTAssertNil(model.executorSessionID)
        try await Task.sleep(for: .milliseconds(1350))
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(showsSuccess(host))
        XCTAssertTrue(completions.isEmpty)

        model.apply(.executors(Self.ready))
        try await waitForLayout(in: host) { showsSuccess(host) }
        try await waitForLayout(in: host, timeout: .seconds(3)) { completions.contains(2) }
        XCTAssertEqual(completions, [2])
    }

    func testDeferringSignInIgnoresLateSuccessDuringPermissionCheck() async throws {
        try await checkSubscription(.deferredSignIn)
    }

    func testReadySubscriptionWaitsForRestoredAndRevokedPermissions() async throws {
        try await checkSubscription(.permissionChanges)
    }

    func testReadySubscriptionCancelsCompletionOnBackAndReconnect() async throws {
        try await checkSubscription(.interruptedCompletion)
    }

    private enum SubscriptionScenario {
        case deferredSignIn
        case permissionChanges
        case interruptedCompletion
    }

    private func checkSubscription(_ scenario: SubscriptionScenario) async throws {
        let deferringSignIn = scenario == .deferredSignIn
        let suite = "openhoot.setup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let flow = OnboardingFlow()
        flow.resume(at: OnboardingFlow.Step.setup.rawValue)
        let sharing = try UsageSharingTests.previewSharing(defaults: defaults)
        let model = readyModel()
        if deferringSignIn {
            model.apply(.executors(.init(preferred: .codex, executors: [.init(id: .codex, state: .signingIn)])))
        }
        let readings = PermissionReadings()
        readings.enabled.withLock {
            $0 = scenario == .permissionChanges ? PermissionKind.requiredForDictation : PermissionKind.allCases
        }
        let permissions = readings.makePermissions()
        var selected: [ExecutorsSnapshot.ID] = []
        var cancelled = false
        var completed = 0
        let view = OnboardingView(
            flow: flow, model: model, hotkey: HotkeyMonitor(defaults: defaults), meter: LevelMeter(),
            permissions: permissions,
            speechModels: TranscriptionModels(
                library: SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"))),
            agents: InstalledAgents(home: home, application: { _ in nil }),
            send: {
                guard deferringSignIn, case .executorCancel(.codex) = $0 else { return XCTFail("Unexpected request") }
                cancelled = true
            },
            choose: { selected.append($0) },
            finish: { deferred in
                XCTAssertEqual(deferred, deferringSignIn)
                completed += 1
            }
        )
        .environment(sharing)
        .environment(\.forceReduceMotion, true).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.wide), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        // A saved final page must not offer either exit while the first snapshot is pending.
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(permissions.known)
        assertCannotAdvance(in: host)
        if deferringSignIn {
            try await waitForLayout(in: host) { accessibilityNode("onboarding.next", in: host) != nil }
            let connect = try XCTUnwrap(accessibilityNode("onboarding.next", in: host))
            XCTAssertEqual(connect.accessibilityPerformPress?(), true)
            try await waitForLayout(in: host) { accessibilityNode("subscription.later", in: host) != nil }
            try await whileValidating(button: "subscription.later") {
                XCTAssertTrue(cancelled)
                try await waitForLayout(in: host) {
                    accessibilityNode("subscription.later", in: host) == nil
                        && accessibilityNode("onboarding.next", in: host)?.isAccessibilityEnabled?() == false
                }
                model.apply(.executors(Self.ready))
                host.layoutSubtreeIfNeeded()
                XCTAssertTrue(selected.isEmpty)
                XCTAssertEqual(completed, 0)
                XCTAssertFalse(sharing.enabled)
            }
            try await waitForLayout(in: host) { completed == 1 }
            XCTAssertTrue(selected.isEmpty)
            XCTAssertTrue(sharing.enabled)
            return
        }

        if scenario == .interruptedCompletion {
            try await waitForLayout(in: host) { accessibilityNode("onboarding.later", in: host) != nil }
            // Going back cancels the original completion, even if the same step is shown again.
            try await whileValidating {
                let back = try XCTUnwrap(accessibilityNode("onboarding.back", in: host))
                XCTAssertEqual(back.accessibilityPerformPress?(), true)
                try await waitForLayout(in: host) { accessibilityNode("onboarding.later", in: host) == nil }
                let next = try XCTUnwrap(accessibilityNode("onboarding.next", in: host))
                XCTAssertEqual(next.accessibilityPerformPress?(), true)
                try await waitForLayout(in: host) { accessibilityNode("onboarding.later", in: host) != nil }
            }
            XCTAssertTrue(selected.isEmpty)
            XCTAssertEqual(completed, 0)

            // Even an identical ready snapshot belongs to a different helper session.
            func canStart() -> Bool? {
                accessibilityNode("onboarding.next", in: host)?.isAccessibilityEnabled?()
            }
            try await whileValidating {
                try await waitForLayout(in: host) { canStart() == false }
                let previous = try XCTUnwrap(model.executorSessionID)
                model.setConnected(false)
                model.setConnected(true)
                model.apply(.executors(Self.ready))
                XCTAssertNotEqual(previous, model.executorSessionID)
            }
            try await waitForLayout(in: host) { canStart() == true }
            XCTAssertTrue(selected.isEmpty)
            XCTAssertEqual(completed, 0)
            XCTAssertFalse(sharing.enabled)
            return
        }

        try await waitForLayout(in: host) {
            flow.practice == .openHootTask && accessibilityNode("onboarding.authorize", in: host) != nil
        }
        assertCannotAdvance(in: host)
        readings.enabled.withLock { $0 = PermissionKind.allCases }
        await permissions.refresh().value
        try await waitForLayout(in: host) { accessibilityNode("onboarding.next", in: host) != nil }
        // A stale Continue button must recheck the switch even before the app becomes active.
        readings.enabled.withLock { $0 = PermissionKind.requiredForDictation }
        let oldNext = try XCTUnwrap(accessibilityNode("onboarding.next", in: host))
        XCTAssertEqual(oldNext.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { accessibilityNode("onboarding.authorize", in: host) != nil }
        XCTAssertEqual(flow.practice, .openHootTask)
        assertCannotAdvance(in: host)
        readings.enabled.withLock { $0 = PermissionKind.allCases }
        await permissions.refresh().value
        try await waitForLayout(in: host) { accessibilityNode("onboarding.next", in: host) != nil }
        let next = try XCTUnwrap(accessibilityNode("onboarding.next", in: host))
        XCTAssertEqual(next.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { accessibilityNode("onboarding.later", in: host) != nil }

        // Pause just the detached read started by the button. An activation refresh can
        // then publish a newer answer before the cancelled read returns its stale snapshot.
        func whileValidating(
            button: String = "onboarding.next",
            snapshot: [PermissionKind] = PermissionKind.allCases, _ change: () async throws -> Void
        ) async throws {
            // Finish the permission refresh triggered by entering this step first.
            await permissions.refresh().value
            readings.enabled.withLock { $0 = snapshot }
            let paused = Mutex(false)
            let resume = DispatchSemaphore(value: 0)
            defer { resume.signal() }
            readings.afterNextSnapshot.withLock { callback in
                callback = {
                    paused.withLock { $0 = true }
                    XCTAssertEqual(resume.wait(timeout: .now() + 3), .success)
                }
            }
            let action = try XCTUnwrap(accessibilityNode(button, in: host))
            XCTAssertEqual(action.accessibilityPerformPress?(), true)
            try await waitForLayout(in: host) { paused.withLock { $0 } }
            try await change()
        }

        try await whileValidating {
            readings.enabled.withLock { $0 = [.microphone] }
            await permissions.refresh().value
        }
        try await waitForLayout(in: host) {
            flow.practice == .openHootInput && accessibilityNode("onboarding.authorize", in: host) != nil
        }
        assertCannotAdvance(in: host)
        XCTAssertTrue(selected.isEmpty)
        XCTAssertEqual(completed, 0)
        XCTAssertFalse(sharing.enabled)

        readings.enabled.withLock { $0 = PermissionKind.allCases }
        await permissions.refresh().value
        // Both practice pages have Back and Continue. Wait for the new permission
        // row so we never press the previous page’s button during a layout pass.
        for permission in [PermissionKind.microphone, .screenRecording] {
            try await waitForLayout(in: host) {
                accessibilityNode("onboarding.permission.\(permission.rawValue)", in: host) != nil
                    && accessibilityNode("onboarding.next", in: host) != nil
            }
            XCTAssertNotNil(accessibilityNode("onboarding.back", in: host))
            let action = try XCTUnwrap(accessibilityNode("onboarding.next", in: host))
            XCTAssertEqual(action.accessibilityPerformPress?(), true)
        }
        try await waitForLayout(in: host) { accessibilityNode("onboarding.later", in: host) != nil }
        XCTAssertTrue(flow.permissionRows.isEmpty)
        func assertNoPermissionLabels(in node: AnyObject) {
            let label: String? = node.accessibilityLabel?()
            let value: Any? = node.accessibilityValue?()
            for text in [label, value as? String].compactMap({ $0 }) {
                XCTAssertNotEqual(text, L10n.text("权限", "Permissions"))
                XCTAssertFalse(text.contains(L10n.text("还差：", "Still needed: ")))
                XCTAssertFalse(PermissionKind.allCases.contains { $0.title == text })
            }
            for child in node.accessibilityChildren?() ?? [] { assertNoPermissionLabels(in: child as AnyObject) }
        }
        assertNoPermissionLabels(in: host)
        XCTAssertFalse(sharing.enabled)

        try await whileValidating(snapshot: [.microphone]) {
            readings.enabled.withLock { $0 = PermissionKind.allCases }
            await permissions.refresh().value
        }
        try await waitForLayout(in: host) { completed == 1 }
        XCTAssertEqual(selected, [.codex])
        XCTAssertTrue(sharing.enabled)
    }

    func testCustomDictationKeys() async throws {
        try await visitSteps(size: Self.wide, language: .chinese, practiceKey: .modifierTap(keyCode: FunctionKey.code))
        try await visitSteps(
            size: Self.wide, language: .chinese, practiceKey: .combination(keyCode: 49, modifiers: [.control, .option]))
    }

    // Visit every step at minimum size. At full size, check each localized page and its transition separately.
    private func visitSteps(
        size: CGSize, language: AppLanguage = .english, only: OnboardingFlow.Step? = nil,
        practiceKey: CaptureShortcut? = nil, revisitSubscription: Bool = false
    ) async throws {
        let previews = ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil
        let suffix = language == .english ? "" : "-zh-Hans"
        let previous = UserDefaults.standard.string(forKey: AppPreferences.languageKey)
        UserDefaults.standard.set(language.rawValue, forKey: AppPreferences.languageKey)
        defer { UserDefaults.standard.set(previous, forKey: AppPreferences.languageKey) }
        let suite = "openhoot.setup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: home) }
        let models = TranscriptionModels(
            library: SpeechModelLibrary(
                home: home, hubCache: home.appending(path: "cache"), systemLanguages: [language.rawValue]))
        let readings = PermissionReadings()
        let flow = OnboardingFlow()
        let start = only ?? (practiceKey == nil ? .language : .openHootInput)
        flow.resume(at: start.rawValue)
        if start == .openHootTask {
            readings.enabled.withLock { $0 = PermissionKind.requiredForDictation }
        } else if start == .setup {
            readings.enabled.withLock { $0 = PermissionKind.allCases }
        }
        let permissions = readings.makePermissions()
        // A normal visit to the final page already has the grants from both practice steps.
        // checkSubscription exercises a relaunch with the first permission snapshot still pending.
        if start == .setup { await permissions.refresh().value }
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        let sharing = try UsageSharingTests.previewSharing(defaults: defaults)
        var bindings = CaptureShortcuts.standard
        bindings.openHootInput = practiceKey ?? .standard
        bindings.save(in: defaults)
        var checks = 0
        let unchecked = ExecutorsSnapshot(preferred: .codex, executors: [.init(id: .codex, state: .unchecked)])
        if size == Self.wide {
            model.setConnected(true)
            model.apply(.executors(unchecked))
        }
        var completed = 0
        let view = OnboardingView(
            flow: flow, model: model, hotkey: HotkeyMonitor(defaults: defaults), meter: LevelMeter(),
            permissions: permissions, speechModels: models,
            agents: InstalledAgents(home: home, application: { _ in nil }),
            send: { message in
                guard case .executorsCheck(nil) = message, flow.isLastStep else {
                    return XCTFail("Only the final step can check for installed agents")
                }
                checks += 1
            },
            choose: { _ in XCTFail("Deferring setup must keep the current agent") },
            finish: { deferred in
                XCTAssertTrue(deferred)
                completed += 1
            }
        )
        .font(.system(size: 14)).foregroundStyle(MainTheme.text).background(MainTheme.side)
        .environment(sharing)
        .environment(\.colorScheme, .light).environment(\.forceReduceMotion, true).environment(
            \.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        if start == .language {
            try await waitForLayout(in: host) { accessibilityNode("onboarding.language.en", in: host) != nil }
            XCTAssertTrue(flow.isLanguageStep)
            XCTAssertEqual(permissions.status(.microphone), .notAsked)
            XCTAssertNil(accessibilityNode("onboarding.back", in: host))
            XCTAssertNil(accessibilityNode("onboarding.authorize", in: host))
            XCTAssertNil(accessibilityNode("onboarding.permission.microphone", in: host))
            let nextLanguage = try XCTUnwrap(accessibilityNode("onboarding.next", in: host))
            XCTAssertEqual(
                nextLanguage.accessibilityLabel?() ?? nextLanguage.accessibilityTitle?(), L10n.text("下一步", "Next"))
            if previews {
                try renderPreview("setup-\(Int(size.width))-1" + suffix, in: host)
            }
            XCTAssertEqual(nextLanguage.accessibilityPerformPress?(), true)
            XCTAssertNil(models.onboardingLanguage)
            if only == .language {
                try await waitForLayout(in: host) { accessibilityNode("onboarding.authorize", in: host) != nil }
                XCTAssertEqual(flow.practice, .openHootInput)
                XCTAssertEqual(checks, 0)
                return
            }
        }
        let steps: [OnboardingFlow.Step] = only.map { [$0] } ?? [.openHootInput, .openHootTask, .setup]
        for step in steps {
            if step != .setup {
                // Let the view's initial permission read expose the button before the simulated click.
                try await waitForLayout(in: host) {
                    flow.step == step.rawValue && accessibilityNode("onboarding.authorize", in: host) != nil
                }
                assertCannotAdvance(in: host)
                if previews, size == Self.wide, practiceKey == nil {
                    let name = step == .openHootInput ? "setup-dictation" : "setup-screen-recording"
                    try renderPreview(name + suffix, in: host)
                }
                if let key = practiceKey {
                    func keyLabel() -> String? {
                        accessibilityNode("onboarding.keyboard", in: host)?.accessibilityLabel?()
                    }
                    let released = key.title.text + " " + L10n.text("已松开", "Released")
                    let pressed = key.title.text + " " + L10n.text("已按下", "Pressed")
                    XCTAssertEqual(keyLabel(), released)
                    if key != .standard {
                        let name = key == .modifierTap(keyCode: FunctionKey.code) ? "setup-fn" : "setup-chord"
                        if previews { try renderPreview(name + suffix, in: host) }
                        return
                    }
                    flow.pressed(second: false)
                    try await waitForLayout(in: host) { keyLabel() == pressed }
                    if previews, size == Self.wide { try renderPreview("setup-pressed" + suffix, in: host) }
                    flow.releaseShortcut()
                    try await waitForLayout(in: host) { keyLabel() == released }
                    assertCannotAdvance(in: host)
                    XCTAssertEqual(checks, 0)
                    XCTAssertEqual(completed, 0)
                    XCTAssertFalse(sharing.enabled)
                    return
                }
                if step == .openHootInput {
                    let microphone = try XCTUnwrap(accessibilityNode("onboarding.authorize", in: host))
                    XCTAssertEqual(microphone.accessibilityPerformPress?(), true)
                    try await waitForLayout(in: host) {
                        permissions.status(.microphone) == .granted && flow.asking == nil
                            && accessibilityNode("onboarding.authorize", in: host) != nil
                    }
                    await permissions.refresh().value
                    host.layoutSubtreeIfNeeded()
                    assertCannotAdvance(in: host)
                    XCTAssertEqual(readings.opened.withLock { $0 }, [])
                    XCTAssertEqual(permissions.status(.accessibility), .notAsked)
                    XCTAssertNil(accessibilityNode("onboarding.practiceHint", in: host))
                    if previews, size == Self.wide { try renderPreview("setup-accessibility" + suffix, in: host) }
                    let accessibility = try XCTUnwrap(accessibilityNode("onboarding.authorize", in: host))
                    XCTAssertEqual(accessibility.accessibilityPerformPress?(), true)
                    try await waitForLayout(in: host) { permissions.status(.accessibility) == .waiting }
                    XCTAssertEqual(readings.opened.withLock { $0 }, [PermissionKind.accessibility.settingsURL])
                    readings.enabled.withLock { $0 = PermissionKind.requiredForDictation }
                } else {
                    XCTAssertNil(accessibilityNode("onboarding.keyboard", in: host))
                    let repair = L10n.text("重新申请权限…", "Request again…")
                    func offersRepair() -> Bool {
                        let button = accessibilityNode("onboarding.authorize", in: host)
                        let actions: [NSAccessibilityCustomAction]? = button?.accessibilityCustomActions?()
                        return actions?.contains { $0.name == repair } == true
                    }
                    XCTAssertFalse(offersRepair())
                    let openSettings = try XCTUnwrap(accessibilityNode("onboarding.authorize", in: host))
                    XCTAssertEqual(openSettings.accessibilityPerformPress?(), true)
                    try await waitForLayout(in: host) {
                        permissions.status(.screenRecording) == .waiting && flow.asking == nil && offersRepair()
                    }
                    XCTAssertEqual(readings.opened.withLock { $0.last }, PermissionKind.screenRecording.settingsURL)
                    XCTAssertNil(accessibilityNode("onboarding.practiceHint", in: host))
                    XCTAssertNil(accessibilityNode("permissions.screenRecording.repair", in: host))
                    assertCannotAdvance(in: host)
                    if previews, size == Self.wide { try renderPreview("setup-recording-waiting" + suffix, in: host) }
                    readings.afterReopen.withLock { $0 = true }
                    await permissions.refresh().value
                    try await waitForLayout(in: host) { accessibilityNode("onboarding.reopen", in: host) != nil }
                    XCTAssertFalse(offersRepair())
                    assertCannotAdvance(in: host)
                    readings.enabled.withLock { $0 = PermissionKind.allCases }
                }
                await permissions.refresh().value
            }
            try await waitForLayout(in: host) {
                flow.step == step.rawValue && accessibilityNode("onboarding.next", in: host) != nil
                    && (accessibilityNode("onboarding.later", in: host) != nil) == (step == .setup)
            }
            XCTAssertNil(accessibilityNode("onboarding.authorize", in: host))
            XCTAssertNil(accessibilityNode("onboarding.reopen", in: host))
            XCTAssertNotNil(accessibilityNode("onboarding.back", in: host))
            if step == .setup {
                let note = try XCTUnwrap(accessibilityNode("onboarding.subscriptionNote", in: host))
                let value: Any? = note.accessibilityValue?()
                let text: String? = value as? String ?? note.accessibilityLabel?()
                XCTAssertTrue(text?.contains(OnboardingText.subscriptionNote) == true)
            }
            XCTAssertNil(models.busyID)
            XCTAssertEqual(models.setupStatus, .missing)
            XCTAssertEqual(completed, 0)
            if previews, !revisitSubscription {
                try renderPreview("setup-\(Int(size.width))-\(step.rawValue)" + suffix, in: host)
            }
            if step == .setup {
                XCTAssertFalse(sharing.enabled)
                if size != Self.wide {
                    // A helper snapshot can arrive after setup is already on the final step.
                    XCTAssertEqual(checks, 0)
                    model.setConnected(true)
                    model.apply(.executors(unchecked))
                }
                try await waitForLayout(in: host) { checks == 1 }
                if size == Self.wide {
                    let toggle = try XCTUnwrap(accessibilityNode("usage.sharing", in: host))
                    let value: Any? = toggle.accessibilityValue?()
                    XCTAssertEqual((value as? NSNumber)?.boolValue, true)
                    XCTAssertEqual(toggle.accessibilityPerformPress?(), true)
                    try await waitForLayout(in: host) { flow.sharingChoice == false }
                    if revisitSubscription {
                        let back = try XCTUnwrap(accessibilityNode("onboarding.back", in: host))
                        XCTAssertEqual(back.accessibilityPerformPress?(), true)
                        try await waitForLayout(in: host) { accessibilityNode("usage.sharing", in: host) == nil }
                        XCTAssertFalse(sharing.enabled)
                        let next = try XCTUnwrap(accessibilityNode("onboarding.next", in: host))
                        XCTAssertEqual(next.accessibilityPerformPress?(), true)
                        try await waitForLayout(in: host) { accessibilityNode("usage.sharing", in: host) != nil }
                        XCTAssertEqual(flow.sharingChoice, false)
                        let restored = try XCTUnwrap(accessibilityNode("usage.sharing", in: host))
                        let restoredValue: Any? = restored.accessibilityValue?()
                        XCTAssertEqual((restoredValue as? NSNumber)?.boolValue, false)
                    }
                } else {
                    // Don't check the previous snapshot or interrupt a sign-in on reconnect.
                    flow.picked = .claude
                    model.setConnected(false)
                    model.setConnected(true)
                    host.layoutSubtreeIfNeeded()
                    model.apply(.executors(.init(preferred: .codex, executors: [.init(id: .codex, state: .signingIn)])))
                    host.layoutSubtreeIfNeeded()
                    XCTAssertEqual(checks, 1)
                    // A restarted helper needs one fresh check, even if SwiftUI missed the disconnect.
                    model.setConnected(false)
                    model.setConnected(true)
                    model.apply(.executors(unchecked))
                    try await waitForLayout(in: host) { checks == 2 }
                    model.apply(.executors(unchecked))
                    host.layoutSubtreeIfNeeded()
                    XCTAssertEqual(flow.picked, .claude)
                }
            }
            let action = try XCTUnwrap(
                accessibilityNode(step == .setup ? "onboarding.later" : "onboarding.next", in: host))
            if step != .setup {
                let title: String? = action.accessibilityLabel?() ?? action.accessibilityTitle?()
                XCTAssertEqual(title, L10n.text("继续", "Continue"))
            }
            XCTAssertEqual(action.accessibilityPerformPress?(), true)
            if only == .openHootInput {
                try await waitForLayout(in: host) {
                    accessibilityNode("onboarding.permission.screen_recording", in: host) != nil
                }
                XCTAssertEqual(flow.practice, .openHootTask)
                XCTAssertEqual(checks, 0)
                return
            }
            if only == .openHootTask {
                // The minimum-size fixture connects the helper during setup.
                let expectedChecks = size == Self.wide ? 1 : 0
                try await waitForLayout(in: host) {
                    accessibilityNode("onboarding.later", in: host) != nil && checks == expectedChecks
                }
                XCTAssertTrue(flow.isLastStep)
                XCTAssertEqual(completed, 0)
                return
            }
        }
        try await waitForLayout(in: host) { completed == 1 }
        XCTAssertEqual(checks, size == Self.wide ? 1 : 2)
        XCTAssertEqual(sharing.enabled, size != Self.wide)
    }

    func testHomeActionsAndDismissal() async throws {
        let suite = "openhoot.setup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = MainWindowState(defaults: defaults)
        let hotkey = HotkeyMonitor(defaults: defaults)
        let tally = OpenHootInputTally(defaults: defaults)
        var requests: [HomeSetup.Action] = []
        func missing() -> HomeSetup {
            HomeSetup(
                model: .missing, taskModelReady: false,
                missing: [PermissionKind.microphone.title], screenRecordingMissing: true,
                snapshot: .init(preferred: .codex, executors: [.init(id: .codex, state: .missing)]),
                intent: .codex, subscriptionSkipped: state.subscriptionSkipped)
        }
        func granted(_ model: HomeSetup.Model) -> HomeSetup {
            HomeSetup(model: model, taskModelReady: true, missing: [], snapshot: Self.ready, intent: .codex)
        }
        func home(_ setup: HomeSetup?) -> some View {
            HomeOverview(
                hotkey: hotkey, tally: tally, openHootTasks: 0, setup: setup, state: state,
                act: { requests.append($0) }
            )
            .padding(24).frame(width: 730, height: 600, alignment: .top)
            .background(MainTheme.panel).environment(\.colorScheme, .light)
            .environment(\.accessibilityEnabled, true)
        }
        let host = NSHostingView(rootView: home(missing()))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await waitForLayout(in: host) { state.setupCompletionPending }
        XCTAssertNil(accessibilityNode("home.setup.dismiss", in: host))
        try renderPreview("setup-home", in: host)
        XCTAssertNil(accessibilityNode("home.setup.chooseModel", in: host))
        let download = try XCTUnwrap(accessibilityNode("home.setup.models", in: host))
        XCTAssertEqual(download.accessibilityLabel?(), L10n.text("语音模型 · 下载", "Speech model · Download"))
        for id in ["models", "permissions", "subscription"] {
            let action = try XCTUnwrap(accessibilityNode("home.setup.\(id)", in: host))
            XCTAssertEqual(action.accessibilityPerformPress?(), true)
        }
        XCTAssertEqual(requests, [.startModel, .allowPermissions, .connect])
        let subscription = try XCTUnwrap(accessibilityNode("home.setup.subscription", in: host))
        let connect = try XCTUnwrap(missing().subscription.actionTitle)
        XCTAssertEqual(subscription.accessibilityLabel?(), "\(missing().subscription.title) · \(connect)")
        let skip = try XCTUnwrap(accessibilityNode("home.setup.skipSubscription", in: host))
        XCTAssertEqual(skip.accessibilityPerformPress?(), true)
        XCTAssertTrue(state.subscriptionSkipped)
        XCTAssertTrue(state.setupCompletionPending)
        XCTAssertEqual(requests, [.startModel, .allowPermissions, .connect])
        host.rootView = home(missing())
        try await waitForLayout(in: host) { accessibilityNode("home.setup.skipSubscription", in: host) == nil }
        XCTAssertNotNil(accessibilityNode("home.setup.models", in: host))
        let assistant = try XCTUnwrap(accessibilityNode("home.setup.subscription", in: host))
        XCTAssertEqual(assistant.accessibilityLabel?(), L10n.text("语音助手 · 连接", "Voice Assistant · Connect"))
        host.rootView = home(granted(.ready))
        try await waitForLayout(in: host) { accessibilityNode("home.setup.dismiss", in: host) != nil }
        XCTAssertNil(accessibilityNode("home.setup.skipSubscription", in: host))
        let dismiss = try XCTUnwrap(accessibilityNode("home.setup.dismiss", in: host))
        XCTAssertEqual(dismiss.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { accessibilityNode("home.setup.dismiss", in: host) == nil }
        XCTAssertTrue(defaults.bool(forKey: AppPreferences.homeSetupDismissedKey))

        // Reopen with the same window state while permissions and installed files are checked.
        window.contentView = nil
        let reopened = NSHostingView(rootView: home(nil))
        window.contentView = reopened
        for model in [HomeSetup.Model.verificationPending, .downloading(nil), .ready] {
            reopened.rootView = home(granted(model))
            reopened.layoutSubtreeIfNeeded()
            XCTAssertNil(accessibilityNode("home.setup.models", in: reopened))
            XCTAssertNil(accessibilityNode("home.setup.dismiss", in: reopened))
        }
        reopened.rootView = home(missing())
        try await waitForLayout(in: reopened) { accessibilityNode("home.setup.permissions", in: reopened) != nil }
        reopened.rootView = home(granted(.ready))
        try await waitForLayout(in: reopened) { accessibilityNode("home.setup.permissions", in: reopened) == nil }
        XCTAssertNil(accessibilityNode("home.setup.dismiss", in: reopened))
    }

    func testSkippingTheLastOptionalStepLeavesDictationReady() async throws {
        let suite = "openhoot.skip.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = MainWindowState(defaults: defaults)
        state.noteSetupRequirement()
        let setup = HomeSetup(
            model: .ready, taskModelReady: true, missing: [],
            snapshot: .init(preferred: .codex, executors: [.init(id: .codex, state: .missing)]), intent: .codex)
        let home = HomeOverview(
            hotkey: HotkeyMonitor(defaults: defaults), tally: OpenHootInputTally(defaults: defaults),
            openHootTasks: 0, setup: setup, state: state, act: { _ in XCTFail("Skip must not start sign-in") }
        )
        .frame(width: 736).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: home)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let id = "home.setup.skipSubscription"
        try await waitForLayout(in: host) { accessibilityNode(id, in: host) != nil }
        XCTAssertNil(accessibilityNode("home.setup.dismiss", in: host))
        XCTAssertFalse(setup.inputUnset)
        let skip = try XCTUnwrap(accessibilityNode(id, in: host))
        XCTAssertEqual(skip.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { accessibilityNode(id, in: host) == nil }
        XCTAssertFalse(state.setupCompletionPending)
        XCTAssertTrue(MainWindowState(defaults: defaults).subscriptionSkipped)
        let connect = try XCTUnwrap(accessibilityNode("home.setup.subscription", in: host))
        XCTAssertEqual(connect.accessibilityLabel?(), L10n.text("语音助手 · 连接", "Voice Assistant · Connect"))
    }

    func testEachScriptedDemoFitsTheAvailableHeight() throws {
        let size = CGSize(width: 440, height: 418)
        for (index, segment) in ([nil] + OnboardingDemo.Segment.allCases.map(Optional.some)).enumerated() {
            let kind: OnboardingDemo.Kind = segment == nil ? .openHootInput : .openHootTask
            XCTAssertLessThanOrEqual(OnboardingDemo.height(kind, in: size), size.height + 0.01)
            let demo = OnboardingDemo(kind: kind, key: "⌥", time: segment == .sheet ? 12.5 : 5.45, segment: segment)
            let host = NSHostingView(rootView: demo.frame(width: size.width, height: size.height))
            host.frame.size = size
            host.layoutSubtreeIfNeeded()
            try renderPreview("setup-demo-\(index)", in: host)
        }
    }
}
