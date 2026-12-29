import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootPresentation

/// 语音记录 lists what was said, newest first: spoken tasks open their task, dictations are listed
/// beside them (owner 2026-12-01, 2026-12-02).
@Suite
struct OpenHootHistoryTests {
    private static func task(
        _ id: String, said: String?, at: Double, replica: Bool = false
    ) -> TaskSnapshot {
        var task = TaskSnapshot(
            id: id, seq: 1, origin: .user, kind: .research, title: "任务 \(id)",
            dispatchText: "正在处理 \(id)", status: .done, progress: nil, summary: nil, detail: nil,
            startedAt: at, finishedAt: at + 1_000)
        if let said { task.sources = [.init(meetingID: "m", quote: said, sentences: [], at: at)] }
        if replica { task.source = RecordSource(deviceId: "phone", deviceName: "iPhone") }
        return task
    }

    @Test func entriesAreWhatWasSaidNewestFirst() {
        let entries = OpenHootHistory.entries([
            Self.task("a", said: "查一下上海天气", at: 1_000_000),
            Self.task("b", said: "看一下 issue", at: 2_000_000),
        ])
        #expect(entries.map(\.said) == ["看一下 issue", "查一下上海天气"])
        #expect(entries.map(\.id) == ["b", "a"])
    }

    @Test func tasksFromTheSameWordsShareOneEntry() {
        let entries = OpenHootHistory.entries([
            Self.task("a", said: "查天气再发给我", at: 1_000_000),
            Self.task("b", said: "查天气再发给我", at: 1_000_500),
        ])
        #expect(entries.count == 1)
        #expect(Set(entries[0].taskIDs) == ["a", "b"])
    }

    @Test func withoutTheWordsTheDispatchLineStandsInAndOtherDevicesAreLeftOut() {
        let entries = OpenHootHistory.entries([
            Self.task("a", said: nil, at: 1_000_000),
            Self.task("p", said: "手机上说的", at: 2_000_000, replica: true),
        ])
        #expect(entries.map(\.said) == ["正在处理 a"])
    }

    @Test func openHootInputsAreListedAmongTheTasks() {
        let entries = OpenHootHistory.entries(
            [Self.task("a", said: "查一下上海天气", at: 2_000_000)],
            inputs: [
                .init(id: "in-1", text: "明天下午三点开会", at: 1_000_000),
                .init(id: "in-2", text: "好的，收到", at: 3_000_000),
            ])
        #expect(entries.map(\.said) == ["好的，收到", "查一下上海天气", "明天下午三点开会"])
        #expect(entries.map(\.kind) == [.input, .task, .input])
        #expect(entries[0].taskIDs.isEmpty)
    }

    // MARK: The History page

    private static let day = 86_400_000.0
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private static let notes = DictationApp(bundleID: "com.apple.Notes", name: "Notes")
    private static let mail = DictationApp(bundleID: "com.apple.mail", name: "Mail")

    private static var mixed: [OpenHootHistory.Entry] {
        OpenHootHistory.entries(
            [task("t", said: "Plan the café visit", at: 20 * day + 5_000)],
            inputs: [
                .init(id: "d1", text: "Lunch at the CAFE", at: 20 * day + 4_000, spoken: "um, lunch", app: mail),
                .init(id: "d2", text: "Second note", at: 20 * day + 3_000, spoken: "the zweite note", app: notes),
                .init(id: "d3", text: "Written reply", at: 19 * day, app: notes, assistant: true),
                .init(id: "d4", text: "An old one", at: 18 * day),
            ])
    }

    private static func listed(_ query: OpenHootHistory.Query) -> [String] {
        OpenHootHistory.Listing(mixed, query: query, calendar: calendar).entries.map(\.id)
    }

    @Test func filtersAndSearchHaveToHoldTogether() {
        #expect(Self.listed(.init()) == ["t", "d1", "d2", "d3", "d4"])
        #expect(Self.listed(.init(filter: .dictation)) == ["d1", "d2", "d4"])
        #expect(Self.listed(.init(filter: .assistant)) == ["t", "d3"])
        #expect(Self.listed(.init(app: Self.notes.bundleID)) == ["d2", "d3"])
        #expect(Self.listed(.init(search: "  café ")) == ["t", "d1"], "Case and accents are ignored")
        #expect(Self.listed(.init(search: "ZWEITE")) == ["d2"], "The words as spoken count")
        #expect(Self.listed(.init(filter: .dictation, app: Self.mail.bundleID, search: "cafe")) == ["d1"])
        #expect(Self.listed(.init(search: "Notes")).isEmpty, "The app's name is not searched")
    }

