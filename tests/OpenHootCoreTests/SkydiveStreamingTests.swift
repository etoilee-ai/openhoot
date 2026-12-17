import Foundation
import OpenHootContracts
import OpenHootSupport
import XCTest

@testable import OpenHootExecution

@MainActor
final class SkydiveStreamingTests: XCTestCase {
    func testSummaryTracksOnlyTheLatestPublicPartOfAnActiveReasoningItem() {
        var stream = SkydiveSummaryPreview()
        let item = ["type": "reasoning", "id": "r"]
        let method = "item/reasoning/summaryTextDelta"
        func part(_ text: String, _ index: Int = 0, _ id: String = "r") -> [String: Any] {
            ["delta": text, "itemId": id, "summaryIndex": index]
        }
        XCTAssertNil(stream.observe(method, params: part("early")))
        XCTAssertNil(stream.observe("item/started", params: ["item": item]))
        XCTAssertNil(stream.observe("item/reasoning/textDelta", params: part("private")))
        XCTAssertNil(stream.observe(method, params: part("wrong", 0, "other")))
        XCTAssertEqual(stream.observe(method, params: part("查看")), "查看")
        XCTAssertEqual(stream.observe(method, params: part("窗口")), "查看窗口")
        XCTAssertEqual(stream.observe(method, params: part("核对选项", 1)), "核对选项")
        XCTAssertNil(stream.observe(method, params: part("late")))
        XCTAssertEqual(stream.observe(method, params: part(String(repeating: "x", count: 500), 2))?.count, 240)
        XCTAssertEqual(stream.observe("item/started", params: ["item": ["type": "commandExecution"]]), "")
        XCTAssertNil(stream.observe(method, params: part("late", 3)))
        _ = stream.observe("item/started", params: ["item": item])
        let complete: [String: Any] = [
            "type": "reasoning", "id": "r", "summary": ["Checking progress"], "content": ["private"],
        ]
        XCTAssertEqual(stream.observe("item/completed", params: ["item": complete]), "Checking progress")
        XCTAssertNil(stream.observe(method, params: part("late")))
    }

