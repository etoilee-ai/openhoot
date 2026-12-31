import OpenHootClient
import OpenHootModelLibrary
import SwiftUI
import XCTest

@testable import OpenHootDesktop
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
final class DictionaryViewTests: XCTestCase {
    func testReturnAddsOneSpellingAndRepeatLocatesIt() throws {
        let dictionary = ProofreadingDictionary()
        let model = DictionaryModel(dictionary: dictionary)
        model.type("   ")
        XCTAssertFalse(model.canAdd)
        model.submit()
        XCTAssertTrue(dictionary.entries.isEmpty)
        model.type("  青岚  ")
        XCTAssertTrue(model.canAdd)
        model.submit()
        let entry = try XCTUnwrap(dictionary.entries.first)
        XCTAssertTrue(entry.alias.isEmpty)
        XCTAssertTrue(entry.enabled)
        XCTAssertEqual(entry.source, .manual)
        XCTAssertEqual(entry.term, "青岚")
        XCTAssertEqual(dictionary.hints(raw: "发给青兰", draft: "发给青兰。"), ["青岚"])
        XCTAssertEqual(model.landed, entry.id.uuidString)
        XCTAssertEqual(model.draft, "")
        model.type("青岚")
        XCTAssertFalse(model.canAdd)
        model.submit()
        XCTAssertEqual(dictionary.entries, [entry])
        XCTAssertEqual(model.draft, "")
        XCTAssertNil(model.issue)
    }

    func testEditAndUndoPreserveAnExistingLocalOnlyChoice() throws {
        let dictionary = ProofreadingDictionary()
        let entry = ProofreadingDictionary.Entry(term: "MiraForge", alias: "mira forge", enabled: false)
        try dictionary.save(entry)
        let model = DictionaryModel(dictionary: dictionary)
        let key = entry.id.uuidString
        model.edit(key)
        model.type("MiraKit")
        model.submit()
        var renamed = entry
        renamed.term = "MiraKit"
        XCTAssertEqual(dictionary.entries, [renamed])
        model.remove(key)
        XCTAssertTrue(dictionary.entries.isEmpty)
        model.undo()
        XCTAssertEqual(dictionary.entries.first?.enabled, false)
        XCTAssertTrue(dictionary.hints(raw: "Mira Kit", draft: "Mira Kit.").isEmpty)
        model.type(String(repeating: "a", count: 65))
        model.submit()
        XCTAssertNotNil(model.issue)
        XCTAssertFalse(model.draft.isEmpty)
        model.clear()
        XCTAssertNil(model.issue)
    }

    private func host(_ model: DictionaryModel, size: CGSize) -> (NSWindow, NSView) {
        let host = NSHostingView(
            rootView: DictionaryView(model: model, visible: false)
                .frame(width: size.width, height: size.height)
                .background(MainTheme.panel)
                .environment(\.colorScheme, .light)
                .environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.appearance = NSAppearance(named: .aqua)
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    private static let examples = [
        "青岚", "KiteDeck", "鹿鸣", "OpenTelemetry", "墨屿", "云舟", "LumaKit", "栖点",
        "MiraForge", "SwiftUI", "知序", "Raycast", "星野", "EchoLab", "TestFlight", "Obsidian",
        "千问", "PostHog", "月白", "Claude", "OpenHoot", "青屿工作室", "飞书", "Codex",
    ]

    /// Load the sample list once per window so setup builds both spelling indexes only once.
    private func makeDictionary(learned: [String] = []) throws -> ProofreadingDictionary {
        struct Fixture: Encodable {
            let version = 1
            let entries: [ProofreadingDictionary.Entry]
        }
        let home = FileManager.default.temporaryDirectory.appending(path: "dictionary-view-\(UUID())")
        let folder = home.appending(path: "openhoot-input")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: home) }

        var entries = Self.examples.enumerated().map { index, term in
            ProofreadingDictionary.Entry(term: term, enabled: true, source: index % 3 == 0 ? .automatic : .manual)
        }
        entries.reverse()
        entries.insert(contentsOf: learned.map { .init(term: $0, enabled: true, source: .automatic) }, at: 0)
        try JSONEncoder().encode(Fixture(entries: entries)).write(to: folder.appending(path: "dictionary.json"))
        let dictionary = ProofreadingDictionary(home: home)
        XCTAssertNil(dictionary.loadError)
        XCTAssertEqual(dictionary.entries, entries)
        return dictionary
    }

