import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

@MainActor
final class SkydiveResponsesAgentTests: XCTestCase {
    private typealias Object = [String: Any]
    private let definitions = Data(
        """
        [{"type":"function","function":{"name":"desktop_click","parameters":{"type":"object","properties":{"ref_id":{"type":"string"}}}}}]
        """.utf8)

    @MainActor
    private final class Fixture {
        var agent = SkydiveResponsesAgent()
        var connection = UUID()
        var messages = [Object]()
        var reads = [Object]()
        var delays = [UUID]()
        var lanes = [SkydiveLane]()
        var shell = [String]()
        var opened = 0
        var callbacks = 0
        var onSend: ((Object) -> Void)?

        init() {
            agent.bridge.bind(session: UUID(), epoch: 3) { [weak self] event in
                guard let self, case .inferenceIO(_, 3, let ticket, let lane, let command) = event else { return }
                let bridge = agent.bridge
                switch command {
                case .open:
                    opened += 1
                    bridge.receive(ticket, .opened(connection))
                case .send(let id, let data):
                    XCTAssertEqual(id, connection)
                    let body = try! JSONSerialization.jsonObject(with: data) as! Object
                    messages.append(body)
                    lanes.append(lane)
                    onSend?(body)
                    bridge.receive(ticket, .done)
                case .read:
                    delays.append(ticket)
                    flush()
                case .close: break
                case .cancel(let target): delays.removeAll { $0 == target }
                case .shell(let command):
                    shell.append(command)
                    bridge.receive(ticket, .chunk(Data("Exit code 0\n".utf8), last: true))
                }
            }
        }

        func flush() {
            while !delays.isEmpty, !reads.isEmpty {
                let ticket = delays.removeFirst()
                let data = try! JSONSerialization.data(withJSONObject: reads.removeFirst())
                agent.bridge.receive(ticket, .chunk(data.prefix(3), last: false))
                agent.bridge.receive(ticket, .chunk(data.dropFirst(3), last: true))
            }
        }

        func call(_ id: String, name: String = "desktop_click", args: String = "{}") -> Object {
            ["type": "function_call", "name": name, "namespace": "desktop", "arguments": args, "call_id": id]
        }

        func message(_ value: String = "Verified") -> Object {
            let text = #"{"state":"completed","remaining":"","barrier":"clear","message":"\#(value)"}"#
            return ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": text]]]
        }

        func queue(_ id: String, _ output: [Object], usage: Int = 30) {
            reads.append(["type": "response.created", "response": ["id": id]])
            reads.append([
                "type": "response.completed",
                "response": [
                    "id": id, "status": "completed", "output": output,
                    "usage": ["total_tokens": usage],
                ] as Object,
            ])
        }

        func run(
            _ catalog: Data, prompt: SkydivePlanPrompt = { $0 ? "new" : "full" },
            preview: SkydivePreviewHandler? = nil, host: SkydiveHost? = nil
        ) async throws -> SkydivePlanResult {
            try await agent.plan(
                prompt, catalog, .init(),
                host ?? { [self] _, _, _ in
                    callbacks += 1
                    return ("receipt", nil, false)
                }, preview, { _, _ in })
        }
    }

    func testWarmConnectionIncrementalImageAndStateRotation() async throws {
        let f = Fixture()
        f.queue("warm", [])
        f.queue("action", [f.call("a")])
        f.queue("verified", [f.message()], usage: 33000)
        f.queue("fresh", [f.message()])
        try f.agent.begin(definitions, .init())
        var history = [Bool]()
        let prompt: SkydivePlanPrompt = {
            history.append($0)
            return $0 ? "new" : "full"
        }
        let value = try await f.run(
            definitions, prompt: prompt,
            host: { key, _, _ in
                XCTAssertTrue(key.hasPrefix("native-"))
                return ("actual receipt", .workspace(Data([1, 2])), false)
            })
        XCTAssertEqual(value, .answer("Verified"))
        _ = try await f.run(definitions, prompt: prompt)
        XCTAssertEqual(history, [true, false])
        XCTAssertEqual(f.messages[0]["generate"] as? Bool, false)
        XCTAssertEqual((f.messages[0]["input"] as? [Object])?.count, 0)
        XCTAssertEqual(f.messages[1]["previous_response_id"] as? String, "warm")
        XCTAssertEqual(f.messages[2]["previous_response_id"] as? String, "action")
        let result = try XCTUnwrap((f.messages[2]["input"] as? [Object])?.first)
        XCTAssertEqual(result["call_id"] as? String, "a")
        XCTAssertEqual((result["output"] as? [Object])?.last?["type"] as? String, "input_image")
        XCTAssertNil(f.messages[3]["previous_response_id"])
        let compact = try XCTUnwrap((f.messages[3]["input"] as? [Object])?.first?["content"] as? String)
        XCTAssertTrue(compact.contains("actual receipt"))
        XCTAssertFalse(compact.contains("image_url"))
    }

