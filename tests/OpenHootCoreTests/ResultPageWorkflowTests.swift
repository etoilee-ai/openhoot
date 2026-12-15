import Foundation
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootContracts
@testable import OpenHootDomain
@testable import OpenHootPersistence

@MainActor
final class ResultPageWorkflowTests: XCTestCase {
    private func task(revision: Int = 1) -> TaskRecord {
        var task = TaskRecord(
            id: "task-one", seq: 1, key: "one", origin: "user", kind: "research",
            title: "Result", dispatchText: "", instruction: "Research", quote: "", repo: nil)
        task.status = "done"
        task.revision = revision
        task.summary = "Summary"
        task.detail = "Source text"
        return task
    }

    func testLegacyGenerateAndRetryOnlyReturnExistingPageToRequester() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SQLiteStore(home: home)
        let tasks = LocalTaskRepository(home: home, store: store)
        var task = task()
        let saved = ResultPageRecord(taskID: task.id, revision: 1, status: .done, html: "<p>Saved</p>")
        try store.save(saved, kind: "page", id: task.id, revision: 1)
        try tasks.save(task)
        task.revision = 2
        task.resultMode = .generativeUI
        task.resultPageInput = "legacy"
        try tasks.save(task)
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let core = try CoreEngine(config: config, taskRepository: tasks)
        let client = UUID()
        let events = CoreEventLog()
        let other = CoreEventLog()
        core.connect(id: client) { events.append($0) }
        core.connect(id: UUID()) { other.append($0) }
        for retry in [false, true] {
            core.send(id: client, command: .pageGenerate(id: task.id, revision: 1, retry: retry))
            let page = try XCTUnwrap(events.typed("result.page").last?["page"] as? [String: Any])
            XCTAssertEqual(page["html"] as? String, saved.html)
            XCTAssertEqual(page["attempt"] as? String, saved.attempt.uuidString)
        }
        core.send(id: client, command: .pageGenerate(id: task.id, revision: 2, retry: true))
        let missing = try XCTUnwrap(events.typed("result.page").last?["page"] as? [String: Any])
        XCTAssertEqual((missing["problem"] as? [String: Any])?["code"] as? String, "page.unavailable")
        core.send(id: client, command: .pageCancel(id: task.id, revision: 2))
        XCTAssertEqual(events.typed("result.page").count, 3)
        XCTAssertTrue(other.typed("result.page").isEmpty)
        await core.shutdown()
        XCTAssertNil(try store.record(kind: "page", id: task.id, revision: 2))
        XCTAssertEqual(try tasks.find(id: task.id, revision: 2)?.resultPageInput, "legacy")
    }

    func testUnreadablePageDoesNotChangeLaterMissingOrSavedPageReplies() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SQLiteStore(home: home)
        let tasks = LocalTaskRepository(home: home, store: store)
        var task = task()
        task.resultMode = .generativeUI
        for revision in 1...3 {
            task.revision = revision
            try tasks.save(task)
        }
        try store.save(["invalid": true], kind: "page", id: task.id, revision: 1)
        let saved = ResultPageRecord(taskID: task.id, revision: 3, status: .done, html: "<p>Saved</p>")
        try store.save(saved, kind: "page", id: task.id, revision: 3)
        let original = try store.records(kind: "page", id: nil, revision: nil)
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let core = try CoreEngine(config: config, taskRepository: tasks)
        let client = UUID()
        let events = CoreEventLog()
        let other = CoreEventLog()
        core.connect(id: client) { events.append($0) }
        core.connect(id: UUID()) { other.append($0) }
        func lookup(_ id: String, _ revision: Int) throws -> ResultPage {
            let request = UUID()
            core.send(id: client, command: .pageGenerate(id: id, revision: revision, retry: true, requestID: request))
            let value = try XCTUnwrap(events.typed("result.page").last?["page"])
            let page = try JSONDecoder().decode(ResultPage.self, from: JSONSerialization.data(withJSONObject: value))
            XCTAssertEqual(page.taskID, id)
            XCTAssertEqual(page.revision, revision)
            if page.status == .failed { XCTAssertEqual(page.attempt, request) }
            return page
        }
        XCTAssertEqual(try lookup(task.id, 1).problem?.code, "page.history_unreadable")
        XCTAssertEqual(core.pages.loadError?.code, "storage.pages_unreadable")
        XCTAssertEqual(try lookup(task.id, 2).problem?.code, "page.unavailable")
        XCTAssertEqual(try lookup("missing-task", 1).problem?.code, "page.not_selected")
        XCTAssertEqual(try lookup(task.id, 3), WireMapping.page(saved))
        XCTAssertEqual(events.typed("result.page").count, 4)
        XCTAssertTrue(other.typed("result.page").isEmpty)
        await core.shutdown()
        XCTAssertEqual(try store.records(kind: "page", id: nil, revision: nil), original)
    }

    func testInterruptedPageIsReadOnlyAndDeletionTakesEffectImmediately() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SQLiteStore(home: home)
        let repository = LocalPageRepository(store: store)
        let flow = ResultPageWorkflow(repository: repository)
        var task = task()
        let saved = ResultPageRecord(taskID: task.id, revision: 1, status: .running, html: "partial")
        try store.save(saved, kind: "page", id: task.id, revision: 1)
        let original = try store.record(kind: "page", id: task.id, revision: 1)?.payload
        task.resultMode = .text
        XCTAssertNil(try flow.savedPage(for: task))
        task.resultMode = .generativeUI
        let page = try XCTUnwrap(flow.savedPage(for: task))
        XCTAssertEqual(page.status, .failed)
        XCTAssertEqual(page.problem?.code, "page.interrupted")
        XCTAssertEqual(page.html, saved.html)
        XCTAssertEqual(try store.record(kind: "page", id: task.id, revision: 1)?.payload, original)
        try LocalTaskRepository(home: home, store: store).delete(id: task.id)
        XCTAssertNil(try flow.savedPage(for: task))
    }

    func testCorruptDatabaseIsPreserved() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("state/openhoot.sqlite")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("invalid-database-fixture".utf8)
        try original.write(to: file)
        let flow = ResultPageWorkflow(repository: LocalPageRepository(store: SQLiteStore(home: home)))
        XCTAssertNotNil(flow.loadError)
        XCTAssertThrowsError(try flow.savedPage(for: task()))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}
