import Foundation
import Testing

@testable import OpenHootPresentation

@MainActor
struct OpenHootInsightsTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    @Test func sumsTheRangeAndRanksTheAppsAndTimes() {
        let insights = OpenHootInsights(calendar: calendar)
        for (day, app) in [(18, "a"), (19, "a"), (20, "a"), (28, "a"), (29, "b")] {
            insights.record(String(repeating: "字", count: 200), spoken: 60, app: app, at: date(day))
        }
        insights.record("Hello world", spoken: 60, app: nil, at: date(29, 14))
        insights.record("...", spoken: 9, app: "a", at: date(30))

        let week = insights.overview(.week, columns: 10, now: date(30, 10))
        #expect(week.dictations == 3)
        #expect(week.seconds == 180)
        #expect(week.pace == 134)
        #expect(week.savedSeconds == 423)
        #expect(!week.partlyTimed)
        #expect(week.streak == 2, "Today has none yet, so the days up to yesterday count")
        #expect(week.longest == 3)
        #expect(week.busiest == 2)
        #expect(week.apps.map(\.bundleID) == ["a", "b"])
        #expect(week.apps.first?.share == 0.5)
        #expect(week.grid.count == 70)
        #expect(week.grid.filter(\.isLater).count == 4)
        let month = insights.overview(.month, columns: 10, now: date(30, 10))
        #expect(month.dictations == 6)
        #expect(month.apps.first?.share == 0.8)
    }

    @Test func editsAndUndoStayWithTheOriginalDictation() throws {
        let insights = OpenHootInsights(calendar: calendar)
        let delivery = try #require(insights.record("青风", spoken: 1, app: "a", at: date(29, 23)))
        insights.record("Sky", spoken: 2, app: "b", at: date(30))
        let original = insights.days
        insights.revise(delivery, by: -1)
        let week = insights.overview(.week, columns: 7, now: date(30))
        #expect(week.words == 2 && week.timedWords == 2)
        #expect(week.dictations == 2 && week.seconds == 3 && week.pace == 40)
        #expect(week.apps.map(\.share) == [0.5, 0.5])
        #expect(insights.days["2026-12-29"]?.hours == [23: 1])
        insights.revise(delivery, by: 1)
        #expect(insights.days == original)
    }

    @Test func sumsTheAppsPastTheFirstFour() {
        let insights = OpenHootInsights(calendar: calendar)
        for (words, app) in [(40, "a"), (30, "b"), (10, "c"), (10, "d"), (10, "e")] {
            insights.record(String(repeating: "字", count: words), spoken: 10, app: app, at: date(29))
        }
        let five = insights.overview(.week, columns: 3, now: date(30))
        #expect(five.apps.map(\.bundleID) == ["a", "b", "c", "d", "e"])
        #expect(five.otherApps == nil)

        insights.record(String(repeating: "字", count: 100), spoken: 10, app: "f", at: date(29))
        let six = insights.overview(.week, columns: 3, now: date(30))
        #expect(six.apps.map(\.bundleID) == ["f", "a", "b", "c"])
        #expect(six.otherApps == .init(count: 2, words: 20, share: 0.1))
    }

    @Test func savesNumbersWithoutTextAndForgetsOldApps() throws {
        var saved = Data()
        let insights = OpenHootInsights(calendar: calendar) { saved = $0 }
        insights.record("Hello world", spoken: 2, app: "a", at: date(1).addingTimeInterval(-10 * 86_400))
        insights.record("Hello again", spoken: 2, app: "a", at: date(30))
        #expect(try OpenHootInsights.decode(saved) == insights.days)
        #expect(!String(decoding: saved, as: UTF8.self).contains("Hello"))
        #expect(insights.days["2026-11-21"]?.words == 2)
        #expect(insights.days["2026-11-21"]?.apps.isEmpty == true)
        #expect(insights.days["2026-12-30"]?.apps == ["a": 2])
    }

    @Test func appIdentifiersExpireOnLoadAndWhileIdleWithoutChangingTotals() throws {
        let old = OpenHootInsights.Day(
            dictations: 1, words: 2, timedWords: 2, seconds: 3, hours: [9: 2], apps: ["a": 2])
        var totals = old
        totals.apps = [:]
        var writes: [Data] = []
        let insights = OpenHootInsights(
            days: ["2026-11-30": old, "2026-12-01": old], calendar: calendar, now: date(30)
        ) { writes.append($0) }
        #expect(try OpenHootInsights.decode(#require(writes.last)) == ["2026-11-30": totals, "2026-12-01": old])
        insights.expireApps(at: date(30, 23))
        #expect(writes.count == 1)
        insights.expireApps(at: date(31, 0))
        #expect(try OpenHootInsights.decode(#require(writes.last)) == ["2026-11-30": totals, "2026-12-01": totals])
    }

    @Test func idleCleanupRetriesAFailedWriteUntilItSucceeds() throws {
        let old = OpenHootInsights.Day(dictations: 1, words: 2, apps: ["a": 2])
        var attempts = 0
        var saved = Data()
        let insights = OpenHootInsights(days: ["2026-11-30": old], calendar: calendar, now: date(30)) { data in
            attempts += 1
            if attempts == 1 { throw CocoaError(.fileWriteOutOfSpace) }
            saved = data
        }
        #expect(attempts == 1)
        #expect(insights.days["2026-11-30"]?.apps.isEmpty == true)
        insights.expireApps(at: date(30, 10))
        #expect(try OpenHootInsights.decode(saved) == insights.days)
        insights.expireApps(at: date(30, 11))
        #expect(attempts == 2)
    }

    @Test func firstUseWithEmptyHistoryStillCompletesTheImport() throws {
        var saved = Data()
        _ = OpenHootInsights(history: []) { saved = $0 }
        #expect(try OpenHootInsights.decode(saved).isEmpty)
    }

    @Test func historyAddsCountsWithoutInventingTimeOrApps() {
        let item = OpenHootInputHistory.Item(
            id: "x", text: "Hello world", at: date(29).timeIntervalSince1970 * 1000)
        let insights = OpenHootInsights(history: [item], calendar: calendar)
        let week = insights.overview(.week, columns: 3, now: date(30))
        #expect(week.dictations == 1)
        #expect(week.partlyTimed)
        #expect(week.seconds == nil)
        #expect(week.pace == nil)
        #expect(week.savedSeconds == nil)
        #expect(week.apps.isEmpty)

        insights.record("Hello", spoken: 3, app: nil, at: date(30, 12))
        let mixed = insights.overview(.week, columns: 3, now: date(30, 11))
        #expect(mixed.seconds == 3)
        #expect(mixed.grid.allSatisfy { !$0.isLater || $0.words == 0 })
    }

    @Test func paceUsesOnlyActuallyTimedWordsEvenDuringTheFirstTwoMinutes() throws {
        let insights = OpenHootInsights(calendar: calendar)
        insights.record("旧记录", spoken: 0, app: nil, at: date(29))
        insights.record(String(repeating: "字", count: 150), spoken: 45, app: "a", at: date(30))
        let summary = insights.overview(.week, columns: 7, now: date(30))
        #expect(summary.dictations == 2)
        #expect(summary.words == 153 && summary.timedWords == 150)
        #expect(summary.seconds == 45 && summary.pace == 200)
        #expect(summary.savedSeconds == 180 && summary.partlyTimed)
        #expect(summary.apps.first?.share == 1)
    }

    @Test func historyKeepsNonDictationsOutOfFreshImportsEvenAfterReopening() throws {
        var saved = Data()
        let history = OpenHootInputHistory(save: { saved = $0 })
        history.record("One", id: "delivered")
        history.record("Two", id: "task", countsAsDictation: false)
        history.revise(id: "task", from: "Two", to: "Three")
        let items = try OpenHootInputHistory.decode(saved)
        #expect(items.count == 2)
        #expect(items.last?.countsAsDictation == false)
        let insights = OpenHootInsights(history: items)
        #expect(insights.overview(.week, columns: 7).dictations == 1)
    }
}
