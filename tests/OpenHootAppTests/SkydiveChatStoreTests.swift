import Foundation
import OpenHootDesktop
import OpenHootInterface
import Testing

struct SkydiveChatStoreTests {
    private let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var history: URL { home.appending(path: "skydive/history") }

    private func file(_ id: UUID) -> URL {
        history.appending(path: id.uuidString + ".json")
    }

    private func sample(at time: TimeInterval, id: UUID = UUID()) -> SkydiveChatRecord {
        let start = Date(timeIntervalSince1970: time)
        return SkydiveChatRecord(
            id: id, startedAt: start, endedAt: start.addingTimeInterval(10),
            model: "test-model", effort: "medium", fast: true,
            entries: [
                .init(
                    id: UUID(), kind: "user", text: "打开计算器", detail: nil, state: "completed",
                    activity: nil, status: nil, diagnostic: nil, taskFailed: false, milliseconds: nil),
                .init(
                    id: UUID(), kind: "step", text: "desktop_launch", detail: "Calculator", state: "notExecuted",
                    activity: "action", status: "Not executed", diagnostic: "No match.", taskFailed: true,
                    milliseconds: 12),
            ])
    }

    @Test func sessionsSurviveRestartAndOnlyAnExplicitDeletionRemovesOne() throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let store = SkydiveChatStore(home: home)
        #expect(try store.load().isEmpty)
        try store.delete(UUID())
        #expect(!files.fileExists(atPath: home.path))
        let earlier = sample(at: 100)
        let latest = sample(at: 40_000_000)
        try store.save(latest)
        try store.save(earlier)
        let reopened = SkydiveChatStore(home: home)
        #expect(try reopened.load() == [latest, earlier])
        let directoryAttributes = try files.attributesOfItem(atPath: history.path)
        let attributes = try files.attributesOfItem(atPath: file(earlier.id).path)
        #expect((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let updated = sample(at: 105, id: earlier.id)
        try reopened.save(updated)
        #expect(try store.load() == [latest, updated])
        #expect(try files.contentsOfDirectory(atPath: history.path).count == 2)
        try reopened.delete(latest.id)
        try reopened.delete(latest.id)
        #expect(try store.load() == [updated])
    }

    @Test func aBrokenRecordDoesNotHideOrReplaceOtherSessions() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SkydiveChatStore(home: home)
        let valid = sample(at: 101)
        try store.save(valid)
        let unreadable = file(UUID())
        let damaged = Data("broken json".utf8)
        try damaged.write(to: unreadable)
        try JSONEncoder().encode(valid).write(to: file(UUID()))
        try damaged.write(to: history.appending(path: ".unfinished.tmp"))
        let report = try store.loadReport()
        #expect(report.records == [valid])
        #expect(report.unreadable == 2)
        #expect(try Data(contentsOf: unreadable) == damaged)
        let invalid = SkydiveChatRecord(
            id: valid.id, startedAt: valid.startedAt, endedAt: valid.endedAt, model: valid.model, effort: valid.effort,
            fast: valid.fast, entries: valid.entries + valid.entries)
        #expect(throws: (any Error).self) { try store.save(invalid) }
        #expect(try store.load() == [valid])
    }

    @Test(arguments: ["skydive", "skydive/history", "record"])
    func aReplacedDirectoryOrFileCannotRedirectHistory(_ component: String) throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let store = SkydiveChatStore(home: home)
        let saved = sample(at: 102)
        try store.save(saved)
        let original = file(saved.id)
        let replaced = component == "record" ? original : home.appending(path: component)
        let target = home.appending(path: "target")
        try files.moveItem(at: replaced, to: target)
        try files.createSymbolicLink(at: replaced, withDestinationURL: target)
        if component == "record" {
            let report = try store.loadReport()
            #expect(report.records.isEmpty && report.unreadable == 1)
        } else {
            #expect(throws: (any Error).self) { try store.load() }
        }
        #expect(throws: (any Error).self) { try store.save(sample(at: 103, id: saved.id)) }
        #expect(throws: (any Error).self) { try store.delete(saved.id) }
        try files.removeItem(at: replaced)
        try files.moveItem(at: target, to: replaced)
        #expect(try store.load() == [saved])
    }
}
