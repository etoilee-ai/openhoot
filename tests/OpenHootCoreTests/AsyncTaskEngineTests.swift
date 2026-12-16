import Foundation
import OpenHootContracts
import OpenHootPorts
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootDomain
@testable import OpenHootPersistence
@testable import OpenHootSupport

/// The core loop of an asynchronous task through the engine: a turn reports `WAIT`, the App hears
/// `cue: waiting` with capture off, choosing Run now wakes the task in the same conversation,
/// and `task.reply` answers an `ASK`.
final class AsyncTaskEngineTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-async-engine-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    @MainActor
    func testSpokenCapitalReachesTheDispatchCueBeforeExecutorProgress() async throws {
        let config = try Configuration(environment: [
            "OPENHOOT_HOME": home.path, "OPENHOOT_STRATEGY": "settle:100",
        ])
        let stream = TestStream()
        let answerStream = TestStream()
        var streams = [stream, answerStream]
        let events = CoreEventLog()
        let client = UUID()
        let generic = "查询最近天气"
        let action = "查询希腊首都雅典最近的天气。"
        let answer = "嗯，希腊的首都。"
        var id: String?
        var created = false
        var resumed = false
        let core = try CoreEngine(
            config: config,
            detection: { messages in
                if !created {
                    created = true
                    return [
                        [
                            "action": "create", "id": NSNull(), "key": "weather", "origin": "user", "kind": "research",
                            "title": generic, "dispatchText": "正在查询最近天气", "instruction": "查询最近的天气",
                            "quote": "帮我查一下最近的天气", "repo": NSNull(),
                        ]
                    ]
                }
                guard let id, !resumed, messages.contains(where: { $0.contains(answer) }) else { return [] }
                resumed = true
                return [
                    [
                        "action": "resume", "id": id, "key": "weather", "origin": "user", "kind": "research",
                        "title": generic, "dispatchText": generic, "instruction": action, "quote": answer,
                        "repo": NSNull(),
                    ]
                ]
            },
            execution: { task, _, progress in
                id = task.id
                if task.revision == 1 { return ("done", "ASK: 想查哪个城市的天气？") }
                progress("我来查询雅典近期的天气预报。")
                return ("done", "SUMMARY: 已查到雅典的预报。")
            }, streamFactory: { streams.removeFirst() }, followUpTasks: 10)
        core.connect(id: client) { events.append($0) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.onTokens([SpeechToken(text: "帮我查一下最近的天气", isFinal: true, speaker: "S1")])
        core.send(id: client, command: .captureStop)
        try await until { core.ledger.tasks.first?.status == TaskRecord.asking }
        let taskID = try XCTUnwrap(id)
        let fromAnswer = events.all.count
        core.send(id: client, command: .openHootTaskStart())
        try await until { answerStream.started }
        answerStream.onTokens([SpeechToken(text: answer, isFinal: true, speaker: "S1")])
        core.send(id: client, command: .captureStop)
        try await until { core.ledger.resultTask(taskID)?.status == "done" }
        var last: [String: Any] = [:]
        var dispatched: [String] = []
        for event in events.all.dropFirst(fromAnswer) {
            if let row = event["task"] as? [String: Any], row["id"] as? String == taskID { last = row }
            if event["cue"] as? String == "dispatch", event["taskId"] as? String == taskID {
                XCTAssertEqual(last["title"] as? String, action)
                XCTAssertEqual(last["revision"] as? Int, 2)
                XCTAssertNil(last["progress"] as? String)
                dispatched.append(try XCTUnwrap(last["dispatchText"] as? String))
            }
        }
        XCTAssertEqual(dispatched, [action])
        await core.shutdown()
    }

    @MainActor
    func testRunningAWaitingTaskAndAnsweringContinuesIt() async throws {
        let config = try Configuration(environment: [
            "OPENHOOT_HOME": home.path,
            "OPENHOOT_STRATEGY": "settle:100",
        ])
        let stream = TestStream()
        var detected = false
        var turns: [TaskRecord] = []
        let core = try CoreEngine(
            config: config,
            detection: { _ in
                if detected { return [] }
                detected = true
                return [
                    [
                        "action": "create", "id": NSNull(), "key": "notes", "origin": "user",
                        "kind": "note", "title": "整理纪要", "dispatchText": "正在整理纪要",
                        "instruction": "等我确认后把纪要整理成 Markdown", "quote": "等我确认后把纪要整理成 Markdown",
                        "repo": NSNull(),
                    ]
                ]
            },
            execution: { task, _, progress in
                turns.append(task)
                switch turns.count {
                case 1: return ("done", "WAIT: 等我确认\n```openhoot\n{\"listen\": true}\n```")
                case 2:
                    return ("done", "ASK: 纪要发给谁？\n```openhoot\n{\"options\":[]}\n```")
                case 3:
                    progress(#"RESUMED: {"action":"整理产品组纪要"}"#)
                    return (
                        "done", "ASK: 纪要要发到群里吗？\n```openhoot\n{\"options\": [\"发\", \"不发\"]}\n```"
                    )
                default: return ("done", "SUMMARY: 已写入 纪要.md")
                }
            },
            streamFactory: { stream })
        let events = CoreEventLog()
        let client = UUID()
        core.connect(id: client) { events.append($0) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.onTokens([SpeechToken(text: "等我确认后把纪要整理成 Markdown", isFinal: true)])
        core.send(id: client, command: .captureStop)
        try await until { core.capture == "off" && core.ledger.tasks.first?.status == TaskRecord.waiting }
        let id = try XCTUnwrap(core.ledger.tasks.first?.id)
        XCTAssertTrue(
            events.all.contains {
                $0["type"] as? String == "cue" && $0["cue"] as? String == "waiting"
            })

        let waiting = try XCTUnwrap(core.ledger.task(id))
        core.send(id: client, command: .taskReply(id: id, revision: waiting.revision, answer: nil))
        try await until { core.ledger.task(id)?.status == TaskRecord.asking }
        XCTAssertEqual(turns[1].continuation?.reason, .run)
        XCTAssertEqual(turns.count, 2)
        let states: [[String: Any]] = events.all.filter { $0["type"] as? String == "state" }
        let lastState = states.last?["state"] as? [String: Any]
        XCTAssertEqual(lastState?["capture"] as? String, "off")
        // Asked with capture off: the App still hears it, and the task stays on the island.
        try await until {
            events.all.contains {
                $0["type"] as? String == "cue" && $0["cue"] as? String == "asking"
                    && $0["taskId"] as? String == id
            }
        }
        XCTAssertNotNil(core.ledger.task(id))
        let asking = try XCTUnwrap(core.ledger.task(id))
        XCTAssertEqual(asking.ask?.options, [])
        let questionID = try XCTUnwrap(asking.ask?.id)
        let beforeReply = events.all.count
        core.send(
            id: client,
            command: .taskReply(
                id: id, revision: asking.revision, answer: " 产品组 ", questionID: questionID, replyKind: .text))
        try await until { core.ledger.task(id)?.ask?.options == ["发", "不发"] }
        XCTAssertEqual(turns[2].continuation?.reason, .reply)
        XCTAssertTrue(turns[2].continuation?.text.contains("\"产品组\"") == true)

        let replyEvents = events.all.dropFirst(beforeReply)
        let dispatch = try XCTUnwrap(
            replyEvents.firstIndex { $0["cue"] as? String == "dispatch" && $0["taskId"] as? String == id })
        XCTAssertNil(replyEvents[dispatch]["wakeID"])
        let running = replyEvents[..<dispatch].compactMap { $0["task"] as? [String: Any] }.last
        XCTAssertEqual(running?["id"] as? String, id)
        XCTAssertEqual(running?["clarificationAnswer"] as? String, "产品组")

        let next = try XCTUnwrap(core.ledger.task(id))
        core.send(id: client, command: .taskReply(id: id, revision: asking.revision, answer: "重复回答"))
        XCTAssertEqual(core.ledger.task(id)?.status, TaskRecord.asking)
        core.send(id: client, command: .taskReply(id: id, revision: next.revision, answer: "发"))
        try await until { core.ledger.resultTask(id)?.status == "done" }
        XCTAssertEqual(turns.count, 4)
        XCTAssertEqual(turns[3].continuation?.reason, .reply)
        XCTAssertTrue(turns[3].continuation?.text.contains("\"发\"") == true)
        let saved = try LocalTaskRepository(home: home, store: SQLiteStore(home: home)).loadTasks()
        XCTAssertEqual(saved.first { $0.id == id }?.status, "done")
        await core.shutdown()
    }
}

/// This executor exposes a live turn without opening an agent or running a command.
@MainActor
private final class SteeringExecutor: TaskExecuting {
    var changed: ((String) -> Void)?
    var turn: String?
    var instructions: [String] = []
    var images: [Data] = []
    func observeSteering(_ changed: @escaping (String) -> Void) { self.changed = changed }
    func steeringID(for task: TaskRecord) -> String? { turn }
    func steer(_ task: TaskRecord, steeringID: String, text: String, image: Data?) async -> TaskSteerOutcome {
        XCTAssertEqual(steeringID, turn)
        instructions.append(text)
        if let image { images.append(image) }
        return .accepted
    }
    func run(_ task: TaskRecord, transcript: String, mayDefer: Bool, progress: @escaping (TaskProgress) -> Void)
        async -> ExecutionResult
    {
        XCTFail("Guidance should not start a task")
        return .init(status: .failed, text: "")
    }
    func cancel(_ id: String) { XCTFail("Guidance should not cancel the turn") }
    func shutdown() async {}
}

extension AsyncTaskEngineTests {
    @MainActor
    func testSteeringValidatesTheWindowImageAndCombinedFrameBeforeDelivery() async throws {
        let executor = SteeringExecutor()
        executor.turn = "live"
        let core = try CoreEngine(
            config: Configuration(environment: ["OPENHOOT_HOME": home.path]),
            detection: { _ in [] }, executor: executor)
        let sender = UUID()
        let events = CoreEventLog()
        core.connect(id: sender) { events.append($0) }
        _ = try core.ledger.apply(
            TaskUpdate(
                action: "create", id: nil, key: "draft", origin: "user", kind: "note", title: "Draft",
                dispatchText: "Draft a note", instruction: "Draft a note", quote: "Draft a note", repo: nil))
        let original = try XCTUnwrap(core.ledger.tasks.first)
        func command(_ id: String, image: Data, text: String = "This window") -> AppMessage {
            .taskSteer(
                id: original.id, revision: original.revision, steeringID: "live", requestID: id,
                text: text, image: image)
        }
        let picture = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 2, 0xFF, 0xD9])
        let largest = picture.prefix(4) + Data(count: AppMessage.maximumSteerImageBytes - 6) + picture.suffix(2)
        let combined = command("combined", image: largest, text: String(repeating: "\n", count: 65_536) + "Look")
        XCTAssertGreaterThan(combined.json.utf8.count, AppMessage.maximumSteerFrameBytes)
        for message in [
            command("missing-header", image: picture.dropFirst()),
            command("missing-end", image: picture.dropLast()),
            command("oversized", image: largest.dropLast(2) + Data([0, 0xFF, 0xD9])),
            combined,
        ] {
            core.send(id: sender, command: message)
        }
        XCTAssertEqual(
            events.typed("task.steered").compactMap { $0["outcome"] as? String }, Array(repeating: "rejected", count: 4)
        )
        let frame = try JSONEncoder().encode(command("valid", image: picture))
        var malformed = try jsonObject(frame)
        malformed["image"] = "not base64!"
        XCTAssertThrowsError(try JSONDecoder().decode(AppMessage.self, from: jsonData(malformed)))
        core.message(id: sender, data: frame)
        try await until { events.typed("task.steered").count == 5 }
        XCTAssertEqual(events.typed("task.steered").last?["outcome"] as? String, "accepted")
        XCTAssertTrue(events.typed("task.steered").allSatisfy { $0["image"] == nil })
        XCTAssertEqual(executor.images, [picture])
        XCTAssertEqual(executor.instructions, ["This window"])
        XCTAssertEqual(core.ledger.tasks, [original])
        await core.shutdown()
    }

    @MainActor
    func testSteeringIsTurnScopedAndOnlyAcknowledgesTheSender() async throws {
        let executor = SteeringExecutor()
        let core = try CoreEngine(
            config: Configuration(environment: ["OPENHOOT_HOME": home.path]),
            detection: { _ in [] }, executor: executor)
        let sender = UUID()
        let events = CoreEventLog()
        core.connect(id: sender) { events.append($0) }
        _ = try core.ledger.apply(
            TaskUpdate(
                action: "create", id: nil, key: "draft", origin: "user", kind: "note", title: "Draft",
                dispatchText: "Draft a note", instruction: "Draft a note", quote: "Draft a note", repo: nil))
        let original = try XCTUnwrap(core.ledger.tasks.first)
        XCTAssertNil(core.wire(original).steeringID)
        executor.turn = "live"
        executor.changed?(original.id)
        let advertised = try XCTUnwrap(events.typed("task").last?["task"] as? [String: Any])
        XCTAssertEqual(advertised["steeringID"] as? String, "live")
        let observer = CoreEventLog()
        core.connect(id: UUID()) { observer.append($0) }
        let snapshots = try XCTUnwrap(observer.typed("snapshot").first?["tasks"] as? [[String: Any]])
        XCTAssertEqual(snapshots.first?["steeringID"] as? String, "live")

        func send(_ request: String, revision: Int? = nil, turn: String = "live", text: String = "  Keep it short ")
            throws
        {
            let command = AppMessage.taskSteer(
                id: original.id, revision: revision ?? original.revision,
                steeringID: turn, requestID: request, text: text)
            core.message(id: sender, data: try JSONEncoder().encode(command))
        }
        try send("expired", turn: "old")
        try send("superseded", revision: original.revision + 1)
        try send("empty", text: "  ")
        try send("large", text: String(repeating: "x", count: AppMessage.maximumSteerBytes + 1))
        try send("request")
        try send("request")
        try await until { events.typed("task.steered").count == 6 }
        let receipts = try events.typed("task.steered").map { event -> TaskSteerOutcome in
            let raw = try JSONSerialization.data(withJSONObject: event)
            guard case .taskSteered(let id, let outcome) = try JSONDecoder().decode(CoreMessage.self, from: raw) else {
                throw CocoaError(.coderReadCorrupt)
            }
            XCTAssertEqual(id, event["requestID"] as? String)
            XCTAssertNil(event["text"])
            return outcome
        }
        XCTAssertEqual(receipts, [.unavailable, .unavailable, .rejected, .rejected, .accepted, .accepted])
        XCTAssertEqual(executor.instructions, ["Keep it short"])
        XCTAssertTrue(executor.images.isEmpty)
        XCTAssertEqual(core.ledger.tasks, [original])

        try send("next", text: "Only include dates")
        try await until { events.typed("task.steered").count == 7 }
        try send("request")
        try await until { events.typed("task.steered").count == 8 }
        XCTAssertEqual(executor.instructions, ["Keep it short", "Only include dates"])
        try send("late")
        executor.turn = "replaced"
        executor.changed?(original.id)
        try await until { events.typed("task.steered").count == 9 }
        XCTAssertEqual(events.typed("task.steered").last?["outcome"] as? String, "unavailable")
        XCTAssertTrue(core.ledger.finish(original.id, revision: original.revision, status: "done", text: "Done"))
        try send("finished", turn: "replaced")
        XCTAssertEqual(events.typed("task.steered").count, 10)
        XCTAssertEqual(executor.instructions, ["Keep it short", "Only include dates"])
        XCTAssertTrue(observer.typed("task.steered").isEmpty)
        await core.shutdown()
    }
}