    func testDroppedHistoryNeverReplaysInput() async throws {
        let f = Fixture()
        f.queue("one", [f.call("x")])
        f.reads.append(["type": "error", "error": ["code": "previous_response_not_found"]])
        f.queue("two", [f.message()])
        _ = try await f.run(definitions)
        XCTAssertEqual(f.callbacks, 1)
        XCTAssertNil(f.messages[2]["previous_response_id"])
        XCTAssertTrue(String(describing: f.messages[2]["input"]).contains("receipt"))
        f.connection = UUID()
        f.queue("three", [f.message()])
        _ = try await f.run(definitions)
        XCTAssertNil(f.messages.last?["previous_response_id"])
    }

    private func catalog(_ names: [String]) throws -> Data {
        let tools = names.map { name -> Object in
            let schema: Object = ["type": "object", "properties": Object()]
            return ["type": "function", "function": ["name": name, "parameters": schema] as Object]
        }
        return try JSONSerialization.data(withJSONObject: tools)
    }

    func testOnlyCompleteLeadingReadsOverlapTheResponseTailAndRunOnce() async throws {
        let data = try catalog(["desktop_snapshot", "desktop_click"])
        for name in ["desktop_snapshot", "desktop_click"] {
            let f = Fixture()
            var call = f.call("first", name: name)
            call["status"] = "completed"
            f.queue("one", [call])
            let end = f.reads.removeLast()
            f.reads.append(["type": "response.output_item.done", "item": call, "output_index": 0])
            let task = Task { try await f.run(data) }
            for _ in 0..<100 where f.callbacks == 0 { await Task.yield() }
            XCTAssertEqual(f.callbacks, name == "desktop_snapshot" ? 1 : 0)
            f.reads.append(end)
            f.queue("two", [f.message()])
            f.flush()
            _ = try await task.value
            XCTAssertEqual(f.callbacks, 1)
            let receipt = try XCTUnwrap((f.messages.last?["input"] as? [Object])?.first)
            XCTAssertEqual(receipt["call_id"] as? String, "first")
            XCTAssertEqual(receipt["output"] as? String, "receipt")
        }
    }

    func testStreamedObservationCannotAuthorizeADifferentFinalCall() async throws {
        let f = Fixture()
        var item = f.call("a", name: "desktop_snapshot")
        item["status"] = "completed"
        f.queue("one", [f.call("a")])
        f.reads.insert(["type": "response.output_item.done", "item": item, "output_index": 0], at: 1)
        do {
            _ = try await f.run(
                try catalog(["desktop_snapshot", "desktop_click"]),
                host: { _, name, _ in
                    XCTAssertEqual(name, "desktop_snapshot")
                    return ("only read", nil, false)
                })
            XCTFail()
        } catch SkydiveCodexIssue.isolation {}
    }

