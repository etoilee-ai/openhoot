import Foundation
import OpenHootPorts
import OpenHootTelemetry
import XCTest

import enum OpenHootContracts.CoreMessage
import struct OpenHootContracts.CoreProblem
import struct OpenHootContracts.ReviewSpeechCard
import struct OpenHootContracts.TaskScreen

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootDomain
@testable import OpenHootIntelligence
@testable import OpenHootPersistence
@testable import OpenHootSupport
@testable import OpenHootTransport

private final class MessageBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [Data] = []
    func append(_ data: Data) { lock.withLock { messages.append(data) } }
    func objects() throws -> [[String: Any]] { try lock.withLock { try messages.map(jsonObject) } }
}

@MainActor
private final class Fixture {
    let home: URL
    let config: Configuration
    init(environment: [String: String] = [:]) throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-native-test-\(UUID().uuidString)")
        var env = [
            "OPENHOOT_HOME": home.path,
            "OPENHOOT_STRATEGY": "settle:100",
        ]
        env.merge(environment) { _, new in new }
        config = try Configuration(environment: env)
    }
    deinit { try? FileManager.default.removeItem(at: home) }
}

@MainActor
private final class FailingArchiveRepository: TaskRepository {
    let base: any TaskRepository
    var failArchive = false
    var failAdmission = false
    private var runningSaves = 0

    init(_ base: any TaskRepository) { self.base = base }
    func save(_ task: TaskRecord) throws {
        if task.status == "running" { runningSaves += 1 }
        if (failArchive && task.archived == true)
            || (failAdmission && task.status == "running" && runningSaves == 2)
        {
            throw CoreFailure("Fixture storage failure")
        }
        try base.save(task)
    }
    func loadTasks() throws -> [TaskRecord] { try base.loadTasks() }
    func find(id: String, revision: Int) throws -> TaskRecord? {
        try base.find(id: id, revision: revision)
    }
    func saveResult(_ text: String, task: TaskRecord) throws {
        try base.saveResult(text, task: task)
    }
}