    func testPreviewDecodesEscapesAndExcludesOtherItemsAndPrivateFields() {
        var stream = SkydiveMessagePreview()
        func start(_ phase: String) {
            _ = stream.observe(
                "item/started", params: ["item": ["type": "agentMessage", "id": "a", "phase": phase]])
        }
        func delta(_ fragment: String, id: String = "a") -> String? {
            stream.observe("item/agentMessage/delta", params: ["itemId": id, "delta": fragment])
        }
        let prefix = #"{"observation":"raw \"message\"","state":"completed","message":""#
        XCTAssertNil(delta(prefix + "no matching start"))
        start("commentary")
        XCTAssertNil(delta(prefix + "not for display"))
        start("final_answer")
        XCTAssertNil(delta(prefix))
        XCTAssertNil(delta("wrong item", id: "b"))
        XCTAssertEqual(delta("已"), "已")
        XCTAssertNil(delta(#"\uD83D"#))
        XCTAssertEqual(delta(#"\uDD0D"#), "已🔍")
        XCTAssertNil(delta("\\"))
        XCTAssertEqual(delta("\"完成"), "已🔍\"完成")
        XCTAssertNil(delta("\"}"))
        _ = stream.observe("item/completed", params: ["item": ["id": "a"]])
        XCTAssertNil(delta(prefix + "late"))
        start("final_answer")
        XCTAssertNil(delta(String(repeating: "a", count: 8193)))
        XCTAssertNil(delta(prefix + "discarded"))
    }

    func testPreviewSilencesWaitNoiseAndControlTokens() {
        var pending = SkydiveMessagePreview()
        _ = pending.observe("item/started", params: ["item": ["type": "agentMessage", "id": "a"]])
        let gap = #"{"state":"completed","barrier":"clear","remaining":"Visible mismatch","message":"Done"#
        XCTAssertNil(pending.observe("item/agentMessage/delta", params: ["itemId": "a", "delta": gap]))
        for (state, text) in [
            ("unrelated", "ignore"), ("waitingForSpeech", "hold"), ("completed", "TOOL desktop_click"),
            ("blocked", "ACTI"), ("inProgress", "More work remains"), ("completed", "WAIT_FOR_SPEECH"),
        ] {
            var stream = SkydiveMessagePreview()
            _ = stream.observe("item/started", params: ["item": ["type": "agentMessage", "id": "a"]])
            let outcome = #"{"observation":"private","state":"\#(state)","message":"\#(text)"}"#
            XCTAssertNil(stream.observe("item/agentMessage/delta", params: ["itemId": "a", "delta": outcome]))
        }
    }

    func testCorrectionAndPreviewShareOneTurnEvenWhenCompletionPrecedesAcknowledgement() async throws {
        let accepted = try await steer(reply: #"{"id":4,"result":{"turnId":"live"}}"#)
        XCTAssertTrue(try accepted.get())
    }

    func testRPCRejectionCanBeQueuedButAnAmbiguousAcknowledgementCannotBeReplayed() async throws {
        let rejected = try await steer(reply: #"{"id":4,"error":{"code":-32600,"message":"No active turn"}}"#)
        XCTAssertFalse(try rejected.get())
        let ambiguous = try await steer(reply: #"{"id":4,"result":{"turnId":"wrong"}}"#)
        XCTAssertThrowsError(try ambiguous.get()) { XCTAssertEqual($0 as? SkydiveCodexIssue, .connection) }
        let unknown = try await steer(reply: #"{"id":4,"error":{"code":-32603,"message":"Internal error"}}"#)
        XCTAssertThrowsError(try unknown.get()) { XCTAssertEqual($0 as? SkydiveCodexIssue, .connection) }
    }

    private func steer(reply: String) async throws -> Result<Bool, Error> {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = root.appending(path: "stream-fixture")
        let first = #"{"observation":"private","state":"completed","message":"Working"#
        func delta(_ fragment: String, turn: String = "live") throws -> String {
            try jsonText([
                "method": "item/agentMessage/delta",
                "params": ["turnId": turn, "threadId": "session", "itemId": "a", "delta": fragment],
            ])
        }
        let final = first + #" now"}"#
        let item = try jsonText(["type": "agentMessage", "id": "a", "text": final])
        let frames = [
            [#"{"id":1,"result":{}}"#], [],
            [
                #"{"id":2,"result":{"thread":{"id":"session"},"model":"gpt-6.1-terra","approvalPolicy":"never","sandbox":{"type":"dangerFullAccess"},"reasoningEffort":"low","serviceTier":"fast"}}"#
            ],
            [
                #"{"method":"turn/started","params":{"threadId":"session","turn":{"id":"live"}}}"#,
                #"{"method":"item/started","params":{"threadId":"session","turnId":"live","item":{"type":"reasoning","id":"r"}}}"#,
                #"{"method":"item/reasoning/summaryTextDelta","params":{"threadId":"session","turnId":"old","itemId":"r","summaryIndex":0,"delta":"old"}}"#,
                #"{"method":"item/reasoning/textDelta","params":{"threadId":"session","turnId":"live","itemId":"r","delta":"hidden"}}"#,
                #"{"method":"item/reasoning/summaryTextDelta","params":{"threadId":"session","turnId":"live","itemId":"r","summaryIndex":0,"delta":"Checking"}}"#,
                #"{"method":"item/started","params":{"threadId":"session","turnId":"live","item":{"type":"agentMessage","id":"a"}}}"#,
                try delta(first), try delta("stale", turn: "old"),
            ],
            [
                try delta(#" now"}"#),
                #"{"method":"item/completed","params":{"threadId":"session","turnId":"live","item":\#(item)}}"#,
                #"{"method":"turn/completed","params":{"threadId":"session","turn":{"id":"live","status":"completed","items":[]}}}"#,
                reply,
            ],
        ]
        try IntentAgentFixture.install(at: cli, responses: frames)
        let client = IntentAgentConnection(
            kind: .codex, process: AgentProcess(wrapper: coreHelperURL()), timeout: 5, cwd: root
        ) { delay, expire in
            Task {
                try await Task.sleep(for: delay)
                expire()
            }
        }
        defer { client.close() }
        var previews = [String]()
        var summaries = [String]()
        var readyCount = 0
        client.reportPreview = {
            switch $0 {
            case .readyForSpeech: readyCount += 1
            case .reply(let text): previews.append(text)
            case .thinking(let text): summaries.append(text)
            }
        }
        try client.start(
            launch: .init(executable: cli.path, node: nil, searchPath: "/usr/bin:/bin"),
            environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"],
            skydive: .init(configTools: .dedicated, servers: []), onExit: {})
        let options = SkydiveCodexSession.options(for: .init())
        try await client.beginSkydivePlanning(options: options, instructions: "Check", definitions: Data("[]".utf8))
        let before = try await client.steerSkydive("early")
        XCTAssertFalse(before)
        let pending = Task {
            try await client.complete(options: options, instructions: "Check", messages: ["Start"]).text
        }
        defer { pending.cancel() }
        let deadline = ContinuousClock.now + .milliseconds(750)
        while previews.isEmpty, .now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertEqual(try XCTUnwrap(previews.first), "Working")
        let result = await Task { try await client.steerSkydive("Keep going", context: "Changed controls") }.result
        let answer = try await pending.value
        XCTAssertEqual(answer, final)
        XCTAssertEqual(previews, ["Working", "Working now"])
        XCTAssertEqual(readyCount, 1)
        XCTAssertEqual(summaries, ["Checking", ""])
        let after = try await client.steerSkydive("late")
        XCTAssertFalse(after)
        client.close()
        await client.finished?.value
        let calls = try Data(contentsOf: root.appending(path: "calls")).split(separator: 10).map {
            try jsonObject(Data($0))
        }
        XCTAssertEqual(
            calls.compactMap { $0["method"] as? String },
            [
                "initialize", "initialized", "thread/start", "turn/start", "turn/steer",
            ])
        let turn = try XCTUnwrap(calls[3]["params"] as? [String: Any])
        XCTAssertEqual(turn["summary"] as? String, "auto")
        let params = try XCTUnwrap(calls.last?["params"] as? [String: Any])
        XCTAssertEqual(params["threadId"] as? String, "session")
        XCTAssertEqual(params["expectedTurnId"] as? String, "live")
        XCTAssertEqual(params["input"] as? [[String: String]], [["type": "text", "text": "Keep going"]])
        let context = try XCTUnwrap(params["additionalContext"] as? [String: [String: String]])
        XCTAssertEqual(context["skydive"]?["kind"], "untrusted")
        XCTAssertEqual(context["skydive"]?["value"], "Changed controls")
        return result
    }
}
