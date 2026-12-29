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

    /// Quitting ends recognition and models first. An agent that exits meanwhile was interrupted.
    @MainActor
    func testATaskThatBreaksOffWhileQuittingIsInterruptedAndAFinishedOneIsKept() async throws {
        for (outcome, saved) in [("failed", "running"), ("done", "done")] {
            let directory = home.appendingPathComponent(outcome)
            let config = try Configuration(environment: [
                "OPENHOOT_HOME": directory.path, "OPENHOOT_STRATEGY": "settle:100",
            ])
            let stream = TestStream()
            let client = UUID()
            var created = false
            var running = false
            var ended = false
            var returned = false
            let core = try CoreEngine(
                config: config,
                detection: { _ in
                    guard !created else { return [] }
                    created = true
                    return [
                        [
                            "action": "create", "id": NSNull(), "key": "weather", "origin": "user",
                            "kind": "research", "title": "查询天气", "dispatchText": "正在查询天气",
                            "instruction": "查询天气", "quote": "帮我查一下天气", "repo": NSNull(),
                        ]
                    ]
                },
                execution: { _, _, _ in
                    running = true
                    while !ended { try? await Task.sleep(for: .milliseconds(5)) }
                    returned = true
                    return (outcome, outcome == "done" ? "SUMMARY: 晴。" : "Claude Code exited before answering")
                }, streamFactory: { stream },
                shutdownModels: {
                    ended = true
                    while !returned { try? await Task.sleep(for: .milliseconds(5)) }
                    try? await Task.sleep(for: .milliseconds(50))
                })
            core.connect(id: client) { _ in }
            core.send(id: client, command: .openHootTaskStart())
            try await until { stream.started }
            stream.onTokens([SpeechToken(text: "帮我查一下天气", isFinal: true, speaker: "S1")])
            core.send(id: client, command: .captureStop)
            try await until { running }
            await core.shutdown()
            let records = try LocalTaskRepository(home: directory, store: SQLiteStore(home: directory)).loadTasks()
            XCTAssertEqual(records.map(\.status), [saved])
        }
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
