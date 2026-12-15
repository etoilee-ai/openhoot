import Foundation
import OpenHootContracts
import OpenHootPersistence
import OpenHootPorts
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootDomain
@testable import OpenHootSupport

/// A task's agent conversation reaches the App, which asks the core to open it in the agent's own
/// app (#272, docs/contracts/app-helper.md).
final class TaskSessionHandoffTests: XCTestCase {
    private func task(_ id: String) -> TaskRecord {
        TaskRecord(
            id: id, seq: 1, key: "notes", origin: "user", kind: "note", title: "整理纪要",
            dispatchText: "正在整理纪要", instruction: "整理纪要", quote: "整理纪要", repo: nil)
    }

    func testTheContractCarriesTheSessionTheCommandAndItsAnswer() throws {
        let command = try JSONDecoder().decode(
            AppMessage.self, from: Data(#"{"type":"task.openSession","id":"t1"}"#.utf8))
        guard case .taskOpenSession(let id) = command else { return XCTFail("\(command)") }
        XCTAssertEqual(id, "t1")
        XCTAssertTrue(
            AppMessage.taskOpenSession(id: "t1").json.contains(#""type":"task.openSession""#))

        let handoff = TaskSessionHandoff(
            taskID: "t1", executor: "codex", url: "codex://threads/th-1",
            command: ["/usr/local/bin/codex", "resume", "th-1"], cwd: "/tmp/work")
        let data = try JSONEncoder().encode(CoreMessage.taskSessionOpened(handoff))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "task.session.opened")
        guard
            case .taskSessionOpened(let decoded) = try JSONDecoder().decode(
                CoreMessage.self, from: data)
        else { return XCTFail() }
        XCTAssertEqual(decoded, handoff)

        let unavailable = TaskSessionHandoff.unavailable("t2", running: true)
        XCTAssertEqual(unavailable.problem?.code, "task.session_running")
        XCTAssertFalse(unavailable.opened)
    }

    func testOnlyThisMacsOwnRunsShowTheirConversation() throws {
        var local = task("t1")
        local.session = TaskSession(executor: "claude", id: "s-1")
        let snapshot = WireMapping.task(local)
        XCTAssertEqual(snapshot.session, TaskSessionSnapshot(executor: "claude", id: "s-1"))
        let encoded = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any]
        )
        XCTAssertEqual((encoded["session"] as? [String: Any])?["id"] as? String, "s-1")

        var remote = local
        remote.remote = TaskRemote(deviceId: "studio", dispatchId: "d-1", revision: 1)
        remote.remote?.phase = "unknown"
        remote.remote?.late = .init(status: "done", summary: "Saved result", detail: "Report", at: 42)
        let archived = WireMapping.task(remote)
        XCTAssertNil(archived.session)
        XCTAssertNil(archived.remote?.phase)
        XCTAssertEqual(archived.remote?.late?.summary, "Saved result")
        XCTAssertNil(WireMapping.task(task("t2")).session)
    }

    @MainActor
    func testRemoteHistoryCannotResumeAndANewLocalRevisionCannotInheritTheRemoteSession() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = LocalTaskRepository(home: home, store: SQLiteStore(home: home))

        for action in ["amend", "resume"] {
            var old = task("t-" + action)
            old.status = action == "amend" ? TaskRecord.waiting : "running"
            old.session = TaskSession(executor: "claude", id: "on-studio")
            old.remote = TaskRemote(
                deviceId: "studio", dispatchId: "d-1", revision: old.revision,
                late: .init(status: "done", summary: "Saved result", detail: "Report", at: 42))
            old.actionReceipts = [.init(connector: .official("computer-use"), id: UUID(), state: .unconfirmed)]
            try repository.save(old)

            let ledger = TaskLedger()
            ledger.restore([try XCTUnwrap(repository.find(id: old.id, revision: old.revision))])
            XCTAssertNil(ledger.task(old.id))
            let update = TaskUpdate(
                action: action, id: old.id, key: old.key, origin: old.origin, kind: old.kind,
                title: old.title, dispatchText: "整理今天的纪要", instruction: "整理今天的纪要", quote: "继续整理今天的纪要", repo: nil)
            XCTAssertThrowsError(try ledger.apply(update)) { error in
                XCTAssertEqual(error as? TaskUpdateRejection, .unknownTask)
            }
            var local = try XCTUnwrap(ledger.resultTask(old.id))
            local.beginLocalRevision()
            XCTAssertEqual(local.revision, old.revision + 1)
            XCTAssertTrue(local.allowsLocalConnectors)
            XCTAssertNil(local.session)
            XCTAssertNil(local.actionReceipts)

            let session = TaskSession(executor: "codex", id: "on-this-mac")
            local.session = session
            local = TaskLedger.finishedRecord(local, status: "done", text: "SUMMARY: Notes")
            try repository.save(local)
            let latest = try XCTUnwrap(repository.find(id: old.id, revision: local.revision))
            XCTAssertEqual(WireMapping.task(latest).session, .init(executor: session.executor, id: session.id))
            XCTAssertEqual(try repository.find(id: old.id, revision: old.revision), old)
        }

        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path, "PATH": home.path])
        let core = try CoreEngine(config: config, detection: { _ in [] }, taskRepository: repository)
        let id = "t-resume"
        let previous = try XCTUnwrap(core.taskRevision(id: id, revision: 1))
        let revision = try JSONDecoder().decode(TaskRevisionResult.self, from: previous)
        XCTAssertEqual(revision.late, .init(status: "done", summary: "Saved result", at: 42))

        await core.shutdown()
    }

    @MainActor
    func testInterruptedHistoryHasNoLiveWriterAndOnlyExplicitDeletionRemovesIt() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = LocalTaskRepository(home: home, store: SQLiteStore(home: home))
        var old = task("interrupted")
        old.session = TaskSession(executor: "codex", id: "previous")
        try repository.save(old)
        let core = try CoreEngine(
            config: Configuration(environment: ["OPENHOOT_HOME": home.path]),
            execution: { _, _, _ in
                XCTFail("Viewing history must not execute the task")
                return ("failed", "")
            }, taskRepository: repository)
        let client = UUID()
        let events = CoreEventLog()
        core.connect(id: client) { events.append($0) }
        XCTAssertTrue(core.ledger.tasks.isEmpty)
        XCTAssertEqual(try repository.loadTasks(), [old])
        XCTAssertFalse(events.all.contains { $0["type"] as? String == "task.session.opened" })
        core.send(id: client, command: .taskOpenSession(id: old.id))
        try await until { events.all.contains { $0["type"] as? String == "task.session.opened" } }
        let answer = try XCTUnwrap(
            events.all.last { $0["type"] as? String == "task.session.opened" }?["handoff"] as? [String: Any])
        // The fixture has no agent app. It must reach the handoff, not a stale running-task guard.
        XCTAssertEqual((answer["problem"] as? [String: Any])?["code"] as? String, "task.session_unavailable")
        XCTAssertEqual(try repository.loadTasks(), [old])
        let request = TaskUpdate(
            action: "create", id: nil, key: old.key, origin: old.origin, kind: old.kind, title: old.title,
            dispatchText: old.dispatchText, instruction: old.instruction, quote: old.quote, repo: nil)
        _ = try core.ledger.apply(request)
        let live = try XCTUnwrap(core.ledger.tasks.first)
        XCTAssertFalse(core.deleteTask(id: live.id))
        core.send(id: client, command: .recordDelete(id: old.id))
        XCTAssertNil(try repository.find(id: old.id, revision: old.revision))
        XCTAssertNotNil(core.ledger.task(live.id))
        XCTAssertNil(core.ledger.resultTask(old.id))
        await core.shutdown()
    }

    @MainActor
    func testATaskWithoutAConversationAnswersOnlyTheAppThatAsked() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-session-handoff-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let core = try CoreEngine(
            config: config, detection: { _ in [] }, execution: { _, _, _ in ("done", "") })
        let asking = CoreEventLog()
        let other = CoreEventLog()
        let client = UUID()
        core.connect(id: client) { asking.append($0) }
        core.connect(id: UUID()) { other.append($0) }
        core.send(id: client, command: .taskOpenSession(id: "t-missing"))
        let deadline = Date().addingTimeInterval(5)
        while !asking.all.contains(where: { $0["type"] as? String == "task.session.opened" }),
            Date() < deadline
        {
            try await Task.sleep(for: .milliseconds(10))
        }
        let answer = try XCTUnwrap(
            asking.all.first { $0["type"] as? String == "task.session.opened" }?["handoff"]
                as? [String: Any])
        XCTAssertEqual(answer["taskID"] as? String, "t-missing")
        XCTAssertEqual(answer["opened"] as? Bool, false)
        XCTAssertEqual(
            (answer["problem"] as? [String: Any])?["code"] as? String, "task.session_unavailable")
        XCTAssertFalse(other.all.contains { $0["type"] as? String == "task.session.opened" })
        await core.shutdown()
    }
}
