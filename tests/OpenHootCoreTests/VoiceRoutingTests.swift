import Foundation
import OpenHootContracts
import OpenHootIntelligence
import OpenHootPorts
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootDomain

@MainActor
private final class VoiceRunner: TaskExecuting {
    var turn: String? = "live"
    var started: [TaskRecord] = []
    var changed: [String] = []
    var words: [String] = []
    var cancelled: [String] = []
    var receipt = TaskSteerOutcome.accepted
    func steeringID(for task: TaskRecord) -> String? { task.status == "running" ? turn : nil }
    func steer(_ task: TaskRecord, steeringID: String, text: String, image: Data?) async -> TaskSteerOutcome {
        XCTAssertEqual(steeringID, turn)
        XCTAssertNil(image)
        changed.append(task.id)
        words.append(text)
        return receipt
    }
    func run(_ task: TaskRecord, transcript: String, mayDefer: Bool, progress: @escaping (TaskProgress) -> Void)
        async -> ExecutionResult
    {
        started.append(task)
        return .init(status: .done, text: "SUMMARY: completed\nCompleted")
    }
    func cancel(_ id: String) { cancelled.append(id) }
    func shutdown() async {}
}

@MainActor
final class VoiceRoutingTests: XCTestCase {
    @MainActor
    private final class Request {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let stream = TestStream()
        let runner = VoiceRunner()
        let client = UUID()
        let events = CoreEventLog()
        var core: CoreEngine!
        var frames: [[String]] = []
        var reply: [[String: Any]] = []

        init() throws {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            core = try CoreEngine(
                config: Configuration(environment: ["OPENHOOT_HOME": home.path]),
                detection: { [unowned self] frames in
                    self.frames.append(frames)
                    return self.reply
                }, executor: runner, streamFactory: { [stream] in stream })
            core.connect(id: client, send: events.append)
        }

        func add(_ key: String = "weather") throws -> String {
            _ = try core.ledger.apply(
                TaskUpdate(
                    action: "create", id: nil, key: key, origin: "user", kind: "research", title: key,
                    dispatchText: "Checking \(key)", instruction: "Check \(key)", quote: "Check \(key)", repo: nil))
            return try XCTUnwrap(core.ledger.tasks.first { $0.key == key }?.id)
        }

        func listen() async throws {
            core.send(id: client, command: .openHootTaskStart())
            try await until { self.stream.started }
        }

        func submit(_ words: String) async throws {
            stream.emit(words)
            core.send(id: client, command: .captureStop)
            try await until { self.stream.stopped && self.core.capture == "off" }
        }

        func close() async throws {
            await core.shutdown()
            try FileManager.default.removeItem(at: home)
        }

        func guidance(id: String, quote: String) -> [String: Any] {
            [
                "action": "steer", "id": id, "origin": "user", "key": "weather", "kind": "research",
                "title": "Weather", "dispatchText": "Checking", "quote": quote,
                "instruction": "Never use these invented instructions", "repo": NSNull(),
            ]
        }
    }

