import Foundation
import Testing

@testable import OpenHootDesktop
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct DictionaryUsageTests {
    @Test func recentDictationsCountOnceAndFollowRevisionsAndExpiry() async {
        let now = Date()
        let history = OpenHootInputHistory()
        history.record("KiteDeck and KiteDeck, also 青岚。", id: "one", at: now)
        history.record("请用 kitedeck 试一下。", id: "two", at: now)
        history.record("KiteDeckPro, Kite Desk, MyKiteDeck and KiteDeck_1.", id: "three", at: now)
        let brand = ProofreadingDictionary.Entry(term: "KiteDeck", alias: "Kite Desk", enabled: true)
        let name = ProofreadingDictionary.Entry(term: "青岚", enabled: true, source: .automatic)
        let usage = DictionaryUsage()
        func update() async {
            await usage.refresh(.init(entries: [brand, name], history: history.items))
        }
        await update()
        #expect(usage.counts == [brand.id: 2, name.id: 1])
        history.revise(id: "two", from: "请用 kitedeck 试一下。", to: "请问青岚。")
        await update()
        #expect(usage.counts == [brand.id: 1, name.id: 2])
        history.expire(at: now.addingTimeInterval(OpenHootInputHistory.keptFor + 5))
        await update()
        #expect(usage.counts.isEmpty)
    }

    @Test func overlappingSpellingsAndMixedLanguageBoundaries() async {
        let words = ["Play", "Playzz", "Google Play", "Vexa", "未出现"]
        let entries = words.map { ProofreadingDictionary.Entry(term: $0, enabled: true) }
        let usage = DictionaryUsage()
        await usage.refresh(
            .init(
                entries: entries,
                history: [
                    .init(id: "one", text: "Playzz 上线 Google  Play，看看ＶＥＸＡ的进展。", at: 0),
                    .init(id: "two", text: "Playzz 的计划。", at: 1),
                ], now: Date(timeIntervalSince1970: 1)))
        #expect(entries.map { usage.counts[$0.id, default: 0] } == [1, 2, 1, 1, 0])
    }

    @Test func rankingsShowOnlyTheFiveMostUsedCurrentEntries() async {
        let entries = (1...7).map { ProofreadingDictionary.Entry(term: "Term\($0)", enabled: true) }
        let usage = DictionaryUsage()
        let history = OpenHootInputHistory()
        for index in 1...6 {
            history.record(entries[(index - 1)...5].map(\.term).joined(separator: " "), id: String(index))
        }
        await usage.refresh(.init(entries: entries, history: history.items))
        let ranked = usage.ranking(in: entries)
        #expect(ranked.map(\.count) == [6, 5, 4, 3, 2])
        #expect(ranked.first?.term == "Term6")
        #expect(usage.ranking(in: [entries[6]]).isEmpty)
    }

    @Test func rankingsFollowCalendarDaysWithOneHitPerDeliveryAndNoTaskOutputs() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10)))
        let now = today.addingTimeInterval(600)
        let usage = DictionaryUsage()
        let recent = ProofreadingDictionary.Entry(term: "Sky", enabled: true, addedAt: now)
        let old = ProofreadingDictionary.Entry(term: "海风", enabled: true, source: .automatic, addedAt: nil)
        let history = OpenHootInputHistory()
        history.record("Sky Sky 海风", id: "today", at: now)
        history.record("海风", id: "task", at: now, countsAsDictation: false)
        let start = try #require(calendar.date(byAdding: .day, value: -6, to: today))
        history.record("Sky", id: "edge", at: start)
        history.record("海风", id: "old", at: start.addingTimeInterval(-1))
        let entries = [old, recent]
        func update(_ range: InsightsOverview.Range) async -> [DictionaryUsage.RankedTerm] {
            await usage.refresh(
                .init(entries: entries, history: history.items, range: range, now: now, calendar: calendar))
            return usage.ranking(in: entries)
        }
        let week = await update(.week)
        #expect(week.map(\.term) == ["Sky", "海风"])
        #expect(week.map(\.count) == [2, 1])
        let month = await update(.month)
        #expect(month.map(\.count) == [2, 2])
        #expect(month.first?.term == "Sky")
        history.revise(id: "edge", from: "Sky", to: "海风")
        let edited = await update(.week)
        #expect(edited.first?.term == "海风" && edited.first?.count == 2)
    }
}
