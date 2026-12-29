import AppKit
import SwiftUI
import Synchronization
import XCTest

@testable import OpenHootClient
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootModelLibrary
@testable import OpenHootPresentation
@testable import OpenHootViews

/// Answers the live transcript's request, so nothing leaves the test.
private final class TraceProtocol: URLProtocol, @unchecked Sendable {
    static let body = Mutex("")
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.withLock { $0 }.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class HomePageTests: ModelSettingsTestCase {
    private var home: URL!
    private var defaults: UserDefaults!
    private var suite = ""
    private let state = MainWindowState()
    private let model = ActivityOverlayModel(
        geometry: NotchGeometry(
            hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720, topY: 900, screenWidth: 1440))

    override func setUp() async throws {
        announceAssistiveApp(true)
        home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        suite = "openhoot.home.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        model.setConnected(true)
        model.captureShortcut = AppText("双击右 ⌥ Option", "Double-tap Right ⌥ Option")
        subscription(.ready)
    }

    override func tearDown() async throws {
        announceAssistiveApp(false)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: home)
    }

    // MARK: The page

    func testTheUsualWindowInBothLanguages() async throws {
        try await showHome([
            (AppLanguage.english, NSSize(width: 1040, height: 800), "home"),
            (.chinese, NSSize(width: 1040, height: 800), "home-zh"),
        ])
    }

    func testTheSmallestWindowAndAWideOne() async throws {
        try await showHome([
            (AppLanguage.english, NSSize(width: 880, height: 600), "home-small"),
            (.chinese, NSSize(width: 880, height: 600), "home-small-zh"),
            (.english, NSSize(width: 1500, height: 900), "home-wide"),
        ])
    }

    private func showHome(_ windows: [(AppLanguage, NSSize, String)]) async throws {
        let records = records()
        spokenTask()
        let speech = try installedSpeech()
        for (language, size, name) in windows {
            try await withInterface(in: language) {
                let page = try await window(records: records, speech: speech, size: size)
                defer { page.close() }
                try renderPreview(name, in: page.host)
                let spoken = page.spoken
                XCTAssertTrue(spoken.contains(L10n.text("随时可以开始", "Ready when you are")), "\(spoken)")
                XCTAssertTrue(spoken.contains(L10n.text("比前 7 天 +45%", "+45% vs previous 7 days")), "\(spoken)")
                XCTAssertNil(accessibilityNode("home.setup.models", in: page.host))
                XCTAssertNotNil(accessibilityNode("home.recent", in: page.host), "Below the edge of a low window")
                let scroll = try XCTUnwrap(Self.scrollView(in: page.host))
                let hidden = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
                if size.height == 600 { XCTAssertGreaterThan(hidden, 200, "The rest scrolls") }
            }
        }
    }

    /// What setup still needs takes the stage's place, above the numbers.
    func testWhatIsMissingStandsAboveTheNumbers() async throws {
        let empty = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en-US"])
        subscription(.missing)
        for (language, size, name) in [
            (AppLanguage.english, NSSize(width: 1040, height: 800), "home-setup"),
            (.chinese, NSSize(width: 1040, height: 800), "home-setup-zh"),
            (.english, NSSize(width: 880, height: 600), "home-setup-small"),
        ] {
            try await withInterface(in: language) {
                let page = try await window(
                    records: records(empty: true), speech: TranscriptionModels(library: empty), size: size,
                    permissions: [.microphone: .notAsked, .accessibility: .granted, .screenRecording: .notAsked])
                defer { page.close() }
                try renderPreview(name, in: page.host)
                for id in ["models", "chooseModel", "permissions", "subscription"] {
                    XCTAssertNotNil(accessibilityNode("home.setup.\(id)", in: page.host), id)
                }
                let spoken = page.spoken
                XCTAssertFalse(spoken.contains(L10n.text("随时可以开始", "Ready when you are")))
                XCTAssertTrue(
                    spoken.contains { $0.hasPrefix(L10n.text("先在上面完成设置。", "Finish setting up above first.")) },
                    "\(spoken)")
            }
        }
    }

