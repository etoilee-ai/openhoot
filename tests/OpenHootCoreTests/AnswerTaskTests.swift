import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootDomain
@testable import OpenHootIntelligence
@testable import OpenHootPersistence

@MainActor
final class AnswerTaskTests: XCTestCase {
    private func fields(_ overrides: [String: Any] = [:]) -> [String: Any] {
        var value: [String: Any] = [
            "action": "create", "id": NSNull(), "key": "catch-capabilities", "origin": "user",
            "kind": "answer", "title": "Catch 能做什么", "dispatchText": "Catch 能做什么",
            "repo": NSNull(), "instruction": "介绍 Catch 能做什么",
            "quote": "嘿 Catch，你可以帮我做些什么？", "answer": "我可以帮你查资料、看代码、记待办。",
        ]
        for (key, item) in overrides { value[key] = item }
        return value
    }

    private func agent(_ action: String, id: String? = nil, quote: String) -> TaskUpdate {
        TaskUpdate(
            action: action, id: id, key: "shanghai-weather", origin: "user", kind: "research",
            title: "查询天气", dispatchText: "正在查询天气", instruction: "查询明天上海天气 \(action)",
            quote: quote, repo: nil)
    }

    @MainActor
    func testMisplacedPresentationFlagsDoNotDispatchOrRejectSiblingUpdates() throws {
        let ledger = TaskLedger()
        let rows = [
            fields(["kind": "research", "presentationOnly": true]),
            fields(["kind": "research", "action": "amend", "id": NSNull(), "presentationOnly": true]),
            fields(),
        ]
        let updates = try rows.map(TaskUpdate.init)
        let batch = ledger.detectionBatch(updates)
        XCTAssertTrue(try ledger.apply(updates[0], batch: batch).isEmpty)
        XCTAssertTrue(try ledger.apply(updates[1], batch: batch).isEmpty)
        XCTAssertEqual(try ledger.apply(updates[2], batch: batch).count, 1)
        XCTAssertEqual(ledger.tasks.map(\.kind), ["answer"])
    }

    func testDecoderAcceptsAnswersAndRejectsMalformedOnes() throws {
        let update = try TaskUpdate(fields())
        XCTAssertEqual(update.kind, "answer")
        XCTAssertEqual(update.answer, "我可以帮你查资料、看代码、记待办。")
        let malformed: [[String: Any]] = [
            ["action": "amend"], ["origin": "catch"], ["repo": "owner/name"], ["answer": NSNull()],
            ["answer": "  "],
        ]
        for bad in malformed {
            XCTAssertThrowsError(try TaskUpdate(fields(bad)), "\(bad)")
        }
        // An overlong answer is shortened instead of failing the other updates in its batch.
        let long = try TaskUpdate(
            fields(["answer": String(repeating: "长", count: TaskUpdate.answerLimit + 1)]))
        XCTAssertEqual(long.answer?.count, TaskUpdate.answerLimit)
        XCTAssertEqual(long.answer?.last, "…")
        // Another kind never carries an answer, and a response without the field still decodes.
        var research = fields(["kind": "research", "answer": "stray"])
        XCTAssertNil(try TaskUpdate(research).answer)
        research.removeValue(forKey: "answer")
        XCTAssertNil(try TaskUpdate(research).answer)
    }

    func testAnAnswerIsFinishedOnCreationAndNothingRestartsIt() throws {
        let ledger = TaskLedger()
        let effects = try ledger.apply(TaskUpdate(fields()), at: 0, spoken: 0..<14)
        guard effects.count == 1, case .answered(let id) = effects[0] else {
            return XCTFail("\(effects)")
        }
        let answer = try XCTUnwrap(ledger.task(id))
        XCTAssertEqual(answer.status, "done")
        XCTAssertEqual(answer.summary, "我可以帮你查资料、看代码、记待办。")
        XCTAssertEqual(answer.spokenResult, answer.summary)
        XCTAssertEqual(answer.detail, answer.summary)
        XCTAssertEqual(answer.resultMode, .text)
        XCTAssertNotNil(answer.finishedAt)
        // The same question read again under another key, or its longer final copy, is not answered twice.
        XCTAssertTrue(
            try ledger.apply(TaskUpdate(fields(["key": "what-catch-does"])), at: 1, spoken: 0..<14)
                .isEmpty)
        let longer = fields(["key": "what-catch-does", "quote": "嘿 Catch，你可以帮我做些什么？说说看"])
        XCTAssertTrue(try ledger.apply(TaskUpdate(longer), at: 2, spoken: 0..<18).isEmpty)
        // Nothing amends, resumes or cancels it.
        for action in ["amend", "resume", "cancel"] {
            XCTAssertTrue(try ledger.apply(agent(action, id: id, quote: "改成调研"), at: 3).isEmpty)
        }
        XCTAssertEqual(ledger.task(id)?.status, "done")
        XCTAssertEqual(ledger.task(id)?.revision, answer.revision)
        // A longer request that quotes the answered question becomes an agent task of its own
        // instead of restarting the answer.
        let started = try ledger.apply(
            agent("create", quote: "嘿 Catch，你可以帮我做些什么？顺便查下明天上海天气"), at: 4, spoken: 0..<26)
        guard started.count == 1, case .start(let agentID) = started[0] else {
            return XCTFail("\(started)")
        }
        XCTAssertNotEqual(agentID, id)
        XCTAssertEqual(ledger.task(id)?.status, "done")
        XCTAssertEqual(ledger.task(id)?.summary, answer.summary)
    }

    /// An answered question is saved like any task, so the next start must read it back with the rest
    /// of the task history (#222).
    func testAnAnsweredQuestionIsReadBackAfterARestart() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = LocalTaskRepository(home: home, store: SQLiteStore(home: home))
        let ledger = TaskLedger()
        ledger.onTask = {
            do { try repository.save($0) } catch { XCTFail("\(error)") }
        }
        _ = try ledger.apply(agent("create", quote: "嘿 Catch，帮我查下明天上海天气"), at: 0)
        let effects = try ledger.apply(TaskUpdate(fields()), at: 1, spoken: 0..<14)
        guard case .answered(let id) = effects.first else { return XCTFail("\(effects)") }

        let saved = try repository.loadTasks()
        XCTAssertEqual(saved.count, 2)
        let restored = TaskLedger()
        restored.restore(saved)
        let answer = try XCTUnwrap(restored.resultTask(id))
        XCTAssertEqual(answer.kind, "answer")
        XCTAssertEqual(answer.status, "done")
        XCTAssertEqual(answer.summary, "我可以帮你查资料、看代码、记待办。")
        XCTAssertEqual(answer.spokenResult, answer.summary)
        // Every kind a task can be saved with is one the App can read.
        for kind in TaskRecord.kinds {
            XCTAssertNotNil(TaskSnapshot.Kind(rawValue: kind), kind)
        }
    }

    func testAQuestionAlreadyGivenToAnAgentIsNotAlsoAnswered() throws {
        let ledger = TaskLedger()
        let quote = "嘿 Catch，帮我查下明天上海天气"
        _ = try ledger.apply(agent("create", quote: quote), at: 0, spoken: 0..<16)
        XCTAssertTrue(
            try ledger.apply(
                TaskUpdate(fields(["key": "weather", "quote": quote])), at: 1, spoken: 0..<16
            )
            .isEmpty)
        XCTAssertEqual(ledger.tasks.count, 1)
    }
}
