import AppKit
import SwiftUI
import XCTest

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// The History page: a list by day, and the open entry with its versions, recording and actions.
@MainActor
final class HistoryPageTests: XCTestCase {
    private static let review = "D3B6A1F2-5C4E-4B5A-9E55-0A6B1C2D3E4F"
    private static let notes = DictationApp(bundleID: "com.apple.Notes", name: "Notes")
    private static let textEdit = DictationApp(bundleID: "com.apple.TextEdit", name: "TextEdit")
    private static let terminal = DictationApp(bundleID: "com.apple.Terminal", name: "Terminal")
    private static let mail = DictationApp(bundleID: "org.example.mail", name: "A Mail App with a Long Name")
    private static let messages = DictationApp(bundleID: "com.apple.MobileSMS", name: "Messages")

    private var home = FileManager.default.temporaryDirectory
    private var arguments: [String: Any] = [:]
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        home = FileManager.default.temporaryDirectory.appendingPathComponent("openhoot-history-\(UUID().uuidString)")
        arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        speak(.english)
    }

    override func tearDown() async throws {
        for window in windows { window.contentView = nil }
        windows = []
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        try? FileManager.default.removeItem(at: home)
    }

    /// L10n reads the process defaults. Override the language only in memory.
    private func speak(_ language: AppLanguage) {
        var localized = arguments
        localized[AppPreferences.languageKey] = language.rawValue
        UserDefaults.standard.setVolatileDomain(localized, forName: UserDefaults.argumentDomain)
    }

    // MARK: Invented records

    private func at(_ hour: Int, _ minute: Int, daysAgo: Int = 0) -> Double {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: Date()))!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!.timeIntervalSince1970 * 1000
    }

    private var items: [OpenHootInputHistory.Item] {
        [
            .init(
                id: Self.review,
                text:
                    "Let’s move the review to Monday at ten. We’ll use the room on the 12th floor, so please read the document before then.",
                at: at(16, 40),
                spoken:
                    "Um, let’s move the review to, uh, Sunday, no, Monday at ten. We’ll use the room on the twelfth floor, so please read the document before then.",
                seconds: 11.4, app: Self.notes),
            .init(
                id: "same",
                text: "Could everyone please add the acceptance cases for their modules by end of day tomorrow?",
                at: at(16, 33),
                spoken: "Could everyone please add the, the acceptance cases for their modules by end of day tomorrow?",
                seconds: 9, app: Self.textEdit),
            .init(
                id: "split",
                text: "Split this function into two steps: validate the arguments first, then send the request.",
                at: at(16, 26),
                spoken: "Split this function into two steps. Validate the arguments first, then send the request.",
                seconds: 8, app: Self.terminal),
            .init(
                id: "dinner", text: "晚饭我来订，七点在楼下那家，人到齐了再点菜。", at: at(16, 18),
                spoken: "嗯，晚饭我来订，七点在楼下那家，呃，人到齐了再点菜。", seconds: 7, app: Self.messages),
            .init(
                id: "long",
                text:
                    "The first round went well. Four of the five people we asked finished the setup without help, and the one who stopped was missing a permission. We should say what the permission is for before we ask for it, and show the page again if it was closed. Second, the words on the finish page are too long. Keep the first sentence and move the rest to the help page. I’ll write both by Friday and send them to everyone for a last read before the release.",
                at: at(15, 10),
                spoken:
                    "So, um, the first round went well. Four of the five people we asked finished the setup without help, and the one who stopped was missing a permission. We should say what the permission is for before we ask for it, and show the page again if it was closed. Uh, second, the words on the finish page are too long. Keep the first sentence and move the rest to the help page. I’ll write both by Friday and send them to everyone for a last read before the release.",
                seconds: 92, app: Self.notes),
            .init(
                id: "old", text: "The draft reads well. Shorten the second part and send it to me.",
                at: at(11, 2, daysAgo: 11)),
            .init(id: "lunch", text: "Lunch moved to one o’clock.", at: at(9, 48, daysAgo: 11)),
        ]
    }

    private func task(_ id: String, _ said: String, at: Double) -> TaskSnapshot {
        TaskSnapshot(
            id: id, seq: 1, origin: .user, kind: .research, title: said, dispatchText: said, status: .done,
            progress: nil, summary: nil, detail: nil, startedAt: at, finishedAt: at + 1_000)
    }

    @MainActor private struct Page {
        let host: NSView
        let window: NSWindow
        let model: ActivityOverlayModel
        let state: MainWindowState
        let records: DictationStores
    }

    private func page(
        _ items: [OpenHootInputHistory.Item]? = nil, tasks: Bool = true, open id: String? = nil,
        size: CGSize = CGSize(width: 1040, height: 720)
    ) -> Page {
        let model = ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720, topY: 900,
                screenWidth: 1440))
        model.setConnected(true)
        if tasks {
            model.apply(.task(task("t1", "Move the design review to Monday and tell everyone.", at: at(16, 52))))
            model.apply(.task(task("t2", "Check tomorrow’s schedule and tell me what clashes.", at: at(16, 21))))
        }
        let records = DictationStores(
            history: OpenHootInputHistory(items: items ?? self.items), recordings: DictationRecordings(home: home))
        let state = MainWindowState()
        state.selection = .records
        state.visible = true
        state.recordFocus = id
        let view = VStack(spacing: 0) {
            MainTopBar(model: model, state: state)
            HistoryPage(records: records, model: model, state: state)
        }
        .font(.system(size: 14)).foregroundStyle(MainTheme.text).background(MainTheme.panel)
        .tint(MainTheme.accent)
        .environment(\.colorScheme, .light).environment(\.forceReduceMotion, true)
        .environment(\.accessibilityEnabled, true).ignoresSafeArea()
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        windows.append(window)
        return Page(host: host, window: window, model: model, state: state, records: records)
    }

    private func record(_ id: String, silent: Bool = false) throws {
        var recording = DictationRecording()
        let samples = (0..<16_000 * 3).map { index in
            silent
                ? 0
                : Int16(
                    sin(Double(index) / 9) * abs(sin(Double(index) / 5_000)) * abs(cos(Double(index) / 1_300)) * 16_000)
        }
        recording.append(samples.withUnsafeBytes { Data($0) })
        try DictationRecordings(home: home).save(recording, id: id)
    }

    /// A control outside the scrolling parts, by what VoiceOver calls it. Its title is not asked for:
    /// SwiftUI's menus answer with an attributed string, which ends the test process.
    private func node(_ label: String, in node: AnyObject) -> AnyObject? {
        let own: String? = node.accessibilityLabel?()
        let value: Any? = node.accessibilityValue?()
        if own == label || value as? String == label { return node }
        for child in node.accessibilityChildren?() ?? [] {
            if let match = self.node(label, in: child as AnyObject) { return match }
        }
        return nil
    }

    /// Waits for it: what a key or a click brings can land a layout pass late.
    private func shows(
        _ label: String, in page: Page, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await waitForLayout(in: page.host, until: { node(label, in: page.host) != nil }, file: file, line: line)
    }

    private func press(_ label: String, in page: Page) async throws {
        try await shows(label, in: page)
        let button = try XCTUnwrap(node(label, in: page.host))
        XCTAssertEqual(button.accessibilityPerformPress?(), true)
    }

    private func key(_ characters: String, _ code: UInt16, command: Bool = false, in page: Page) async throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: command ? .command : [], timestamp: 0,
                    windowNumber: page.window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            if !command {
                page.window.sendEvent(event)
            } else if type == .keyDown {
                XCTAssertTrue(page.window.performKeyEquivalent(with: event))
            }
        }
        try await Task.sleep(for: .milliseconds(40))
        page.host.layoutSubtreeIfNeeded()
    }

    private func up(in page: Page) async throws { try await key("\u{F700}", 126, in: page) }
    private func down(in page: Page) async throws { try await key("\u{F701}", 125, in: page) }

    /// Centring settles in a second pass.
    private func settle(_ page: Page) async throws {
        try await Task.sleep(for: .milliseconds(120))
        page.host.layoutSubtreeIfNeeded()
    }

    // MARK: Pictures

    func testAnEntryWithItsChangesAndRecording() async throws {
        try record(Self.review)
        let page = page(open: Self.review)
        XCTAssertNotNil(page.records.recordings?.url(for: Self.review))
        try await shows("Changes 3", in: page)
        XCTAssertNil(page.state.recordFocus, "The page took over what another page asked for")
        XCTAssertNotNil(node("Play", in: page.host))
        XCTAssertNotNil(node("Delete", in: page.host))
        XCTAssertNil(node("View task", in: page.host))
        try await settle(page)
        try renderPreview("history", in: page.host)
        try await press("Changes 3", in: page)
        try await settle(page)
        try renderPreview("history-changes", in: page.host)
        try await press("As spoken", in: page)
        try await settle(page)
        try renderPreview("history-spoken", in: page.host)
    }

    func testAnEntryFromAnEarlierVersion() async throws {
        let page = page(items.filter { [Self.review, "dinner", "old", "lunch"].contains($0.id) }, open: "old")
        try await shows("Copy", in: page)
        XCTAssertNil(node("Polished", in: page.host))
        XCTAssertNil(node("Play", in: page.host))
        try await settle(page)
        try renderPreview("history-old", in: page.host)
    }

    func testASpokenTaskOpensItsTask() async throws {
        let page = page()
        try await shows("View task", in: page)
        XCTAssertNil(node("Delete", in: page.host), "A task is deleted on its own page")
        try await settle(page)
        try renderPreview("history-task", in: page.host)
        try await press("View task", in: page)
        XCTAssertEqual(page.state.selection, .tasks)
        XCTAssertEqual(page.state.taskFocus, .task("t1"))
    }

    func testChinese() async throws {
        speak(.chinese)
        try record("8E9B7B0E-51A1-4C0B-8F0E-6B1D54A0B6D1")
        let dinner = items[3]
        let own = OpenHootInputHistory.Item(
            id: "8E9B7B0E-51A1-4C0B-8F0E-6B1D54A0B6D1", text: dinner.text, at: dinner.at, spoken: dinner.spoken,
            seconds: dinner.seconds, app: dinner.app)
        let page = page(items.filter { $0.id != "dinner" } + [own], open: own.id)
        try await shows("改动 2", in: page)
        try await settle(page)
        try renderPreview("history-zh", in: page.host)
        try await press("改动 2", in: page)
        try await settle(page)
        try renderPreview("history-zh-changes", in: page.host)
    }

    func testTheSmallestWindow() async throws {
        try record(Self.review)
        for language in AppLanguage.allCases {
            speak(language)
            let page = page(open: Self.review, size: MainWindowPlacement.minimum)
            try await shows(L10n.text("改动 3", "Changes 3"), in: page)
            try await settle(page)
            try renderPreview("history-small-\(language.rawValue)", in: page.host)
        }
    }

    func testNothingKeptYet() async throws {
        let page = page([], tasks: false)
        try await shows("Nothing here yet", in: page)
        XCTAssertNil(node("Dictation", in: page.host), "Nothing to filter")
        try renderPreview("history-empty", in: page.host)
    }

    func testAFilterWithoutEntriesKeepsTheControls() async throws {
        let page = page(items, tasks: false)
        try await press("Voice Assistant", in: page)
        try await shows("Nothing to show", in: page)
        try renderPreview("history-none", in: page.host)
        try await press("Dictation", in: page)
        try await shows("Copy", in: page)
    }

    /// The parts that need typing or a click on a menu, on their own.
    func testMarksAndTheDictionaryPopover() throws {
        for language in AppLanguage.allCases {
            speak(language)
            try renderPreview("history-parts-\(language.rawValue)", in: parts())
        }
    }

    private func parts() -> NSView {
        let entry = OpenHootHistory.entries([], inputs: items).first { $0.id == Self.review }!
        let rewritten = OpenHootHistory.entries(
            [],
            inputs: [
                .init(
                    id: "r", text: "Ask Lena for the numbers.", at: 0,
                    spoken: "so maybe someone could get those figures from her, I mean Lena")
            ])[0]
        let longNamed = OpenHootHistory.entries([], inputs: [.init(id: "m", text: "Hi", at: 0, app: Self.mail)])[0]
        let view = VStack(alignment: .leading, spacing: 24) {
            OpenHootHistoryList(
                days: OpenHootHistory.Listing(
                    OpenHootHistory.entries([], inputs: items), query: .init(search: "the re")
                )
                .days, chosen: Self.review, words: "the re", now: Date()
            ) { _ in }
            .frame(width: OpenHootHistoryList.width)
            HistoryWords(
                entry: entry, changes: DictationChanges(spoken: entry.spoken!, text: entry.said), version: .polished,
                words: "the re")
            HistoryWords(
                entry: rewritten, changes: DictationChanges(spoken: rewritten.spoken!, text: rewritten.said),
                version: .changes, words: "")
            HStack(alignment: .top, spacing: 24) {
                HistoryAddWord(dictionary: DictationDictionary()).border(MainTheme.line)
                VStack(alignment: .leading, spacing: 8) {
                    HistoryAppMenu(apps: OpenHootHistory.apps([entry]), app: .constant(Self.notes.bundleID))
                    HistoryAppMenu(apps: OpenHootHistory.apps([longNamed]), app: .constant(Self.mail.bundleID))
                }
            }
        }
        .padding(24).frame(width: 603, height: 940, alignment: .topLeading).background(MainTheme.panel)
        .foregroundStyle(MainTheme.text).environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: .aqua)
        host.frame = CGRect(x: 0, y: 0, width: 603, height: 940)
        host.layoutSubtreeIfNeeded()
        return host
    }

    // MARK: Behaviour

    func testTheKeyboardMovesThroughTheList() async throws {
        let page = page(open: Self.review)
        try await settle(page)
        XCTAssertNil(node("View task", in: page.host))
        try await up(in: page)
        // The spoken task is above the dictation
        try await shows("View task", in: page)
        try await up(in: page)
        // The first one stays
        try await shows("View task", in: page)
        try await down(in: page)
        XCTAssertNil(node("View task", in: page.host))
    }

    func testSearchingMarksWhatItFoundAndEscReturnsToTheList() async throws {
        let page = page(open: Self.review)
        try await settle(page)
        try await key("f", 3, command: true, in: page)
        let field = try XCTUnwrap(page.window.firstResponder as? NSTextView, "⌘F goes to the search field")
        field.insertText("THE re", replacementRange: field.selectedRange())
        try await shows("Clear", in: page)
        try await settle(page)
        try renderPreview("history-search", in: page.host)
        try await key("\u{1B}", 53, in: page)
        XCTAssertNil(node("Clear", in: page.host))
        try await up(in: page)
        // The list has the keyboard again
        try await shows("View task", in: page)
        try await down(in: page)
        try await key("f", 3, command: true, in: page)
        let again = try XCTUnwrap(page.window.firstResponder as? NSTextView)
        again.insertText("qqq", replacementRange: again.selectedRange())
        try await shows("Nothing matches “qqq”", in: page)
        XCTAssertNil(node("Copy", in: page.host))
        try await key("\u{1B}", 53, in: page)
        // What was open comes back
        try await shows("Changes 3", in: page)
        try await up(in: page)
        // The list was gone and still has the keyboard
        try await shows("View task", in: page)
    }

    func testAnEntryOpenedFromAnotherPageIsNeverHidden() async throws {
        let page = page(open: Self.review)
        try await press("Voice Assistant", in: page)
        try await shows("View task", in: page)
        page.state.revealRecord("long")
        try await shows("Changes 2", in: page)
        XCTAssertNil(page.state.recordFocus)
        try await settle(page)
        try renderPreview("history-long", in: page.host)
    }

    func testTheChosenEntryIsKeptWhileAnotherPageIsOpen() async throws {
        let first = page()
        try await settle(first)
        XCTAssertNil(first.state.recordChosen, "Nobody chose the newest one")
        try await down(in: first)
        let chosen = try XCTUnwrap(first.state.recordChosen)
        try await settle(first)
        XCTAssertEqual(first.state.recordChosen, chosen)
        first.state.revealRecord("long")
        try await shows("Changes 2", in: first)
        XCTAssertEqual(first.state.recordChosen, "long")
    }

    func testARecordingAppearsOnceItIsWritten() async throws {
        let page = page(open: Self.review)
        try await settle(page)
        XCTAssertNil(node("Play", in: page.host))
        try record(Self.review)
        page.records.history.recordingSaved(Self.review)
        try await shows("Play", in: page)
    }

    /// Silent, and skipped where no sound device can play it.
    func testPlaybackStopsWithTheWindowAndWithTheEntry() async throws {
        try record(Self.review, silent: true)
        let probe = RecordingPlayer()
        XCTAssertTrue(probe.open(try XCTUnwrap(DictationRecordings(home: home).url(for: Self.review))))
        probe.toggle()
        try XCTSkipUnless(probe.playing, "No sound device")
        probe.close()
        let page = page(open: Self.review)
        try await settle(page)
        try await key(" ", 49, in: page)
        // Space plays
        try await shows("Pause", in: page)
        page.state.visible = false
        try await shows("Play", in: page)
        // Closing the window stops it
        try await shows("0:00 of 0:03", in: page)
        page.state.visible = true
        try await press("Play", in: page)
        try await up(in: page)
        XCTAssertNil(node("Pause", in: page.host))
        try await down(in: page)
        // Another entry stopped it
        try await shows("Play", in: page)
        try await press("Play", in: page)
        try await shows("Pause", in: page)
        // Dictation is not a capture for the island, but the microphone hears the recording.
        page.model.microphoneOn = true
        try await shows("Play", in: page)
        try await key(" ", 49, in: page)
        XCTAssertNil(node("Pause", in: page.host))
    }

    func testDeletingTakesTheRecordingAlongAndOpensAnotherEntry() async throws {
        try record(Self.review)
        let page = page(open: Self.review)
        try await settle(page)
        page.records.delete(Self.review)
        XCTAssertNil(page.records.recordings?.url(for: Self.review))
        XCTAssertFalse(page.records.history.items.contains { $0.id == Self.review })
        try await shows("View task", in: page)
        XCTAssertNil(node("Play", in: page.host))
    }

    func testTheAppMenuCountsAndChooses() throws {
        var app: String?
        let entries = OpenHootHistory.entries([], inputs: items)
        let choices = HistoryAppChoices(
            apps: OpenHootHistory.apps(entries), app: Binding(get: { app }, set: { app = $0 }))
        let menu = NSHostingMenu(rootView: choices)
        menu.update()
        XCTAssertEqual(menu.items.map(\.title), ["All apps", "", "Notes", "TextEdit", "Terminal", "Messages"])
        XCTAssertEqual(menu.items.map { $0.badge?.stringValue }, [nil, nil, "2", "1", "1", "1"])
        XCTAssertEqual(menu.items.first?.state, .on)
        XCTAssertEqual(menu.items.last?.image?.size, NSSize(width: 16, height: 16))
        menu.performActionForItem(at: 2)
        XCTAssertEqual(app, Self.notes.bundleID)
    }

    func testAWordHeardWrongJoinsTheDictionary() {
        let dictionary = DictationDictionary()
        XCTAssertNil(HistoryAddWord.add(" ", heardAs: "open hood", to: dictionary))
        XCTAssertEqual(HistoryAddWord.add("OpenHoot", heardAs: "", to: dictionary)?.english, "Added to Dictionary")
        XCTAssertEqual(
            HistoryAddWord.add("openhoot", heardAs: "", to: dictionary)?.english, "Already in your dictionary")
        XCTAssertEqual(
            HistoryAddWord.add("OpenHoot", heardAs: "open hood", to: dictionary)?.english,
            "Already in your dictionary. Added what it was heard as")
        XCTAssertEqual(dictionary.words.map(\.word), ["OpenHoot"])
        XCTAssertEqual(dictionary.correct("open hood is here"), "OpenHoot is here")
        XCTAssertEqual(
            HistoryAddWord.add("OpenHoot", heardAs: "Open Hood", to: dictionary)?.english, "Already in your dictionary")
    }

    func testChangesAreMarkedWithoutColour() {
        let changes = DictationChanges(spoken: "我们周三开会", text: "我们周五开会")
        let changed = HistoryText.changed(changes)
        XCTAssertEqual(String(changed.characters), "我们周三\u{2009}五开会")
        XCTAssertEqual(changed.runs.filter { $0.strikethroughStyle != nil }.count, 1)
        XCTAssertEqual(changed.runs.filter { $0.underlineStyle != nil }.count, 1)
        XCTAssertEqual(HistoryText.described(changes), "我们周(removed: 三)(added: 五)开会")
        let polished = HistoryText.polished("我们周五开会", changes: changes, words: "周五", size: 28)
        XCTAssertEqual(String(polished.characters), "我们周五开会")
        XCTAssertEqual(
            polished.runs.filter { $0.font != nil }.map { String(polished[$0.range].characters) }.joined(), "周五")
    }

    func testBarsKeepTheLoudestPartOfTheirShare() {
        var levels = [Double](repeating: 0.1, count: 60)
        levels[31] = 1
        for width in [60.0, 243, 396, 900] {
            let bars = RecordingWave.bars(levels, width: width)
            XCTAssertEqual(bars.count, Int((width + 3) / 7))
            XCTAssertEqual(bars.max(), 1)
        }
        XCTAssertTrue(RecordingWave.bars(levels, width: 0).isEmpty)
        XCTAssertEqual(RecordingWave.bars([], width: 11), [0, 0])
    }

    func testDaysAreNamedFromToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_768_392_000)
        func text(daysAgo: Double) -> [String] {
            let day = now.addingTimeInterval(-daysAgo * 86_400)
            return [
                HistoryDate.name(day, now: now, calendar: calendar),
                HistoryDate.detail(day, now: now, calendar: calendar),
            ]
        }
        XCTAssertEqual(text(daysAgo: 0), ["Today", "Wed, Jan 14"])
        XCTAssertEqual(text(daysAgo: 1), ["Yesterday", "Tue, Jan 13"])
        XCTAssertEqual(text(daysAgo: 11), ["Jan 3", "Saturday"])
        XCTAssertEqual(text(daysAgo: 20), ["Dec 25, 2025", "Thursday"])
        speak(.chinese)
        XCTAssertEqual(text(daysAgo: 0), ["今天", "1月14日 周三"])
        XCTAssertEqual(text(daysAgo: 11), ["1月3日", "星期六"])
    }
}