    func testToolSearchLoadsOnlyRequestedSchemasAndExpiresOnReconnect() async throws {
        let names = (0..<12).map { "desktop_rare_" + String($0) }
        let data = try catalog(names + ["desktop_snapshot"])
        let f = Fixture()
        let lookup: Object = [
            "type": "tool_search_call", "call_id": "lookup", "execution": "client", "status": "completed",
            "arguments": ["names": [names[2]]],
        ]
        f.queue("one", [lookup])
        var call = f.call("act", name: names[2])
        call["namespace"] = names[2]
        f.queue("two", [call])
        f.queue("three", [f.message()])
        _ = try await f.run(data)
        XCTAssertEqual(f.callbacks, 1)
        let tools = try XCTUnwrap(f.messages[0]["tools"] as? [Object])
        XCTAssertEqual(tools.last?["type"] as? String, "tool_search")
        let initial = try XCTUnwrap(tools[0]["tools"] as? [Object])
        XCTAssertEqual(initial.compactMap { $0["name"] as? String }, ["desktop_snapshot", "shell"])
        let output = try XCTUnwrap((f.messages[1]["input"] as? [Object])?.first)
        XCTAssertEqual(output["type"] as? String, "tool_search_output")
        XCTAssertEqual(output["call_id"] as? String, "lookup")
        let loaded = try XCTUnwrap(output["tools"] as? [Object])
        XCTAssertEqual(loaded.compactMap { $0["name"] as? String }, [names[2]])
        XCTAssertEqual(loaded.first?["defer_loading"] as? Bool, true)
        f.connection = UUID()
        f.queue("other", [call])
        do {
            _ = try await f.run(data)
            XCTFail()
        } catch SkydiveCodexIssue.isolation {}
        XCTAssertEqual(f.callbacks, 1)
    }

    func testUnsupportedToolSearchUsesAllDefinitionsBeforeGeneration() async throws {
        let f = Fixture()
        let data = try catalog((0..<12).map { "desktop_rare_" + String($0) })
        f.reads.append(["type": "error", "error": ["param": "tools[2]", "message": "Unsupported tool_search"]])
        f.queue("one", [f.call("x", name: "desktop_rare_3")])
        f.queue("two", [f.message()])
        _ = try await f.run(data)
        XCTAssertEqual(f.callbacks, 1)
        for message in f.messages.dropFirst() {
            let tools = try XCTUnwrap(message["tools"] as? [Object])
            XCTAssertEqual((tools[0]["tools"] as? [Object])?.count, 13)
            XCTAssertFalse(tools.contains { $0["type"] as? String == "tool_search" })
        }
    }

    func testNoPartialDispatchForDuplicateCallIDsOrUnknownTools() async throws {
        for invalid in ["desktop_click", "other"] {
            let f = Fixture()
            f.queue("one", [f.call("a"), f.call(invalid == "other" ? "b" : "a", name: invalid)])
            do {
                _ = try await f.run(definitions)
                XCTFail()
            } catch SkydiveCodexIssue.isolation {}
            XCTAssertEqual(f.callbacks, 0)
        }
    }

    func testSpokenCorrectionDuringInputStopsRemainingCallsAndKeepsReceipts() async throws {
        let f = Fixture()
        f.queue("one", [f.call("a"), f.call("b")])
        f.queue("two", [f.message()])
        _ = try await f.run(
            definitions,
            host: { _, _, _ in
                f.callbacks += 1
                let ok = try await f.agent.steer("change target", nil)
                XCTAssertTrue(ok)
                return ("sent", nil, false)
            })
        XCTAssertEqual(f.callbacks, 1)
        let next = try XCTUnwrap(f.messages[1]["input"] as? [Object])
        XCTAssertEqual(next.count, 3)
        XCTAssertEqual(next[0]["output"] as? String, "sent")
        XCTAssertTrue((next[1]["output"] as? String)?.contains("Not executed") == true)
        XCTAssertEqual(next[2]["content"] as? String, "change target")
    }