    func testUsageRanksBothSourcesBeforeDatesAndSurvivesFiltering() throws {
        let dictionary = ProofreadingDictionary()
        let date = Date(timeIntervalSince1970: 1_765_000_000)
        let popular = ProofreadingDictionary.Entry(term: "Top", enabled: true, source: .automatic, addedAt: nil)
        let older = ProofreadingDictionary.Entry(term: "Torch", enabled: true, addedAt: date)
        let newer = ProofreadingDictionary.Entry(term: "Token", enabled: true, addedAt: date.addingTimeInterval(10))
        let unused = ProofreadingDictionary.Entry(term: "Atlas", enabled: true, addedAt: date.addingTimeInterval(20))
        for entry in [popular, newer, older, unused] { try dictionary.save(entry) }
        let model = DictionaryModel(dictionary: dictionary)
        let counts = [popular.id: 8, older.id: 3, newer.id: 3]
        XCTAssertEqual(model.rows(counts: counts), [popular, newer, older, unused])
        model.query = "to"
        XCTAssertEqual(model.rows(counts: counts), [popular, newer, older])
        model.selectSource(.manual)
        XCTAssertEqual(model.rows(counts: counts), [newer, older])
        model.selectSource(nil)
        XCTAssertEqual(model.rows(counts: [newer.id: 5, popular.id: 2]), [newer, popular, older])
    }

    func testSearchSortAndEnable() throws {
        let dictionary = ProofreadingDictionary()
        let date = Date(timeIntervalSince1970: 1_765_000_000)
        let recent = ProofreadingDictionary.Entry(term: "Zeta", alias: "Z Tee", enabled: true, addedAt: date)
        let old = ProofreadingDictionary.Entry(term: "Beta", enabled: true, addedAt: date.addingTimeInterval(-100))
        let legacy = ProofreadingDictionary.Entry(term: "Alpha", enabled: true, addedAt: nil)
        for entry in [legacy, old, recent] { try dictionary.save(entry) }
        let model = DictionaryModel(dictionary: dictionary)
        func rows() -> [String] {
            model.rows(counts: [recent.id: 2, old.id: 8]).map(\.term)
        }
        XCTAssertEqual(rows(), ["Beta", "Zeta", "Alpha"])
        model.sort(by: .heard)
        XCTAssertEqual(rows(), ["Alpha", "Zeta", "Beta"])
        model.sort(by: .added)
        XCTAssertEqual(rows(), ["Zeta", "Beta", "Alpha"])
        model.sort(by: .added)
        XCTAssertEqual(rows(), ["Beta", "Zeta", "Alpha"])
        model.sort(by: .heard)
        XCTAssertEqual(rows(), ["Beta", "Zeta", "Alpha"])
        model.query = " z tee "
        XCTAssertEqual(rows(), ["Zeta"])
        model.query = "ALp"
        XCTAssertEqual(rows(), ["Alpha"])
        model.edit(legacy.id.uuidString)
        model.draftEnabled = false
        XCTAssertTrue(model.canAdd)
        model.submit()
        XCTAssertEqual(dictionary.entries.first { $0.id == legacy.id }?.enabled, false)
        XCTAssertTrue(model.query.isEmpty)
        XCTAssertFalse(model.composing)
    }

    private func names(_ node: AnyObject) -> [String] {
        let value = (node.accessibilityValue?() as Any?) as? String
        let names: [String?] = [
            node.accessibilityLabel?(), node.accessibilityTitle?(), node.accessibilityPlaceholderValue?(), value,
        ]
        return names.compactMap { $0 }.filter { !$0.isEmpty }
    }

    private func labels(_ node: AnyObject) -> [String] {
        names(node) + (node.accessibilityChildren?() ?? []).flatMap { labels($0 as AnyObject) }
    }

    private func segment(_ title: String, in node: AnyObject) -> AnyObject? {
        if node.accessibilityRole?() == .button && names(node).contains(title) { return node }
        for child in node.accessibilityChildren?() ?? [] {
            if let match = segment(title, in: child as AnyObject) { return match }
        }
        return nil
    }

    func testListDistinguishesSourcesWithoutSettings() async throws {
        let dictionary = try makeDictionary()
        let model = DictionaryModel(dictionary: dictionary)
        let size = CGSize(width: 780, height: 560)
        let (window, view) = host(model, size: size)
        defer { window.contentView = nil }
        try await waitForLayout(in: view, timeout: .milliseconds(200)) {
            accessibilityNode("dictionary.add", in: view) != nil
        }
        try renderPreview("dictionary", in: view)
        let headings = labels(view)
        XCTAssertFalse(headings.contains("词条") || headings.contains("Word"))
        for label in [DictionaryText.all, DictionaryText.manual, DictionaryText.automatic] {
            XCTAssertNotNil(segment(label, in: view), label)
        }
        XCTAssertTrue(labels(view).contains(DictionaryText.search), "\(labels(view))")
        for id in ["dictionary.settings", "dictionary.context", "dictionary.automatic"] {
            XCTAssertNil(accessibilityNode(id, in: view))
        }
        model.add()
        model.type("浮光")
        try await waitForLayout(in: view, timeout: .milliseconds(200)) {
            accessibilityNode("dictionary.save", in: view) != nil
        }
        try renderPreview("dictionary-add", in: view)
    }