    func testARecentLineOpensInHistoryAndEveryDayIsAnElement() async throws {
        let speech = try installedSpeech()
        let records = records()
        try await withInterface(in: .english) {
            let page = try await window(records: records, speech: speech)
            defer { page.close() }
            XCTAssertTrue(page.spoken.contains { $0.contains(" words · ") && $0.contains(" dictations · ") })
            let line = accessibilityNode("home.recent", in: page.host)
            XCTAssertEqual(line?.accessibilityPerformPress?(), true)
            XCTAssertEqual(state.selection, .records)
            try await waitForLayout(in: page.host) { state.recordFocus == nil }
            XCTAssertNil(state.recordFocus, "History went to the line")
            var opened: [String] = []
            let rows = HomeRecentRow.latest(spoken: [], inputs: records.history.items, now: Date())
            let recent = PagePreview(HomeRecent(rows: rows, hint: "") { opened.append($0) })
            defer { recent.close() }
            _ = accessibilityNode("home.recent", in: recent.host)?.accessibilityPerformPress?()
            XCTAssertEqual(opened, ["said-2"], "The newest one stands first")
        }
    }

    func testBeforeTheFirstDictation() async throws {
        let speech = try installedSpeech()
        for language in AppLanguage.allCases {
            try await withInterface(in: language) {
                let page = try await window(records: records(empty: true), speech: speech)
                defer { page.close() }
                try renderPreview("home-first-\(language.rawValue)", in: page.host)
                let spoken = page.spoken
                XCTAssertTrue(spoken.contains(L10n.text("按右 ⌥", "Press Right ⌥")), "\(spoken)")
                XCTAssertTrue(spoken.contains(L10n.text("你说的话会出现在这里", "Your words will land here")), "\(spoken)")
                XCTAssertTrue(spoken.contains(L10n.text("还没有语音输入", "Nothing dictated yet")), "\(spoken)")
            }
        }
    }

    func testACaptureFromTheFirstSecondToItsWords() async throws {
        let speech = try installedSpeech()
        let records = records()
        let details = try details()
        try await withInterface(in: .english) {
            details.newCapture(observedStart: true)
            listen()
            var page = try await window(records: records, speech: speech, details: details)
            XCTAssertTrue(page.spoken.contains("Listening"), "\(page.spoken)")
            try renderPreview("home-listen", in: page.host)
            page.close()

            await details.refresh()
            page = try await window(records: records, speech: speech, details: details)
            // A hidden window calls what it has stale.
            await details.refresh()
            page.host.layoutSubtreeIfNeeded()
            XCTAssertTrue(page.spoken.contains("Move the design review to Monday."), "\(page.spoken)")
            XCTAssertTrue(page.spoken.contains("View full transcript"), "\(page.spoken)")
            try renderPreview("home-words", in: page.host)
            page.close()
        }
    }

    func testTheFullTranscriptTakesThePageUntilTheCaptureEnds() async throws {
        let speech = try installedSpeech()
        let records = records()
        let details = try details()
        try await withInterface(in: .english) {
            details.newCapture(observedStart: true)
            listen()
            await details.refresh()
            state.liveTranscriptOpen = true
            var page = try await window(records: records, speech: speech, details: details)
            await details.refresh()
            page.host.layoutSubtreeIfNeeded()
            XCTAssertTrue(page.spoken.contains("Back to live"), "\(page.spoken)")
            XCTAssertFalse(page.spoken.contains("+45% vs previous 7 days"), "The transcript takes the page")
            try renderPreview("home-full", in: page.host)
            page.close()

            state.liveTranscriptOpen = false
            model.setCapturing(false)
            model.apply(.state(.initial))
            page = try await window(records: records, speech: speech, details: details)
            XCTAssertTrue(page.spoken.contains("Ready when you are"), "\(page.spoken)")
            page.close()
        }
    }

    func testEveryStateOfACaptureHasItsWords() async throws {
        let speech = try installedSpeech()
        let records = records()
        func said(_ capture: CoreState.Capture, capturing: Bool, connected: Bool = true, name: String) async throws
            -> [String]
        {
            model.setConnected(connected)
            model.setCapturing(capturing)
            var core = CoreState.initial
            core.capture = capture
            model.apply(.state(core))
            let page = try await window(records: records, speech: speech)
            defer { page.close() }
            try renderPreview(name, in: page.host)
            return page.spoken
        }
        try await withInterface(in: .english) {
            let starting = try await said(.starting, capturing: true, name: "home-starting")
            XCTAssertTrue(starting.contains("Starting") && starting.contains("Stop"), "\(starting)")
            let thinking = try await said(.stopping, capturing: false, name: "home-thinking")
            XCTAssertTrue(thinking.contains("Thinking") && thinking.contains("Recording ended"), "\(thinking)")
            XCTAssertTrue(thinking.contains("Start"), "The next request can start")
            let waiting = try await said(.off, capturing: false, connected: false, name: "home-connecting")
            XCTAssertTrue(waiting.contains("Connecting…"), "\(waiting)")
        }
    }