final class CoreTests: XCTestCase {
    @MainActor
    func testArchivedTaskRestoresOnlyItsMissingQuotesWithoutRewritingHistory() async throws {
        let fixture = try Fixture()
        let store = SQLiteStore(home: fixture.home)
        let first = UUID().uuidString
        let second = UUID().uuidString
        let original = StoredRecord(
            kind: "meeting", id: first,
            payload: Data(
                #"{"id":"\#(first)","sentences":[{"text":"unrelated","n":1},{"text":"recovered"},{"text":"original","n":2},{"text":"request","n":3}]}"#
                    .utf8))
        try store.write([.put(original)])
        let folder = fixture.home.appendingPathComponent("meetings")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(second).json")
        let bytes = Data(#"{"id":"\#(second)","sentences":[{"text":"follow-up","n":2}]}"#.utf8)
        try bytes.write(to: file)
        func source(_ id: String, _ numbers: [Int], quote: String? = nil) throws -> TaskTranscriptContext {
            var row: [String: Any] = [
                "meetingID": id, "sourceSentences": numbers, "confirmedThrough": 3,
                "includesProvisional": false, "excerpt": "",
            ]
            row["quote"] = quote
            return try JSONDecoder().decode(TaskTranscriptContext.self, from: jsonData(row))
        }
        var task = TaskRecord(
            id: "old", seq: 1, key: "note", origin: "user", kind: "note", title: "Note",
            dispatchText: "", instruction: "Note", quote: "most recent", repo: nil,
            contexts: try [
                source(first, [2, 3]), source(second, [2], quote: "  "), source(first, [1], quote: "explicit"),
            ])
        task.status = "done"
        task.archived = true
        try store.save(task, kind: "task", id: task.id)
        let saved = try store.records(kind: "task")
        let core = try CoreEngine(config: fixture.config)
        let output = MessageBuffer()
        core.connect(id: UUID()) { output.append($0) }
        let event = try XCTUnwrap(try output.objects().first { $0["type"] as? String == "task.archived" })
        let snapshot = try XCTUnwrap(event["task"] as? [String: Any])
        let sources = try XCTUnwrap(snapshot["sources"] as? [[String: Any]])
        XCTAssertEqual(sources.compactMap { $0["quote"] as? String }, ["original request", "follow-up", "explicit"])
        XCTAssertNil(core.ledger.history.first?.sources.first?.quote)
        XCTAssertNil(core.active)
        await core.shutdown()
        XCTAssertEqual(try store.records(kind: "task"), saved)
        XCTAssertEqual(try store.records(kind: "meeting"), [original])
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    @MainActor
    func testRetiredRecordsAndCommandsCannotStartCaptureOrChangeStorage() async throws {
        let fixture = try Fixture()
        let store = SQLiteStore(home: fixture.home)
        let legacy = ["meeting", "meeting.deleted", "hotword"].map {
            StoredRecord(kind: $0, id: "legacy", payload: Data(#"{"legacy":"untouched"}"#.utf8))
        }
        try store.write(legacy.map(RecordWrite.put))
        let stream = TestStream()
        let core = try CoreEngine(config: fixture.config, streamFactory: { stream })
        let client = UUID()
        let output = MessageBuffer()
        core.connect(id: client) { output.append($0) }
        for request in [
            #"{"type":"capture.start"}"#,
            #"{"type":"capture.start","kind":"meeting"}"#,
            #"{"type":"record.delete","kind":"meeting","id":"legacy"}"#,
            #"{"type":"meeting.summary.retry","id":"legacy"}"#,
            #"{"type":"hotwords.add","term":"new"}"#,
        ] {
            core.message(id: client, data: Data(request.utf8))
        }
        let (status, _, _) = await core.request(method: "GET", path: "/api/diagnostics/hotwords", body: Data())
        XCTAssertEqual(status, 404)
        XCTAssertNil(core.pendingStart)
        XCTAssertNil(core.active)
        XCTAssertFalse(stream.started)
        XCTAssertEqual(try output.objects().compactMap { $0["type"] as? String }, ["snapshot"])
        await core.shutdown()
        for record in legacy { XCTAssertEqual(try store.records(kind: record.kind), [record]) }
    }

    @MainActor
    func testTaskSpeechSelectsOnlyExplicitSummariesAndCompleteShortAnswers() throws {
        let short = "我可以帮你查资料和业务指标、阅读或修改代码、整理笔记，也能在已连接的应用和账户中执行操作。"
        let ledger = TaskLedger()
        _ = try ledger.apply(update())
        let task = try XCTUnwrap(ledger.tasks.first)
        for (raw, expected) in [
            ("SUMMARY: 近期值得关注的新闻涉及航天、科技和旅行。\n\n- News https://example.com/", "近期值得关注的新闻涉及航天、科技和旅行。"),
            ("SUMMARY: **查到了**[任务](https://example.com/task)。\n- 报告", "查到了任务。"),
            ("Summary: The latest news covers space.\r\nA long report.", "The latest news covers space."),
            ("SUMMARY：已存档。\n详细报告", "已存档。"), (short, short), ("I can help you find that.", "I can help you find that."),
            ("最新消息\n\n- 第一条新闻", nil), ("SUMMARY:\n真实正文", nil),
            ("Read https://example.com.", nil), ("- only one item", nil), ("| a | b |", nil),
            ("1. A result", nil), ("One. Two. Three.", nil), (String(repeating: "中", count: 65), nil),
            (String(repeating: "my ", count: 31), nil), ("BLOCKED: missing access", nil),
        ] as [(String, String?)] {
            let result = TaskLedger.finishedRecord(task, status: "done", text: raw)
            XCTAssertEqual(result.spokenResult, expected, raw)
            XCTAssertEqual(WireMapping.task(result).spokenResult, expected)
        }
        XCTAssertNil(TaskLedger.finishedRecord(task, status: "failed", text: short).spokenResult)
    }

    @MainActor
    func testTaskQuestionsForwardTheFirstNonemptyReplyWithoutOpeningAnIntentModel() async throws {
        let fixture = try Fixture()
        let core = try CoreEngine(
            config: fixture.config, detection: { _ in [] }, streamFactory: { TestStream() })
        let client = UUID()
        let replies = MessageBuffer()
        core.connect(id: client, send: replies.append)
        core.openReplyJudge = {
            XCTFail("Agent questions must not depend on the intent CLI")
            throw CoreFailure("No model")
        }
        for (options, answer) in [
            ([], "帮我把上海的邮政编码填一下。"),
            (["公司", "家里"], "第二个，地址改成刚才那个。"),
            ([], "为什么需要这个？"),
            ([], "先别填。"),
        ] {
            let id = UUID()
            let card = ReviewSpeechCard(
                kind: .question, text: "请提供电话、地址和邮编。", options: options, freeAnswer: true)
            var clips = 0
            core.makeReviewTranscriber = {
                { _ in
                    clips += 1
                    return [SpeechToken(text: clips == 1 ? "  " : answer, isFinal: true, startMS: 0, endMS: 90)]
                }
            }
            core.send(id: client, command: .reviewSpeechStart(id: id, capturing: false, card: card))
            func events() throws -> [[String: Any]] {
                try replies.objects().filter { $0["id"] as? String == id.uuidString }
            }
            for expectedCount in [1, 3] {
                core.send(id: client, command: .reviewSpeechClip(id: id, pcm: Data(count: 3200)))
                try await until { (try? events().count) == expectedCount }
            }
            core.send(id: client, command: .reviewSpeechClip(id: id, pcm: Data(count: 3200)))
            await Task.yield()
            let sent = try events()
            XCTAssertEqual(clips, 2)
            XCTAssertEqual(sent.compactMap { $0["decision"] as? String }, ["answer"])
            XCTAssertEqual(sent.last?["text"] as? String, answer)
            XCTAssertEqual(sent.last?["type"] as? String, "review.speech.decision")
        }
        await core.shutdown()
    }

    func testLegacyReviewDecisionsDeliverTheTranscriptAsAReply() throws {
        let id = UUID()
        for value in ["unclear", "unavailable", "answer"] {
            let data = try jsonData([
                "type": "review.speech.decision", "id": id.uuidString,
                "text": "先改一下", "decision": value,
            ])
            let message = try JSONDecoder().decode(CoreMessage.self, from: data)
            guard case .reviewSpeechDecision(let received, let text, .answer) = message else {
                return XCTFail("Missing reply")
            }
            XCTAssertEqual(received, id)
            XCTAssertEqual(text, "先改一下")
            XCTAssertEqual(try jsonObject(JSONEncoder().encode(message))["decision"] as? String, "answer")
        }
    }

    @MainActor
    func testReviewSpeechIsolatedFromDictationAndScopedToItsOwner()
        async throws
    {
        let fixture = try Fixture()
        let stream = TestStream()
        let core = try CoreEngine(
            config: fixture.config, detection: { _ in [] },
            streamFactory: { stream })
        let client = UUID()
        let other = UUID()
        let live = UUID()
        let idle = UUID()
        let replies = MessageBuffer()
        let others = MessageBuffer()
        core.connect(id: client, send: replies.append)
        core.connect(id: other, send: others.append)
        func send(_ value: [String: Any], from owner: UUID) throws {
            core.message(id: owner, data: try JSONSerialization.data(withJSONObject: value))
        }
        func texts(_ id: UUID, in buffer: MessageBuffer) throws -> [String] {
            try buffer.objects().filter {
                $0["type"] as? String == "review.speech.result" && $0["id"] as? String == id.uuidString
            }
            .compactMap { $0["text"] as? String }
        }
        func decisions(_ id: UUID, in buffer: MessageBuffer) throws -> [String] {
            try buffer.objects().filter {
                $0["type"] as? String == "review.speech.decision"
                    && $0["id"] as? String == id.uuidString
            }
            .map { "\($0["text"] as? String ?? ""): \($0["decision"] as? String ?? "")" }
        }
        // The model reads the card and what was heard; no words are matched in the core.
        func start(_ id: UUID, capturing: Bool = false) throws {
            let card: [String: Any] = [
                "kind": "confirmation", "text": "发送邮件", "options": [], "freeAnswer": false,
            ]
            let start: [String: Any] = [
                "type": "review.speech.start", "id": id.uuidString, "capturing": capturing,
                "card": card,
            ]
            try send(start, from: client)
        }
        var judged: [String] = []
        var closed = 0
        core.openReplyJudge = {
            SpokenReplyJudge(
                judge: { seen, heard in
                    XCTAssertEqual(seen, ReviewSpeechCard(kind: .confirmation, text: "发送邮件"))
                    judged.append(heard)
                    return heard.hasPrefix("确认") ? .confirm : .cancel
                }, close: { closed += 1 })
        }
        var files = 0
        core.makeReviewTranscriber = {
            { data in
                files += 1
                XCTAssertEqual(data, Data(repeating: 1, count: 3200))
                return [SpeechToken(text: "取消发送。", isFinal: true, startMS: 0, endMS: 90)]
            }
        }
        core.send(id: client, command: .dictationStart(id: nil))
        try await until { stream.started }
        core.audio(id: client, data: Data(count: 32_000))
        // A dedicated reply can never share dictation, even for a client that asks for it.
        let command = SpeechToken(text: "确认发送。", isFinal: true, startMS: 1200, endMS: 1600)
        let end = SpeechToken(text: "<end>", isFinal: true)
        try start(live, capturing: true)
        try start(UUID())
        XCTAssertNil(core.speechReview)
        stream.onTokens([command, end])
        XCTAssertEqual(try texts(live, in: replies), [])
        XCTAssertEqual(try decisions(live, in: replies), [])
        XCTAssertEqual(try texts(live, in: others), [])
        XCTAssertTrue(judged.isEmpty)
        XCTAssertEqual(files, 0)
        core.send(id: client, command: .captureStop)
        try await until { stream.closed }

        let pcm = Data(repeating: 1, count: 3200).base64EncodedString()
        try start(live, capturing: true)
        XCTAssertNil(core.speechReview)
        let approval = UUID()
        let idleTranscriber = core.makeReviewTranscriber
        core.makeReviewTranscriber = { { _ in [command] } }
        try start(approval)
        try send(["type": "review.speech.clip", "id": approval.uuidString, "pcm": pcm], from: client)
        try await until { (try? decisions(approval, in: replies)) == ["确认发送。: confirm"] }
        core.send(id: client, command: .reviewSpeechStop(id: approval))
        XCTAssertEqual(closed, 1)
        core.makeReviewTranscriber = idleTranscriber
        try start(idle)
        try send(["type": "review.speech.clip", "id": idle.uuidString, "pcm": pcm], from: other)
        try send(["type": "review.speech.clip", "id": live.uuidString, "pcm": pcm], from: client)
        try send(["type": "review.speech.clip", "id": idle.uuidString, "pcm": pcm], from: client)
        try await until { (try? texts(idle, in: replies).count) == 1 }
        XCTAssertEqual(try texts(idle, in: replies), ["取消发送。"])
        try await until { (try? decisions(idle, in: replies)) == ["取消发送。: cancel"] }
        XCTAssertEqual(judged, ["确认发送。", "取消发送。"])
        XCTAssertEqual(files, 1)
        for (error, retryable) in [
            (URLError(.timedOut) as any Error, true),
            (CoreFailure(CoreProblem("cloud.signed_out", text: "")) as any Error, false),
        ] {
            let key = UUID()
            core.makeReviewTranscriber = { { _ in throw error } }
            try start(key)
            try send(["type": "review.speech.clip", "id": key.uuidString, "pcm": pcm], from: client)
            try await until { (try? replies.objects().contains { $0["id"] as? String == key.uuidString }) == true }
            let event = try XCTUnwrap(replies.objects().first { $0["id"] as? String == key.uuidString })
            XCTAssertEqual(event["retryable"] as? Bool ?? false, retryable)
            XCTAssertNil(event["text"])
        }
        // Model errors never grant approval, even when the words sound affirmative.
        let failing = UUID()
        core.makeReviewTranscriber = { { _ in [command] } }
        core.openReplyJudge = {
            SpokenReplyJudge(judge: { _, _ in throw CoreFailure("Model failed") }, close: {})
        }
        try start(failing)
        try send(
            ["type": "review.speech.clip", "id": failing.uuidString, "pcm": pcm], from: client)
        try await until { (try? decisions(failing, in: replies)) == ["确认发送。: answer"] }
        let unjudged = UUID()
        core.openReplyJudge = { throw CoreFailure("No model") }
        try start(unjudged)
        try send(["type": "review.speech.clip", "id": unjudged.uuidString, "pcm": pcm], from: client)
        try await until { (try? decisions(unjudged, in: replies)) == ["确认发送。: answer"] }

        core.openReplyJudge = { SpokenReplyJudge(judge: { _, _ in .confirm }, close: {}) }
        var pending: CheckedContinuation<[SpeechToken], Never>?
        core.makeReviewTranscriber = { { _ in await withCheckedContinuation { pending = $0 } } }
        try start(idle)
        try send(["type": "review.speech.clip", "id": idle.uuidString, "pcm": pcm], from: client)
        try await until { pending != nil }
        core.disconnect(id: client)
        pending?.resume(returning: [command])
        await core.shutdown()
        XCTAssertEqual(try texts(idle, in: replies).count, 1)
        XCTAssertEqual(try decisions(idle, in: replies).count, 1)
        XCTAssertEqual(try texts(idle, in: others), [])
    }

    /// A local model hears an idle reply while it is spoken: the card gets its words as they come,
    /// and the words it heard are the reply, with no second transcription. Audio out of order falls
    /// back to transcribing the whole clip. A new capture closes the card's audio session.
    @MainActor
    func testReviewSpeechSendsAReplysWordsAsTheyCome() async throws {
        let fixture = try Fixture()
        let stream = TestStream()
        let core = try CoreEngine(
            config: fixture.config, detection: { _ in [] },
            streamFactory: { stream })
        let client = UUID()
        let replies = MessageBuffer()
        core.connect(id: client, send: replies.append)
        func send(_ value: [String: Any]) throws {
            core.message(id: client, data: try JSONSerialization.data(withJSONObject: value))
        }
        func start(_ id: UUID, capturing: Bool = false) throws {
            try send([
                "type": "review.speech.start", "id": id.uuidString, "capturing": capturing,
                "card": [
                    "kind": "confirmation", "text": "发送邮件", "options": [], "freeAnswer": false,
                ],
            ])
        }
        func audio(_ id: UUID, _ pcm: Data, offset: Int) throws {
            try send([
                "type": "review.speech.audio", "id": id.uuidString,
                "pcm": pcm.base64EncodedString(), "offset": offset,
            ])
        }
        func partials(_ id: UUID) throws -> [String] {
            try replies.objects().filter {
                $0["type"] as? String == "review.speech.partial"
                    && $0["id"] as? String == id.uuidString
            }
            .map { "\($0["text"] as? String ?? "")|\($0["tentative"] as? String ?? "")" }
        }
        func texts(_ id: UUID) throws -> [String] {
            try replies.objects().filter {
                $0["type"] as? String == "review.speech.result"
                    && $0["id"] as? String == id.uuidString
            }
            .compactMap { $0["text"] as? String }
        }
        core.openReplyJudge = { SpokenReplyJudge(judge: { _, _ in .confirm }, close: {}) }
        var files = 0
        core.makeReviewTranscriber = {
            { _ in
                files += 1
                return [SpeechToken(text: "整段", isFinal: true, startMS: 0, endMS: 90)]
            }
        }
        var pushed: [Int] = []
        var opened = 0
        var cancelled = 0
        var pushFails = false
        struct Broken: Error {}
        core.makeReplyTranscription = {
            {
                opened += 1
                return ReplyTranscription(
                    push: { pcm in
                        if pushFails { throw Broken() }
                        pushed.append(pcm.count)
                        return pushed.count == 1
                            ? [SpeechToken(text: "确认", isFinal: false, startMS: 0)]
                            : [
                                SpeechToken(text: "确认发送", isFinal: true, startMS: 0, endMS: 300),
                                SpeechToken(text: "吧", isFinal: false, startMS: 300),
                            ]
                    },
                    finish: { [SpeechToken(text: "吧", isFinal: true, startMS: 300, endMS: 400)] },
                    cancel: { cancelled += 1 })
            }
        }
        let frame = Data(repeating: 1, count: 3200)
        let spoken = UUID()
        try start(spoken)
        try audio(spoken, frame + frame, offset: 0)
        try audio(spoken, frame, offset: 6400)
        try await until { (try? partials(spoken).count) == 2 }
        XCTAssertEqual(try partials(spoken), ["|确认", "确认发送|吧"])
        try send([
            "type": "review.speech.clip", "id": spoken.uuidString,
            "pcm": (frame + frame + frame).base64EncodedString(),
        ])
        try await until { (try? texts(spoken)) == ["确认发送吧"] }
        XCTAssertEqual(pushed, [6400, 3200])
        XCTAssertEqual(files, 0, "The words heard as they came are the reply")

        // A gap in the audio ends the live words; the whole clip is transcribed instead.
        let gapped = UUID()
        try start(gapped)
        try audio(gapped, frame, offset: 0)
        try audio(gapped, frame, offset: 6400)
        try send([
            "type": "review.speech.clip", "id": gapped.uuidString,
            "pcm": (frame + frame).base64EncodedString(),
        ])
        try await until { (try? texts(gapped)) == ["整段"] }
        XCTAssertEqual(files, 1)
        try await until { cancelled == 1 }
        XCTAssertEqual(opened, 2)

        // A failed push still closes the model's session once the utterance ends.
        pushFails = true
        let failed = UUID()
        try start(failed)
        try audio(failed, frame, offset: 0)
        try send([
            "type": "review.speech.clip", "id": failed.uuidString,
            "pcm": frame.base64EncodedString(),
        ])
        try await until { cancelled == 2 }
        XCTAssertEqual(opened, 3)

        // A new request owns its audio. The old review receives no words from it.
        let interrupted = UUID()
        try start(interrupted)
        XCTAssertNotNil(core.speechReview)
        core.send(id: client, command: .openHootTaskStart(id: nil))
        try await until { stream.started }
        XCTAssertNil(core.speechReview)
        let live = UUID()
        try start(live, capturing: true)
        XCTAssertNil(core.speechReview)
        stream.emit("新建任务")
        XCTAssertEqual(try partials(live), [])
        XCTAssertEqual(try texts(interrupted), [])
        XCTAssertEqual(try texts(live), [])
        core.send(id: client, command: .captureStop)
        try await until { stream.closed }
        await core.shutdown()
    }

    /// One batch can close a sentence and start the next: the closed one still goes out final, so
    /// the island reads back the whole request.
    @MainActor
    func testATranscriptBatchThatClosesASentenceSendsItBeforeTheNext() async throws {
        let fixture = try Fixture()
        let stream = TestStream()
        let core = try CoreEngine(
            config: fixture.config, detection: { _ in [] }, streamFactory: { stream })
        let client = UUID()
        let output = MessageBuffer()
        core.connect(id: client, send: output.append)
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        func transcripts() throws -> [String] {
            try output.objects().filter { $0["type"] as? String == "transcript" }.compactMap {
                guard let value = $0["transcript"] as? [String: Any] else { return nil }
                return "\(value["text"] as? String ?? "")|\(value["final"] as? Bool == true)"
            }
        }
        stream.emitTokens([["text": "帮我看一下", "is_final": false]])
        stream.emitTokens([
            ["text": "帮我看一下。", "is_final": true], ["text": "这个", "is_final": false],
        ])
        try await until { (try? transcripts().count) == 3 }
        XCTAssertEqual(try transcripts(), ["帮我看一下|false", "帮我看一下。|true", "这个|false"])
        stream.emitTokens([["text": "这个消息怎么回？", "is_final": true]])
        try await until { (try? transcripts().count) == 4 }
        XCTAssertEqual(try transcripts().last, "这个消息怎么回？|true", "sent once, as the latest")
        await core.shutdown()
    }

    @MainActor
    func testCaptureLifecycleIsLoggedWithStopReasonCountersAndHeartbeat() async throws {
        let fixture = try Fixture()
        let stream = TestStream()
        let log = RecordingLog()
        let heartbeats = CaptureHeartbeats(home: fixture.home, runID: RequestTrace.runID)
        let core = try CoreEngine(
            config: fixture.config, detection: { _ in [] }, streamFactory: { stream },
            telemetry: CoreTelemetry(log: log, heartbeats: heartbeats))
        XCTAssertEqual(log.named("core.started").count, 1)
        let client = UUID()
        core.connect(id: client) { _ in }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        let captureID = try XCTUnwrap(log.named("capture.started").first?.context.captureID)
        let beat = heartbeats.directory.appendingPathComponent("\(captureID).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: beat.path), "Heartbeat starts with the capture")

        core.audio(id: client, data: Data(count: 32_000))
        var roomTone = Data(count: 3_200)
        roomTone[0] = 1
        core.audio(id: client, data: roomTone)
        core.send(id: client, command: .captureStop)
        try await until { !log.named("capture.stopped").isEmpty }
        let stopped = try XCTUnwrap(log.named("capture.stopped").first)
        XCTAssertEqual(stopped.context.captureID, captureID)
        XCTAssertEqual(stopped.level, .info)
        XCTAssertEqual(stopped.attributes["reason"], "user")
        XCTAssertEqual(stopped.attributes["audio_ms"], .int(1100))
        XCTAssertEqual(stopped.attributes["silent_audio_ms"], .int(1000))
        for key in ["billed_ms", "reconnect_count", "gap_count", "lost_ms", "backfill_pending"] {
            XCTAssertNil(stopped.attributes[key], key)
        }
        XCTAssertEqual(stopped.attributes["estimated"], false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: beat.path))

        // A provider failure ends the next capture with its own reason and an error level.
        let failing = TestStream()
        let next = try CoreEngine(
            config: fixture.config, detection: { _ in [] }, streamFactory: { failing },
            telemetry: CoreTelemetry(log: log, heartbeats: nil))
        next.connect(id: client) { _ in }
        next.send(id: client, command: .openHootTaskStart())
        try await until { failing.started }
        let problem = CoreProblem("speech.local_failed", text: "本地转录失败")
        failing.onFailure(CaptureProblem(active: problem, allowsPartialResult: false))
        try await until { log.named("capture.stopped").count == 2 }
        XCTAssertEqual(log.named("capture.stopped")[1].attributes["reason"], "failure")
        XCTAssertEqual(log.named("capture.stopped")[1].level, .error)
        XCTAssertEqual(log.named("capture.stopped")[1].attributes["silent_audio_ms"], .int(0))
        XCTAssertEqual(next.state.error, problem.legacyText)
        XCTAssertEqual(next.state.problems.first, problem)

        await core.shutdown()
        await next.shutdown()
        XCTAssertEqual(log.named("core.stopped").count, 2)
    }

    @MainActor
    func testCaptureStartedWhileThePreviousOneFinishesKeepsItsOwnLogRecords() async throws {
        let fixture = try Fixture()
        let first = TestStream()
        first.holdStop = true
        let second = TestStream()
        var created = 0
        let log = RecordingLog()
        let heartbeats = CaptureHeartbeats(home: fixture.home, runID: RequestTrace.runID)
        let core = try CoreEngine(
            config: fixture.config, detection: { _ in [] },
            streamFactory: {
                created += 1
                return created == 1 ? first : second
            },
            telemetry: CoreTelemetry(log: log, heartbeats: heartbeats))
        let client = UUID()
        core.connect(id: client) { _ in }
        core.send(id: client, command: .openHootTaskStart())
        try await until { first.started }
        core.audio(id: client, data: Data(count: 32_000))
        core.send(id: client, command: .captureStop)
        core.send(id: client, command: .openHootTaskStart())
        try await until { second.started }
        try await until { first.stopped }
        core.audio(id: client, data: Data(count: 64_000))

        let ids = log.named("capture.started").compactMap(\.context.captureID)
        XCTAssertEqual(ids.count, 2)
        XCTAssertNotEqual(ids.first, ids.last)
        XCTAssertTrue(log.named("capture.stopped").isEmpty, "The first stop waits for its stream")
        for id in ids {
            XCTAssertTrue(
                FileManager.default.fileExists(
                    atPath: heartbeats.directory.appendingPathComponent("\(id).json").path))
        }

        first.resumeStop()
        try await until { log.named("capture.stopped").count == 1 }
        let previous = try XCTUnwrap(log.named("capture.stopped").first)
        XCTAssertEqual(previous.context.captureID, ids.first)
        XCTAssertEqual(previous.attributes["reason"], "user")
        XCTAssertEqual(previous.attributes["audio_ms"], .int(1000), "Later audio is not counted")

        // Quitting during the next capture records it once, with only its own counters.
        await core.shutdown()
        let stops = log.named("capture.stopped")
        XCTAssertEqual(stops.count, 2)
        XCTAssertEqual(stops[1].context.captureID, ids.last)
        XCTAssertEqual(stops[1].attributes["reason"], "quit")
        XCTAssertEqual(stops[1].attributes["audio_ms"], .int(2000))
        let left = try? FileManager.default.contentsOfDirectory(atPath: heartbeats.directory.path)
        XCTAssertEqual(left ?? [], [], "Both heartbeats are removed once their stops are logged")
    }

    /// A recovered instruction an older core held for a click comes back cancelled (#219): the App
    /// gets a status it can read, the saved proposal keeps its revision, and nothing runs it.
    @MainActor
    func testAHeldHistoricalInstructionFromAnOlderCoreIsArchivedCancelledAndNeverRun()
        async throws
    {
        let fixture = try Fixture()
        let repository = LocalTaskRepository(
            home: fixture.home, store: SQLiteStore(home: fixture.home))
        var held = TaskRecord(
            id: "held", seq: 1, key: "recovery:old-batch:old-note", origin: "user", kind: "note",
            title: "Old note", dispatchText: "Writing", instruction: "Write the old note",
            quote: "Write the old note", repo: nil)
        held.status = TaskRecord.legacyAwaitingApproval
        held.recoveryTranscript = "Preserved offline discussion from the original capture."
        try repository.save(held)
        var executions = 0
        let core = try CoreEngine(
            config: fixture.config, detection: { _ in [] },
            execution: { _, _, _ in
                executions += 1
                return ("done", "Saved")
            }, streamFactory: { TestStream() })
        XCTAssertTrue(core.ledger.tasks.isEmpty)
        XCTAssertEqual(core.ledger.history, [held])
        let output = MessageBuffer()
        core.connect(id: UUID()) { output.append($0) }
        func archived() -> [String: Any]? {
            (try? output.objects().first { $0["type"] as? String == "task.archived" })?["task"]
                as? [String: Any]
        }
        try await until { archived() != nil }
        XCTAssertEqual(archived()?["id"] as? String, "held")
        XCTAssertEqual(archived()?["status"] as? String, "cancelled")
        XCTAssertEqual(try repository.find(id: "held", revision: 1)?.status, "awaitingApproval")
        let latest = try XCTUnwrap(repository.loadTasks().first)
        XCTAssertEqual(latest, held)
        XCTAssertNil(try repository.find(id: held.id, revision: 2))
        XCTAssertEqual(executions, 0)
        await core.shutdown()
    }

    @MainActor
    func testTraceProvidesMeasuredDispatchAndExecutorStagesWithModuleDiagnostics() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "sentence"])
        let stream = TestStream()
        let core = try CoreEngine(
            config: fixture.config,
            detection: { _ in
                [
                    [
                        "action": "create", "id": NSNull(), "key": "timing", "origin": "user",
                        "kind": "note",
                        "title": "记录决定", "dispatchText": "正在记录", "instruction": "请记录决定",
                        "quote": "请记录决定。",
                        "repo": NSNull(),
                    ]
                ]
            }, execution: { _, _, _ in ("done", "SUMMARY: 已记录") }, streamFactory: { stream }, followUpTasks: 10)
        let client = UUID()
        core.connect(id: client) { _ in }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        core.audio(id: client, data: Data(repeating: 0, count: 64_000))
        stream.emitTokens([["text": "请记录决定。", "is_final": true]])
        core.send(id: client, command: .captureStop)
        try await until { core.ledger.tasks.first?.status == "done" }
        let (_, data, _) = await core.request(method: "GET", path: "/api/trace", body: Data())
        let trace = try jsonObject(data)
        let metrics = try XCTUnwrap(trace["metrics"] as? [String: Any])
        XCTAssertEqual(metrics["dispatchSamples"] as? Int, 1)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(metrics["dispatchMedianMs"] as? Double), 0)
        let execution = try XCTUnwrap((trace["executions"] as? [[String: Any]])?.first)
        XCTAssertEqual(execution["state"] as? String, "done")
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(execution["startedAt"] as? Double),
            try XCTUnwrap(execution["queuedAt"] as? Double))
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(execution["finishedAt"] as? Double),
            try XCTUnwrap(execution["startedAt"] as? Double))
        XCTAssertEqual(
            (trace["captureDiagnostics"] as? [String: Any])?["audioSeconds"] as? Double, 2)
        for field in ["runtime", "spend", "detectionDiagnostics"] {
            XCTAssertNotNil(trace[field])
        }
        await core.shutdown()
    }

    @MainActor
    func testTaskSourcesUseTheSameSentenceNumbersAsTheLiveAndStoppedTrace() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "sentence"])
        let stream = TestStream()
        let output = MessageBuffer()
        var created = false
        func update(_ action: String, _ key: String, _ quote: String) -> [String: Any] {
            [
                "action": action, "id": NSNull(), "key": key, "origin": "user", "kind": "note",
                "title": key, "dispatchText": key, "instruction": quote, "quote": quote,
                "repo": NSNull(),
            ]
        }
        let core = try CoreEngine(
            config: fixture.config,
            detection: { messages in
                let text = messages.joined()
                if !created, text.contains("再查一下留存") {
                    created = true
                    return [
                        update("create", "decision", "请记录决定"),
                        update("create", "retention", "留存按渠道拆一下"),
                    ]
                }
                return []
            },
            execution: { _, _, _ in ("done", "SUMMARY: 好") }, streamFactory: { stream })
        let client = UUID()
        core.connect(id: client) { output.append($0) }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        stream.emitTokens([["text": "先说背景。", "is_final": true]])
        stream.emitTokens([["text": "请记录决定，再查一下留存。", "is_final": true]])
        stream.emitTokens([["text": "留存按渠道拆一下。", "is_final": true]])
        let live = try XCTUnwrap(
            JSONSerialization.jsonObject(with: core.traceSnapshot()) as? [String: Any])
        XCTAssertEqual(
            (live["sentences"] as? [[String: Any]])?.compactMap { $0["n"] as? Int }, [1, 2, 3])
        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        try await until {
            (try? output.objects().last { $0["type"] as? String == "state" }?["state"]
                as? [String: Any])?["capture"] as? String == "off"
        }
        try await until { core.ledger.history.count == 2 }
        let record = try jsonObject(core.traceSnapshot())
        let sentences = try XCTUnwrap(record["sentences"] as? [[String: Any]])
        XCTAssertEqual(
            sentences.compactMap { $0["text"] as? String },
            ["先说背景。", "请记录决定，再查一下留存。", "留存按渠道拆一下。"])
        XCTAssertEqual(sentences.map { $0["n"] as? Int }, [1, 2, 3])
        func sources(_ key: String) throws -> [[String: Any]] {
            let id = try XCTUnwrap(core.ledger.history.first { $0.key == key }?.id)
            let task =
                try output.objects().last {
                    ["task", "task.archived"].contains($0["type"] as? String)
                        && ($0["task"] as? [String: Any])?["id"] as? String == id
                }?["task"] as? [String: Any]
            return try XCTUnwrap(task?["sources"] as? [[String: Any]])
        }
        let meetingID = try XCTUnwrap(record["captureID"] as? String)
        let decision = try sources("decision")
        XCTAssertEqual(decision.map { $0["meetingID"] as? String }, [meetingID])
        XCTAssertEqual(decision.map { $0["quote"] as? String }, ["请记录决定"])
        XCTAssertEqual(decision.map { $0["sentences"] as? [Int] }, [[2]])
        let retention = try sources("retention")
        XCTAssertEqual(retention.map { $0["quote"] as? String }, ["留存按渠道拆一下"])
        XCTAssertEqual(retention.map { $0["sentences"] as? [Int] }, [[3]])
        XCTAssertTrue(retention.allSatisfy { $0["at"] is Double })
        XCTAssertEqual(retention.map { $0["revision"] as? Int }, [1])
        let retentionID = try XCTUnwrap(core.ledger.history.first { $0.key == "retention" }?.id)
        let (status, body, _) = await core.request(
            method: "GET", path: "/api/tasks/\(retentionID)/revisions/1", body: Data())
        XCTAssertEqual(status, 200)
        let first = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(first["revision"] as? Int, 1)
        XCTAssertEqual(first["status"] as? String, "done")
        XCTAssertEqual(first["summary"] as? String, "好")
        for (path, expected) in [
            ("/api/tasks/\(retentionID)/revisions/9", 404), ("/api/tasks/missing/revisions/1", 404),
            ("/api/tasks/\(retentionID)/revisions/0", 400),
            ("/api/tasks/\(retentionID)/revisions/01", 400),
            ("/api/tasks/../revisions/1", 400), ("/api/tasks/\(retentionID)/revisions", 400),
        ] {
            let (code, _, _) = await core.request(method: "GET", path: path, body: Data())
            XCTAssertEqual(code, expected, path)
        }
        await core.shutdown()
    }

    @MainActor
    func testStoppedCaptureArchivesTasksForTheTasksPageAcrossReconnectAndRestart() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "sentence"])
        let stream = TestStream()
        let detection: @MainActor ([String]) async throws -> [[String: Any]] = { _ in
            [
                [
                    "action": "create", "id": NSNull(), "key": "keep", "origin": "user",
                    "kind": "note",
                    "title": "记录决定", "dispatchText": "正在记录", "instruction": "请记录决定",
                    "quote": "请记录决定。", "repo": NSNull(),
                ]
            ]
        }
        let core = try CoreEngine(
            config: fixture.config, detection: detection,
            execution: { _, _, _ in ("done", "SUMMARY: 已记录") }, streamFactory: { stream })
        let buffer = MessageBuffer()
        let client = UUID()
        core.connect(id: client) { buffer.append($0) }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        stream.emitTokens([["text": "请记录决定。", "is_final": true]])
        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        try await until { core.ledger.history.first?.status == "done" }
        let id = try XCTUnwrap(core.ledger.history.first?.id)
        XCTAssertTrue(core.ledger.tasks.isEmpty)
        let types = try buffer.objects().compactMap { $0["type"] as? String }
        let archived = try XCTUnwrap(types.firstIndex(of: "task.archived"))
        XCTAssertLessThan(archived, try XCTUnwrap(types.firstIndex(of: "tasks.cleared")))
        XCTAssertEqual(core.ledger.history.map(\.id), [id])

        func archivedOnConnect(_ core: CoreEngine) throws -> [[String: Any]] {
            let buffer = MessageBuffer()
            core.connect(id: UUID()) { buffer.append($0) }
            return try buffer.objects().filter { $0["type"] as? String == "task.archived" }
                .compactMap { $0["task"] as? [String: Any] }
        }
        XCTAssertEqual(try archivedOnConnect(core).compactMap { $0["id"] as? String }, [id])
        await core.shutdown()

        let restarted = try CoreEngine(
            config: fixture.config, detection: detection,
            execution: { _, _, _ in ("done", "unused") }, streamFactory: { stream })
        XCTAssertTrue(restarted.ledger.tasks.isEmpty)
        let restored = try archivedOnConnect(restarted)
        XCTAssertEqual(restored.compactMap { $0["id"] as? String }, [id])
        XCTAssertEqual(restored.first?["status"] as? String, "done")
        XCTAssertEqual(restored.first?["summary"] as? String, "已记录")
        await restarted.shutdown()
    }

    @MainActor
    func testQuitFinishesTranscriptOnceAndNeverCreatesARecordEvenDuringStop() async throws {
        for phase in ["starting", "on", "stopping", "empty"] {
            let fixture = try Fixture(environment: ["OPENHOOT_TRACE_REQUESTS": "1"])
            let stream = TestStream()
            stream.autoReady = phase != "starting"
            stream.holdStop = phase == "stopping"
            let core = try CoreEngine(
                config: fixture.config, detection: { _ in [] },
                execution: { _, _, _ in ("done", "unused") },
                streamFactory: { stream })
            let buffer = MessageBuffer()
            let client = UUID()
            core.connect(id: client) { buffer.append($0) }
            core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "dictation"]))
            try await until { stream.started }
            if phase != "empty" {
                stream.emitTokens([
                    ["text": "已确认。", "is_final": true, "speaker": "1"],
                    ["text": "未带标点的确认词", "is_final": true, "speaker": "1"],
                    ["text": "不应保存的临时词", "is_final": false, "speaker": "1"],
                ])
            }
            if phase == "stopping" {
                core.message(id: client, data: try jsonData(["type": "capture.stop"]))
                try await until { stream.stopped }
            }
            await core.shutdown()
            await core.shutdown()
            XCTAssertTrue(stream.closed, phase)
            let session = try XCTUnwrap(core.active)
            XCTAssertTrue(session.transcriptEnded)
            XCTAssertEqual(session.transcript.sentences.map(\.text), phase == "empty" ? [] : ["已确认。", "未带标点的确认词"])
            XCTAssertFalse(try buffer.objects().contains { $0["type"] as? String == "meeting" }, phase)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("context").path))
            let journal = fixture.home.appendingPathComponent("runs/requests/\(RequestTrace.runID)/events.jsonl")
            let events = try String(contentsOf: journal, encoding: .utf8).split(separator: "\n")
                .map { try jsonObject(Data($0.utf8)) }.filter { $0["event"] as? String == "capture-transcript" }
            XCTAssertEqual(events.count, 1, phase)
            XCTAssertNil((events.first?["payload"] as? [String: Any])?["sentences"], phase)
        }
    }
    @MainActor
    func testStartDuringStopBeginsAtOnceWhilePreviousCaptureFinishes() async throws {
        let fixture = try Fixture()
        let first = TestStream()
        first.holdStop = true
        first.finalTokens = [["text": "最后一句。", "is_final": true, "speaker": "1"]]
        first.stopFailure = CaptureProblem(active: .fixture("转写收尾超时，最后一句可能不完整"))
        let next = TestStream()
        var created = 0
        let output = MessageBuffer()
        let core = try CoreEngine(
            config: fixture.config, detection: { _ in [] },
            streamFactory: {
                created += 1
                return created == 1 ? first : next
            })
        let client = UUID()
        core.connect(id: client) { output.append($0) }
        func states() throws -> [[String: Any]] {
            try output.objects().compactMap {
                $0["type"] as? String == "state" ? $0["state"] as? [String: Any] : nil
            }
        }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { first.started }
        let previous = try XCTUnwrap(core.active)
        first.emitTokens([["text": "第一段。", "is_final": true, "speaker": "1"]])
        // Stop and start arrive back to back; the start must not wait for the stop to finish.
        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { next.started }
        try await until { first.stopped }
        XCTAssertEqual(try states().last?["capture"] as? String, "on")
        core.audio(id: client, data: Data(count: 320))
        XCTAssertEqual(next.bytes, 320)
        next.emitTokens([["text": "第二段。", "is_final": true, "speaker": "1"]])

        first.resumeStop()
        try await until { previous.transcriptEnded }
        XCTAssertEqual(previous.transcript.sentences.map(\.text), ["第一段。", "最后一句。"])
        XCTAssertEqual(try states().last?["capture"] as? String, "on")
        XCTAssertFalse(try states().contains { $0["capture"] as? String == "off" })
        XCTAssertEqual(
            try states().last?["error"] as? String, "上一段采集：转写收尾超时，最后一句可能不完整")
        let transcripts = try output.objects().filter { $0["type"] as? String == "transcript" }
        XCTAssertEqual(
            (transcripts.last?["transcript"] as? [String: Any])?["text"] as? String, "第二段。")
        let (_, trace, _) = await core.request(method: "GET", path: "/api/trace", body: Data())
        XCTAssertEqual(
            (try jsonObject(trace)["sentences"] as? [[String: Any]])?.compactMap {
                $0["text"] as? String
            }, ["第二段。"])

        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        try await until { (try? states().last?["capture"] as? String) == "off" }
        XCTAssertEqual(core.active?.transcript.sentences.map(\.text), ["第二段。"])
        await core.shutdown()
    }

    private func update(
        action: String = "create", id: String? = nil, key: String = "meeting-note",
        request: String = "Record the decision", quote: String = "Please record this decision"
    ) throws -> TaskUpdate {
        try TaskUpdate([
            "action": action, "id": id as Any? ?? NSNull(), "key": key, "origin": "user",
            "kind": "note",
            "title": "Record decision",
            "dispatchText": "Recording the decision", "instruction": request, "quote": quote,
            "repo": NSNull(),
        ])
    }

    func testConfigurationDoesNotReplaceEnvironmentAndRejectsUnsupportedSyntax() throws {
        let env = try Configuration.parseEnvironment(
            "# comment\nexport OPENAI_API_KEY='fixture # value'\nOPENHOOT_STRATEGY=poll:4321 # explanation\n"
        )
        XCTAssertEqual(env["OPENAI_API_KEY"], "fixture # value")
        XCTAssertEqual(env["OPENHOOT_STRATEGY"], "poll:4321")
        XCTAssertThrowsError(try Configuration.parseEnvironment("KEY='unterminated"))
        XCTAssertThrowsError(try Configuration.parseEnvironment("invalid-key=value"))
    }

    @MainActor
    func testConfigurationReadsUserFileAndDoesNotSilentlyChangeStrategy() throws {
        let fixture = try Fixture()
        try "OPENHOOT_PORT=47599\nOPENHOOT_STRATEGY=poll:4321\n".write(
            to: fixture.home.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        let configuration = try Configuration(environment: [
            "OPENHOOT_HOME": fixture.home.path, "OPENHOOT_PORT": "47598",
        ])
        XCTAssertEqual(configuration.port, 47598)
        XCTAssertEqual(configuration.strategy, "poll:4321")
        XCTAssertThrowsError(
            try Configuration(environment: [
                "OPENHOOT_HOME": fixture.home.path, "OPENHOOT_STRATEGY": "silence:900",
            ]))
        XCTAssertThrowsError(
            try Configuration(environment: [
                "OPENHOOT_HOME": fixture.home.path, "OPENHOOT_EXECUTOR_TIMEOUT_MS": "nan",
            ]))
    }

    @MainActor
    func testTaskTimeoutsAreOptionalAndMustFitTaskReports() throws {
        let fixture = try Fixture()
        let base = ["OPENHOOT_HOME": fixture.home.path]
        let unlimited = try Configuration(environment: base)
        XCTAssertNil(unlimited.executorTimeout)
        XCTAssertNil(unlimited.metricTimeout)
        for key in ["OPENHOOT_EXECUTOR_TIMEOUT_MS", "OPENHOOT_METRIC_TIMEOUT_MS"] {
            for value in ["1e20", "9223372036854775808", "0", "-1", "inf"] {
                XCTAssertThrowsError(try Configuration(environment: base.merging([key: value]) { _, new in new }))
            }
        }
        let limits = try Configuration(environment: [
            "OPENHOOT_HOME": fixture.home.path, "OPENHOOT_EXECUTOR_TIMEOUT_MS": String(Int.max),
            "OPENHOOT_METRIC_TIMEOUT_MS": "1250.5",
        ])
        XCTAssertEqual(limits.executorTimeout?.milliseconds, Int.max)
        XCTAssertEqual(limits.metricTimeout?.milliseconds, 1251)
        XCTAssertEqual(limits.metricTimeout?.seconds, 1.2505)
    }

    @MainActor
    func testDefaultStrategyInDiagnosticsIsEndpoint() throws {
        let fixture = try Fixture()
        let configuration = try Configuration(environment: ["OPENHOOT_HOME": fixture.home.path])
        XCTAssertEqual(configuration.strategy, "endpoint")
    }

    @MainActor
    func testLegacyBundledFileIsNeverReadOrUsedForAuthorization() throws {
        let fixture = try Fixture()
        try "OPENHOOT_STRATEGY=poll:4321\nOPENROUTER_API_KEY=old-key\n".write(
            to: fixture.home.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try "INVALID BUNDLE CONTENT".write(
            to: fixture.home.appendingPathComponent("bundled.env"), atomically: true,
            encoding: .utf8)
        let configuration = try Configuration(environment: ["OPENHOOT_HOME": fixture.home.path])
        XCTAssertEqual(configuration.strategy, "poll:4321")
        XCTAssertEqual(configuration.port, 47601)
        let detector = TaskDetector(config: configuration)
        XCTAssertEqual(detector.configuredRoute, "unavailable")
        XCTAssertFalse(detector.configured)
    }

    func testAssemblerReplacesProvisionalWordsAndKeepsDecimals() {
        var assembler = TranscriptAssembler()
        assembler.accept([
            ["text": "Version 3.", "is_final": true, "speaker": "1"],
            ["text": "5", "is_final": true, "speaker": "1"],
            ["text": " is slow", "is_final": false, "speaker": "1"],
        ])
        XCTAssertEqual(assembler.sentences.count, 0)
        assembler.accept([["text": " is ready.", "is_final": false, "speaker": "1"]])
        XCTAssertEqual(assembler.tail.map(\.text).joined(), "Version 3.5 is ready.")
        assembler.accept([
            ["text": " is ready.", "is_final": true, "speaker": "1"],
            ["text": "<end>", "is_final": true],
        ])
        XCTAssertEqual(assembler.sentences, [Speech(speaker: "S1", text: "Version 3.5 is ready.")])
        XCTAssertEqual(assembler.tail, [])
    }

    func testAssemblerKeepsFinalPrefixSpeakerAndClosingQuoteVisible() {
        var assembler = TranscriptAssembler()
        assembler.accept([
            ["text": "帮我查一下", "is_final": true, "speaker": "1"],
            ["text": "上周月活。", "is_final": false, "speaker": "1"],
        ])
        XCTAssertEqual(assembler.latest?.text, "帮我查一下上周月活。")
        XCTAssertEqual(assembler.tail.count, 1)
        assembler.accept([["text": "上周月活。”", "is_final": true]])
        XCTAssertEqual(assembler.latest?.text, "帮我查一下上周月活。”")
        XCTAssertEqual(assembler.sentences.last?.speaker, "S1")
        XCTAssertTrue(assembler.tail.isEmpty)
    }

    func testAssemblerPlacesAQuoteWhereItWasLastSaid() {
        var assembler = TranscriptAssembler()
        assembler.accept([
            ["text": "Hey Catch, 查一下天气。", "is_final": true, "speaker": "1"],
            ["text": "好的。", "is_final": true, "speaker": "2"],
        ])
        XCTAssertEqual(assembler.spoken("hey catch 查一下天气"), 0..<13)
        assembler.accept([["text": "Hey Catch，查一下天气", "is_final": false, "speaker": "1"]])
        XCTAssertEqual(assembler.spoken("Hey Catch, 查一下天气。"), 15..<28)
        assembler.accept([["text": "Hey Catch，查一下天气。", "is_final": true, "speaker": "1"]])
        XCTAssertEqual(assembler.spoken("Hey Catch, 查一下天气。"), 15..<28)
        XCTAssertNil(assembler.spoken("明天的天气"))
    }

    @MainActor
    func testLedgerKeepsOneTaskForTheSameSpokenRequestAfterAMinute() throws {
        let ledger = TaskLedger()
        let weather = { (key: String) in
            try self.update(key: key, quote: "Hey Catch, 你帮我查一下今天武汉的天气。")
        }
        guard
            case .start(let id) = try ledger.apply(
                weather("wuhan-weather"), at: 1000, spoken: 10..<30
            )
            .first
        else { return XCTFail("Task was not started") }
        XCTAssertTrue(ledger.finish(id, revision: 1, status: "done", text: "SUMMARY: 小雨"))
        // Read again over a minute later under another key, quoting the words that started the task.
        XCTAssertEqual(
            try ledger.apply(weather("wuhan-weather-repeat"), at: 66_000, spoken: 10..<30), [])
        XCTAssertEqual(ledger.tasks.count, 1)
        // The same words said again later in the meeting are a new request.
        let again = try ledger.apply(weather("wuhan-weather-again"), at: 70_000, spoken: 40..<60)
        XCTAssertEqual(again.count, 1)
        XCTAssertNotEqual(again, [.start(id)])
        // A new capture's transcript is new: a span from the previous one names other words.
        ledger.transcriptRestarted()
        XCTAssertEqual(
            try ledger.apply(weather("wuhan-weather-next"), at: 200_000, spoken: 40..<60).count, 1)
        XCTAssertEqual(ledger.tasks.count, 3)
    }

    @MainActor
    func testLedgerDeduplicatesQuotesAndRejectsStaleResults() throws {
        let ledger = TaskLedger()
        let start = try ledger.apply(update(), at: 1000)
        guard case .start(let id) = start.first else { return XCTFail("Task was not started") }
        XCTAssertEqual(try ledger.apply(update(key: "different-key"), at: 1500), [])
        let effects = try ledger.apply(
            update(
                action: "amend", id: id, request: "Include the owner",
                quote: "Also include who owns the decision"), at: 2000)
        XCTAssertEqual(effects, [.restart(id)])
        XCTAssertFalse(ledger.finish(id, revision: 1, status: "done", text: "SUMMARY: stale"))
        XCTAssertEqual(ledger.cancel(id), [.cancel(id)])
        XCTAssertFalse(
            ledger.finish(id, revision: 2, status: "done", text: "SUMMARY: cancelled result"))
        XCTAssertEqual(try ledger.apply(update(action: "resume", id: id)), [])
        XCTAssertEqual(ledger.task(id)?.status, "cancelled")
    }

    @MainActor
    func testBlockedTaskCanResumeWithoutReplacingItsID() throws {
        let ledger = TaskLedger()
        _ = try ledger.apply(update())
        let id = try XCTUnwrap(ledger.tasks.first?.id)
        XCTAssertTrue(
            ledger.finish(
                id, revision: 1, status: "done",
                text: "BLOCKED: Need an owner\n\nNo owner was spoken."))
        XCTAssertEqual(try ledger.apply(update(action: "resume", id: id)), [.restart(id)])
        XCTAssertEqual(ledger.tasks.count, 1)
        XCTAssertEqual(ledger.task(id)?.revision, 2)
        XCTAssertNil(ledger.task(id)?.blocker)
    }

    @MainActor
    func testEmptySuccessfulAgentResultIsFailure() {
        let result = TaskLedger.result(status: "done", text: "  \n ")
        XCTAssertEqual(result.status, "failed")
        XCTAssertFalse(result.summary.isEmpty)
    }

    @MainActor
    func testEveryDetectorKindParsesAndHasExecutorRules() throws {
        let policy = try canonicalPolicyJSON()
        let spoken = try XCTUnwrap(policy["openHootTask"] as? [String: Any])
        let schema = try XCTUnwrap(spoken["schema"] as? [String: Any])
        let updates = try XCTUnwrap(
            (schema["properties"] as? [String: Any])?["updates"] as? [String: Any])
        let fields = try XCTUnwrap(
            (updates["items"] as? [String: Any])?["properties"] as? [String: Any])
        let kinds = try XCTUnwrap((fields["kind"] as? [String: Any])?["enum"] as? [String])
        XCTAssertTrue(kinds.contains("action"))
        let kindRules = try XCTUnwrap(policy["kindRules"] as? [String: String])
        for kind in kinds {
            let update = try TaskUpdate([
                "action": "create", "id": NSNull(), "key": "fixture-\(kind)", "origin": "user",
                "kind": kind,
                "title": "Fixture", "dispatchText": "Running fixture",
                "instruction": "Fixture request",
                "quote": "Fixture request", "repo": NSNull(),
                "answer": "Fixture answer", "text": "Fixture input",
            ])
            XCTAssertEqual(update.kind, kind)
            if !["metric", "answer", TaskUpdate.inputKind].contains(kind) {
                XCTAssertFalse(kindRules[kind, default: ""].isEmpty, kind)
            }
        }
    }

    @MainActor
    func testTwoTasksFromOneSpokenRequestReachExecution() async throws {
        let fixture = try Fixture()
        let stream = TestStream()
        let quote = "Record the decision and check the forecast."
        var executed = Set<String>()
        let core = try CoreEngine(
            config: fixture.config,
            detection: { _ in
                [("minutes", "note", "Record the decision"), ("forecast", "research", "Check the forecast")].map {
                    [
                        "action": "create", "id": NSNull(), "key": $0.0, "origin": "user",
                        "kind": $0.1, "title": $0.2, "dispatchText": $0.2, "instruction": $0.2,
                        "quote": quote, "repo": NSNull(),
                    ]
                }
            },
            execution: { task, _, _ in
                executed.insert(task.key)
                return ("done", "SUMMARY: Completed")
            }, streamFactory: { stream }, followUpTasks: 10)
        let client = UUID()
        core.connect(id: client) { _ in }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        stream.emitTokens([["text": quote, "is_final": true, "speaker": "1"], ["text": "<end>", "is_final": true]])
        try await until { executed.count == 2 }
        XCTAssertEqual(executed, ["minutes", "forecast"])
        XCTAssertEqual(core.ledger.tasks.count, 2)
        await core.shutdown()
    }

    @MainActor
    func testTranscriptionDetectionExecutionWireFlowWithoutPaidServices() async throws {
        let fixture = try Fixture()
        let stream = TestStream()
        let output = MessageBuffer()
        var requests: [String] = []
        var executions = 0
        let core = try CoreEngine(
            config: fixture.config,
            detection: { messages in
                requests = messages
                return [
                    [
                        "action": "create", "id": NSNull(), "key": "test-note", "origin": "user",
                        "kind": "note", "title": "Record decision",
                        "dispatchText": "Recording decision",
                        "instruction": "Record the spoken decision",
                        "quote": "Please record this decision.",
                        "repo": NSNull(),
                    ]
                ]
            },
            execution: { task, _, progress in
                executions += 1
                XCTAssertEqual(task.instruction, "Record the spoken decision")
                progress("Writing note")
                return ("done", "SUMMARY: Decision recorded\n\nThe spoken decision.")
            }, streamFactory: { stream }, followUpTasks: 10)
        let client = UUID()
        core.connect(id: client) { output.append($0) }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        let audioCursor = try XCTUnwrap(jsonObject(core.traceSnapshot())["updateCursor"] as? String)
        core.audio(id: client, data: Data([0, 0, 1, 0]))
        core.audio(id: UUID(), data: Data([2, 0]))
        XCTAssertEqual(stream.bytes, 4)
        let audioSnapshot = try jsonObject(core.traceSnapshot())
        XCTAssertEqual(
            audioSnapshot["updateCursor"] as? String, audioCursor,
            "Pure audio must not force repeated encoding of the whole transcript")
        XCTAssertEqual(
            (audioSnapshot["captureDiagnostics"] as? [String: Any])?["audioBytes"] as? Int, 4)
        stream.emitTokens([
            ["text": "Please record this decision.", "is_final": true, "speaker": "1"],
            ["text": "<end>", "is_final": true],
        ])
        try await until { core.ledger.tasks.first?.resultMode == .text }
        XCTAssertNotEqual(
            try jsonObject(core.traceSnapshot())["updateCursor"] as? String, audioCursor,
            "New transcript and task evidence must still wake live diagnostics")
        XCTAssertEqual(executions, 1)
        XCTAssertEqual(core.ledger.tasks.first?.spoken, [0..<24])
        XCTAssertTrue(requests.joined().contains("Please record this decision."))
        let messages = try output.objects()
        XCTAssertTrue(messages.contains { $0["type"] as? String == "transcript" })
        XCTAssertTrue(
            messages.contains {
                $0["type"] as? String == "task"
                    && ($0["task"] as? [String: Any])?["status"] as? String == "done"
            })
        XCTAssertEqual(messages.filter { $0["cue"] as? String == "dispatch" }.count, 1)
        XCTAssertEqual(messages.filter { $0["cue"] as? String == "done" }.count, 1)
        let (_, trace, _) = await core.request(method: "GET", path: "/api/trace", body: Data())
        XCTAssertEqual(try jsonObject(trace)["scheduledTasks"] as? Int, 0)
        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        try await until { stream.closed }
        await core.shutdown()
    }

    @MainActor
    func testAttachedHomeCanStopButCannotFeedAnExistingCapture() async throws {
        let fixture = try Fixture()
        let stream = TestStream()
        stream.holdStop = true
        defer { stream.resumeStop() }
        let next = TestStream()
        let core = try CoreEngine(config: fixture.config, streamFactory: { stream.started ? next : stream })
        let owner = UUID()
        core.connect(id: owner) { _ in }
        core.send(id: owner, command: .openHootTaskStart(id: "existing"))
        try await until { stream.started }

        let attached = UUID()
        let output = MessageBuffer()
        core.connect(id: attached, send: output.append)
        func observedStates() throws -> [String] {
            var states: [String] = []
            for message in try output.objects() where message["type"] as? String == "state" {
                if let phase = (message["state"] as? [String: Any])?["capture"] as? String, phase != states.last {
                    states.append(phase)
                }
            }
            return states
        }
        let snapshot = try XCTUnwrap(output.objects().first { $0["type"] as? String == "snapshot" })
        XCTAssertEqual((snapshot["state"] as? [String: Any])?["capture"] as? String, "on")
        core.audio(id: attached, data: Data(count: 640))
        XCTAssertEqual(stream.bytes, 0)
        core.audio(id: owner, data: Data(count: 320))
        XCTAssertEqual(stream.bytes, 320)
        core.send(id: attached, command: .captureStop)
        try await until { stream.stopped }

        // The owner can start again while the first stream drains. Home never sees an intervening off.
        core.send(id: owner, command: .openHootTaskStart(id: "next"))
        try await until { next.started }
        XCTAssertFalse(stream.closed)
        XCTAssertEqual(try observedStates(), ["stopping", "starting", "on"])
        stream.resumeStop()
        try await until { core.finishing.isEmpty }
        XCTAssertTrue(stream.closed)
        XCTAssertEqual(try observedStates().last, "on")
        XCTAssertFalse(try observedStates().contains("off"))
        core.audio(id: owner, data: Data(count: 640))
        XCTAssertEqual(next.bytes, 640)
        core.send(id: attached, command: .captureStop)
        try await until { (try? observedStates().last) == "off" }
        XCTAssertTrue(next.stopped)
        await core.shutdown()
    }

    @MainActor
    func testCaptureBuffersAudioDuringStartupAndIgnoresFailuresFromAnOlderStream() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "poll:60000"])
        let first = TestStream()
        let next = TestStream()
        first.autoReady = false
        var created = 0
        let output = MessageBuffer()
        var heard: [String] = []
        let core = try CoreEngine(
            config: fixture.config,
            detection: { messages in
                for message in messages {
                    let value = try jsonObject(Data(message.utf8))
                    heard += (value["speech"] as? [[String: Any]] ?? []).compactMap {
                        $0["text"] as? String
                    }
                }
                return []
            }, execution: { _, _, _ in ("failed", "unused") },
            streamFactory: {
                created += 1
                return created == 1 ? first : next
            })
        let client = UUID()
        core.connect(id: client) { output.append($0) }
        func state() throws -> [String: Any] {
            try output.objects().last { $0["type"] as? String == "state" }?["state"]
                as? [String: Any]
                ?? [:]
        }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { first.started }
        XCTAssertEqual(try state()["capture"] as? String, "starting")
        XCTAssertEqual(try state()["network"] as? String, "good")
        XCTAssertEqual(try state()["lagMs"] as? Double, 0)
        core.audio(id: client, data: Data(count: 320))
        XCTAssertEqual(first.bytes, 320)
        first.onReady()
        XCTAssertEqual(try state()["capture"] as? String, "on")
        XCTAssertTrue(try state()["error"] is NSNull)
        first.emitTokens([
            ["text": "请记录", "is_final": true, "speaker": "1"],
            ["text": "草稿", "is_final": false, "speaker": "1"],
        ])
        core.audio(id: client, data: Data(count: 640))
        XCTAssertEqual(first.bytes, 960)
        XCTAssertEqual(try state()["capture"] as? String, "on")
        first.emitTokens([["text": "决定。", "is_final": true, "speaker": "1"]])
        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        try await until { (try? state()["capture"] as? String) == "off" }
        XCTAssertEqual(heard, ["请记录决定。"])
        XCTAssertTrue(try state()["error"] is NSNull)
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { next.started }
        first.onFailure(CaptureProblem(active: .fixture("stale")))
        XCTAssertEqual(try state()["capture"] as? String, "on")
        XCTAssertTrue(try state()["error"] is NSNull)
        await core.shutdown()
    }

    @MainActor
    func testStopDisplaysTheProviderFailureInsteadOfInventingATimeout() async throws {
        let fixture = try Fixture()
        let stream = TestStream()
        stream.stopFailure = CaptureProblem(active: CoreProblem("speech.local_failed", text: "本地转录未能完成"))
        stream.finalTokens = [["text": "这句已经听清。", "is_final": true]]
        let output = MessageBuffer()
        var finalDetections = 0
        let core = try CoreEngine(
            config: fixture.config,
            detection: { _ in
                finalDetections += 1
                return []
            },
            execution: { _, _, _ in ("failed", "unused") },
            streamFactory: { stream })
        let client = UUID()
        core.connect(id: client) { output.append($0) }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        func state() throws -> [String: Any] {
            try output.objects().last { $0["type"] as? String == "state" }?["state"]
                as? [String: Any]
                ?? [:]
        }
        try await until { (try? state()["capture"] as? String) == "off" }
        XCTAssertEqual(try state()["error"] as? String, stream.stopFailure?.active.legacyText)
        XCTAssertEqual(core.state.problems.first?.code, "speech.local_failed")
        XCTAssertEqual(finalDetections, 1)
        XCTAssertTrue(core.ledger.tasks.isEmpty, "A failed drain cannot dispatch the unplaced text as a new task")
        await core.shutdown()
    }

    @MainActor
    func testDictationUsesConfirmedWordsOnlyWhenTheStopFailureAllowsIt() async throws {
        for allowsPartial in [true, false] {
            let fixture = try Fixture()
            let stream = TestStream()
            stream.stopFailure = CaptureProblem(
                active: .fixture("finalization failed"), allowsPartialResult: allowsPartial)
            let output = MessageBuffer()
            var polished: [String] = []
            let core = try CoreEngine(
                config: fixture.config, detection: { _ in [] }, streamFactory: { stream },
                polishing: {
                    polished.append($0)
                    return nil
                })
            let client = UUID()
            core.connect(id: client, send: output.append)
            core.send(id: client, command: .dictationStart(id: "review"))
            try await until { stream.started }
            stream.emitTokens([["text": "已经听清。", "is_final": true]])
            core.send(id: client, command: .captureStop)
            func final() throws -> [String: Any]? {
                try output.objects().compactMap { $0["dictation"] as? [String: Any] }.last {
                    $0["ended"] as? Bool == true
                }
            }
            try await until { (try? final()) != nil }
            let result = try XCTUnwrap(final())
            XCTAssertEqual(result["failed"] as? Bool ?? false, !allowsPartial)
            XCTAssertEqual(result["incomplete"] as? Bool ?? false, allowsPartial)
            XCTAssertEqual(polished, allowsPartial ? ["已经听清。"] : [])
            if allowsPartial { XCTAssertEqual(result["text"] as? String, "已经听清。") }
            await core.shutdown()
        }
    }

    @MainActor
    func testDisconnectedPendingStartDoesNotOpenTranscription() async throws {
        let fixture = try Fixture()
        let stream = TestStream()
        let core = try CoreEngine(
            config: fixture.config, detection: { _ in [] },
            execution: { _, _, _ in ("failed", "unused") },
            streamFactory: { stream })
        let client = UUID()
        core.connect(id: client) { _ in }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        core.disconnect(id: client)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(stream.started)
        await core.shutdown()
    }

    @MainActor
    func testFinalDrainFailuresAreCuedThenArchivedIncludingAdmissionFailure() async throws {
        for admissionFailure in [false, true] {
            let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "poll:60000"])
            let stream = TestStream()
            stream.finalTokens = [["text": "修一下代码。", "is_final": true]]
            let output = MessageBuffer()
            let repository = FailingArchiveRepository(
                LocalTaskRepository(home: fixture.home, store: SQLiteStore(home: fixture.home)))
            repository.failAdmission = admissionFailure
            var executions = 0
            let core = try CoreEngine(
                config: fixture.config,
                detection: { _ in
                    [
                        [
                            "action": "create", "id": NSNull(), "key": "final-code",
                            "origin": "user",
                            "kind": "code", "title": "修改代码", "dispatchText": "正在修改",
                            "instruction": "修一下代码", "quote": "修一下代码。", "repo": NSNull(),
                        ]
                    ]
                },
                execution: { _, _, _ in
                    executions += 1
                    return ("done", "BLOCKED: 没有听出要改哪个仓库")
                }, streamFactory: { stream },
                taskRepository: repository)
            let client = UUID()
            core.connect(id: client) { output.append($0) }
            core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
            try await until { stream.started }
            core.message(id: client, data: try jsonData(["type": "capture.stop"]))
            try await until {
                (try? output.objects().contains { $0["type"] as? String == "tasks.cleared" })
                    == true
            }
            let events = try output.objects()
            let failed = try XCTUnwrap(
                events.firstIndex {
                    ($0["task"] as? [String: Any])?["status"] as? String == "failed"
                })
            let cue = try XCTUnwrap(events.firstIndex { $0["cue"] as? String == "failed" })
            let clear = try XCTUnwrap(
                events.firstIndex { $0["type"] as? String == "tasks.cleared" })
            XCTAssertLessThan(failed, cue)
            XCTAssertLessThan(cue, clear)
            XCTAssertEqual(executions, admissionFailure ? 0 : 1)
            XCTAssertTrue(core.ledger.tasks.isEmpty)
            let saved = try XCTUnwrap(repository.loadTasks().first)
            XCTAssertEqual(saved.status, "failed")
            XCTAssertEqual(saved.archived, true)
            XCTAssertEqual(events[clear]["ids"] as? [String], [saved.id])
            await core.shutdown()
        }
    }

    @MainActor
    func testStoppingBeforeFirstProgressStillDetectsTheFinalizedRequest() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "poll:60000"])
        let stream = TestStream()
        stream.autoReady = false
        stream.finalTokens = [
            ["text": "Please record this decision.", "is_final": true, "speaker": "1"]
        ]
        var requests = 0
        var executions = 0
        let core = try CoreEngine(
            config: fixture.config,
            detection: { messages in
                requests += 1
                XCTAssertTrue(messages.joined().contains("Please record this decision."))
                return [
                    [
                        "action": "create", "id": NSNull(), "key": "final-request",
                        "origin": "user",
                        "kind": "note", "title": "Record decision",
                        "dispatchText": "Recording decision",
                        "instruction": "Record the spoken decision",
                        "quote": "Please record this decision.",
                        "repo": NSNull(),
                    ]
                ]
            },
            execution: { task, _, _ in
                executions += 1
                XCTAssertEqual(task.key, "final-request")
                return ("done", "Decision recorded")
            }, streamFactory: { stream })
        let client = UUID()
        core.connect(id: client) { _ in }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        try await until { requests == 1 && executions == 1 }
        XCTAssertEqual(executions, 1)
        await core.shutdown()
    }

    @MainActor
    func testDetectorFailureStaysVisibleUntilDetectorRecovers() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "sentence"])
        let stream = TestStream()
        let output = MessageBuffer()
        let core = try CoreEngine(config: fixture.config, streamFactory: { stream })
        let client = UUID()
        core.connect(id: client) { output.append($0) }
        func visibleError() -> String? {
            (try? output.objects().last { $0["type"] as? String == "state" }?["state"]
                as? [String: Any])?[
                    "error"] as? String
        }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        core.detector.onRecovery(CoreProblem("detect.failed", text: "任务识别失败：offline detector failure；try again"))
        try await until { visibleError() == "任务识别失败：offline detector failure，try again" }
        core.detector.onRecovery(nil)
        try await until { visibleError() == nil }
        XCTAssertNil(visibleError())
        await core.shutdown()
    }

    @MainActor
    func testTaskRevisionInvalidatesPendingDetectionWithoutLateOverwrite() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "sentence"])
        let stream = TestStream()
        var replies: [CheckedContinuation<[[String: Any]], Never>] = []
        let core = try CoreEngine(
            config: fixture.config,
            detection: { _ in
                await withCheckedContinuation { replies.append($0) }
            }, execution: { _, _, _ in ("done", "unused") }, streamFactory: { stream })
        _ = try core.ledger.apply(update())
        let id = try XCTUnwrap(core.ledger.tasks.first?.id)
        let client = UUID()
        core.connect(id: client) { _ in }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        stream.emitTokens([["text": "Inspect the task。", "is_final": true]])
        core.send(id: client, command: .captureStop)
        try await until { replies.count == 1 }
        _ = try core.ledger.apply(
            update(action: "amend", id: id, request: "Use revised context", quote: "Use Friday"))
        try await until { replies.count == 2 }
        try XCTUnwrap(replies.isEmpty ? nil : replies.removeFirst()).resume(returning: [
            [
                "action": "amend", "id": id, "key": "meeting-note", "origin": "user",
                "kind": "note",
                "title": "stale", "dispatchText": "stale", "instruction": "stale context",
                "quote": "stale", "repo": NSNull(),
            ]
        ])
        try XCTUnwrap(replies.isEmpty ? nil : replies.removeFirst()).resume(returning: [])
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(core.ledger.task(id)?.instruction, "Use revised context")
        XCTAssertEqual(core.ledger.task(id)?.revision, 2)
        await core.shutdown()
    }

    @MainActor
    func testTaskCancellationDuringFinalDrainRestartsBatchWithinOriginalDeadline() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "poll:60000"])
        let stream = TestStream()
        let output = MessageBuffer()
        var first: CheckedContinuation<String, Never>?
        var calls = 0
        var heard = Set<Int>()
        let core = try CoreEngine(
            config: fixture.config,
            detection: { messages in
                calls += 1
                if calls == 1 {
                    let key = await withCheckedContinuation { first = $0 }
                    return [
                        [
                            "action": "create", "id": NSNull(), "key": key, "origin": "user",
                            "kind": "note",
                            "title": key, "dispatchText": key, "instruction": key, "quote": key,
                            "repo": NSNull(),
                        ]
                    ]
                }
                for message in messages {
                    for sentence in try jsonObject(Data(message.utf8))["speech"] as? [[String: Any]]
                        ?? []
                    {
                        if let n = sentence["n"] as? Int { heard.insert(n) }
                    }
                }
                return []
            }, execution: { _, _, _ in ("failed", "unused") }, streamFactory: { stream })
        _ = try core.ledger.apply(update())
        let id = try XCTUnwrap(core.ledger.tasks.first?.id)
        let client = UUID()
        core.connect(id: client) { output.append($0) }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        stream.emitTokens((1...50).map { ["text": "Fixture sentence \($0)。", "is_final": true] })
        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        try await until { first != nil }
        core.message(id: client, data: try jsonData(["type": "task.cancel", "id": id]))
        try await until { heard.count == 50 }
        XCTAssertEqual(calls, 4, "Cancelled batch is replaced, then both remaining batches drain")
        first?.resume(returning: "stale")
        first = nil
        try await until {
            (try? output.objects().last { $0["type"] as? String == "state" }?["state"]
                as? [String: Any])?[
                    "capture"] as? String == "off"
        }
        XCTAssertFalse(core.ledger.tasks.contains { $0.key == "stale" })
        let (_, trace, _) = await core.request(method: "GET", path: "/api/trace", body: Data())
        XCTAssertEqual((try jsonObject(trace)["sentences"] as? [[String: Any]])?.count, 50)
        await core.shutdown()
    }

    @MainActor
    func testStopDrainsMoreThanTwoDetectorBatches() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "poll:60000"])
        let stream = TestStream()
        var heard = Set<Int>()
        let core = try CoreEngine(
            config: fixture.config,
            detection: { messages in
                for message in messages {
                    let value = try jsonObject(Data(message.utf8))
                    for sentence in value["speech"] as? [[String: Any]] ?? [] {
                        if let n = sentence["n"] as? Int { heard.insert(n) }
                    }
                }
                return []
            }, execution: { _, _, _ in ("failed", "unused") }, streamFactory: { stream })
        let client = UUID()
        core.connect(id: client) { _ in }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        stream.emitTokens((1...50).map { ["text": "Fixture sentence \($0)。", "is_final": true] })
        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        try await until { heard.count == 50 }
        await core.shutdown()
    }

    @MainActor
    func testRejectedUpdateDoesNotLoseValidUpdatesOrBlockLaterSpeech() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "poll:60000"])
        let stream = TestStream()
        let output = MessageBuffer()
        var heard = Set<Int>()
        var requests = 0
        var executions = 0
        let core = try CoreEngine(
            config: fixture.config,
            detection: { messages in
                requests += 1
                for message in messages {
                    let value = try jsonObject(Data(message.utf8))
                    for sentence in value["speech"] as? [[String: Any]] ?? [] {
                        if let n = sentence["n"] as? Int { heard.insert(n) }
                    }
                }
                let valid: [String: Any] = [
                    "action": "create", "id": NSNull(), "key": "fixture-\(requests)",
                    "origin": "user",
                    "kind": "note", "title": "Record decision",
                    "dispatchText": "Recording decision",
                    "instruction": "Record decision", "quote": "", "repo": NSNull(),
                ]
                var rejected = valid
                rejected["action"] = "resume"
                rejected["id"] = "tunknown"
                return [rejected, valid]
            },
            execution: { _, _, _ in
                executions += 1
                return ("done", "SUMMARY: Fixture finished")
            }, streamFactory: { stream })
        let client = UUID()
        core.connect(id: client) { output.append($0) }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        stream.emitTokens((1...50).map { ["text": "Fixture sentence \($0)。", "is_final": true] })
        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        try await until { heard.count == 50 && executions >= 3 }
        let errors = try output.objects().compactMap {
            ($0["state"] as? [String: Any])?["error"] as? String
        }
        XCTAssertTrue(errors.contains { $0.contains("已跳过 1 条") })
        await core.shutdown()
    }

    @MainActor
    func testSpokenTaskAcknowledgesBeforeDetectionAndAssociatesEveryDispatch() async throws {
        for scenario in ["addressed", "passive", "unmatched"] {
            let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "sentence"])
            let stream = TestStream()
            let output = MessageBuffer()
            var requests = 0
            var executions = 0
            let core = try CoreEngine(
                config: fixture.config,
                detection: { _ in
                    requests += 1
                    return [
                        [
                            "action": "create", "id": NSNull(), "key": "wake-note",
                            "origin": scenario == "passive" ? "catch" : "user",
                            "kind": "note", "title": "Record decision",
                            "dispatchText": "Recording decision", "instruction": "Record decision",
                            "quote": scenario == "unmatched"
                                ? "A different request" : "Please record this decision.",
                            "repo": NSNull(),
                        ]
                    ]
                },
                execution: { _, _, _ in
                    executions += 1
                    return ("done", "Recorded")
                }, streamFactory: { stream })
            let client = UUID()
            core.connect(id: client) { output.append($0) }
            core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
            try await until { stream.started }
            stream.emitTokens([["text": "Hey Catch", "is_final": false, "speaker": "1"]])
            let early = try output.objects()
            let wake = try XCTUnwrap(early.first { $0["type"] as? String == "wake" })
            XCTAssertEqual(requests, 0)
            XCTAssertEqual(executions, 0)
            XCTAssertTrue(core.ledger.tasks.isEmpty)
            stream.emitTokens([
                [
                    "text": "Hey Catch, Please record this decision.", "is_final": true,
                    "speaker": "1",
                ],
                ["text": "<end>", "is_final": true],
            ])
            try await until { executions == 1 }
            let events = try output.objects()
            XCTAssertEqual(events.filter { $0["type"] as? String == "wake" }.count, 1)
            let dispatch = try XCTUnwrap(events.first { $0["cue"] as? String == "dispatch" })
            XCTAssertEqual(dispatch["wakeID"] as? String, wake["id"] as? String)
            await core.shutdown()
        }
    }

    @MainActor
    func testAnAnswerIsAFinishedTaskWithoutDispatchOrAgent() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "sentence"])
        let stream = TestStream()
        let output = MessageBuffer()
        var executions = 0
        let core = try CoreEngine(
            config: fixture.config,
            detection: { messages in
                guard messages.joined().contains("做些什么") else { return [] }
                return [
                    [
                        "action": "create", "id": NSNull(), "key": "catch-capabilities",
                        "origin": "user", "kind": "answer", "title": "Catch 能做什么",
                        "dispatchText": "Catch 能做什么", "repo": NSNull(),
                        "instruction": "介绍 Catch 能做什么", "quote": "嘿 Catch，你可以帮我做些什么？",
                        "answer": "我可以帮你查资料、看代码、记待办。",
                    ]
                ]
            },
            execution: { _, _, _ in
                executions += 1
                return ("done", "Unused")
            },
            streamFactory: { stream }, followUpTasks: 10)
        let client = UUID()
        core.connect(id: client) { output.append($0) }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { stream.started }
        stream.emitTokens([
            ["text": "嘿 Catch，你可以帮我做些什么？", "is_final": true, "speaker": "1"],
            ["text": "<end>", "is_final": true],
        ])
        try await until { core.ledger.tasks.contains { $0.kind == "answer" } }
        try await Task.sleep(for: .milliseconds(100))
        let task = try XCTUnwrap(core.ledger.tasks.first { $0.kind == "answer" })
        XCTAssertEqual(task.status, "done")
        XCTAssertEqual(task.summary, "我可以帮你查资料、看代码、记待办。")
        XCTAssertEqual(executions, 0)
        let events = try output.objects()
        XCTAssertNil(events.first { $0["cue"] as? String == "dispatch" })
        let done = try XCTUnwrap(events.first { $0["cue"] as? String == "done" })
        XCTAssertEqual(done["taskId"] as? String, task.id)
        // The answer responds to the wake, which then ends.
        XCTAssertNotNil(done["wakeID"] as? String)
        let state = try XCTUnwrap(
            events.last { $0["type"] as? String == "state" }?["state"] as? [String: Any])
        XCTAssertNil(state["wakeID"])
        await core.shutdown()
    }

    @MainActor
    func testStartupKeepsEarlierTasksInHistoryWithoutSavingAnotherRevision() async throws {
        let fixture = try Fixture()
        var leftover = TaskRecord(
            id: "tleft", seq: 1, key: "old-weather", origin: "user", kind: "research",
            title: "查询天气", dispatchText: "正在查询天气", instruction: "查询明天上海天气",
            quote: "帮我查一下天气", repo: nil)
        leftover.status = "done"
        leftover.finishedAt = 1
        leftover.summary = "晴"
        leftover.contexts = [
            TaskTranscriptContext(
                meetingID: "earlier", sentences: [], provisional: [], quote: "帮我查一下天气")
        ]
        // Even an interrupted execution is history, independent of its old archive marker.
        var interrupted = TaskRecord(
            id: "tcut", seq: 2, key: "old-report", origin: "user", kind: "research",
            title: "整理周报", dispatchText: "正在整理周报", instruction: "整理本周周报",
            quote: "帮我整理一下周报", repo: nil)
        interrupted.contexts = leftover.contexts
        let repository = LeftoverTaskRepository(saved: [leftover, interrupted])
        let core = try CoreEngine(config: fixture.config, taskRepository: repository)
        XCTAssertTrue(core.ledger.tasks.isEmpty)
        XCTAssertEqual(core.ledger.history, [leftover, interrupted])
        await core.shutdown()
        XCTAssertEqual(repository.saved, [leftover, interrupted])
    }

    @MainActor
    func testDetectionCarriesTimesAndEarlierRunningTasksForFollowUps() async throws {
        let fixture = try Fixture(environment: ["OPENHOOT_STRATEGY": "sentence"])
        let first = TestStream()
        let second = TestStream()
        var created = 0
        var held: CheckedContinuation<Void, Never>?
        var executionKeys: [String] = []
        var lastRequest: [String] = []
        let core = try CoreEngine(
            config: fixture.config,
            detection: { messages in
                lastRequest = messages
                guard messages.joined().contains("请记录第一场的决定") else { return [] }
                return [
                    [
                        "action": "create", "id": NSNull(), "key": "first-request",
                        "origin": "user", "kind": "note", "title": "记录决定",
                        "dispatchText": "正在记录", "instruction": "记录第一场的决定",
                        "quote": "请记录第一场的决定。", "repo": NSNull(),
                    ]
                ]
            },
            execution: { task, _, _ in
                // Only the first request has to stay open for the follow-up. A separate
                // legacy fallback must not replace its continuation during the drain.
                executionKeys.append(task.key)
                if executionKeys.count == 1 { await withCheckedContinuation { held = $0 } }
                return ("done", "SUMMARY: 已记录\n\n已记录。")
            },
            streamFactory: {
                created += 1
                return created == 1 ? first : second
            })
        let client = UUID()
        core.connect(id: client) { _ in }
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { first.started }
        first.emitTokens([["text": "请记录第一场的决定。", "is_final": true, "speaker": "1"]])
        core.message(id: client, data: try jsonData(["type": "capture.stop"]))
        try await until { held != nil && core.ledger.tasks.first?.status == "running" && first.closed }
        // The earlier request's task is still running when the next capture starts.
        core.message(id: client, data: try jsonData(["type": "capture.start", "kind": "task"]))
        try await until { second.started }
        second.emitTokens([["text": "我们继续开会。", "is_final": true, "speaker": "1"]])
        core.send(id: client, command: .captureStop)
        try await until { lastRequest.joined().contains("我们继续开会") }
        XCTAssertTrue(lastRequest.joined().contains("first-request"))
        let newest = try XCTUnwrap(lastRequest.last)
        XCTAssertTrue(newest.contains("\"now\":\""), newest)
        XCTAssertTrue(
            lastRequest.contains { $0.contains("我们继续开会") && $0.contains("\"at\":\"") })
        XCTAssertEqual(core.ledger.tasks.first(where: { $0.key == "first-request" })?.status, "running")
        held?.resume()
        held = nil
        await core.shutdown()
        XCTAssertEqual(executionKeys.first, "first-request")
        XCTAssertEqual(executionKeys.filter { $0 == "first-request" }.count, 1)
    }
}

@MainActor
private final class LeftoverTaskRepository: TaskRepository {
    var saved: [TaskRecord]
    init(saved: [TaskRecord]) { self.saved = saved }
    func save(_ task: TaskRecord) throws {
        saved.removeAll { $0.id == task.id && $0.revision == task.revision }
        saved.append(task)
    }
    func loadTasks() throws -> [TaskRecord] { saved }
    func find(id: String, revision: Int) throws -> TaskRecord? {
        saved.last { $0.id == id && $0.revision == revision }
    }
    func saveResult(_ text: String, task: TaskRecord) throws {}
}