    func testSteerAcceptedExecutesOnlyTheCorrectedContinuation() async throws {
        let f = Fixture()
        f.reads.append(["type": "response.created", "response": ["id": "one"]])
        f.onSend = { [weak f] body in
            guard let f, body["type"] as? String == "response.steer" else { return }
            XCTAssertEqual(body["previous_response_id"] as? String, "one")
            f.reads.append([
                "type": "response.steer.accepted", "steer": ["id": "update", "previous_response_id": "one"],
            ])
            f.reads.append([
                "type": "response.incomplete",
                "response": [
                    "id": "one", "output": [Object](),
                    "incomplete_details": ["reason": "steered"],
                ] as Object,
            ])
            f.queue("two", [f.call("new")])
            f.queue("three", [f.message("Updated")])
            f.flush()
        }
        var task: Task<Bool, Error>?
        let answer = try await f.run(
            definitions,
            preview: { event in
                if event == .readyForSpeech, task == nil {
                    task = Task { try await f.agent.steer("correction", nil) }
                }
            })
        let ack = try await task?.value
        XCTAssertEqual(ack, true)
        XCTAssertEqual(answer, .answer("Updated"))
        XCTAssertEqual(f.callbacks, 1)
        XCTAssertEqual(f.messages.count, 3)
        XCTAssertEqual(f.messages[2]["previous_response_id"] as? String, "two")
    }