    func testVoiceAssistantWaitsForASubscriptionInStartsPlace() async throws {
        subscription(.missing)
        let speech = try installedSpeech()
        for language in AppLanguage.allCases {
            try await withInterface(in: language) {
                let page = try await window(records: records(), speech: speech)
                defer { page.close() }
                try renderPreview("home-subscription-\(language.rawValue)", in: page.host)
                XCTAssertNotNil(accessibilityNode("home.setup.subscription", in: page.host))
                XCTAssertFalse(page.spoken.contains(L10n.text("开始", "Start")))
            }
        }
    }

    func testAShortcutThatCannotBeUsedIsSaidWithItsButton() async throws {
        for key in [AppPreferences.openHootInputShortcutKey, AppPreferences.openHootTaskShortcutKey] {
            defaults.set("tap:61", forKey: key)
        }
        let hotkey = HotkeyMonitor(defaults: defaults)
        XCTAssertThrowsError(try hotkey.switchTo(hotkey.shortcuts.openHootTask, for: .openHootInput))
        XCTAssertNotNil(hotkey.problem(for: .openHootTask))
        model.captureShortcut = nil
        let speech = try installedSpeech()
        for language in AppLanguage.allCases {
            try await withInterface(in: language) {
                let page = try await window(records: records(), speech: speech, hotkey: hotkey)
                defer { page.close() }
                try renderPreview("home-shortcut-\(language.rawValue)", in: page.host)
                XCTAssertTrue(page.spoken.contains(L10n.text("语音助手快捷键", "Voice Assistant shortcut")), "\(page.spoken)")
                XCTAssertTrue(page.spoken.contains(L10n.text("恢复默认", "Reset")), "\(page.spoken)")
                let hint = L10n.text(
                    "快捷键不可用，请在设置中更换。在任意 App 里语音输入，短按或按住右 ⌥。",
                    "Shortcut unavailable. Change it in Settings. To dictate in any app, tap or hold Right ⌥.")
                XCTAssertTrue(page.spoken.contains(hint), "\(page.spoken)")
            }
        }
    }

    // MARK: Its words

    func testTheLinesSayOnlyWhatIsKnown() async throws {
        await withInterface(in: .english) {
            XCTAssertEqual(HomeSummary.counted(dictations: 148, tasks: 6), "in 148 dictations and 6 tasks")
            XCTAssertEqual(HomeSummary.counted(dictations: 1, tasks: 1), "in 1 dictation and 1 task")
            XCTAssertEqual(HomeSummary.counted(dictations: 2, tasks: 0), "in 2 dictations")
            XCTAssertEqual(HomeSummary.counted(dictations: 0, tasks: 6), "6 tasks")
            XCTAssertEqual(HomeSummary.counted(dictations: 0, tasks: 0), "Nothing dictated")
            XCTAssertEqual(HomeSummary.counted(dictations: 0, tasks: 0, ever: false), "Nothing dictated yet")
            let now = date(1, 14)
            let calendar = calendar
            func saved(_ minutes: Int?, since: Date? = nil) -> String? {
                HomeSummary.saved(minutes, since: since, now: now, calendar: calendar)
            }
            XCTAssertNil(saved(nil))
            XCTAssertNil(saved(0))
            XCTAssertEqual(saved(12), "about 12 min saved over typing")
            XCTAssertEqual(saved(61), "about 1 hr saved over typing")
            XCTAssertEqual(saved(100, since: date(1, 4)), "about 2 hr saved over typing since Jan 4")
            XCTAssertEqual(
                HomeSummary.lifetime(words: 12_345, tasks: 12, savedMinutes: 301),
                "Counts finished dictations. Since you installed OpenHoot: 12,345 words, 12 tasks, "
                    + "about 5 hr saved over typing.")
            XCTAssertEqual(
                HomeSummary.lifetime(words: 1, tasks: 0, savedMinutes: 0),
                "Counts finished dictations. Since you installed OpenHoot: 1 word.")
            XCTAssertEqual(HomeSummary.change(61, days: 7), "+61% vs previous 7 days")
            XCTAssertEqual(HomeSummary.change(-3, days: 30), "-3% vs previous 30 days")
            XCTAssertEqual(HomeSummary.change(0, days: 7), "0% vs previous 7 days")
        }
    }

