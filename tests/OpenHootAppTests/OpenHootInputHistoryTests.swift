import Foundation
import Testing

@testable import OpenHootDesktop
@testable import OpenHootPresentation

/// Dictations kept for 语音记录, on this Mac only (owner 2026-12-02).
@MainActor
@Suite
struct OpenHootInputHistoryTests {
    @Test func keepsEachOpenHootInputOnceAndSavesTheList() throws {
        var saved: [Data] = []
        let history = OpenHootInputHistory { saved.append($0) }
        history.record("  明天下午三点开会 \n", id: "a", at: Date(timeIntervalSince1970: 1_000))
        history.record("明天下午三点开会", id: "a")
        history.record("   ", id: "b")
        #expect(history.items == [.init(id: "a", text: "明天下午三点开会", at: 1_000_000, countsAsDictation: true)])
        #expect(saved.count == 1)
        #expect(try OpenHootInputHistory.decode(saved[0]) == history.items)
    }

    @Test func readsLegacyEntriesWithoutAttributingASource() throws {
        let json = #"{"version":1,"items":[{"id":"a","text":"Test","at":1000000}]}"#
        let items = try OpenHootInputHistory.decode(Data(json.utf8))
        #expect(items == [.init(id: "a", text: "Test", at: 1_000_000)])
        #expect(OpenHootInsights(history: items).days.values.first?.words == 1)
    }

    @Test func openHootInputsAreKeptForThirtyDays() throws {
        let day = 24 * 60 * 60 * 1000.0
        let now = Date(timeIntervalSince1970: 100 * 24 * 60 * 60)
        let nowMS = now.timeIntervalSince1970 * 1000
        var saved: [Data] = []
        let history = OpenHootInputHistory(
            items: [
                .init(id: "old", text: "上个月的", at: nowMS - 31 * day),
                .init(id: "new", text: "上周的", at: nowMS - 7 * day),
            ], now: now
        ) { saved.append($0) }
        #expect(history.items.map(\.id) == ["new"])
        #expect(try saved.map { try OpenHootInputHistory.decode($0).map(\.id) } == [["new"]])

        history.expire(at: now.addingTimeInterval(20 * 24 * 60 * 60))
        #expect(history.items.map(\.id) == ["new"])
        #expect(saved.count == 1)
        history.expire(at: now.addingTimeInterval(24 * 24 * 60 * 60))
        #expect(history.items.isEmpty)
        #expect(try OpenHootInputHistory.decode(saved[1]).isEmpty)
    }

    @Test func theFileIsPrivateAndAnUnreadableOneIsSetAside() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("openhoot-input-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let file = OpenHootInputHistoryFile(home: home)
        #expect(try file.read() == nil)

        try file.write(Data("{}".utf8))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(throws: (any Error).self) { try OpenHootInputHistory.decode(file.read() ?? Data()) }

        try file.setAside(at: Date(timeIntervalSince1970: 42))
        #expect(try file.read() == nil)
        let aside = file.url.deletingLastPathComponent()
            .appendingPathComponent("history.unreadable-42.json")
        #expect(FileManager.default.fileExists(atPath: aside.path))
    }
}