    func testAutomaticTermKeepsSourceAcrossEditAndUndoAndCanBeFoundFromAnotherFilter() throws {
        let dictionary = ProofreadingDictionary()
        let name = ProofreadingDictionary.Entry(term: "KiteDeck", enabled: true, source: .automatic)
        try dictionary.save(name)
        let model = DictionaryModel(dictionary: dictionary)
        model.selectSource(.automatic)
        let key = name.id.uuidString
        model.edit(key)
        model.type("KiteDesk")
        model.submit()
        XCTAssertEqual(model.rows(counts: [:]).map(\.term), ["KiteDesk"])
        XCTAssertEqual(model.rows(counts: [:]).first?.source, .automatic)
        model.remove(key)
        XCTAssertTrue(model.rows(counts: [:]).isEmpty)
        model.selectSource(.manual)
        model.undo()
        XCTAssertNil(model.filter)
        XCTAssertEqual(dictionary.entries.first?.source, .automatic)
        XCTAssertEqual(model.rows(counts: [:]).first?.id.uuidString, key)
        model.selectSource(.manual)
        XCTAssertTrue(model.rows(counts: [:]).isEmpty)
        model.type("KiteDesk")
        model.submit()
        XCTAssertNil(model.filter)
        XCTAssertEqual(model.rows(counts: [:]).first?.id.uuidString, key)
        model.selectSource(.automatic)
        model.type("MiraKit")
        model.submit()
        XCTAssertNil(model.filter)
        XCTAssertEqual(model.rows(counts: [:]).map(\.source), [.manual, .automatic])
    }

    func testOpenListReceivesNewTermsAndFiltersViaAccessibility() async throws {
        let dictionary = ProofreadingDictionary()
        let manual = ProofreadingDictionary.Entry(term: "SkyDesk", enabled: true)
        try dictionary.save(manual)
        let model = DictionaryModel(dictionary: dictionary)
        let (window, view) = host(model, size: CGSize(width: 574, height: 500))
        defer { window.contentView = nil }
        try await waitForLayout(in: view, timeout: .milliseconds(220)) { model.rows(counts: [:]).count == 1 }
        try dictionary.learn(["MiraKit"])
        let name = try XCTUnwrap(dictionary.entries.first(where: { $0.source == .automatic }))
        try await waitForLayout(in: view, timeout: .milliseconds(220)) {
            accessibilityNode("dictionary.entry.\(name.id.uuidString)", in: view) != nil
        }
        for (title, expected) in [
            (DictionaryText.automatic, [name.term]), (DictionaryText.manual, [manual.term]),
            (DictionaryText.all, [name.term, manual.term]),
        ] {
            view.layoutSubtreeIfNeeded()
            let node = try XCTUnwrap(segment(title, in: view), title)
            XCTAssertEqual(node.accessibilityPerformPress?(), true)
            XCTAssertEqual(model.rows(counts: [:]).map(\.term), expected)
        }
    }

    func testWindowShowsEmptyDictionary() async throws {
        try await checkWindow(ProofreadingDictionary(), preview: "dictionary-window-empty")
    }

    func testWindowShowsDictionaryWithBothSources() async throws {
        try await checkWindow(makeDictionary(), preview: "dictionary-window")
    }

    func testWindowFitsALargerList() async throws {
        let teams = ["北辰", "千帆", "云深", "风铃"]
        let projects = ["Studio", "Kit", "AI", "文库", "云端", "工作室"]
        let dictionary = try makeDictionary(learned: teams.flatMap { team in projects.map { team + $0 } })
        XCTAssertEqual(dictionary.entries.count, 48)
        try await checkWindow(dictionary, preview: "dictionary-window-many")
    }