    func testTasksCountByTheirStartAndARangeOlderThanSpeakingTimeSaysSo() async throws {
        let now = date(1, 14)
        let usage = DictationUsage(saved: .init(since: date(1, 4)), now: now, calendar: calendar)
        for day in 4...14 {
            usage.record(words(400), at: date(1, day), seconds: 150, app: nil)
        }
        let spoken = OpenHootHistory.entries([
            task("in", at: date(1, 8, 0)), task("out", at: date(1, 7, 23)),
        ])
        await withInterface(in: .english) {
            let week = HomeSummary(usage: usage, spoken: spoken, days: 7, now: now, calendar: calendar)
            XCTAssertEqual(week.headline, "2,800 words")
            XCTAssertEqual(week.lines, ["in 7 dictations and 1 task", "about 53 min saved over typing"])
            let month = HomeSummary(usage: usage, spoken: spoken, days: 30, now: now, calendar: calendar)
            XCTAssertEqual(
                month.lines, ["in 11 dictations and 2 tasks", "about 1 hr saved over typing since Jan 4"])
        }
    }

    func testARecentLineIsOneLineWithItsTimeAndApp() async throws {
        let now = date(1, 14, 18)
        await withInterface(in: .english) {
            XCTAssertEqual(HomeRecentRow.time(date(1, 14, 16), now: now, calendar: calendar), "16:00")
            XCTAssertEqual(HomeRecentRow.time(date(1, 13, 9), now: now, calendar: calendar), "Yesterday 09:00")
            XCTAssertEqual(HomeRecentRow.time(date(1, 12, 9), now: now, calendar: calendar), "Jan 12")
            let history = OpenHootInputHistory(now: now)
            for hour in 10...14 {
                history.record(
                    "One\n  two \(hour)", id: "\(hour)", at: date(1, 14, hour),
                    app: hour == 13 ? nil : DictationApp(bundleID: "app.notes", name: "Notes"))
            }
            let rows = HomeRecentRow.latest(
                spoken: OpenHootHistory.entries([task("t", at: date(1, 14, 15))]), inputs: history.items, now: now)
            XCTAssertEqual(rows.map(\.text), ["Do t", "One two 14", "One two 13", "One two 12"])
            XCTAssertEqual(rows.map(\.app), ["Voice Assistant", "Notes", nil, "Notes"])
        }
    }

    func testTheShortcutInHomesSentences() async throws {
        XCTAssertEqual(HomeShortcut.short("Right ⌥ Option"), "Right ⌥")
        XCTAssertEqual(HomeShortcut.short("⌃⌥ Space"), "⌃⌥ Space")
        await withInterface(in: .english) {
            XCTAssertEqual(
                HomeShortcut(HotkeyMonitor(defaults: defaults))?.anywhere, "To dictate in any app, tap or hold Right ⌥."
            )
            defaults.set("double:61", forKey: AppPreferences.openHootInputShortcutKey)
            let double = HomeShortcut(HotkeyMonitor(defaults: defaults))
            XCTAssertEqual(double?.headline, "Double-tap Right ⌥")
            XCTAssertEqual(double?.anywhere, "To dictate in any app, double-tap Right ⌥.")
        }
        await withInterface(in: .chinese) {
            for (saved, headline, start) in [
                ("tap:61", "按右 ⌥", "短按右 ⌥ 开始说话"), ("tap:63", "按 Fn", "短按 Fn 开始说话"),
                ("key:49:3", "按 ⌃⌥空格", "按一下 ⌃⌥空格开始说话"),
            ] {
                defaults.set(saved, forKey: AppPreferences.openHootInputShortcutKey)
                let shortcut = HomeShortcut(HotkeyMonitor(defaults: defaults))
                XCTAssertEqual(shortcut?.headline, headline)
                XCTAssertEqual(shortcut?.firstUse.contains(start), true, shortcut?.firstUse ?? saved)
            }
        }
    }

    // MARK: The chart