    func testDictationNeverPreparesAnAgentAndDiscardCancelsSpeechPreparation() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        var preparations = 0
        var cancelled = false
        let detector = TaskDetector(
            config: config,
            selectLocal: {
                LocalIntentInference(
                    provider: "codex", model: "default",
                    prepare: {
                        preparations += 1
                        do { try await Task.sleep(for: .seconds(60)) } catch { cancelled = Task.isCancelled }
                    },
                    respond: { _ in
                        XCTFail("A discarded recording cannot start inference")
                        return LocalModelReply(text: "{}")
                    })
            })
        let core = try CoreEngine(config: config, detector: detector)
        let client = UUID()
        core.connect(id: client) { _ in }
        core.send(id: client, command: .dictationStart(id: "dictation"))
        try await until { core.capture == "on" }
        core.send(id: client, command: .captureStop)
        try await until { core.capture == "off" }
        XCTAssertEqual(preparations, 0)
        core.send(id: client, command: .openHootTaskStart())
        try await until { core.capture == "on" && preparations == 1 }
        core.send(id: client, command: .dictationDiscard)
        try await until { core.capture == "off" && cancelled }
        XCTAssertEqual(preparations, 1)
        await core.shutdown()
    }

    func testFinishingSpeechKeepsInputHeldThroughNewerDictationAndCannotChangeANewTurn() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let first = TestStream()
        first.holdStop = true
        let next = TestStream()
        let runner = VoiceRunner()
        let core = try CoreEngine(
            config: Configuration(environment: ["OPENHOOT_HOME": home.path]),
            detection: { _ in
                return []
            }, executor: runner, streamFactory: { first.started ? next : first })
        let client = UUID()
        let events = CoreEventLog()
        core.connect(id: client, send: events.append)
        _ = try core.ledger.apply(
            TaskUpdate(
                action: "create", id: nil, key: "note", origin: "user", kind: "note",
                title: "Note", dispatchText: "Draft", instruction: "Draft", quote: "Draft", repo: nil))
        core.send(id: client, command: .openHootTaskStart())
        try await until { first.started }
        first.emit("改成第三项")
        core.send(id: client, command: .captureStop)
        try await until { first.stopped }
        runner.turn = "replacement"
        core.send(id: client, command: .dictationStart(id: "newer"))
        try await until { next.started }
        XCTAssertEqual(core.state.voicePending, true)
        core.send(id: client, command: .captureStop)
        try await until { core.capture == "off" }
        XCTAssertEqual(core.state.voicePending, true)
        first.resumeStop()
        try await until { core.finishing.isEmpty }
        XCTAssertNil(core.state.voicePending)
        let state = try XCTUnwrap(events.typed("state").last?["state"] as? [String: Any])
        XCTAssertNil(state["voicePending"])
        XCTAssertTrue(runner.changed.isEmpty && runner.started.isEmpty)
        XCTAssertTrue(events.typed("openhoot.task.guided").isEmpty)
        await core.shutdown()
    }

    func testLegacyModelCorrectionUsesNoSecondAgent() async throws {
        let request = try Request()
        let id = try request.add()
        let observer = CoreEventLog()
        request.core.connect(id: UUID(), send: observer.append)
        try await request.listen()
        XCTAssertEqual(request.stream.endpointPause, WakeAcknowledgement.guidancePause)
        request.stream.onTokens([SpeechToken(text: "取消", isFinal: false)])
        XCTAssertTrue(request.runner.cancelled.isEmpty)
        request.reply = [request.guidance(id: id, quote: "改成北京。")]
        try await request.submit("改成北京。")
        XCTAssertEqual(request.runner.changed, [id])
        XCTAssertEqual(request.runner.words, ["改成北京。"])
        XCTAssertEqual(request.core.ledger.tasks.count, 1)
        XCTAssertEqual(request.events.typed("openhoot.task.ended").last?["dispatched"] as? Bool, true)
        let receipt = try XCTUnwrap(request.events.typed("openhoot.task.guided").first)
        XCTAssertTrue(observer.typed("openhoot.task.guided").isEmpty)
        let data = try JSONSerialization.data(withJSONObject: receipt)
        guard case .openHootTaskGuided(let wake, let target) = try JSONDecoder().decode(CoreMessage.self, from: data)
        else { return XCTFail("Missing receipt") }
        XCTAssertEqual(wake, request.events.typed("wake").last?["id"] as? String)
        XCTAssertEqual(target, id)
        XCTAssertNil(receipt["text"])
        let timing = try XCTUnwrap(request.core.active?.detection.diagnostics)
        XCTAssertEqual(timing["voiceRoute"] as? String, "classified-steer")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(timing["finalizeMs"] as? Int), 0)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(timing["routeMs"] as? Int), 0)
        XCTAssertTrue(request.runner.started.isEmpty && request.frames.count == 1)
        try await request.close()
    }

    func testLostReceiptOrTurnChangeCannotStartDuplicateWork() async throws {
        for replacement in [false, true] {
            let request = try Request()
            let id = try request.add()
            request.reply = [request.guidance(id: id, quote: "等一下，改成上海")]
            try await request.listen()
            if replacement { request.runner.turn = "replaced" }
            request.runner.receipt = .unconfirmed
            try await request.submit("等一下，改成上海")
            XCTAssertEqual(request.runner.words.count, replacement ? 0 : 1)
            XCTAssertTrue(request.runner.started.isEmpty && request.frames.count == 1)
            XCTAssertEqual(request.core.ledger.tasks.count, 1)
            XCTAssertTrue(request.events.typed("openhoot.task.ended").isEmpty)
            XCTAssertTrue(request.events.typed("openhoot.task.guided").isEmpty)
            try await request.close()
        }
    }

    func testPartialQuoteOrConflictingCreateNeverGuidesAnExistingTask() async throws {
        for conflict in [false, true] {
            let request = try Request()
            let id = try request.add()
            _ = try request.add("stock")
            let words = "天气只查明天的。"
            var create = request.guidance(id: id, quote: words)
            create["action"] = "create"
            create["id"] = NSNull()
            request.reply = [request.guidance(id: id, quote: conflict ? words : "天气")]
            if conflict { request.reply.append(create) }
            try await request.listen()
            try await request.submit(words)
            XCTAssertEqual(request.frames.count, 1)
            XCTAssertTrue(request.runner.started.isEmpty && request.runner.changed.isEmpty)
            XCTAssertEqual(request.core.ledger.tasks.count, 2)
            try await request.close()
        }
    }

    func testTwoTurnsNeedOneGroundedTargetAndReceiveOnlySpeech() async throws {
        for valid in [false, true] {
            let request = try Request()
            let first = try request.add()
            let second = try request.add("stock")
            let words = "天气只查明天的。"
            request.reply = [request.guidance(id: first, quote: valid ? words : "改查纽约")]
            try await request.listen()
            try await request.submit(words)
            let last = try XCTUnwrap(request.frames.first?.last)
            XCTAssertTrue(last.contains("steerableTaskIDs") && last.contains(first) && last.contains(second))
            XCTAssertEqual(request.runner.changed, valid ? [first] : [])
            XCTAssertEqual(request.runner.words, valid ? [words] : [])
            XCTAssertTrue(request.runner.started.isEmpty)
            XCTAssertEqual(request.core.ledger.tasks.count, 2)
            try await request.close()
        }
    }

    func testFinalizationFailureAndEscNeverSubmitAPartialCorrection() async throws {
        for discard in [false, true] {
            let request = try Request()
            _ = try request.add()
            try await request.listen()
            request.stream.emit("改成北京")
            if discard {
                request.core.send(id: request.client, command: .dictationDiscard)
            } else {
                request.stream.stopFailure = CaptureProblem(
                    active: CoreProblem("capture.incomplete", text: "Incomplete"), allowsPartialResult: true)
                request.core.send(id: request.client, command: .captureStop)
            }
            try await until { request.stream.closed && request.core.capture == "off" }
            XCTAssertTrue(request.runner.started.isEmpty && request.runner.changed.isEmpty && request.frames.isEmpty)
            try await request.close()
        }
    }

    func testSlotsRespectArrivalWithdrawalAndShutdown() async throws {
        let pool = ExecutionSlots(limit: 1)
        let admitted = await pool.take("active")
        XCTAssertTrue(admitted)
        let first = Task { await pool.take("first") }
        try await until { pool.queuedIDs == ["first"] }
        let second = Task { await pool.take("second") }
        try await until { pool.queuedIDs.count == 2 }
        let third = Task { await pool.take("third") }
        try await until { pool.queuedIDs.count == 3 }
        pool.withdraw("second")
        pool.release()
        let (ran, withdrawn) = await (first.value, second.value)
        XCTAssertTrue(ran)
        XCTAssertFalse(withdrawn)
        XCTAssertEqual(pool.queuedIDs, ["third"])
        pool.close()
        let rejected = await third.value
        XCTAssertFalse(rejected)
    }
}
