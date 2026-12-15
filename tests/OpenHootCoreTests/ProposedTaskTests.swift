import Foundation
import OpenHootContracts
import OpenHootPersistence
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootDomain

/// Previous helpers held proposals for a click. Reading one can never authorize a new task.
@MainActor
final class ProposedTaskTests: XCTestCase {
    func testHeldRequestsRemainHistoryWhenAnOldClientApprovesOrReplies() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SQLiteStore(home: home)
        let repository = LocalTaskRepository(home: home, store: store)
        let statuses = ["awaitingApproval", "proposed", "waiting", "asking"]
        for (index, status) in statuses.enumerated() {
            var record = TaskRecord(
                id: status, seq: index + 1, key: "notes", origin: "catch", kind: "note",
                title: "Notes", dispatchText: "Writing notes", instruction: "Take notes",
                quote: "Take notes", repo: nil)
            record.status = status
            if status == "waiting" { record.wait = TaskWait(note: "Overdue", wakeAt: 1) }
            if status == "asking" {
                record.ask = TaskAsk(question: "Proceed?", options: ["Yes", "No"], by: .agent, at: 1)
            }
            try repository.save(record)
        }
        let saved = try store.records(kind: "task")
        let core = try CoreEngine(
            config: Configuration(environment: ["OPENHOOT_HOME": home.path]),
            execution: { _, _, _ in
                XCTFail("History must never start an executor")
                return ("failed", "Unexpected dispatch")
            }, taskRepository: repository, followUpTasks: 10)
        let client = UUID()
        core.subscribe(id: client) { message in
            if case .taskArchived(let snapshot) = message {
                XCTAssertEqual(snapshot.status, .cancelled)
                XCTAssertNil(snapshot.ask)
                XCTAssertNil(snapshot.wait)
            }
            if case .task = message { XCTFail("History became live") }
            if case .cue = message { XCTFail("History emitted a cue") }
        }
        core.send(id: client, command: .systemWoke)
        for id in statuses {
            let data = try XCTUnwrap(core.taskRevision(id: id, revision: 1))
            let revision = try JSONDecoder().decode(TaskRevisionResult.self, from: data)
            XCTAssertEqual(revision.status.rawValue, id == "awaitingApproval" ? "cancelled" : id)
            core.send(id: client, command: .taskApprove(id: id))
            core.send(id: client, command: .taskReply(id: id, revision: 1, answer: id == "waiting" ? nil : "Yes"))
            core.send(id: client, command: .taskCancel(id: id))
            XCTAssertThrowsError(
                try core.ledger.apply(
                    TaskUpdate(
                        action: "resume", id: id, key: "notes", origin: "user", kind: "note",
                        title: "Notes", dispatchText: "Continuing", instruction: "Continue", quote: "Yes", repo: nil)))
        }
        XCTAssertTrue(core.ledger.tasks.isEmpty)
        XCTAssertEqual(core.ledger.history.map(\.status), statuses)
        await core.shutdown()
        XCTAssertEqual(try store.records(kind: "task"), saved)
    }

    func testExplicitRequestWithSameWordsStartsOnlyNewWorkOnce() throws {
        let ledger = TaskLedger()
        var held = TaskRecord(
            id: "old", seq: 1, key: "notes", origin: "catch", kind: "note", title: "Notes",
            dispatchText: "Writing notes", instruction: "Take notes", quote: "Take notes", repo: nil)
        held.status = TaskRecord.proposed
        ledger.restore([held])
        let request = TaskUpdate(
            action: "create", id: nil, key: held.key, origin: "user", kind: held.kind,
            title: held.title, dispatchText: held.dispatchText, instruction: held.instruction,
            quote: held.quote, repo: nil)
        let effects = try ledger.apply(request)
        let task = try XCTUnwrap(ledger.tasks.first)
        XCTAssertNotEqual(task.id, held.id)
        XCTAssertEqual(effects, [.start(task.id)])
        XCTAssertTrue(try ledger.apply(request).isEmpty)
        XCTAssertEqual(ledger.history, [held])
    }

    func testTheApproveMessageRoundTrips() throws {
        let data = try JSONEncoder().encode(AppMessage.taskApprove(id: "t1"))
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: data) as? [String: String],
            ["type": "task.approve", "id": "t1"])
        guard case .taskApprove(let id) = try JSONDecoder().decode(AppMessage.self, from: data)
        else { return XCTFail("Decoded as another message") }
        XCTAssertEqual(id, "t1")
    }
}
