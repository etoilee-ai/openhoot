import OpenHootClient
import OpenHootContracts
import OpenHootInterface
import SwiftUI
import XCTest

@testable import OpenHootDesktop
@testable import OpenHootModelLibrary
@testable import OpenHootPresentation
@testable import OpenHootViews

/// Optional offscreen snapshots of the real window. Keep all data and model lookups isolated.
@MainActor final class MainPageLayoutTests: ModelSettingsTestCase {
    func testPageMargins() {
        XCTAssertEqual(MainTheme.side(in: 800), 32)
        XCTAssertEqual(MainTheme.side(in: 1040), 48)
        XCTAssertEqual(1400 - 2 * MainTheme.side(in: 1400), MainTheme.pageWidth)
    }

    func testNavigationOnlyOffersStopDuringCapture() async throws {
        let model = ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        model.setConnected(true)
        var stops = 0
        let bar = MainNavigationBar(
            model: model, state: MainWindowState(), updates: nil, narrow: false, updateOpen: .constant(false)
        ) {
            stops += 1
            model.setCapturing(false)
        }
        let host = NSHostingView(rootView: bar.frame(width: 1040).environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 1040, height: MainNavigationBar.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }

        let start = L10n.text("开始", "Start")
        let stop = L10n.text("停止", "Stop")
        try await waitForLayout(in: host) { button(MainSection.home.title, in: host) != nil }
        XCTAssertNil(button(start, in: host))
        XCTAssertNil(button(stop, in: host))
        model.setCapturing(true)
        try await waitForLayout(in: host) { button(stop, in: host) != nil }
        let action = try XCTUnwrap(button(stop, in: host))
        XCTAssertEqual(action.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { button(stop, in: host) == nil }
        XCTAssertEqual(stops, 1)
        XCTAssertNil(button(start, in: host))
    }

    private func button(_ title: String, in node: AnyObject) -> AnyObject? {
        element(.button, title, in: node)
    }

    private func element(_ role: NSAccessibility.Role, _ title: String? = nil, in node: AnyObject) -> AnyObject? {
        if node.accessibilityRole?() == role {
            guard let title else { return node }
            let value: String? = role == .staticText ? node.accessibilityValue?() : nil
            if node.accessibilityLabel?() == title || node.accessibilityTitle?() == title || value == title {
                return node
            }
        }
        for child in node.accessibilityChildren?() ?? [] {
            if let match = element(role, title, in: child as AnyObject) { return match }
        }
        return nil
    }

    func testHomeKeepsSpeechModelRecoveryInTheSetupCard() async throws {
        try await checkSpeechRecovery(size: CGSize(width: 1040, height: 720), deferred: false)
    }

    func testCompactHomeWithOptionalSubscription() async throws {
        try await checkSpeechRecovery(size: MainWindowPlacement.minimum, deferred: true)
    }

    func testHomeSetupPreviews() async throws {
        guard ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil else { return }
        try await checkSpeechRecovery(size: CGSize(width: 1040, height: 720), deferred: true)
        try await checkSpeechRecovery(size: CGSize(width: 960, height: 640), deferred: true)
        try await checkSpeechRecovery(size: MainWindowPlacement.minimum, deferred: true, words: 0)
    }

    private func checkSpeechRecovery(size: CGSize, deferred: Bool, words: Int = 12571) async throws {
        let suite = "home-recovery-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let session = ModelDownloadFixture.session([])
        defer {
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        defaults.set(AppPreferences.language().rawValue, forKey: AppPreferences.languageKey)
        defaults.set(true, forKey: AppPreferences.homeSetupDismissedKey)
        defaults.set(words, forKey: AppPreferences.openHootInputWordsKey)
        if words > 0 { defaults.set(3740, forKey: AppPreferences.openHootInputSecondsKey) }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "cache"), systemLanguages: ["en"])
        let models = TranscriptionModels(library: library, session: session)
        let notice = try XCTUnwrap(models.captureNotice(forDictation: true))
        let overlay = connectedOverlay()
        if words > 0 {
            overlay.apply(
                .task(
                    TaskSnapshot(
                        id: "sample", seq: 1, origin: .user, kind: .note, title: "Sample task",
                        dispatchText: "Example", status: .done, startedAt: 1000, revision: 1)))
        }
        if deferred {
            overlay.apply(.executors(.init(preferred: .codex, executors: [.init(id: .codex, state: .missing)])))
        } else {
            // A failed Voice Assistant shortcut registration must leave the usage summary in place.
            overlay.captureShortcut = nil
        }
        var openedHome = false
        overlay.reportHomeSetup(
            problem: { [weak models] in models?.captureNotice(forDictation: true)?.message },
            showHome: { openedHome = true })
        XCTAssertEqual(overlay.localProblem, notice.message.text)
        let setupAction = try XCTUnwrap(overlay.problemAction)
        overlay.pointer(inside: true)
        overlay.click()
        XCTAssertTrue(openedHome)
        let meetings = MeetingFixture(home: home, openHub: false)
        let state = MainWindowState(defaults: defaults)
        let (window, host) = try pageHost(
            size: size, defaults: defaults, state: state,
            overlay: overlay, models: models, meetings: meetings, history: OpenHootInputHistory(),
            dictionary: DictionaryModel(dictionary: ProofreadingDictionary()))
        defer { window.contentView = nil }
        let heading = NSAccessibility.Role(rawValue: "AXHeading")
        let title =
            words > 0
            ? L10n.text("语音输入 \(words) 字", "\(words) words dictated")
            : L10n.text("随时可以开始", "Ready when you are")
        let summary = HomeSummary.text(
            openHootTasks: 1, savedMinutes: OpenHootInputTally(defaults: defaults).savedMinutes)
        // The checklist scrolls with the shortcuts. The wave stays above the scroll area.
        func scrollHeight() -> CGFloat {
            element(.scrollArea, in: host)?.accessibilityFrame?().height ?? 0
        }
        try await waitForLayout(in: host) {
            element(heading, title, in: host) != nil && scrollHeight() > size.height / 2
        }
        let titleFrame = try XCTUnwrap(element(heading, title, in: host)?.accessibilityFrame?())
        let summaryFrame = element(.staticText, summary, in: host)?.accessibilityFrame?()
        if words > 0 { XCTAssertNotNil(summaryFrame) }
        XCTAssertNil(button(notice.action.text, in: host))
        XCTAssertNil(button(setupAction.label, in: host))
        let previews = ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil
        let name = deferred ? "home-\(Int(size.width))" + (words == 0 ? "-empty" : "") : "home-model"
        if previews {
            try renderPreview("\(name)-missing", in: host)
        }
        if deferred {
            overlay.apply(.executors(.init(preferred: .codex, executors: [.init(id: .codex, state: .ready)])))
        }

        // Restore the local model without making another capture attempt to clear the earlier notice.
        let speech = try XCTUnwrap(models.setupModel)
        try makeInventory(speech, in: library.directory(for: speech))
        try library.save(.init(model: speech))
        models.refresh()
        XCTAssertNil(models.captureNotice(forDictation: true))
        try await waitForLayout(in: host) {
            scrollHeight() > 0 && scrollHeight() < size.height / 2 && overlay.localProblem == nil
        }
        XCTAssertEqual(element(heading, title, in: host)?.accessibilityFrame?(), titleFrame)
        XCTAssertEqual(element(.staticText, summary, in: host)?.accessibilityFrame?(), summaryFrame)
        XCTAssertNil(overlay.problemAction)
        XCTAssertNil(overlay.toast)
        XCTAssertNil(button(notice.action.text, in: host))
        XCTAssertNil(button(setupAction.label, in: host))
        if previews {
            try renderPreview("\(name)-restored", in: host)
        }

        let settings = AppText("打开系统设置", "Open System Settings")
        overlay.report(
            problem: AppText("麦克风不可用", "Microphone unavailable"),
            action: .init(label: settings) { XCTFail() })
        try await waitForLayout(in: host) { button(settings.text, in: host) != nil }
    }

