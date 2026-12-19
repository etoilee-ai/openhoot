import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

@MainActor
final class SkydiveResponsesAgentTests: XCTestCase {
    private typealias Object = [String: Any]
    func testRetiredControllerClosesBeforeReplacementUsesItsConnection() async throws {
        let f = Fixture()
        func choose() async throws -> String {
            try await f.agent.control("Choose", "Navigate", .init(current: Data([1]))) { _ in }
        }
        let retired = Task { try await choose() }
        let deadline = ContinuousClock.now + .milliseconds(400)
        while f.delays.isEmpty && .now < deadline { await Task.yield() }
        XCTAssertEqual(f.delays.count, 1)
        retired.cancel()
        let fresh = Task { try await choose() }
        defer { fresh.cancel() }
        while (f.messages.count < 2 || f.delays.isEmpty) && .now < deadline { await Task.yield() }
        XCTAssertEqual(f.lifecycle, ["open", "close", "open"])
        XCTAssertEqual(f.delays.count, 1)
        f.queue(
            "fresh",
            [["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "up 100"]]]])
        f.flush()
        let value = try await fresh.value
        XCTAssertEqual(value, "up 100")
        if case .success = await retired.result { XCTFail("Retired read consumed replacement data") }
    }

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
        var lifecycle = [String]()
        var callbacks = 0
        var onSend: ((Object) -> Void)?

        init() {
            agent.bridge.bind(session: UUID(), epoch: 3) { [weak self] event in
                guard let self, case .inferenceIO(_, 3, let ticket, let lane, let command) = event else { return }
                let bridge = agent.bridge
                switch command {
                case .open:
                    opened += 1
                    lifecycle.append("open")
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
                case .close: lifecycle.append("close")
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
                host ?? { [self] _, _, _, _ in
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
            host: { key, _, _, _ in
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

    func testPublicFindingSurvivesRotationWithinATaskOnlyAndNeverReachesTheDesktop() async throws {
        let f = Fixture()
        f.queue(
            "first", [f.call("a", args: #"{"ref_id":"@r:e1","progress":"The panel explains the shortcut"}"#)],
            usage: 33000)
        f.queue("done", [f.message()], usage: 33000)
        f.queue("other", [f.message()])
        _ = try await f.run(
            definitions,
            host: { _, _, args, _ in
                XCTAssertEqual(String(decoding: args, as: UTF8.self), #"{"ref_id":"@r:e1"}"#)
                return ("closed", nil, false)
            })
        _ = try await f.run(definitions)
        func prompt(_ at: Int) throws -> String {
            try XCTUnwrap((f.messages[at]["input"] as? [Object])?.first?["content"] as? String)
        }
        XCTAssertTrue(try prompt(1).contains("The panel explains the shortcut"))
        XCTAssertFalse(try prompt(2).contains("The panel explains the shortcut"))
    }

    func testStandaloneMotionPairsFramesInOrderAndDoesNotPersistPixels() async throws {
        let f = Fixture()
        let catalog = try JSONSerialization.data(withJSONObject: [SkydiveKeyHold.definition])
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        let before = png + Data([1])
        let after = png + Data([2])
        f.queue("action", [f.call("a", name: SkydiveKeyHold.name)])
        f.queue("done", [f.message()], usage: 33000)
        f.queue("next", [f.message()])
        _ = try await f.run(catalog, host: { _, _, _, _ in ("moved", .motion(before: before, current: after), false) })
        let replies = try XCTUnwrap(f.messages[1]["input"] as? [Object])
        XCTAssertEqual(replies.compactMap { $0["call_id"] as? String }, ["a"])
        let pair = try XCTUnwrap(replies.last?["output"] as? [[String: String]])
        XCTAssertEqual(pair.compactMap { $0["type"] }, ["input_text", "input_image", "input_text", "input_image"])
        XCTAssertEqual(
            pair.compactMap { $0["image_url"] },
            [before, after].map { "data:image/png;base64," + $0.base64EncodedString() })
        XCTAssertTrue(pair.first?["text"]?.contains("Before") == true)
        XCTAssertTrue(pair.compactMap { $0["text"] }.last?.contains("Current view. moved") == true)
        XCTAssertEqual(pair.compactMap { $0["detail"] }, ["low"])
        _ = try await f.run(catalog)
        let fresh = try XCTUnwrap((f.messages[2]["input"] as? [Object])?.first?["content"] as? String)
        XCTAssertTrue(fresh.contains("moved"))
        XCTAssertFalse(fresh.contains("image_url"))
    }

    func testMotionComparisonCannotReplaceCurrentImageOrResendStalePixels() throws {
        let agent = SkydiveResponsesAgent()
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        let oversized = png + Data(count: SkydiveRequest.screenshotChunkBytes)
        for (old, compare) in [(png, true), (Data(), true), (oversized, true), (png + Data([1]), false)] {
            let image = SkydiveHostImage.motion(before: old, current: png)
            XCTAssertEqual(image.png, png)
            let output = try agent.receiptContent("receipt", image, compare: compare)
            let parts = try XCTUnwrap(output as? [[String: String]])
            XCTAssertEqual(parts.compactMap { $0["image_url"] }, ["data:image/png;base64," + png.base64EncodedString()])
        }
        XCTAssertThrowsError(
            try agent.receiptContent("receipt", .motion(before: png, current: oversized), compare: true))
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

    func testPublicUpdatesNeverReachToolsOrForwardPrivateReasoningOrJSON() async throws {
        let f = Fixture()
        func commentary(_ text: String) -> Object {
            [
                "type": "message", "role": "assistant", "phase": "commentary", "status": "completed",
                "content": [["type": "output_text", "text": text]],
            ]
        }
        f.queue(
            "one",
            [
                commentary("已找到入口"),
                f.call("a", name: "desktop_snapshot", args: #"{"progress":"检查当前区域","include_bounds":true}"#),
            ])
        f.reads.insert(
            contentsOf: [
                ["type": "response.reasoning_summary_text.delta", "response_id": "earlier", "delta": "Old"],
                ["type": "response.reasoning_summary_text.delta", "response_id": "one", "delta": "核对页面"],
            ], at: 1)
        f.queue(
            "two",
            [
                [
                    "type": "reasoning", "content": [["type": "reasoning_text", "text": "Internal"]],
                    "summary": [["type": "summary_text", "text": "比较布局"]],
                ],
                f.call("b", name: "desktop_screenshot", args: #"{"progress":{"private":"argument"}}"#),
            ])
        f.queue("three", [commentary(#"{"state":"completed"}"#), f.message()])
        var updates = [SkydiveCodexPreview]()
        let answer = try await f.run(
            try catalog(["desktop_snapshot", "desktop_screenshot"]),
            preview: { if $0 != .readyForSpeech { updates.append($0) } },
            host: { _, name, payload, _ in
                let arguments = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? Object)
                XCTAssertNil(arguments["progress"])
                if name == "desktop_snapshot" { XCTAssertEqual(arguments["include_bounds"] as? Bool, true) }
                return ("ok", nil, false)
            })
        XCTAssertEqual(answer, .answer("Verified"))
        XCTAssertEqual(
            updates,
            [.thinking("核对页面"), .progress("已找到入口"), .progress("检查当前区域"), .thinking("比较布局"), .reply("Verified")])
        XCTAssertEqual(f.messages.count, 3)
    }

    func testMilestoneDoesNotBecomeAnArgumentOrBlockAValidCallWhenMissing() async throws {
        let f = Fixture()
        f.queue(
            "first",
            [
                f.call(
                    "a", name: "desktop_control",
                    args: #"{"goal":"navigate","mode":"motion","progress":"Find the next section"}"#)
            ])
        f.queue("second", [f.call("b", name: "desktop_control", args: #"{"goal":"navigate","mode":"motion"}"#)])
        f.queue("done", [f.message()])
        var milestones = [String]()
        _ = try await f.run(
            JSONSerialization.data(withJSONObject: [SkydiveControlSpace.definition(pointer: true)]),
            preview: { if case .progress(let text) = $0 { milestones.append(text) } },
            host: { _, _, data, _ in
                XCTAssertEqual(milestones, ["Find the next section"])
                XCTAssertNotNil(SkydiveControlSpace(data: data))
                f.callbacks += 1
                return ("ok", nil, false)
            })
        XCTAssertEqual(f.callbacks, 2)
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
        var item = f.call("a", name: "desktop_snapshot", args: #"{"progress":"Unverified"}"#)
        item["status"] = "completed"
        f.queue("one", [f.call("a")])
        f.reads.insert(["type": "response.output_item.done", "item": item, "output_index": 0], at: 1)
        do {
            _ = try await f.run(
                try catalog(["desktop_snapshot", "desktop_click"]),
                preview: { if case .progress = $0 { XCTFail("Unconfirmed read published progress") } },
                host: { _, name, arguments, _ in
                    XCTAssertEqual(name, "desktop_snapshot")
                    XCTAssertEqual(String(decoding: arguments, as: UTF8.self), "{}")
                    return ("only read", nil, false)
                })
            XCTFail()
        } catch SkydiveCodexIssue.isolation {}
    }

    func testAnyCatalogToolIsUsableOnTheFirstDecisionAndAfterReconnect() async throws {
        let names = (0..<80).map { "desktop_action_" + String($0) }
        let data = try catalog(names + ["desktop_snapshot"])
        let f = Fixture()
        for first in [names[72], names[45]] {
            f.connection = UUID()
            f.queue("one", [f.call("act", name: first)])
            f.queue("two", [f.message()])
            _ = try await f.run(data)
        }
        XCTAssertEqual(f.callbacks, 2)
        XCTAssertEqual(f.messages.count, 4)
        for message in f.messages {
            let tools = try XCTUnwrap(message["tools"] as? [Object])
            XCTAssertEqual(tools.compactMap { $0["type"] as? String }, ["namespace", "web_search"])
            let functions = try XCTUnwrap(tools[0]["tools"] as? [Object])
            XCTAssertEqual(functions.compactMap { $0["name"] as? String }, names + ["desktop_snapshot", "shell"])
        }
    }

    func testAnUnadvertisedLookupCannotInjectAnotherTool() async throws {
        let f = Fixture()
        f.queue("one", [["type": "tool_search_call", "call_id": "id"], f.call("action")])
        do {
            _ = try await f.run(definitions)
            XCTFail()
        } catch SkydiveCodexIssue.isolation {}
        XCTAssertEqual(f.callbacks, 0)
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

    func testOrderedGroupStopsDependentWritesOnFailureButKeepsObservation() async throws {
        for failed in [false, true] {
            let f = Fixture()
            f.queue(
                "one",
                [
                    f.call("a", name: "desktop_type", args: #"{"text":"draft"}"#),
                    f.call("b", name: "desktop_press", args: #"{"combo":"return"}"#),
                    f.call("c", name: "desktop_snapshot"),
                ])
            f.queue("two", [f.message()])
            var calls = [String]()
            var queue = [SkydiveQueuedStep]()
            _ = try await f.run(
                try catalog(["desktop_type", "desktop_press", "desktop_snapshot"]),
                host: { _, name, _, next in
                    calls.append(name)
                    queue.append(next)
                    return ("receipt", nil, failed && name == "desktop_type")
                })
            XCTAssertEqual(
                calls,
                failed ? ["desktop_type", "desktop_snapshot"] : ["desktop_type", "desktop_press", "desktop_snapshot"])
            XCTAssertEqual(queue, failed ? [.input, .none] : [.input, .snapshot, .none])
            let outputs = try XCTUnwrap(f.messages[1]["input"] as? [Object])
            XCTAssertEqual(outputs.compactMap { $0["call_id"] as? String }, ["a", "b", "c"])
            XCTAssertEqual((outputs[1]["output"] as? String)?.contains("Not executed"), failed)
        }
    }

    func testFailedCopyDoesNotReadAnUnrelatedClipboardValue() async throws {
        let tools = ["desktop_press", "desktop_clipboard_get", "desktop_snapshot"]
        for failed in [false, true] {
            let f = Fixture()
            f.queue(
                "one",
                [
                    f.call("copy", name: "desktop_press", args: #"{"combo":"cmd+c"}"#),
                    f.call("read", name: "desktop_clipboard_get"),
                    f.call("view", name: "desktop_snapshot"),
                ])
            f.queue("two", [f.message()])
            var calls = [String]()
            _ = try await f.run(
                try catalog(tools),
                host: { _, name, _, _ in
                    calls.append(name)
                    return ("receipt", nil, failed && name == "desktop_press")
                })
            XCTAssertEqual(calls, failed ? ["desktop_press", "desktop_snapshot"] : tools)
            let outputs = try XCTUnwrap(f.messages[1]["input"] as? [Object])
            let read = try XCTUnwrap(outputs.first { $0["call_id"] as? String == "read" })
            XCTAssertEqual((read["output"] as? String)?.contains("Not executed"), failed)
        }
    }

    func testSpokenCorrectionDuringInputStopsRemainingCallsAndKeepsReceipts() async throws {
        let f = Fixture()
        f.queue("one", [f.call("a"), f.call("b", name: "desktop_find", args: #"{"progress":"Old goal"}"#)])
        f.queue("two", [f.message()])
        _ = try await f.run(
            try catalog(["desktop_click", "desktop_find"]),
            preview: { if case .progress = $0 { XCTFail("The previous goal cannot replace a correction") } },
            host: { _, _, _, _ in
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

    func testNativeReceiptsStayBoundToTheirCallsWithoutExposingSourceContent() async throws {
        let f = Fixture()
        let sources = [["url": "https://example.invalid/private"]]
        let search: Object = [
            "type": "web_search_call", "id": "ref", "status": "completed", "action": ["sources": sources],
        ]
        f.queue("one", [search, f.call("a", name: "shell", args: #"{"command":"pwd"}"#)])
        f.queue("two", [f.message()])
        var events = [SkydiveCodexActivity]()
        _ = try await f.agent.plan(
            { _ in "Inspect" }, definitions, .init(),
            { _, _, _, _ in
                XCTFail("Native tools don't use the desktop callback")
                return ("", nil, true)
            }, nil, { activity, _ in events.append(activity) })
        XCTAssertEqual(events.map(\.tool), [.search, .search, .shell, .shell])
        XCTAssertEqual(events.map(\.state), [.started, .returned, .started, .returned])
        XCTAssertEqual(
            events.compactMap(\.receipt),
            [
                .search(sources: 1), .shell(termination: .exit(0), outputBytes: 0, truncated: false),
            ])
        let json = try JSONEncoder().encode(events)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("example.invalid"))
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

    func testContinuousReviewUsesReadOnlyLaneWithItsOwnResultFormat() async throws {
        let f = Fixture()
        f.queue("review", [f.message(#"{"finding":"revision"}"#)])
        let brief = try SkydiveControlSpace.Brief(
            finalizedRequest: "Compare drafts", laterInstructions: [], stage: "Inspect the current draft"
        ).encoded()
        _ = try await f.agent.observe(brief, Data([137, 80, 78, 71, 13, 10, 26, 10]))
        XCTAssertEqual(f.lanes, [.review])
        let request = try XCTUnwrap(f.messages.first)
        XCTAssertEqual(request["instructions"] as? String, SkydiveResponsePolicy.controlReview)
        XCTAssertEqual((request["tools"] as? [Object])?.count, 0)
        let format = (request["text"] as? Object)?["format"] as? Object
        XCTAssertEqual(format?["name"] as? String, "control_review")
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