    func testBarsReachBothEdgesAndLabelsStayInside() {
        let bars = DayBars(count: 30, width: 944)
        XCTAssertEqual(bars.center(0), 4)
        XCTAssertEqual(bars.center(29), 940)
        XCTAssertEqual(bars.nearest(to: -20), 0)
        XCTAssertEqual(bars.nearest(to: 2_000), 29)
        for index in 0..<30 { XCTAssertEqual(bars.nearest(to: bars.center(index) + 10), index) }
        XCTAssertEqual(bars.dated, [1, 8, 15, 22, 29])
        XCTAssertEqual(bars.dateAlignment(29), .trailing)
        XCTAssertEqual(bars.dateAlignment(8), .center)
        XCTAssertEqual(bars.label(0).edge, .leading)
        XCTAssertEqual(bars.label(0).inset, 0)
        XCTAssertEqual(bars.label(29).edge, .trailing)
        XCTAssertEqual(bars.label(29).inset, 0)
        XCTAssertEqual(DayBars.height(0, most: 900, full: 184), 8)
        XCTAssertEqual(DayBars.height(450, most: 900, full: 184), 92)
        XCTAssertEqual(DayBars.height(0, most: 0, full: 184), 8)
    }

    func testTheDayUnderThePointerIsNamed() async throws {
        let points = records().usage.days(30, now: Date())
        for (language, name) in [(AppLanguage.english, "home-hover"), (.chinese, "home-hover-zh")] {
            try await withInterface(in: language) {
                let page = PagePreview(
                    VStack(spacing: 40) {
                        ForEach([0, 8, 29], id: \.self) {
                            HomeChart(points: points, range: 7, now: Date(), pointed: $0)
                        }
                    }
                    .padding(48), height: 900)
                defer { page.close() }
                try renderPreview(name, in: page.host)
            }
        }
    }

    func testTheDaysMoveOnAtMidnight() async throws {
        let records = DictationStores(
            tally: OpenHootInputTally(defaults: defaults), usage: DictationUsage(calendar: calendar))
        records.usage.record(words(40), at: date(1, 8), seconds: 20, app: nil)
        func days(_ now: Date) -> [String] {
            let page = PagePreview(
                HomeNumbers(
                    hotkey: HotkeyMonitor(defaults: defaults), model: model, records: records, state: state, now: now))
            defer { page.close() }
            return page.spoken
        }
        let (late, early) = (date(1, 14, 23), date(1, 15, 0))
        await withInterface(in: .english) {
            let evening = days(late)
            XCTAssertTrue(evening.contains("40 words") && evening.contains("Thu, Jan 14"), "\(evening)")
            XCTAssertFalse(evening.contains("Fri, Jan 15"))
            let morning = days(early)
            XCTAssertTrue(morning.contains("0 words") && morning.contains("Fri, Jan 15"), "\(morning)")
        }
    }