    func testStandardPages() async throws { try await pages(1040, 720, .chinese) }
    func testCompactPages() async throws { try await pages(800, 560, .chinese) }
    func testCompactEnglishPages() async throws { try await pages(800, 560, .english) }
    func testWidePages() async throws { try await pages(1400, 900, .english) }
    func testExpandedSettings() async throws { try await pages(1040, 2720, .chinese, expanded: true) }
    func testCompactExpandedSettings() async throws { try await pages(840, 2890, .english, expanded: true) }

    func testEmptyListsAndLiveCapture() async throws { try await pages(1040, 720, .chinese, empty: true) }

    /// Import the existing History fixture, then add timed deliveries without changing History or the other pages.
    private func sampleInsights(_ history: OpenHootInputHistory) throws -> OpenHootInsights {
        let insights = OpenHootInsights(history: history.items)
        guard !history.items.isEmpty else { return insights }
        let calendar = OpenHootInsights.calendar
        let now = Date()
        // The sixth app is outside this week, so the month also exercises the grouped app row.
        let samples = [
            ("com.apple.Notes", 186, [0, 1, 2, 3, 5, 9, 12, 20]),
            ("com.apple.Safari", 123, [1, 3, 4, 8, 13, 18, 24]),
            ("com.apple.mail", 84, [2, 5, 10, 12, 17]),
            ("com.apple.TextEdit", 52, [1, 4, 9, 21]),
            ("com.apple.iChat", 32, [3, 11, 27]),
            ("com.apple.reminders", 28, [9, 14, 28]),
        ]
        for (app, words, days) in samples {
            for daysAgo in days {
                let date = try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo, to: now))
                let hour = 7 + (words + daysAgo) % 15
                let time = try XCTUnwrap(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date))
                insights.record(
                    String(repeating: "字", count: words), spoken: Double(words) / 3,
                    app: app, at: daysAgo == 0 ? now : time)
            }
        }
        return insights
    }

    private func pages(
        _ width: Int, _ height: Int, _ language: AppLanguage, expanded: Bool = false, empty: Bool = false
    ) async throws {
        guard ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil else { return }
        let domain = UserDefaults.argumentDomain
        let previous = UserDefaults.standard.volatileDomain(forName: domain)
        var arguments = previous
        arguments[AppPreferences.languageKey] = language.rawValue
        UserDefaults.standard.setVolatileDomain(arguments, forName: domain)
        defer { UserDefaults.standard.setVolatileDomain(previous, forName: domain) }
        let dictionary = ProofreadingDictionary()
        if !empty {
            for (i, name) in [
                "青岚", "Helio", "流星", "Polaris", "木棉", "OpenHoot", "北极星", "Autumn", "云朵", "Harbor", "Studio", "竹影",
            ].enumerated() {
                try dictionary.save(.init(term: name, enabled: true, source: i % 3 == 0 ? .manual : .automatic))
            }
        }
        let suite = "main-layout-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let model = DictionaryModel(dictionary: dictionary)
        defaults.set(language.rawValue, forKey: AppPreferences.languageKey)
        defaults.set(12571, forKey: AppPreferences.openHootInputWordsKey)
        defaults.set(3740, forKey: AppPreferences.openHootInputSecondsKey)
        defaults.set(true, forKey: AppPreferences.homeSetupDismissedKey)
        let state = MainWindowState(defaults: defaults)
        state.selection = expanded ? .settings : .home
        if expanded { state.openSettings = [.subscription, .transcription, .intentDetection, .taskExecution] }
        let overlay = connectedOverlay()
        let history = OpenHootInputHistory()
        let names = dictionary.entries.prefix(15).map(\.term)
        for index in 1...5 {
            let words = names.enumerated().filter { $0.offset % 6 >= index }.map(\.element)
            if !words.isEmpty { history.record(words.joined(separator: " "), id: "sample-\(index)") }
        }
        if !empty {
            for (index, title) in ["整理周报", "回顾项目进度", "汇总本周反馈", "检查新版本的交互"].enumerated() {
                overlay.apply(
                    .task(
                        TaskSnapshot(
                            id: "task-\(index)", seq: index + 1, origin: .user, kind: .note, title: title,
                            dispatchText: "请帮我完成这项任务。", status: .done,
                            startedAt: Date().timeIntervalSince1970 * 1000 - Double(300000 * (4 - index)), revision: 1))
                )
            }
        }
        let code = language == .chinese ? "zh" : "en"
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "cache"), systemLanguages: [code])
        let recognizer = try XCTUnwrap(DictationLanguage.rankedASR(for: code).first)
        let local = try XCTUnwrap(DictationSettings.rankedPolish(for: code).first)
        for item in [recognizer, local] { try makeInventory(item, in: library.directory(for: item)) }
        try library.save(.init(model: recognizer))
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.prepareForLaunch(onboarding: false, defaults: defaults)
        let meetings = MeetingFixture(home: home, openHub: false)
        defer { XCTAssertTrue(meetings.sent.isEmpty) }
        let size = CGSize(width: width, height: height)
        let (window, host) = try pageHost(
            size: size, defaults: defaults, state: state, overlay: overlay, models: models,
            meetings: meetings, history: history, dictionary: model)
        defer { window.contentView = nil }
        func snapshot(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(75))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.size, size)
            try renderPreview(name, in: host)
        }
        let sections: [MainSection] =
            expanded ? [.settings] : empty ? [.insights, .records, .tasks, .dictionary] : MainSection.allCases
        for section in sections {
            state.selection = section
            let suffix = expanded ? "-expanded" : empty ? "-empty" : ""
            let name = "page-\(section.rawValue)-\(width)-\(language.rawValue)\(suffix)"
            try await snapshot(name)
            if section == .insights, !empty {
                state.insightsRange = .month
                try await snapshot(name + "-month")
                state.insightsRange = .week
            }
        }
        if empty {
            state.selection = .home
            overlay.capturing = true
            try await snapshot("page-recording")
            overlay.apply(.transcript(Transcript(text: "帮我整理一下今天的项目进展。", speaker: nil, final: false, at: 0)))
            try await snapshot("page-live")
        }
    }

    private func connectedOverlay() -> ActivityOverlayModel {
        let overlay = ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        overlay.captureShortcut = AppText("右 ⌥ Option", "Right ⌥ Option")
        overlay.setConnected(true)
        overlay.apply(.executors(.init(preferred: .codex, executors: [.init(id: .codex, state: .ready)])))
        return overlay
    }

    private func pageHost(
        size: CGSize, defaults: UserDefaults, state: MainWindowState, overlay: ActivityOverlayModel,
        models: TranscriptionModels, meetings: MeetingFixture, history: OpenHootInputHistory,
        dictionary: DictionaryModel
    ) throws -> (NSWindow, NSView) {
        let home = meetings.home
        let intent = IntentModels(home: home)
        intent.fetchCatalog = { _, _ in [.init(id: "default", name: "Default")] }
        let main = MainWindowView(
            model: overlay, state: state, details: CaptureDetailStore(port: 0, resolvePort: { nil }),
            inputDevices: AudioInputDevices(snapshot: .init(devices: [], defaultID: nil)),
            hotkey: HotkeyMonitor(defaults: defaults),
            recordActions: RecordActions(), meetings: meetings.windows,
            speechModels: models,
            intentModels: intent, agents: InstalledAgents(home: home, application: { _ in nil }),
            meter: LevelMeter(), stopCapture: {}, openDebug: {}, onboarding: OnboardingFlow(),
            permissions: SystemPermissions(
                openURL: { _ in false }, screenRecordingInNewLaunch: { nil }, requestMicrophone: { false },
                readStatuses: { Dictionary(uniqueKeysWithValues: PermissionKind.allCases.map { ($0, .granted) }) }),
            send: { _ in XCTFail("No helper messages when viewing sample pages.") }, finishOnboarding: {},
            openHootInputTally: OpenHootInputTally(defaults: defaults),
            openHootInputHistory: history, dictionaryModel: dictionary,
            openHootInsights: try sampleInsights(history))
        let host = NSHostingView(
            rootView: main.frame(width: size.width, height: size.height)
                .defaultAppStorage(defaults).environment(\.accessibilityEnabled, true)
                .environment(\.forceReduceMotion, true))
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.appearance = NSAppearance(named: .aqua)
        return (window, host)
    }
}