    /// Render the top navigation and page header offscreen. The window stays inactive so no polling,
    /// model checks or shortcut monitoring starts. All stores use an isolated empty home.
    private func checkWindow(_ dictionary: ProofreadingDictionary, preview: String) async throws {
        let suite = "dictionary-window-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let model = DictionaryModel(dictionary: dictionary)
        let state = MainWindowState()
        state.selection = .dictionary
        let overlay = ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        let history = OpenHootInputHistory()
        let names = dictionary.entries.prefix(15).map(\.term)
        for index in 1...5 {
            let words = names.enumerated().filter { $0.offset % 6 >= index }.map(\.element)
            if !words.isEmpty { history.record(words.joined(separator: " "), id: "sample-\(index)") }
        }
        let meetings = MeetingFixture(home: home, openHub: false)
        defer { XCTAssertTrue(meetings.sent.isEmpty) }
        let main = MainWindowView(
            model: overlay, state: state, details: CaptureDetailStore(port: 0, resolvePort: { nil }),
            inputDevices: AudioInputDevices(snapshot: .init(devices: [], defaultID: nil)),
            hotkey: HotkeyMonitor(defaults: defaults),
            recordActions: RecordActions(), meetings: meetings.windows,
            speechModels: TranscriptionModels(
                library: SpeechModelLibrary(home: home, hubCache: home.appending(path: "cache"))),
            intentModels: IntentModels(home: home), agents: InstalledAgents(home: home, application: { _ in nil }),
            meter: LevelMeter(), stopCapture: {}, openDebug: {}, onboarding: OnboardingFlow(),
            permissions: SystemPermissions(
                openURL: { _ in false }, screenRecordingInNewLaunch: { nil }, requestMicrophone: { false },
                readStatuses: { [:] }),
            send: { _ in XCTFail("The dictionary should not send helper messages.") }, finishOnboarding: {},
            openHootInputTally: OpenHootInputTally(defaults: defaults),
            openHootInputHistory: history, dictionaryModel: model)
        let size = CGSize(width: 1040, height: 720)
        let host = NSHostingView(
            rootView: main.frame(width: size.width, height: size.height)
                .defaultAppStorage(defaults).environment(\.accessibilityEnabled, true)
                .environment(\.forceReduceMotion, true))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.appearance = NSAppearance(named: .aqua)
        // Wait for usage before querying the header. Walking every row for all its
        // accessibility attributes is expensive and can mistake a term for a title.
        let required = Set(["OpenHoot", MainSection.dictionary.title, DictionaryText.add])
        var missing = required
        var foundAdd = false
        func findHeader(in node: AnyObject) {
            guard !foundAdd || !missing.isEmpty else { return }
            let id = node.accessibilityIdentifier?()
            guard id?.hasPrefix("dictionary.entry.") != true else { return }
            if id == "dictionary.add" { foundAdd = true }
            missing.subtract(self.names(node))
            for child in node.accessibilityChildren?() ?? [] { findHeader(in: child as AnyObject) }
        }
        try await waitForLayout(in: host) {
            guard history.items.isEmpty || model.usage.counts.values.contains(1) else { return false }
            if !foundAdd {
                missing = required
                findHeader(in: host)
            }
            return foundAdd
        }
        let actualCounts = model.usage.counts
        let displayed = model.rows(counts: actualCounts).map { actualCounts[$0.id, default: 0] }
        XCTAssertEqual(displayed, displayed.sorted(by: >))
        XCTAssertTrue(missing.isEmpty, "Missing dictionary window labels: \(missing)")
        if ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil {
            try renderPreview(preview, in: host)
        }
    }

    func testListActionsViaAccessibility() async throws {
        let dictionary = ProofreadingDictionary()
        let model = DictionaryModel(dictionary: dictionary)
        let (window, view) = host(model, size: CGSize(width: 574, height: 500))
        defer { window.contentView = nil }
        func press(_ id: String) async throws {
            try await waitForLayout(in: view, timeout: .milliseconds(220)) { accessibilityNode(id, in: view) != nil }
            let node = try XCTUnwrap(accessibilityNode(id, in: view), "\(id) \(labels(view))")
            XCTAssertEqual(node.accessibilityPerformPress?(), true)
        }
        try await press("dictionary.add")
        model.type("浮光")
        try await press("dictionary.save")
        let entry = try XCTUnwrap(dictionary.entries.first)
        XCTAssertEqual(entry.term, "浮光")
        let key = entry.id.uuidString
        try await press("dictionary.entry.\(key)")
        XCTAssertEqual(model.draft, entry.term)
        model.type("浮光集")
        try await press("dictionary.save")
        XCTAssertEqual(dictionary.entries.first?.term, "浮光集")
        try await waitForLayout(in: view, timeout: .milliseconds(200)) {
            accessibilityNode("dictionary.entry.\(key)", in: view)?.accessibilityLabel?() == "浮光集"
        }
        let item = try XCTUnwrap(accessibilityNode("dictionary.entry.\(key)", in: view))
        let remove = try XCTUnwrap(item.accessibilityCustomActions?()?.first)
        XCTAssertTrue(remove.handler?() == true)
        XCTAssertFalse(dictionary.entries.contains { $0.id == entry.id })
        try await press("dictionary.undo")
        XCTAssertEqual(dictionary.entries.first?.id, entry.id)
    }
}