    func testTheWaveRestsWhileItsWindowIsOutOfSight() {
        _ = NSApplication.shared
        let marker = WindowSight.Marker()
        var seen: [Bool] = []
        marker.changed = { seen.append($0) }
        let windows = (0..<2).map { _ in
            NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        }
        func change(_ window: NSWindow) {
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        windows[0].contentView?.addSubview(marker)
        change(windows[1])
        XCTAssertEqual(seen, [], "Only its own window")
        change(windows[0])
        XCTAssertEqual(seen, [false])
        marker.removeFromSuperview()
        change(windows[0])
        XCTAssertEqual(seen, [false])
    }

    func testADaysDetailLeavesOutSpeakingTimeThatWasNotKept() async {
        await withInterface(in: .english) {
            var day = DictationUsage.Day()
            XCTAssertEqual(HomeChart.detail(day), "Nothing dictated")
            day.slots[2] = 941
            day.dictations = 28
            XCTAssertEqual(HomeChart.detail(day), "941 words · 28 dictations")
            day.seconds = 300
            XCTAssertEqual(HomeChart.detail(day), "941 words · 28 dictations · 5 min")
        }
    }

    // MARK: Made up

    private let calendar = DictationUsage.calendar

    private func date(_ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour))!
    }

    private func words(_ count: Int) -> String { String(repeating: "word ", count: count) }

    private func task(_ id: String, at date: Date) -> TaskSnapshot {
        let at = date.timeIntervalSince1970 * 1000
        return TaskSnapshot(
            id: id, seq: 1, origin: .user, kind: .action, title: id, dispatchText: "Do \(id)", status: .done,
            startedAt: at, finishedAt: at)
    }

    private func spokenTask() {
        var asked = task("review", at: Date().addingTimeInterval(-600))
        asked.dispatchText = "Move the design review to Monday and tell everyone."
        model.apply(.task(asked))
    }

    /// Thirty days ending now, and the last few texts.
    private func records(empty: Bool = false) -> DictationStores {
        let tally = OpenHootInputTally(defaults: defaults)
        let usage = DictationUsage(saved: .init(since: .distantPast), save: { _ in })
        let history = OpenHootInputHistory()
        guard !empty else { return DictationStores(tally: tally, history: history, usage: usage) }
        let now = Date()
        let day = [
            320, 610, 180, 0, 0, 720, 540, 880, 460, 390, 0, 210, 760, 930, 640, 820, 500, 0, 270, 690, 1010, 580, 740,
            890, 0, 310, 960, 1180, 850, 1320,
        ]
        for (index, count) in day.enumerated() where count > 0 {
            let at = calendar.date(byAdding: .day, value: index - 29, to: now)!
            for _ in 0..<10 { usage.record(words(count / 10), at: at, seconds: Double(count) / 23, app: nil) }
        }
        let notes = DictationApp(bundleID: "app.notes", name: "Notes")
        let mail = DictationApp(bundleID: "app.mail", name: "Mail")
        for (index, (text, app)) in [
            ("The new build is ready, and the onboarding page loads twice as fast as it did last week.", notes),
            (
                "Thanks for the notes. I will send the revised plan before lunch tomorrow, with the open questions.",
                mail
            ),
            ("把周五的演示改到下午三点，会议室不变，记得提前十分钟到。", notes),
        ].enumerated() {
            history.record(text, id: "said-\(index)", at: now.addingTimeInterval(Double(index - 3) * 900), app: app)
        }
        return DictationStores(tally: tally, history: history, usage: usage)
    }

    private func subscription(_ state: ExecutorsSnapshot.Executor.State) {
        model.apply(.executors(.init(preferred: .codex, executors: [.init(id: .codex, state: state)])))
    }

    /// An installed speech model. Its files are empty space of the right size, so Home sees one that only
    /// waits for its check and has nothing to ask for.
    private func installedSpeech() throws -> TranscriptionModels {
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en-US"])
        let speech = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        try makeInventory(speech, in: library.directory(for: speech))
        try library.save(.init(model: speech))
        let models = TranscriptionModels(library: library)
        XCTAssertEqual(models.setupStatus, .verificationPending)
        return models
    }

    private func details() throws -> CaptureDetailStore {
        TraceProtocol.body.withLock {
            $0 =
                #"{"captureID":"c1","sentences":[{"index":0,"speaker":null,"text":"Move the design review to Monday.","n":1},{"index":1,"speaker":null,"text":"And tell everyone who was invited, with the new room.","n":2}],"tail":[{"speaker":null,"text":"Then find"}],"events":[]}"#
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TraceProtocol.self]
        return CaptureDetailStore(port: 47999, session: URLSession(configuration: configuration))
    }

    private func listen() {
        model.setCapturing(true)
        var core = CoreState.initial
        core.capture = .on
        model.apply(.state(core))
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    /// The whole window, never shown.
    private func window(
        records: DictationStores, speech: TranscriptionModels, details: CaptureDetailStore? = nil,
        hotkey: HotkeyMonitor? = nil, size: NSSize = .init(width: 1040, height: 800),
        permissions statuses: [PermissionKind: PermissionStatus] = [
            .microphone: .granted, .accessibility: .granted, .screenRecording: .granted,
        ]
    ) async throws -> PagePreview {
        let intent = IntentModels(home: home)
        intent.select(.codex)
        let permissions = SystemPermissions(
            openURL: { _ in true }, screenRecordingInNewLaunch: { nil }, requestMicrophone: { false },
            readStatuses: { statuses })
        state.selection = .home
        let view = MainWindowView(
            model: model, state: state, details: details ?? CaptureDetailStore(port: 1),
            inputDevices: AudioInputDevices(), hotkey: hotkey ?? HotkeyMonitor(defaults: defaults),
            recordActions: RecordActions(), speechModels: speech, intentModels: intent,
            agents: InstalledAgents(home: home, application: { _ in nil }), meter: LevelMeter(), toggleCapture: {},
            openDebug: {}, onboarding: OnboardingFlow(), permissions: permissions, send: { _ in },
            finishOnboarding: {}, records: records)
        let page = PagePreview(view, width: size.width, height: size.height + MainTopBar.height)
        // Home waits for the first reading of the permissions.
        try await waitForLayout(in: page.host) { permissions.known }
        return page
    }
}