    @Test func entriesAreGroupedByDayInTheirOrder() {
        let days = OpenHootHistory.Listing(Self.mixed, calendar: Self.calendar).days
        #expect(days.map { $0.entries.map(\.id) } == [["t", "d1", "d2"], ["d3"], ["d4"]])
        #expect(days.map(\.id.timeIntervalSince1970) == [20, 19, 18].map { $0 * 86_400 })
    }

    @Test func oneEntryIsAlwaysOpen() {
        let all = OpenHootHistory.Listing(Self.mixed, calendar: Self.calendar)
        #expect(all.entry(nil)?.id == "t" && all.entry("d3")?.id == "d3")
        let dictations = OpenHootHistory.Listing(Self.mixed, query: .init(filter: .dictation), calendar: Self.calendar)
        #expect(dictations.entry("d3")?.id == "d1", "The first one stands in for a hidden one")
        #expect(all.neighbour(of: "t", by: 1)?.id == "d1" && all.neighbour(of: "t", by: -1) == nil)
        #expect(all.successor(of: "d1") == "d2" && all.successor(of: "d4") == "d3")
        #expect(OpenHootHistory.Listing([]).entry("t") == nil)
    }

    @Test func appsAreCountedTheMostUsedFirst() {
        let apps = OpenHootHistory.apps(Self.mixed)
        #expect(apps.map(\.app) == [Self.notes, Self.mail] && apps.map(\.count) == [2, 1])
        let even = OpenHootHistory.apps(Self.mixed.filter { $0.id != "d3" })
        #expect(even.map(\.app) == [Self.mail, Self.notes], "The latest first among equals")
    }

    @Test func searchFindsEveryPlace() {
        func found(_ words: String, in text: String) -> [String] {
            OpenHootHistory.matches(words, in: text).map { String(text[$0]) }
        }
        #expect(found("cafe", in: "Café, CAFE and cafés") == ["Café", "CAFE", "café"])
        #expect(found("周三", in: "我们周三开会，周三见") == ["周三", "周三"])
        #expect(found("", in: "text").isEmpty && found("x", in: "").isEmpty)
    }

    @Test func aMonthOfHistoryIsSearchedBetweenKeystrokes() {
        let text = String(repeating: "Could everyone please add their notes before the end of the day? ", count: 4)
        let entries = OpenHootHistory.entries(
            [], inputs: (0..<3_000).map { .init(id: "\($0)", text: text, at: Double($0) * 800_000, spoken: text) })
        let clock = ContinuousClock()
        let time = clock.measure {
            #expect(OpenHootHistory.Listing(entries, query: .init(search: "missing")).entries.isEmpty)
        }
        #expect(time < .milliseconds(400))
    }

    @Test func longTextOpensInSmallerType() {
        #expect(OpenHootHistory.TextSize(String(repeating: "a", count: 160)) == .large)
        #expect(OpenHootHistory.TextSize(String(repeating: "a", count: 161)) == .medium)
        #expect(OpenHootHistory.TextSize(String(repeating: "字", count: 80)) == .large)
        #expect(OpenHootHistory.TextSize(String(repeating: "字", count: 81)) == .medium)
        #expect(OpenHootHistory.TextSize(String(repeating: "字", count: 241)) == .small)
    }

    @Test func recordsOfEarlierVersionsAndLengthsAreTold() {
        #expect(Self.mixed.filter(\.textOnly).map(\.id) == ["d4"])
        #expect([0, 9.9, 92, 3_725].map(OpenHootHistory.clock) == ["0:00", "0:09", "1:32", "62:05"])
        let lines = OpenHootHistory.entries([], inputs: [.init(id: "d", text: "One\n\ntwo", at: 0)])
        #expect(lines[0].preview == "One two")
    }
}
