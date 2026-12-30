import AppKit
import Observation
import SwiftUI
import Testing
import XCTest

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootModelLibrary
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct OnboardingTests {
    @Test func anUnansweredPromptIsNotARefusal() {
        // A refresh while the macOS prompt is on screen reads "not asked" and must not replace it.
        #expect(PermissionStatus.refreshed(.asking, read: .notAsked) == .asking)
        #expect(PermissionStatus.refreshed(.asking, read: .granted) == .granted)
        // After opening System Settings, only the switch turning on ends the wait.
        #expect(PermissionStatus.refreshed(.waiting, read: .denied) == .waiting)
        #expect(PermissionStatus.refreshed(.waiting, read: .granted) == .granted)
        #expect(PermissionStatus.refreshed(.notAsked, read: .denied) == .denied)
        #expect(PermissionStatus.refreshed(.denied, read: .granted) == .granted)
    }

    @Test func aNewLibraryDictatesInTheSystemLanguage() throws {
        #expect(DictationLanguage.system(["zh-Hant-TW", "en-US"]) == .chinese)
        #expect(DictationLanguage.system(["ja-JP", "zh-Hans"]) == .english)
        #expect(DictationLanguage.system([]) == .english)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func library(_ folder: String) -> SpeechModelLibrary {
            SpeechModelLibrary(
                home: home.appendingPathComponent(folder),
                hubCache: home.appendingPathComponent("hub"), systemLanguages: ["en-US"])
        }
        let english = library("new")
        let speech = TranscriptionModels(library: english)
        #expect(speech.speechPickerModel?.id == "parakeet-unified-en-0.6b-gguf-q4_k_m")
        #expect(speech.polishPickerModel?.id == "s1-mini-q4_k_m")
        #expect(speech.busyID == nil)
        #expect(try english.dictationSettings().language == .english)

        let used = library("used")
        let selection = home.appendingPathComponent("used/models/transcription/selection.json")
        try FileManager.default.createDirectory(
            at: selection.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(["model": "qwen3-asr-0.6b-gguf-q4_k_m"]).write(to: selection)
        #expect(try used.dictationSettings().language == .chinese)
    }

    @Test func dictationRequiresOnlyMicrophoneAndAccessibility() {
        #expect(PermissionKind.requiredForDictation == [.microphone, .accessibility])
        #expect(PermissionsSection.all == [.microphone, .accessibility, .screenRecording])
        #expect(
            PermissionKind.accessibility.settingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        #expect(
            PermissionKind.screenRecording.settingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    @Test func voiceAssistantOnlyShowsWindowAccessBeforeAndAfterTheRequest() async throws {
        let flow = OnboardingFlow()
        flow.next(granted: [])
        let permissions = SystemPermissions(screenRecordingInNewLaunch: { nil })
        let list = PracticePermissionList(flow: flow, permissions: permissions)
            .frame(width: 320, height: 160)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: list)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let screen = "onboarding.permission.screen_recording"
        let microphone = "onboarding.permission.microphone"
        let accessibility = "onboarding.permission.accessibility"
        try await waitForLayout(in: host) {
            accessibilityNode(microphone, in: host) != nil && accessibilityNode(accessibility, in: host) != nil
        }
        #expect(accessibilityNode(screen, in: host) == nil)
        flow.next(granted: Set(PracticeAsk.allCases))
        try await waitForLayout(in: host) { accessibilityNode(screen, in: host) != nil }
        let title = PermissionKind.screenRecording.title
        #expect(texts(host).contains { $0.contains(title) })
        #expect(!texts(host).contains { $0.contains(L10n.text("可选", "Optional")) })
        #expect(accessibilityNode(microphone, in: host) == nil)
        #expect(accessibilityNode(accessibility, in: host) == nil)
        #expect(flow.asking == nil && !flow.listening)
        #expect(flow.nextAsk(granted: [.microphone, .accessibility]) == .screenRecording)
        // Exercise the presentation state without asking macOS for access.
        flow.ask(.screenRecording)
        try await waitForLayout(in: host) { accessibilityNode(screen, in: host) != nil }
        #expect(accessibilityNode(microphone, in: host) == nil)
        #expect(accessibilityNode(accessibility, in: host) == nil)
        #expect(flow.permissionRows == [.screenRecording])
    }

    @Test func lateGrantsCannotOpenSettingsAfterLeavingPractice() {
        let flow = OnboardingFlow()
        flow.next(granted: [])
        flow.ask(.microphone)
        flow.cancelPermissionRequest()
        flow.reconcile(granted: [.microphone])
        #expect(flow.asking == nil)
        flow.next(granted: Set(PracticeAsk.allCases))
        flow.ask(.screenRecording)
        flow.next(granted: Set(PracticeAsk.allCases))
        #expect(flow.isLastStep && flow.asking == nil)
        let permissions = SystemPermissions(
            openURL: { _ in
                Issue.record("Setup has moved past permissions")
                return false
            }, screenRecordingInNewLaunch: { nil })
        permissions.applyScreenRecordingResult(.notAsked, shouldOpenSettings: flow.asking == .screenRecording)
        #expect(permissions.status(.screenRecording) == .notAsked)
        permissions.applyScreenRecordingResult(.waiting, shouldOpenSettings: false)
        #expect(permissions.awaitingReopen.contains(.screenRecording))
    }

    @Test func openingScreenSettingsOnceStartsOneGuideAndWaitsForTheSwitch() async {
        var opened: [URL] = []
        var guides: [PermissionKind] = []
        let permissions = SystemPermissions(
            openURL: {
                opened.append($0)
                return true
            }, screenRecordingInNewLaunch: { false })
        permissions.onSettingsOpened = { guides.append($0) }
        permissions.applyScreenRecordingResult(.notAsked, shouldOpenSettings: true)
        #expect(permissions.status(.screenRecording) == .waiting)
        #expect(permissions.awaitingReopen.isEmpty)
        // A second queued request cannot replay the same visit.
        await permissions.request(.screenRecording, surface: "onboarding")
        #expect(opened == [PermissionKind.screenRecording.settingsURL])
        #expect(guides == [.screenRecording])
    }

    @Test func grantedScreenAccessNeverOpensSettings() {
        let permissions = SystemPermissions(
            openURL: { _ in
                Issue.record("A working grant does not need a Settings visit")
                return false
            }, screenRecordingInNewLaunch: { nil })
        permissions.applyScreenRecordingResult(.waiting, shouldOpenSettings: true)
        #expect(permissions.awaitingReopen == [.screenRecording])
        permissions.applyScreenRecordingResult(.granted, shouldOpenSettings: true)
        #expect(permissions.awaitingReopen.isEmpty)
        permissions.applyScreenRecordingResult(.notAsked, shouldOpenSettings: true)
        #expect(permissions.status(.screenRecording) == .granted)
    }

    @Test func permissionsListIncludesScreenRecordingWithoutAnOptionalBadge() throws {
        let shown = try permissionRows(SystemPermissions(), resting: true, filename: "permissions.png")
        for expected in [
            L10n.text("麦克风", "Microphone"),
            L10n.text("辅助功能", "Accessibility"),
            L10n.text("屏幕与系统录音", "Screen & System Audio Recording"),
        ] {
            #expect(shown.contains(expected), "\(expected)")
        }
        #expect(!shown.contains(L10n.text("可选", "Optional")))
        #expect(shown.count { $0.contains(L10n.text("语音助手", "Voice Assistant")) } == 3)
        #expect(shown.contains { $0.contains(L10n.text("在光标处输入文字", "type at the cursor")) })
        #expect(shown.contains { $0.contains(L10n.text("录制系统音频", "include system audio")) })
        #expect(shown.count { $0 == L10n.text("打开系统设置", "Open System Settings") } == 2)
    }

    @Test func recordingOffersRepairOnlyWhileTheSwitchIsStillMissing() throws {
        let previous = UserDefaults.standard.string(forKey: AppPreferences.languageKey)
        defer { UserDefaults.standard.set(previous, forKey: AppPreferences.languageKey) }
        for language in AppLanguage.allCases {
            UserDefaults.standard.set(language.rawValue, forKey: AppPreferences.languageKey)
            let permissions = SystemPermissions()
            let repair = L10n.text("重新申请权限…", "Request again…")
            let inconclusive = PermissionsSection.screenRecordingHelp(for: .unavailable, app: "OpenHoot Dev")
            let resetFailed = PermissionsSection.screenRecordingHelp(for: .resetFailed, app: "OpenHoot Dev")
            #expect(inconclusive.contains(L10n.text("未做重置", "Nothing was reset")))
            #expect(!inconclusive.contains(L10n.text("移除", "Remove")))
            #expect(resetFailed.contains(L10n.text("无法重置", "Couldn’t reset")))
            permissions.applyScreenRecordingProbe(true)
            let granted = try permissionRows(permissions, filename: "reopen-\(language.rawValue).png")
            #expect(granted.contains { $0.contains(L10n.text("重新打开 OpenHoot", "Reopen OpenHoot")) })
            #expect(!granted.contains(repair))
            permissions.applyScreenRecordingProbe(false)
            let waiting = try permissionRows(permissions, filename: "waiting-\(language.rawValue).png")
            #expect(waiting.contains(repair))
            #expect(!waiting.contains { $0.contains(L10n.text("重新打开 OpenHoot", "Reopen OpenHoot")) })
        }
    }

    private func permissionRows(_ permissions: SystemPermissions, resting: Bool = false, filename: String) throws
        -> [String]
    {
        let section = PermissionsSection(
            permissions: permissions, surface: "settings", resting: resting
        )
        .frame(width: 544).padding(20).background(MainTheme.panel)
        .environment(\.colorScheme, .light).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: section)
        host.appearance = NSAppearance(named: .aqua)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        if let folder = ProcessInfo.processInfo.environment["OPENHOOT_PERMISSIONS_PREVIEW_DIR"] {
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(filename))
        }
        return texts(host)
    }

    private func texts(_ node: AnyObject) -> [String] {
        let label: String? = node.accessibilityLabel?()
        let value: Any? = node.accessibilityValue?()
        let own = [label, value as? String].compactMap { $0 }
        return own + (node.accessibilityChildren?() ?? []).flatMap { texts($0 as AnyObject) }
    }

    /// Setup asks to reopen OpenHoot after allowing Screen & System Audio Recording: the first run
    /// resumes on its step until onboarding is done.
    @Test func onboardingCompletionIsPersisted() throws {
        let suite = "openhoot.onboarding.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!AppPreferences.onboardingCompleted(in: defaults))
        AppPreferences.completeOnboarding(in: defaults)
        #expect(AppPreferences.onboardingCompleted(in: defaults))
    }

}
