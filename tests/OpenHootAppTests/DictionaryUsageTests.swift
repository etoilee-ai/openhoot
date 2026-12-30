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
                ]))
        #expect(entries.map { usage.counts[$0.id, default: 0] } == [1, 2, 1, 1, 0])
    }
}
