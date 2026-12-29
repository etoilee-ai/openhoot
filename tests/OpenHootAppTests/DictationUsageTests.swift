import Foundation
import Testing

@testable import OpenHootPresentation

/// Home and Insights count dictation by day on this Mac and keep no words.
@MainActor
@Suite
struct DictationUsageTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()
    private let notes = DictationApp(bundleID: "com.apple.Notes", name: "Notes")
    private let mail = DictationApp(bundleID: "com.apple.mail", name: "Mail")

    private func date(_ day: Int, _ hour: Int = 10, month: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour))!
    }

    private func words(_ count: Int) -> String { Array(repeating: "word", count: count).joined(separator: " ") }

    @Test func eachDictationLandsInItsDayAndPartOfTheDay() throws {
        var saved: [Data] = []
        let usage = DictationUsage(now: date(4), calendar: calendar) { saved.append($0) }
        usage.record(words(30), at: date(13, 9), seconds: 12, app: notes)
        usage.record("晚饭我来订", at: date(13, 23), seconds: 3, app: mail)
        usage.record("  ", at: date(13), seconds: 3, app: mail)
        let day = try #require(usage.days(2, now: date(14)).first?.day)
        #expect(day.slots == [0, 0, 30, 0, 0, 0, 5])
        #expect(day.dictations == 2 && day.words == 35 && day.seconds == 15)
        let last = try DictationUsage.decode(#require(saved.last))
        #expect(last == usage.saved)
        #expect(!String(decoding: try #require(saved.last), as: UTF8.self).contains("晚饭"))
    }

    @Test func paceAndSavedTimeNeedTwoMinutesOfKnownSpeaking() {
        let usage = DictationUsage(now: date(4), calendar: calendar)
        usage.record(words(400), at: date(10), seconds: nil, app: nil)
        usage.record(words(160), at: date(13), seconds: 100, app: notes)
        #expect(usage.total(7, now: date(14)).wordsPerMinute == nil)
        #expect(usage.total(7, now: date(14)).savedMinutes == nil)
        usage.record(String(repeating: "字", count: 100), at: date(13), seconds: 20, app: notes)
        let total = usage.total(7, now: date(14))
        #expect(total.words == 660 && total.timedWords == 260)
        #expect(total.savedMinutes == 4, "160 words take 4 minutes to type and 100 characters take 2")
        #expect(total.wordsPerMinute == 130)
    }

    @Test func aChangeNeedsTheWholeEarlierPeriod() {
        let usage = DictationUsage(now: date(4), calendar: calendar)
        usage.record(words(100), at: date(5), seconds: nil, app: nil)
        usage.record(words(161), at: date(13), seconds: nil, app: nil)
        #expect(usage.change(7, now: date(14)) == nil, "The earlier week began before the first dictation")
        #expect(usage.change(7, now: date(18)) == 61)
        #expect(usage.change(30, now: date(18)) == nil)
    }

    @Test func aStreakSurvivesUntilTodayIsOver() {
        let usage = DictationUsage(now: date(4), calendar: calendar)
        for day in [5, 6, 7, 11, 12] { usage.record("hello", at: date(day), seconds: nil, app: nil) }
        #expect(usage.streak(now: date(12)) == 2)
        #expect(usage.streak(now: date(13)) == 2)
        #expect(usage.streak(now: date(14)) == 0)
        #expect(usage.longestStreak == 3)
    }

    @Test func appsRankByWords() {
        let usage = DictationUsage(now: date(4), calendar: calendar)
        usage.record(words(10), at: date(5), seconds: 5, app: mail)
        usage.record(words(30), at: date(6), seconds: 5, app: notes)
        usage.record(words(60), at: date(6), seconds: 5, app: nil)
        #expect(usage.topApps(5, now: date(8)).map(\.app.name) == ["Notes", "Mail"])
        #expect(usage.topApps(5, now: date(8)).map(\.share) == [0.75, 0.25])
        #expect(usage.topApps(1, now: date(8)).count == 1)
        #expect(usage.topApps(5, days: 3, now: date(8)).map(\.app.name) == ["Notes"], "Only the last days count")
    }

    @Test func aRangeSaysWhenItReachesBackFurtherThanSpeakingTime() {
        let usage = DictationUsage(now: date(4, 15), calendar: calendar)
        #expect(usage.partlyKept(7, now: date(10)) == nil, "The first of the seven days is the one that began it")
        #expect(usage.partlyKept(7, now: date(9)) == date(4, 15))
        #expect(usage.partlyKept(30, now: date(14)) == date(4, 15))
        #expect(usage.partlyKept(7, now: date(4, 16)) == date(4, 15))
    }

    @Test func theGridRanksItsSquares() {
        #expect(
            DictationUsage.levels([[0, 1, 2, 3], [4, 5, 6, 9_000]]) == [[0, 1, 2, 2], [3, 3, 4, 4]],
            "One very long part of a day does not pale the others")
        #expect(
            DictationUsage.levels([[7, 0], [7, 7]]) == [[4, 0], [4, 4]], "Equal squares share the higher rank")
        #expect(DictationUsage.levels([[0], [0]]) == [[0], [0]])
        #expect(DictationUsage.levels([[5]]) == [[4]])
    }

    @Test func theGridEndsNowAndCountsItsActiveDays() throws {
        let usage = DictationUsage(now: date(4), calendar: calendar)
        usage.record(words(5), at: date(2, 9), seconds: nil, app: nil)
        usage.record(words(20), at: date(10, 9), seconds: nil, app: nil)
        usage.record(words(20), at: date(13, 19), seconds: nil, app: nil)
        let grid = usage.grid(5, now: date(14, 13))
        #expect(grid.days.map(\.date) == [10, 11, 12, 13, 14].map { date($0, 0) })
        #expect(grid.levels[0] == [0, 0, 4, 0, 0, 0, 0] && grid.levels[3] == [0, 0, 0, 0, 0, 4, 0])
        #expect(grid.activeDays == 2 && grid.busiestSlot == 2, "The earlier of two equal parts of the day")
        #expect(grid.since == date(10, 0), "Dictations go back further than the grid")
        #expect(usage.grid(50, now: date(14, 13)).since == date(2, 0))
        #expect(grid.hasBegun(day: 4, slot: 3) && !grid.hasBegun(day: 4, slot: 4))
        #expect(grid.hasBegun(day: 3, slot: 6))
        let empty = DictationUsage(now: date(4), calendar: calendar).grid(now: date(4))
        #expect(empty.days.count == 50 && empty.activeDays == 0 && empty.since == nil && empty.busiestSlot == nil)
    }

    @Test func theFirstLaunchCountsWhatHistoryStillHas() {
        let item = OpenHootInputHistory.Item(id: "a", text: words(12), at: date(2).timeIntervalSince1970 * 1000)
        let usage = DictationUsage(history: [item], now: date(4), calendar: calendar)
        #expect(usage.total(7, now: date(4)).words == 12)
        #expect(usage.since == date(4))
        let reopened = DictationUsage(saved: usage.saved, history: [item], now: date(5), calendar: calendar)
        #expect(reopened.total(7, now: date(5)).words == 12, "A saved file is not counted twice")
    }
}
