import CSQLite
import Foundation
import OpenHootPorts
import XCTest

@testable import OpenHootDomain
@testable import OpenHootPersistence

@MainActor
final class StorageRecoveryTests: XCTestCase {
    private func home() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("state"), withIntermediateDirectories: true)
        return home
    }

    func testHistoricalQuotesUseOnlyNumberedSpeechFromTheRequestedCapture() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SQLiteStore(home: home)
        let tasks = LocalTaskRepository(home: home, store: store)
        let id = UUID().uuidString
        let source = TaskSource(meetingID: id, quote: nil, sentences: [2], at: nil)
        let context = LocalCaptureContextRepository(home: home)
        try context.saveTranscript(
            .init(
                meetingID: id, sentences: [Speech(text: "background"), Speech(text: "request")],
                provisional: [Speech(text: "draft")], ended: true))
        let lookup = tasks.makeQuoteLookup(for: [source])
        XCTAssertEqual(lookup(source), "request")
        let directory = home.appendingPathComponent("context/captures")
        try FileManager.default.moveItem(at: directory, to: home.appendingPathComponent("context/meetings"))
        let legacy = tasks.makeQuoteLookup(for: [source])
        XCTAssertEqual(legacy(source), "request")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))

        let other = Data(#"{"id":"different","sentences":[{"n":2,"text":"other capture"}]}"#.utf8)
        try store.write([.put(.init(kind: "meeting", id: id, payload: other))])
        let mismatched = tasks.makeQuoteLookup(for: [source])
        XCTAssertNil(mismatched(source))
        let numbered = Data(#"{"id":"\#(id)","sentences":[{"n":1,"text":"first"}]}"#.utf8)
        try store.write([.put(.init(kind: "meeting", id: id, payload: numbered))])
        let missing = tasks.makeQuoteLookup(for: [source])
        XCTAssertNil(missing(source))
        let record = Data(#"{"id":"\#(id)","sentences":[{"text":"first"},{"text":"unnumbered"}]}"#.utf8)
        try store.write([.put(.init(kind: "meeting", id: id, payload: record))])
        let provisional = TaskSource(meetingID: id, quote: nil, sentences: [3], at: nil)
        let unnumbered = tasks.makeQuoteLookup(for: [source, provisional])
        XCTAssertEqual(unnumbered(source), "request")
        XCTAssertNil(unnumbered(provisional))
    }

    func testUnreadableArchiveUsesOnlyMatchingUndeletedTaskContext() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SQLiteStore(home: home)
        let tasks = LocalTaskRepository(home: home, store: store)
        let id = UUID().uuidString
        let source = TaskSource(meetingID: id, quote: nil, sentences: [1], at: nil)
        let context = LocalCaptureContextRepository(home: home)
        let archive = StoredRecord(kind: "meeting", id: id, payload: Data("{".utf8))
        try store.write([.put(archive)])
        let transcript = CaptureTranscript(
            meetingID: id, sentences: [Speech(text: "request")], provisional: [], ended: true)
        try context.saveTranscript(transcript)
        let file = try context.readTranscript(meetingID: id).url
        let other = CaptureTranscript(
            meetingID: UUID().uuidString, sentences: [Speech(text: "unrelated")], provisional: [], ended: true)
        try JSONEncoder().encode(other).write(to: file)
        let mismatched = tasks.makeQuoteLookup(for: [source])
        XCTAssertNil(mismatched(source))

        try context.saveTranscript(transcript)
        let lookup = tasks.makeQuoteLookup(for: [source])
        XCTAssertEqual(lookup(source), "request")
        XCTAssertEqual(try store.records(kind: "meeting"), [archive])

        try store.write([.put(.init(kind: "meeting.deleted", id: id, payload: Data("{}".utf8)))])
        let deleted = tasks.makeQuoteLookup(for: [source])
        XCTAssertNil(deleted(source))
    }

    func testQuoteLookupKeepsOnlyRequestedSentencesWithinOneSnapshot() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SQLiteStore(home: home)
        let tasks = LocalTaskRepository(home: home, store: store)
        let id = UUID().uuidString
        let context = LocalCaptureContextRepository(home: home)
        let first = TaskSource(meetingID: id, quote: nil, sentences: [1], at: nil)
        let second = TaskSource(meetingID: id, quote: nil, sentences: [2], at: nil)
        let explicit = TaskSource(meetingID: id, quote: "saved", sentences: [3], at: nil)
        let unrelated = TaskSource(meetingID: id, quote: nil, sentences: [4], at: nil)
        try context.saveTranscript(
            .init(
                meetingID: id,
                sentences: [Speech(text: "one"), Speech(text: "two"), Speech(text: "old"), Speech(text: "extra")],
                provisional: [], ended: true))
        let lookup = tasks.makeQuoteLookup(for: [first, second, explicit])
        XCTAssertEqual(lookup(first), "one")
        XCTAssertNil(lookup(explicit))
        XCTAssertNil(lookup(unrelated))
        try context.saveTranscript(
            .init(
                meetingID: id, sentences: [Speech(text: "one"), Speech(text: "updated")],
                provisional: [], ended: true))
        XCTAssertEqual(lookup(second), "two")
        let refreshed = tasks.makeQuoteLookup(for: [second])
        XCTAssertEqual(refreshed(second), "updated")
    }

    func testDeletedCaptureCannotSupplyWordsFromRemainingFiles() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SQLiteStore(home: home)
        let id = UUID().uuidString
        let source = TaskSource(meetingID: id, quote: nil, sentences: [1], at: nil)
        let directory = home.appendingPathComponent("meetings")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(id).json")
        let bytes = Data(#"{"id":"\#(id)","sentences":[{"n":1,"text":"deleted"}]}"#.utf8)
        try bytes.write(to: file)
        try store.write([.put(.init(kind: "meeting.deleted", id: id, payload: Data("{}".utf8)))])
        let tasks = LocalTaskRepository(home: home, store: store)
        let lookup = tasks.makeQuoteLookup(for: [source])
        XCTAssertNil(lookup(source))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertTrue(try store.records(kind: "meeting").isEmpty)
    }

    func testTaskDeletionIsAtomicAndPreservesUnrelatedLegacyData() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SQLiteStore(home: home)
        let tasks = LocalTaskRepository(home: home, store: store)
        let id = UUID().uuidString
        let directory = home.appendingPathComponent("meetings")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = directory.appendingPathComponent("\(id).json")
        let bytes = Data(#"{"legacy":"unchanged"}"#.utf8)
        try bytes.write(to: original)
        let legacy = ["meeting", "meeting.deleted", "hotword"].map {
            StoredRecord(kind: $0, id: id, payload: bytes)
        }
        try store.write(legacy.map(RecordWrite.put))
        let callKind = TaskCallRecords.prefix("task-a") + "detail"
        try store.save("first", kind: "task", id: "task-a", revision: 1)
        try store.save("second", kind: "task", id: "task-a", revision: 2)
        try store.save("page", kind: "page", id: "task-a")
        try store.save("call", kind: callKind, id: "one")
        try store.save("another task", kind: "task", id: "task-ab")
        let work = home.appendingPathComponent("tasks/task-a/work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let file = work.appendingPathComponent("result.md")
        try bytes.write(to: file)

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(home.appendingPathComponent("state/openhoot.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        // Fail the last operation of a multi-table delete, after the revisions and calls were removed.
        XCTAssertEqual(
            sqlite3_exec(
                db,
                "CREATE TRIGGER refuse_page BEFORE DELETE ON records WHEN OLD.kind='page' BEGIN SELECT RAISE(ABORT, 'fixture'); END",
                nil, nil, nil), SQLITE_OK)
        XCTAssertThrowsError(try tasks.delete(id: "task-a"))
        XCTAssertEqual(try store.records(kind: "task").count, 3)
        XCTAssertEqual(try store.records(kind: callKind).count, 1)
        XCTAssertEqual(try store.records(kind: "meeting").count, 1)
        XCTAssertEqual(sqlite3_exec(db, "DROP TRIGGER refuse_page", nil, nil, nil), SQLITE_OK)

        try tasks.delete(id: "task-a")
        try tasks.delete(id: "task-a")
        let reopened = SQLiteStore(home: home)
        XCTAssertEqual(try reopened.records(kind: "task").map(\.id), ["task-ab"])
        XCTAssertTrue(try reopened.records(kind: callKind).isEmpty)
        XCTAssertTrue(try reopened.records(kind: "page").isEmpty)
        for record in legacy { XCTAssertEqual(try reopened.records(kind: record.kind), [record]) }
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
    func testEmptyInterruptedDatabaseCanInitializeButForeignSchemaIsPreserved() throws {
        for foreign in [false, true] {
            let home = try home()
            defer { try? FileManager.default.removeItem(at: home) }
            let file = home.appendingPathComponent("state/openhoot.sqlite")
            var database: OpaquePointer?
            XCTAssertEqual(sqlite3_open(file.path, &database), SQLITE_OK)
            if foreign {
                XCTAssertEqual(
                    sqlite3_exec(database, "CREATE TABLE foreign_data(value TEXT)", nil, nil, nil),
                    SQLITE_OK)
            }
            sqlite3_close(database)
            let before = try Data(contentsOf: file)
            let store = SQLiteStore(home: home)
            if foreign {
                XCTAssertThrowsError(try store.save(["value": "new"], kind: "fixture", id: "one"))
                XCTAssertEqual(try Data(contentsOf: file), before)
            } else {
                try store.save(["value": "new"], kind: "fixture", id: "one")
                XCTAssertEqual(
                    try store.load([String: String].self, kind: "fixture"), [["value": "new"]])
            }
        }
    }
    func testArchivedAndUnmarkedHistoryDoNotOccupyLiveLedger() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = LocalTaskRepository(home: home, store: SQLiteStore(home: home))
        for index in 1...85 {
            var task = TaskRecord(
                id: "task-\(index)", seq: index, key: "same-key", origin: "user", kind: "research",
                title: "history", dispatchText: "", instruction: "", quote: "", repo: nil)
            task.status = "done"
            task.archived = index < 80 ? true : nil
            try repository.save(task)
        }
        var interrupted = TaskRecord(
            id: "interrupted", seq: 86, key: "interrupted", origin: "user", kind: "research",
            title: "interrupted", dispatchText: "", instruction: "", quote: "", repo: nil)
        interrupted.archived = nil
        try repository.save(interrupted)
        let ledger = TaskLedger()
        ledger.restore(try repository.loadTasks())
        XCTAssertTrue(ledger.tasks.isEmpty)
        XCTAssertEqual(ledger.history.count, 86)
        XCTAssertEqual(ledger.resultTask(interrupted.id), interrupted)
        let effects = try ledger.apply(
            TaskUpdate(
                action: "create", id: nil, key: "same-key", origin: "user", kind: "research",
                title: "new", dispatchText: "", instruction: "new", quote: "", repo: nil))
        XCTAssertEqual(effects.count, 1)
        XCTAssertEqual(ledger.tasks.last?.seq, 87)
        XCTAssertEqual(try repository.find(id: "task-85", revision: 1)?.title, "history")
    }
}