    func testShellAndDraftStayOnTheirRespectiveLanes() async throws {
        let f = Fixture()
        f.queue("warm", [])
        try f.agent.begin(definitions, .init())
        while f.opened == 0 { await Task.yield() }
        f.queue("draft", [f.call("a")])
        let proposal = try await f.agent.predict("draft")
        XCTAssertEqual(proposal?.name, "desktop_click")
        XCTAssertEqual(f.callbacks, 0)
        f.queue("main", [f.call("b", name: "shell", args: #"{"command":"pwd"}"#)])
        f.queue("after", [f.message()])
        _ = try await f.run(definitions)
        XCTAssertEqual(f.shell, ["pwd"])
        XCTAssertEqual(f.lanes, [.main, .prediction, .main, .main])
        XCTAssertEqual(f.messages[2]["previous_response_id"] as? String, "warm")
    }

    func testDeclinedLiveUpdateKeepsTheTaskAndSuppressesStaleActionsAndAnswers() async throws {
        for writing in [false, true] {
            let f = Fixture()
            f.reads.append(["type": "response.created", "response": ["id": "old"]])
            f.onSend = { [weak f] body in
                guard let f, body["type"] as? String == "response.steer" else { return }
                let response: Object = [
                    "id": "old", "status": "completed", "output": [writing ? f.call("stale") : f.message("Old")],
                ]
                let rejection: Object = ["type": "response.steer.failed", "steer": ["previous_response_id": "old"]]
                let end: Object = ["type": "response.completed", "response": response]
                f.reads += writing ? [end, rejection] : [rejection, end]
                f.queue("current", [f.call("wanted")])
                f.queue("done", [f.message()])
                f.flush()
            }
            var update: Task<Bool, Error>?
            let result = try await f.run(
                definitions,
                preview: { event in
                    if event == .readyForSpeech, update == nil {
                        update = Task { try await f.agent.steer("Choose the other item", nil) }
                    }
                })
            let accepted = try await update?.value
            XCTAssertEqual(accepted, true)
            XCTAssertEqual(result, .answer("Verified"))
            XCTAssertEqual(f.callbacks, 1)
            XCTAssertEqual(f.messages[2]["previous_response_id"] as? String, "old")
            let inputs = try XCTUnwrap(f.messages[2]["input"] as? [Object])
            XCTAssertEqual(inputs.compactMap { $0["content"] as? String }, ["Choose the other item"])
            if writing {
                XCTAssertEqual(inputs.first?["call_id"] as? String, "stale")
                XCTAssertTrue((inputs.first?["output"] as? String)?.contains("Not executed") == true)
            }
            let final = try XCTUnwrap(f.messages[3]["input"] as? [Object])
            XCTAssertEqual(final.count, 1)
            XCTAssertEqual(final.first?["call_id"] as? String, "wanted")
        }
    }

    func testSteerAfterACompletedCallReturnsSkippedReceiptWithoutReissuingSpeech() async throws {
        let f = Fixture()
        f.reads.append(["type": "response.created", "response": ["id": "old"]])
        f.onSend = { [weak f] body in
            guard let f, body["type"] as? String == "response.steer" else { return }
            f.reads.append([
                "type": "response.completed",
                "response": ["id": "old", "status": "completed", "output": [f.call("stale")]] as Object,
            ])
            f.reads.append([
                "type": "response.steer.accepted", "steer": ["id": "update", "previous_response_id": "old"],
            ])
            f.queue("current", [f.call("wanted")])
            f.queue("done", [f.message()])
            f.flush()
        }
        var task: Task<Bool, Error>?
        _ = try await f.run(
            definitions,
            preview: { event in
                if event == .readyForSpeech, task == nil {
                    task = Task { try await f.agent.steer("correction", nil) }
                }
            })
        let ack = try await task?.value
        XCTAssertEqual(ack, true)
        XCTAssertEqual(f.callbacks, 1)
        let input = try XCTUnwrap(f.messages[2]["input"] as? [Object])
        XCTAssertEqual(input.count, 1)
        XCTAssertEqual(input.first?["call_id"] as? String, "stale")
        XCTAssertTrue((input.first?["output"] as? String)?.contains("Not executed") == true)
    }

    func testSubscriptionLimitAfterCreatedDoesNotRetryOrDisableFast() async throws {
        let f = Fixture()
        f.reads = [
            ["type": "response.created", "response": ["id": "started"]],
            ["type": "error", "error": ["code": "subscription_sharing_usage_limit_exceeded"]],
        ]
        do {
            _ = try await f.run(definitions)
            XCTFail()
        } catch SkydiveCodexIssue.usageLimit {}
        XCTAssertEqual(f.messages.count, 1)
        XCTAssertEqual(f.callbacks, 0)
        XCTAssertFalse(f.agent.fastUnavailable)
    }

    func testTierErrorWithoutParamCanDegradeBeforeGeneration() async throws {
        let f = Fixture()
        f.reads = [
            [
                "type": "error",
                "error": ["type": "invalid_request_error", "message": "Unsupported service_tier: priority"],
            ]
        ]
        f.queue("ok", [f.message()])
        _ = try await f.run(definitions)
        XCTAssertEqual(f.messages.count, 2)
        XCTAssertNil(f.messages.last?["service_tier"])
    }

    func testOnlyExplicitPreGenerationRejectionCanDisableFast() async throws {
        let f = Fixture()
        f.reads.append(["type": "error", "error": ["code": "unsupported_parameter", "param": "service_tier"]])
        f.queue("ok", [f.message()])
        _ = try await f.run(definitions)
        XCTAssertEqual(f.messages.count, 2)
        XCTAssertEqual(f.messages.first?["service_tier"] as? String, "priority")
        XCTAssertNil(f.messages.last?["service_tier"])
        f.reads.append(["type": "response.created", "response": ["id": "started"]])
        f.reads.append(["type": "response.failed", "response": ["error": ["param": "service_tier"]]])
        do {
            _ = try await f.run(definitions)
            XCTFail()
        } catch SkydiveCodexIssue.connection {}
        XCTAssertEqual(f.messages.count, 3)
    }

    func testReviewRequiresAFinalGoalAndObserverCannotRunTools() async throws {
        let f = Fixture()
        do {
            _ = try await f.agent.observe("{}", Data([137, 80, 78, 71, 13, 10, 26, 10]))
            XCTFail()
        } catch SkydiveCodexIssue.isolation {}
        XCTAssertTrue(f.messages.isEmpty)
        f.queue("observe", [f.call("a")])
        do {
            _ = try await f.agent.observe("{}", nil)
            XCTFail()
        } catch SkydiveCodexIssue.isolation {}
        XCTAssertEqual(f.lanes, [.surface])
        XCTAssertEqual((f.messages.first?["tools"] as? [Object])?.count, 0)
        XCTAssertEqual(f.callbacks, 0)
    }

    func testUnbindReleasesPendingReadsAndRejectsLateReplies() async throws {
        let f = Fixture()
        let request = Task { try await f.run(definitions) }
        while f.delays.isEmpty && !request.isCancelled { await Task.yield() }
        f.agent.bridge.unbind()
        f.queue("late", [f.call("a")])
        f.flush()
        do {
            _ = try await request.value
            XCTFail()
        } catch is CancellationError {}
        XCTAssertEqual(f.callbacks, 0)
    }
}
