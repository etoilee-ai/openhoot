import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootSupport
import Synchronization
import XCTest

@testable import OpenHootApplication
@testable import OpenHootExecution

func isolatedSkydiveConfiguration() -> [String: Any] {
    let disabled = [
        "apps", "plugins", "multi_agent", "hooks", "code_mode", "js_repl", "memories",
        "computer_use", "browser_use",
    ]
    var features = Dictionary(uniqueKeysWithValues: disabled.map { ($0, false) })
    features["skip_host_skill_discovery"] = true
    features["shell_tool"] = true
    features["unified_exec"] = true
    return [
        "features": features, "skills": ["include_instructions": false], "web_search": "live",
        "computer_use": ["default_app_access": "deny"], "project_doc_max_bytes": 0,
    ]
}

@MainActor
final class SkydiveCodexIntentTests: XCTestCase {
    func testControlStreamAcceptsOnlyTheMatchedAssistantAnswer() throws {
        var output = ""
        var stream = SkydiveControlOutput { output += $0 }
        func start(_ id: String, _ phase: String) throws {
            try stream.observe("item/started", ["item": ["type": "agentMessage", "phase": phase, "id": id]])
        }
        try start("info", "commentary")
        try stream.observe("item/agentMessage/delta", ["itemId": "info", "delta": "A"])
        try start("answer", "final_answer")
        try stream.observe("item/agentMessage/delta", ["itemId": "other", "delta": "B"])
        try stream.observe("item/agentMessage/delta", ["itemId": "answer", "delta": "C"])
        XCTAssertEqual(output, "C")
        XCTAssertThrowsError(try start("second", "final_answer"))
    }

    private let catalog = Data(
        """
        [{"name":"desktop_launch","description":"Launch app","inputSchema":{"type":"object",
         "properties":{"app":{"type":"string"}},"required":["app"],"additionalProperties":false}}]
        """.utf8)

    func testDraftDefinitionsKeepOnlyBoundFieldsWithoutNarrowingTheMainThread() throws {
        let data = Data(
            """
            [{"name":"desktop_click","description":"Click","inputSchema":{"type":"object",
            "properties":{"ref_id":{"type":"string"},"timeout_ms":{"type":"integer"}},"required":["ref_id"]}},
            {"name":"desktop_press","description":"Press","inputSchema":{"type":"object",
            "properties":{"combo":{"type":"string"}},"required":["combo"]}},
            {"name":"desktop_batch","description":"Run","inputSchema":{"type":"object",
            "properties":{"commands_json":{"type":"string"}},"required":["commands_json"]}}]
            """.utf8)
        let tools = try SkydiveNativeTools(SkydiveTools(catalog: data).plannerDefinitions)
        let draft = String(
            decoding: try JSONSerialization.data(withJSONObject: tools.proposalDefinitions), as: UTF8.self)
        let full = String(decoding: try JSONSerialization.data(withJSONObject: tools.definitions), as: UTF8.self)
        XCTAssertTrue(draft.contains("click(ref_id)"))
        XCTAssertFalse(draft.contains("timeout_ms") || draft.contains("press"))
        XCTAssertTrue(full.contains("timeout_ms") && full.contains("press(combo)"))
    }

    func testBundledModelProfileRetainsShellAndWebSearchButDropsUnrelatedTools() throws {
        let data = Data(
            #"{"models":[{"slug":"other","shell_type":"disabled"},{"slug":"sample","shell_type":"unified_exec","use_responses_lite":true,"web_search_tool_type":"text_and_image","tool_mode":"code_mode_only","apply_patch_tool_type":"freeform","experimental_supported_tools":["clock"],"supports_search_tool":true,"context_window":8192,"input_modalities":["text","image"]}]}"#
                .utf8)
        let profile = try SkydiveCodexPolicy.isolatedCatalog(data, model: "sample")
        let entries = try XCTUnwrap(try jsonObject(profile)["models"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry["slug"] as? String, "sample")
        XCTAssertEqual(entry["input_modalities"] as? [String], ["text", "image"])
        XCTAssertEqual(entry["context_window"] as? Int, 8192)
        XCTAssertNil(entry["tool_mode"])
        XCTAssertTrue(entry["apply_patch_tool_type"] is NSNull)
        XCTAssertEqual(entry["shell_type"] as? String, "unified_exec")
        XCTAssertEqual(entry["web_search_tool_type"] as? String, "text_and_image")
        XCTAssertEqual(entry["use_responses_lite"] as? Bool, false)
        XCTAssertEqual(entry["experimental_supported_tools"] as? [String], [])
        XCTAssertEqual(entry["supports_search_tool"] as? Bool, true)
        var policy = SkydiveCodexPolicy(configTools: .dedicated, servers: [])
        XCTAssertFalse(policy.supportsDeferredTools)
        policy.modelCatalog = profile
        XCTAssertTrue(policy.supportsDeferredTools)
        for flag in [false, 1, "true", NSNull()] as [Any] {
            var older = entry
            older["supports_search_tool"] = flag is NSNull ? nil : flag
            let data = try JSONSerialization.data(withJSONObject: ["models": [older]])
            policy.modelCatalog = try SkydiveCodexPolicy.isolatedCatalog(data, model: "sample")
            XCTAssertFalse(policy.supportsDeferredTools)
        }
        XCTAssertThrowsError(try SkydiveCodexPolicy.isolatedCatalog(data, model: "missing"))
        XCTAssertThrowsError(try SkydiveCodexPolicy.isolatedCatalog(data, model: "other"))
    }

    func testDiagnosticsCannotCorruptTheServerListJSON() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let process = AgentProcess(wrapper: coreHelperURL())
        let output = try await process.runToEnd(
            ["/bin/sh", "-c", #"echo 'startup warning' >&2; echo '[{"name":"local"}]'"#],
            cwd: root, environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"], seconds: 5, mergeErrors: false)
        XCTAssertEqual(output.status, 0)
        XCTAssertEqual(
            try SkydiveCodexPolicy.disabledServers(Data(output.output.utf8)), ["mcp_servers.local.enabled=false"])
    }

    func testSignedDiscoveryLooksPastUncheckedWrappersAndRefusesUnsignedCopies() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let shim = root.appending(path: "shim/codex")
        let other = root.appending(path: ".local/bin/codex")
        for candidate in [shim, other] {
            try FileManager.default.createDirectory(
                at: candidate.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "#!/bin/sh\nexit 1\n".write(to: candidate, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: candidate.path)
        }
        let checked = Mutex<[String]>([])
        let locator = ExecutorLocator(
            userHome: root, basePath: shim.deletingLastPathComponent().path, systemDirectories: [],
            trust: DesktopCLITrust { _, url, _ in
                checked.withLock { $0.append(url.path) }
                return nil
            }, readLoginShell: { nil })
        XCTAssertEqual(try locator.resolve(.codex, settings: .init(), failures: [:]).executable, shim.path)
        XCTAssertThrowsError(try locator.resolve(.codex, settings: .init(), failures: [:], requireSignature: true))
        XCTAssertEqual(checked.withLock { $0 }, [shim, other].map { $0.resolvingSymlinksInPath().path })
    }

    func testToolIsolationNegotiatesOnlyOnTheReadOnlyProbe() async throws {
        for preferred in [SkydiveCodexPolicy.ConfigTools.dedicated, .override] {
            var probes = [[String]]()
            let policy = try await SkydiveCodexPolicy.discover(preferred: preferred) { arguments in
                probes.append(arguments)
                return .init(status: probes.count == 1 ? 1 : 0, output: #"[{"name":"local"}]"#, timedOut: false)
            }
            XCTAssertEqual(probes.count, 2)
            XCTAssertTrue(probes[0].starts(with: preferred.arguments))
            XCTAssertNotEqual(policy.configTools, preferred)
            XCTAssertTrue(policy.arguments.starts(with: probes[1]))
            XCTAssertTrue(policy.arguments.contains("mcp_servers.local.enabled=false"))
            for flags in probes {
                XCTAssertTrue(flags.contains("features.shell_tool=true"))
                XCTAssertTrue(flags.contains("features.unified_exec=true"))
                XCTAssertTrue(flags.contains("features.plugins=false"))
                XCTAssertTrue(flags.contains("features.computer_use=false"))
                XCTAssertTrue(flags.contains("features.browser_use=false"))
                XCTAssertTrue(flags.contains("features.skip_host_skill_discovery=true"))
                XCTAssertTrue(flags.contains("skills.include_instructions=false"))
                XCTAssertTrue(flags.contains("project_doc_max_bytes=0"))
                XCTAssertTrue(flags.contains("web_search=\"live\""))
                XCTAssertNotEqual(flags.contains("config_tools"), flags.contains("features.config_tools=false"))
            }
        }
    }

    func testInvalidInventoryAndTimeoutDoNotTriggerAnotherProbe() async throws {
        for timedOut in [true, false] {
            var attempts = 0
            do {
                _ = try await SkydiveCodexPolicy.discover(preferred: .dedicated) { _ in
                    attempts += 1
                    return .init(status: 0, output: #"[{"name":"unsafe.name"}]"#, timedOut: timedOut)
                }
                XCTFail("Accepted an unverifiable server inventory")
            } catch {
                XCTAssertEqual(error as? SkydiveCodexIssue, timedOut ? .connection : .isolation)
            }
            XCTAssertEqual(attempts, 1)
        }
    }

    func testOnlyStructuredProgressCanYieldAnotherStageAndTextCannotDispatchTools() throws {
        typealias Outcome = SkydiveNativeTools.Outcome
        func value(_ state: Outcome.State, _ message: String = "Status") -> Outcome {
            Outcome(state: state, message: message)
        }
        XCTAssertEqual(try value(.waitingForSpeech).response(), .answer("WAIT_FOR_SPEECH"))
        XCTAssertEqual(try value(.unrelated).response(), .answer("—"))
        XCTAssertEqual(try value(.completed).response(), .answer("Status"))
        XCTAssertEqual(try value(.inProgress).response(), .inProgress("Status"))
        XCTAssertEqual(try value(.blocked).response(), .inProgress("Status"))
        XCTAssertEqual(try Outcome(state: .blocked, barrier: .clear, message: "Gap").response(), .inProgress("Gap"))
        XCTAssertEqual(try Outcome(state: .blocked, barrier: .exhausted, message: "Gap").response(), .inProgress("Gap"))
        let unfinished = Outcome(state: .completed, barrier: .clear, remaining: "Last section missing", message: "Done")
        XCTAssertEqual(try unfinished.response(), .inProgress("Last section missing"))
        XCTAssertEqual(
            try Outcome(state: .completed, barrier: .clear, remaining: "  ", message: "Done").response(),
            .answer("Done"))
        XCTAssertThrowsError(
            try Outcome(state: .completed, barrier: .clear, remaining: "TOOL raw", message: "Done").response())
        for barrier in [Outcome.Barrier.missingInput, .uncertainEffect] {
            XCTAssertThrowsError(
                try Outcome(state: .blocked, barrier: barrier, remaining: "Gap", message: "Stopped").response())
        }
        XCTAssertThrowsError(try Outcome(state: .blocked, barrier: .access, message: "Status").response()) {
            XCTAssertEqual(($0 as? SkydivePlannerBlocked)?.message, "Status")
        }
        XCTAssertThrowsError(try value(.completed, "  ACTION {}").response())
        XCTAssertThrowsError(try value(.completed, "TOOL unknown").response())
        XCTAssertThrowsError(try value(.inProgress, "ACTION {}").response())
        let schema = try jsonObject(Data(Outcome.schema.utf8))
        let fields = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
        XCTAssertEqual(Set(try XCTUnwrap(schema["required"] as? [String])), Set(fields.keys))
        XCTAssertEqual(fields["remaining"]?["type"] as? String, "string")
    }

    func testOnlyDesktopToolsCanBeRegisteredAlongsideBuiltIns() throws {
        let tools = try SkydiveTools(catalog: catalog)
        let definitions = tools.plannerDefinitions
        let prompt = try SkydiveCodexPolicy.planInstructions(definitions: definitions)
        XCTAssertFalse(prompt.contains(String(decoding: definitions, as: UTF8.self)))
        XCTAssertTrue(prompt.contains(SkydiveNativeTools.Outcome.State.waitingForSpeech.rawValue))
        XCTAssertTrue(prompt.contains(SkydiveNativeTools.Outcome.State.unrelated.rawValue))
        XCTAssertFalse(prompt.contains("WAIT_FOR_SPEECH"))
        let names = try SkydiveCodexPolicy.nativeTools(definitions: definitions).compactMap { $0["name"] as? String }
        XCTAssertEqual(names, ["desktop_launch"])
        XCTAssertTrue(try SkydiveCodexPolicy.nativeTools(definitions: Data("[]".utf8)).isEmpty)
        for text in ["", "   ", "foo\0bar", String(repeating: "字", count: 22_000)] {
            XCTAssertThrowsError(try SkydiveCodexPolicy.validateRequest(text))
        }
        let recursive = Data(
            #"[{"type":"function","function":{"name":"codex","parameters":{"type":"object","properties":{}}}}]"#.utf8)
        for invalid in [
            recursive, Data("[{}]".utf8), definitions + Data(repeating: 32, count: 131_072),
        ] {
            XCTAssertThrowsError(try SkydiveCodexPolicy.planInstructions(definitions: invalid))
        }
    }

    func testDeferredToolsKeepTheirNativeSchemaAndRequireTheirExactNamespace() throws {
        typealias Object = [String: Any]
        let direct = [
            "desktop_snapshot", "desktop_click", "desktop_screenshot", "desktop_batch", "desktop_drag",
            "desktop_find", "desktop_type", "desktop_press", "desktop_launch", "desktop_mouse_click",
        ]
        let extras = [
            "desktop_version", "desktop_skills_get", "desktop_permissions", "desktop_trace_show",
            "desktop_cursor_overlay_enable", "desktop_list_notifications", "desktop_status",
            "desktop_get", "desktop_wait", "desktop_expand", "desktop_clipboard_set", "desktop_future_tool",
        ]
        func catalog(_ names: [String]) throws -> Data {
            let tools = names.map { name -> Object in
                let fields = ["app": ["type": "string"]]
                return [
                    "name": name, "description": name,
                    "inputSchema": ["type": "object", "properties": fields] as Object,
                ]
            }
            let data = try JSONSerialization.data(withJSONObject: tools)
            let registry = try SkydiveTools(catalog: data)
            return registry.plannerDefinitions
        }
        let all = try catalog(direct + extras)
        let eager = try SkydiveNativeTools(all)
        XCTAssertEqual(eager.definitions.compactMap { $0["name"] as? String }, direct + extras)
        let small = try SkydiveNativeTools(catalog(["desktop_version"]), deferred: true)
        XCTAssertTrue(small.registered(["tool": "desktop_version"]))

        var bridge = try SkydiveNativeTools(all, deferred: true)
        XCTAssertEqual(bridge.definitions.dropLast().compactMap { $0["name"] as? String }, direct)
        let group = try XCTUnwrap(bridge.definitions.last)
        XCTAssertEqual(group["type"] as? String, "namespace")
        let namespace = try XCTUnwrap(group["name"] as? String)
        let deferred = try XCTUnwrap(group["tools"] as? [Object])
        XCTAssertEqual(deferred.compactMap { $0["name"] as? String }, extras)
        for (var expected, actual) in zip(eager.definitions.suffix(extras.count), deferred) {
            expected["deferLoading"] = true
            XCTAssertEqual(expected as NSDictionary, actual as NSDictionary)
        }
        XCTAssertTrue(bridge.registered(["tool": "desktop_snapshot", "namespace": NSNull()]))
        XCTAssertFalse(bridge.registered(["tool": "desktop_snapshot", "namespace": namespace]))
        XCTAssertFalse(bridge.registered(["tool": "desktop_version"]))
        XCTAssertFalse(bridge.registered(["tool": "desktop_version", "namespace": "other"]))
        XCTAssertFalse(bridge.registered(["tool": "desktop_unknown", "namespace": namespace]))
        let request: Object = [
            "threadId": "main", "turnId": "turn", "callId": "one", "tool": "desktop_list_notifications",
            "namespace": namespace, "arguments": ["app": "Example"],
        ]
        try bridge.receive(["id": 5, "params": request], thread: "main", turn: "turn")
        let call = try XCTUnwrap(bridge.waiting)
        XCTAssertEqual(call.name, "desktop_list_notifications")
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: call.arguments), ["app": "Example"])
        XCTAssertFalse(bridge.hasQueuedSnapshot(after: call.token))
        for (index, args) in [["app": "Other"], [:]].enumerated() {
            let params: Object = [
                "threadId": "main", "turnId": "turn", "callId": "read\(index)",
                "tool": "desktop_snapshot", "arguments": args,
            ]
            try bridge.receive(["id": 6 + index, "params": params], thread: "main", turn: "turn")
        }
        XCTAssertFalse(bridge.hasQueuedSnapshot(after: call.token))
        _ = try bridge.resume(token: call.token, name: call.name, value: "OK", failed: false, workspace: nil)
        XCTAssertFalse(bridge.hasQueuedSnapshot(after: call.token))
        XCTAssertTrue(bridge.hasQueuedSnapshot(after: try XCTUnwrap(bridge.waiting).token))
        let inFlight = try XCTUnwrap(bridge.waiting)
        bridge.supersedePending()
        XCTAssertFalse(bridge.hasQueuedSnapshot(after: inFlight.token))
        XCTAssertFalse(inFlight.superseded)
        _ = try bridge.resume(token: inFlight.token, name: inFlight.name, value: "OK", failed: false, workspace: nil)
        let stale = try XCTUnwrap(bridge.waiting)
        XCTAssertTrue(stale.superseded)
        _ = try bridge.resume(token: stale.token, name: stale.name, value: "Superseded", failed: true, workspace: nil)
        var fresh = request
        fresh["callId"] = "fresh"
        try bridge.receive(["id": 8, "params": fresh], thread: "main", turn: "turn")
        XCTAssertFalse(try XCTUnwrap(bridge.waiting).superseded)
    }

    func testSkydiveAppliesFullAccessWithoutApprovalToTheThreadAndTurn() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let input = "打开示例\n" + String(repeating: "观察数据 ", count: 800) + "end of input"
        let (result, calls) = try await exchange(input, tools: tools)
        let reply = try result.get()
        XCTAssertEqual(reply, #"ACTION {"tool":"desktop_launch","arguments":{"app":"示例"}}"#)
        XCTAssertEqual(
            calls.compactMap { $0["method"] as? String },
            [
                "initialize", "initialized", "getAuthStatus", "model/list", "config/read", "thread/start", "turn/start",
            ])
        XCTAssertEqual(calls[2]["params"] as? [String: Bool], ["refreshToken": false, "includeToken": false])
        let thread = try XCTUnwrap(calls[5]["params"] as? [String: Any])
        XCTAssertEqual(thread["ephemeral"] as? Bool, true)
        XCTAssertNil(thread["environments"])
        XCTAssertEqual(thread["useSearchMcp"] as? Bool, false)
        let config = try XCTUnwrap(thread["config"] as? [String: Any])
        XCTAssertEqual(config["features.shell_tool"] as? Bool, true)
        XCTAssertEqual(config["features.unified_exec"] as? Bool, true)
        XCTAssertEqual(config["web_search"] as? String, "live")
        XCTAssertEqual(config["skills.include_instructions"] as? Bool, false)
        XCTAssertEqual(thread["allowProviderModelFallback"] as? Bool, false)
        XCTAssertEqual(thread["sandbox"] as? String, "danger-full-access")
        XCTAssertEqual(thread["approvalPolicy"] as? String, "never")
        XCTAssertEqual(thread["approvalsReviewer"] as? String, "user")
        XCTAssertEqual(thread["model"] as? String, "gpt-6.1-terra")
        let native = try XCTUnwrap(thread["dynamicTools"] as? [[String: Any]])
        XCTAssertTrue(native.contains { $0["name"] as? String == "desktop_launch" && $0["inputSchema"] != nil })
        XCTAssertFalse(native.contains { $0["name"] as? String == "command" })
        let instructions = try XCTUnwrap(thread["developerInstructions"] as? String)
        XCTAssertFalse(instructions.contains("ACTION ") || instructions.contains("inputSchema"))
        XCTAssertFalse(instructions.contains("观察数据"))
        let turn = try XCTUnwrap(calls[6]["params"] as? [String: Any])
        XCTAssertNil(turn["environments"])
        XCTAssertEqual(turn["input"] as? [[String: String]], [["type": "text", "text": input]])
        XCTAssertEqual(turn["effort"] as? String, "low")
        XCTAssertEqual(turn["serviceTier"] as? String, "fast")
        XCTAssertEqual(turn["approvalPolicy"] as? String, "never")
        XCTAssertEqual(turn["approvalsReviewer"] as? String, "user")
        XCTAssertEqual(turn["sandboxPolicy"] as? [String: String], ["type": "dangerFullAccess"])
    }

    func testChangedPermissionsStopBeforeSendingInput() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        for (approval, sandbox) in [("on-request", "dangerFullAccess"), ("never", "readOnly")] {
            let (result, calls) = try await exchange("test", tools: tools, approval: approval, sandbox: sandbox)
            XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? SkydiveCodexIssue, .isolation) }
            XCTAssertEqual(calls.last?["method"] as? String, "thread/start")
        }
    }

    private let started = #"{"method":"turn/started","params":{"threadId":"test","turn":{"id":"run0"}}}"#

    private func nativeCall(
        _ id: Int, key: String, name: String = "desktop_launch", thread: String = "test", turn: String = "run0",
        app: String = "Sample", arguments: [String: Any]? = nil
    ) throws -> String {
        try jsonText([
            "id": id, "method": "item/tool/call",
            "params": [
                "threadId": thread, "turnId": turn, "callId": key, "tool": name, "arguments": arguments ?? ["app": app],
            ] as [String: Any],
        ])
    }

    func testPredictionStandbyIsEmptySingleUseAndDoesNotStartExtraInference() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        func opened(_ request: Int, _ id: String) -> String {
            #"{"id":\#(request),"result":{"thread":{"id":"\#(id)"},"model":"gpt-6.1-terra","approvalPolicy":"never","sandbox":{"type":"readOnly"},"reasoningEffort":"low","serviceTier":"fast"}}"#
        }
        let began = #"{"method":"turn/started","params":{"threadId":"draft","turn":{"id":"guess"}}}"#
        let proposal = try nativeCall(71, key: "a", thread: "draft", turn: "guess")
        let (result, calls) = try await exchange(
            "Final request", tools: tools,
            beforeMainReplies: [[opened(6, "draft")], [began, proposal], [], [], [opened(10, "standby")]],
            beforeMain: { client in
                client.prepareSkydivePrediction()
                await client.prepareSkydivePrediction()?.value
                XCTAssertNil(client.prepareSkydivePrediction())
                let suggestion = try await client.proposeSkydive("Partial speech")
                XCTAssertEqual(suggestion?.name, "desktop_launch")
                await client.prepareSkydivePrediction()?.value
                XCTAssertNil(client.prepareSkydivePrediction())
                XCTAssertFalse(client.hasPlanningHistory)
            })
        _ = try result.get()
        let threads = calls.filter { $0["method"] as? String == "thread/start" }
        XCTAssertEqual(threads.count, 3)
        let turns = calls.filter { $0["method"] as? String == "turn/start" }
        XCTAssertEqual(
            turns.compactMap { ($0["params"] as? [String: Any])?["threadId"] as? String }, ["draft", "test"])
        XCTAssertFalse(calls.contains { $0["result"] != nil })
    }

    func testProposalReturnsAnUnexecutedCallAndKeepsDraftOutOfMainHistory() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let opened =
            #"{"id":6,"result":{"thread":{"id":"draft"},"model":"gpt-6.1-terra","approvalPolicy":"never","sandbox":{"type":"readOnly"},"reasoningEffort":"low","serviceTier":"fast"}}"#
        let began = #"{"method":"turn/started","params":{"threadId":"draft","turn":{"id":"guess"}}}"#
        let proposal = try nativeCall(71, key: "a", thread: "draft", turn: "guess")
        let late = try nativeCall(72, key: "b", thread: "draft", turn: "guess")
        // The main turn and the two cleanup writes can interleave. Wait for all three
        // before delivering the late proposal and the actual main response.
        let (result, calls) = try await exchange(
            "Final request", tools: tools, firstNotifications: [late],
            beforeMainReplies: [[opened], [began, proposal], [], []],
            beforeMain: { client in
                client.desktopHost = { _, _, _ in
                    XCTFail("A tentative tool call reached the desktop")
                    throw SkydiveCodexIssue.isolation
                }
                let response = try await client.proposeSkydive("Unfinished phrase")
                let call = try XCTUnwrap(response)
                XCTAssertEqual(call.name, "desktop_launch")
                XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: call.arguments), ["app": "Sample"])
                XCTAssertTrue(client.planningReady)
                XCTAssertFalse(client.hasPlanningHistory)
            })
        _ = try result.get()
        typealias Object = [String: Any]
        func requests(_ method: String) -> [Object] {
            calls.filter { $0["method"] as? String == method }.compactMap { $0["params"] as? Object }
        }
        let threads = requests("thread/start")
        XCTAssertEqual(threads.count, 2)
        let draft = try XCTUnwrap(threads.last)
        XCTAssertEqual(draft["ephemeral"] as? Bool, true)
        XCTAssertEqual(draft["sandbox"] as? String, "read-only")
        XCTAssertEqual(draft["environments"] as? [String], [])
        XCTAssertEqual((draft["dynamicTools"] as? [Object])?.compactMap { $0["name"] as? String }, ["desktop_launch"])
        let config = try XCTUnwrap(draft["config"] as? Object)
        XCTAssertEqual(config["features.shell_tool"] as? Bool, false)
        XCTAssertEqual(config["features.unified_exec"] as? Bool, false)
        XCTAssertEqual(config["web_search"] as? String, "disabled")
        let turns = requests("turn/start")
        XCTAssertEqual(turns.compactMap { $0["threadId"] as? String }, ["draft", "test"])
        let first = try XCTUnwrap(turns.first)
        let policy = try XCTUnwrap(first["sandboxPolicy"] as? Object)
        XCTAssertEqual(policy["type"] as? String, "readOnly")
        XCTAssertEqual(policy["networkAccess"] as? Bool, false)
        XCTAssertEqual(first["input"] as? [[String: String]], [["type": "text", "text": "Unfinished phrase"]])
        XCTAssertEqual(turns.last?["input"] as? [[String: String]], [["type": "text", "text": "Final request"]])
        XCTAssertEqual(requests("turn/interrupt").first as? [String: String], ["threadId": "draft", "turnId": "guess"])
        XCTAssertEqual(requests("thread/unsubscribe").first?["threadId"] as? String, "draft")
        XCTAssertFalse(calls.contains { $0["result"] != nil })
    }

    func testTextAndUnsupportedProposalEventsReleaseThePlannerWithoutWaitingForCompletion() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let opened =
            #"{"id":6,"result":{"thread":{"id":"draft"},"model":"gpt-6.1-terra","approvalPolicy":"never","sandbox":{"type":"readOnly"},"reasoningEffort":"low","serviceTier":"fast"}}"#
        let began = #"{"method":"turn/started","params":{"threadId":"draft","turn":{"id":"guess"}}}"#
        for type in ["agentMessage", "commandExecution", "unrecognized"] {
            let event =
                #"{"method":"item/started","params":{"threadId":"draft","turnId":"guess","item":{"type":"\#(type)"}}}"#
            let (result, _) = try await exchange(
                "Final request", tools: tools, beforeMainReplies: [[opened], [began, event], [], []],
                beforeMain: { client in
                    do {
                        let suggestion = try await client.proposeSkydive("Partial")
                        XCTAssertNil(suggestion)
                        XCTAssertEqual(type, "agentMessage")
                    } catch SkydiveCodexIssue.isolation {
                        XCTAssertNotEqual(type, "agentMessage")
                    }
                    XCTAssertTrue(client.planningReady)
                })
            _ = try result.get()
        }
    }

    func testMissingProposalToolsSkipDraftWithoutLosingMainThread() async throws {
        let (result, calls) = try await exchange(
            "Final request", tools: SkydiveTools(),
            beforeMain: { client in
                let proposal = try await client.proposeSkydive("Unfinished phrase")
                XCTAssertNil(proposal)
                XCTAssertTrue(client.planningReady)
            })
        _ = try result.get()
        XCTAssertEqual(calls.filter { $0["method"] as? String == "thread/start" }.count, 1)
        let turns = calls.filter { $0["method"] as? String == "turn/start" }
        XCTAssertEqual(turns.count, 1)
        let turn = try XCTUnwrap(turns.first?["params"] as? [String: Any])
        XCTAssertEqual(turn["input"] as? [[String: String]], [["type": "text", "text": "Final request"]])
    }

    func testNativeCallsRoundTripDirectlyInsideOneCodexTurn() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let item = #"{"type":"dynamicToolCall","tool":"desktop_launch","id":"call-a"}"#
        let begin = #"{"method":"item/started","params":{"threadId":"test","turnId":"run0","item":\#(item)}}"#
        let end = #"{"method":"item/completed","params":{"threadId":"test","turnId":"run0","item":\#(item)}}"#
        let (result, frames) = try await exchange(
            "Check the workspace", tools: tools,
            callbacks: [
                [started, begin, try nativeCall(71, key: "call-a")],
                [end, try nativeCall(84, key: "call-b", app: "Other")],
            ])
        XCTAssertEqual(try result.get(), "Finished")
        XCTAssertEqual(frames.filter { $0["method"] as? String == "turn/start" }.count, 1)
        let replies = frames.filter { $0["result"] != nil }
        XCTAssertEqual(replies.compactMap { $0["id"] as? Int }, [71, 84])
        for (reply, app) in zip(replies, ["Sample", "Other"]) {
            let body = try XCTUnwrap(reply["result"] as? [String: Any])
            XCTAssertEqual(body["success"] as? Bool, true)
            XCTAssertEqual(
                body["contentItems"] as? [[String: String]], [["type": "inputText", "text": "Observed \(app)"]])
        }
    }

    func testDynamicBatchCarriesTypedGuardsAndAFinalReadInOneRequest() throws {
        typealias Object = [String: Any]
        let schema = Data(
            """
            [{"name":"desktop_batch","description":"batch","inputSchema":{"type":"object","properties":{
             "commands_json":{"type":"string"},"stop_on_error":{"type":"boolean"},
             "timeout_ms":{"type":"integer","default":60000}},"required":["commands_json"]}},
             {"name":"desktop_mouse_click","description":"click","inputSchema":{"type":"object","properties":{
             "xy":{"type":"string"},"count":{"type":"integer"},"modifiers":{"type":"array","items":{"type":"string"}}}}},
             {"name":"desktop_wait","description":"wait","inputSchema":{"type":"object","properties":{
             "text":{"type":"string"},"timeout":{"type":"integer"}}}},
             {"name":"desktop_find","description":"find","inputSchema":{"type":"object","properties":{
             "count":{"type":"boolean"},"role":{"type":"string"}}}}]
            """.utf8)
        let tools = try SkydiveTools(catalog: schema)
        var bridge = try SkydiveNativeTools(tools.plannerDefinitions)
        let batch = try XCTUnwrap(bridge.definitions.first { $0["name"] as? String == "desktop_batch" })
        let input = try XCTUnwrap(batch["inputSchema"] as? Object)
        let fields = try XCTUnwrap(input["properties"] as? [String: Object])
        XCTAssertEqual(fields["timeout_ms"]?["default"] as? Int, 38_000)
        let step = try XCTUnwrap(fields["commands_json"]?["items"] as? Object)
        XCTAssertEqual(step["type"] as? String, "array")
        let steps: [[Any]] = [
            ["mouse-click", ["xy": "8,13", "count": 1, "after": ["text": "Ready"]] as Object],
            ["find", ["role": "button", "count": false] as Object],
        ]
        let request: Object = [
            "threadId": "test", "turnId": "run0", "callId": "one", "tool": "desktop_batch",
            "arguments": ["commands_json": steps],
        ]
        try bridge.receive(["id": 1, "params": request], thread: "test", turn: "run0")
        let call = try XCTUnwrap(bridge.waiting)
        let wire = try XCTUnwrap(tools.parse(call.name, data: call.arguments).arguments)
        let encoded = try XCTUnwrap(try jsonObject(wire)["commands_json"] as? String)
        let native = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [Object])
        XCTAssertEqual(native.compactMap { $0["command"] as? String }, ["mouse-click", "wait", "find"])
        _ = try bridge.resume(token: call.token, name: call.name, value: "Controls", failed: false, workspace: nil)
        XCTAssertNil(bridge.waiting)
        for bad in [["count": true] as Object, ["modifiers": [1]]] {
            let invalid: [[Any]] = [["mouse-click", bad]]
            let data = try JSONSerialization.data(withJSONObject: ["commands_json": invalid])
            XCTAssertThrowsError(try tools.parse("desktop_batch", data: data))
        }
    }

    func testConcurrentRequestsKeepOrderAndUseOneTurn() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let (result, frames) = try await exchange(
            "Check the workspace", tools: tools,
            callbacks: [
                [started, try nativeCall(91, key: "first"), try nativeCall(92, key: "second", app: "Other")], [],
            ])
        XCTAssertEqual(try result.get(), "Finished")
        XCTAssertEqual(frames.filter { $0["method"] as? String == "turn/start" }.count, 1)
        let replies = frames.filter { $0["result"] != nil }
        XCTAssertEqual(replies.compactMap { $0["id"] as? Int }, [91, 92])
        XCTAssertEqual(
            replies.compactMap {
                (($0["result"] as? [String: Any])?["contentItems"] as? [[String: String]])?.first?["text"]
            }, ["Observed Sample", "Observed Other"])
    }

    func testOnlySimultaneousIdenticalSnapshotsShareTheirDesktopRead() async throws {
        let tools = try SkydiveTools(
            catalog: Data(
                #"[{"name":"desktop_snapshot","description":"Read","inputSchema":{"type":"object","properties":{"include_bounds":{"type":"boolean"}}}}]"#
                    .utf8))
        let duplicate = try nativeCall(72, key: "b", name: "desktop_snapshot", arguments: [:])
        let changed = try nativeCall(73, key: "c", name: "desktop_snapshot", arguments: ["include_bounds": true])
        let initial = try nativeCall(71, key: "a", name: "desktop_snapshot", arguments: [:])
        let fresh = try nativeCall(74, key: "d", name: "desktop_snapshot", arguments: [:])
        var reads = 0
        let (result, calls) = try await exchange(
            "Inspect", tools: tools, callbacks: [[started, initial, duplicate, changed], [], [], [fresh]],
            beforeMain: { client in
                client.desktopHost = { [weak client] token, name, _ in
                    XCTAssertEqual(name, "desktop_snapshot")
                    reads += 1
                    if reads == 1 {
                        let limit = ContinuousClock.now + .milliseconds(300)
                        while client?.hasQueuedSnapshot(after: token) != true && ContinuousClock.now < limit {
                            await Task.yield()
                        }
                    }
                    return ("view-\(reads)", nil, false)
                }
            })
        _ = try result.get()
        let replies = calls.filter { $0["result"] != nil }
        XCTAssertEqual(replies.compactMap { $0["id"] as? Int }, [71, 72, 73, 74])
        XCTAssertEqual(
            replies.compactMap {
                (($0["result"] as? [String: Any])?["contentItems"] as? [[String: String]])?.first?["text"]
            }, ["view-1", "view-1", "view-2", "view-3"])
    }

    func testOnlyTheMatchingSuccessfulScreenshotCanReturnOneWorkspaceImage() throws {
        let schema = Data(
            #"[{"name":"desktop_screenshot","description":"Capture","inputSchema":{"type":"object","properties":{"app":{"type":"string"}}}}]"#
                .utf8)
        let png = try XCTUnwrap(
            Data(
                base64Encoded:
                    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        for name in ["desktop_launch", "desktop_screenshot"] {
            let tools = try SkydiveTools(catalog: name == "desktop_launch" ? catalog : schema)
            var bridge = try SkydiveNativeTools(tools.plannerDefinitions)
            let frame = try nativeCall(72, key: "request", name: name)
            try bridge.receive(jsonObject(Data(frame.utf8)), thread: "test", turn: "run0")
            let token = try XCTUnwrap(bridge.waiting?.token)
            func resume(_ id: String, _ tool: String, _ image: Data, failed: Bool = false) throws -> [String: Any] {
                try bridge.resume(
                    token: id, name: tool, value: "Current view", failed: failed, workspace: .workspace(image))
            }
            if name == "desktop_launch" {
                XCTAssertThrowsError(try resume(token, name, png))
                continue
            }
            XCTAssertThrowsError(try resume("stale", name, png))
            XCTAssertThrowsError(try resume(token, "desktop_launch", png))
            XCTAssertThrowsError(try resume(token, name, png, failed: true))
            XCTAssertThrowsError(try resume(token, name, Data("not PNG".utf8)))
            XCTAssertThrowsError(
                try bridge.resume(
                    token: token, name: name, value: String(repeating: "a", count: 65537), failed: false, workspace: nil
                ))
            let reply = try resume(token, name, png)
            XCTAssertEqual(reply["id"] as? Int, 72)
            let body = try XCTUnwrap(reply["result"] as? [String: Any])
            XCTAssertEqual(body["success"] as? Bool, true)
            XCTAssertEqual(
                body["contentItems"] as? [[String: String]],
                [
                    ["type": "inputText", "text": "Current view"],
                    ["type": "inputImage", "imageUrl": "data:image/png;base64," + png.base64EncodedString()],
                ])
            XCTAssertNil(bridge.waiting)
            XCTAssertThrowsError(try resume(token, name, png))
        }
    }

    func testRefusedKeyCanReturnCurrentImageWithoutReportingSuccess() throws {
        let schema = Data(
            """
            [{"name":"desktop_press","description":"Press","inputSchema":{"type":"object",
            "properties":{"combo":{"type":"string"}},"required":["combo"]}}]
            """.utf8)
        var bridge = try SkydiveNativeTools(SkydiveTools(catalog: schema).plannerDefinitions)
        let frame = try nativeCall(72, key: "request", name: "desktop_press", arguments: ["combo": "cmd+f"])
        try bridge.receive(jsonObject(Data(frame.utf8)), thread: "test", turn: "run0")
        let call = try XCTUnwrap(bridge.waiting)
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        func resume(_ image: SkydiveHostImage, failed: Bool = true) throws -> [String: Any] {
            try bridge.resume(
                token: call.token, name: call.name, value: "Not executed. PROCESS_FOCUS refused",
                failed: failed, workspace: image)
        }
        XCTAssertThrowsError(try resume(.workspace(png)))
        XCTAssertThrowsError(try resume(.refusedKey(png), failed: false))
        XCTAssertThrowsError(try resume(.refusedKey(Data())))
        XCTAssertThrowsError(try resume(.displacedClick(png)))
        let reply = try resume(.refusedKey(png))
        let body = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(body["success"] as? Bool, false)
        let items = try XCTUnwrap(body["contentItems"] as? [[String: String]])
        XCTAssertEqual(items.compactMap { $0["type"] }, ["inputText", "inputImage"])
        XCTAssertNil(bridge.waiting)
    }

    func testUnknownAndStaleNativeRequestsNeverReachHost() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        for call in try [
            nativeCall(71, key: "unknown", name: "desktop_unregistered"),
            nativeCall(72, key: "old", turn: "previous"),
            nativeCall(73, key: "legacy", name: "command"),
        ] {
            let (result, frames) = try await exchange("Inspect", tools: tools, firstNotifications: [started, call])
            XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? SkydiveCodexIssue, .isolation) }
            XCTAssertFalse(frames.contains { $0["result"] != nil })
        }
    }

    func testDuplicateNativeCallIDCannotDispatchTwiceWithANewRPCID() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let (result, frames) = try await exchange(
            "Inspect", tools: tools,
            callbacks: [[started, try nativeCall(71, key: "same")], [try nativeCall(72, key: "same")]])
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? SkydiveCodexIssue, .isolation) }
        XCTAssertEqual(frames.filter { $0["result"] != nil }.compactMap { $0["id"] as? Int }, [71])
    }

    func testWarmedThreadDoesNotRewriteUserTextResemblingAReceipt() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let goal = "Open the requested app"
        let step = ["tool": "desktop_launch", "arguments": #"{"app":"示例"}"#, "observation": "Opened"]
        let receipt = try jsonText(["request": goal, "steps": [step]])
        let (result, calls) = try await exchange(
            goal, tools: tools, warm: true, more: [receipt, "Next request"])
        _ = try result.get()
        XCTAssertEqual(calls.filter { $0["method"] as? String == "thread/start" }.count, 1)
        let turns = try calls.filter { $0["method"] as? String == "turn/start" }.map {
            try XCTUnwrap($0["params"] as? [String: Any])
        }
        XCTAssertEqual(turns.count, 3)
        for turn in turns {
            XCTAssertEqual(turn["threadId"] as? String, "test")
            XCTAssertEqual(turn["approvalPolicy"] as? String, "never")
            XCTAssertEqual(turn["sandboxPolicy"] as? [String: String], ["type": "dangerFullAccess"])
        }
        let texts = try turns.map { try XCTUnwrap(($0["input"] as? [[String: String]])?.first?["text"]) }
        XCTAssertEqual(texts.first, goal)
        XCTAssertEqual(texts.dropFirst().first, receipt)
        XCTAssertEqual(texts.last, "Next request")
    }

    func testSelectedEffortAppliesToTheWarmThreadAndEveryTurn() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let (result, calls) = try await exchange("First", tools: tools, effort: .xhigh, warm: true, more: ["Next"])
        _ = try result.get()
        let starts = calls.filter { $0["method"] as? String == "thread/start" }
        XCTAssertEqual(starts.count, 1)
        let thread = try XCTUnwrap(starts.first?["params"] as? [String: Any])
        let config = try XCTUnwrap(thread["config"] as? [String: Any])
        XCTAssertEqual(config["model_reasoning_effort"] as? String, "xhigh")
        XCTAssertEqual(thread["serviceTier"] as? String, "fast")
        let turns = calls.filter { $0["method"] as? String == "turn/start" }
            .compactMap { $0["params"] as? [String: Any] }
        XCTAssertEqual(turns.compactMap { $0["effort"] as? String }, ["xhigh", "xhigh"])
        XCTAssertEqual(turns.compactMap { $0["serviceTier"] as? String }, ["fast", "fast"])
    }

    func testSelectedStandardTierModelReachesTheNativeThreadAndTurns() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let (result, calls) = try await exchange(
            "First", tools: tools, model: "another", requested: "another", fast: false,
            effort: .high, warm: true, more: ["Second"])
        _ = try result.get()
        let steps = calls.filter { ["thread/start", "turn/start"].contains($0["method"] as? String ?? "") }
            .compactMap { $0["params"] as? [String: Any] }
        XCTAssertEqual(steps.first?["model"] as? String, "another")
        XCTAssertEqual(steps.compactMap { $0["serviceTier"] as? String }, ["default", "default", "default"])
    }

    func testWarmupRejectsUnexpectedEffortBeforeSendingAnySpeech() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let (result, calls) = try await exchange("First", tools: tools, effort: .medium, openedEffort: .low)
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? SkydiveCodexIssue, .model) }
        XCTAssertEqual(calls.last?["method"] as? String, "thread/start")
    }

    func testWarmupRejectsUnexpectedModelBeforeSendingAnySpeech() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let (result, calls) = try await exchange("test", tools: tools, model: "other", warm: true)
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? SkydiveCodexIssue, .model) }
        XCTAssertEqual(calls.last?["method"] as? String, "thread/start")
    }

    func testCompactionLeavesTheNativeThreadInChargeOfHistory() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        let goal = "Continue the task"
        let step = ["tool": "desktop_launch", "arguments": #"{"app":"示例"}"#, "observation": "Opened"]
        let receipt = try jsonText(["request": goal, "steps": [step]])
        let next = try jsonText(["request": goal, "steps": [step, step]])
        let events = ["item/started", "item/completed"].map {
            #"{"method":"\#($0)","params":{"threadId":"test","turnId":"run0","item":{"id":"c","type":"contextCompaction"}}}"#
        }
        let legacy = #"{"method":"thread/compacted","params":{"threadId":"test","turnId":"run0"}}"#
        let cases: [([String], [String])] = [(events, []), ([legacy], []), ([], ["contextCompaction"])]
        for (notifications, types) in cases {
            let (result, calls) = try await exchange(
                goal, tools: tools, warm: true, more: [receipt, next],
                firstNotifications: notifications, firstItemTypes: types)
            _ = try result.get()
            XCTAssertEqual(calls.filter { $0["method"] as? String == "thread/start" }.count, 1)
            let texts = try calls.filter { $0["method"] as? String == "turn/start" }.map {
                let params = try XCTUnwrap($0["params"] as? [String: Any])
                XCTAssertEqual(params["threadId"] as? String, "test")
                return try XCTUnwrap((params["input"] as? [[String: String]])?.first?["text"])
            }
            XCTAssertEqual(Array(texts.prefix(2)), [goal, receipt])
            XCTAssertEqual(texts.last, next)
        }
    }

    func testNativeShellAndSearchStayInsideOneTurnWithoutHostTools() async throws {
        let tools = try SkydiveTools()
        let shell =
            #"{"type":"commandExecution","id":"s","command":"pwd","cwd":"/","source":"unifiedExecStartup","commandActions":[],"status":"completed","exitCode":0}"#
        let web = #"{"type":"webSearch","id":"w","query":"public documentation","action":{"type":"search"}}"#
        let events = [shell, web].flatMap { item in
            ["item/started", "item/completed"].map { method in
                #"{"method":"\#(method)","params":{"threadId":"test","turnId":"run0","item":\#(item)}}"#
            }
        }
        var activity: [SkydiveCodexActivity] = []
        let (result, calls) = try await exchange(
            "Inspect", tools: tools, firstNotifications: [started] + events,
            firstItemTypes: ["commandExecution", "webSearch"], report: { event, _ in activity.append(event) })
        _ = try result.get()
        XCTAssertEqual(activity.map(\.tool), [.shell, .shell, .search, .search])
        XCTAssertEqual(activity.map(\.state), [.started, .returned, .started, .returned])
        let thread = try XCTUnwrap(
            calls.first { $0["method"] as? String == "thread/start" }?["params"] as? [String: Any])
        XCTAssertEqual((thread["dynamicTools"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(calls.filter { $0["method"] as? String == "turn/start" }.count, 1)
        XCTAssertFalse(calls.contains { $0["result"] != nil })
    }

    func testPluginCannotStartACommandDuringAPlanningTurn() async throws {
        let plugin =
            #"{"method":"item/started","params":{"threadId":"test","item":{"type":"commandExecution","pluginId":"unrelated"}}}"#
        try await expectIsolatedTurn(notifications: [plugin])
    }

    func testCompletedTurnRejectsUnexpectedToolsAfterAllowedItems() async throws {
        try await expectIsolatedTurn(items: ["contextCompaction", "mcpToolCall"])
        try await expectIsolatedTurn(items: ["webSearch", "fileChange"])
    }

    private func expectIsolatedTurn(notifications: [String] = [], items: [String] = []) async throws {
        let (result, calls) = try await exchange(
            "test", tools: SkydiveTools(catalog: catalog), firstNotifications: notifications, firstItemTypes: items)
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? SkydiveCodexIssue, .isolation) }
        XCTAssertEqual(calls.filter { $0["method"] as? String == "turn/start" }.count, 1)
    }

    func testReadinessIssuesStopBeforeStartingAThread() async throws {
        let tools = try SkydiveTools(catalog: catalog)
        for issue in [SkydiveCodexIssue.signIn, .model, .isolation] {
            let (result, calls) = try await exchange("test", tools: tools, issue: issue)
            XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? SkydiveCodexIssue, issue) }
            XCTAssertFalse(calls.contains { $0["method"] as? String == "thread/start" })
        }
    }

    func testDisabledShellAndInheritedProjectInstructionsFailTheEffectiveConfigurationCheck() throws {
        for name in ["unified_exec", "shell_tool"] {
            var config = isolatedSkydiveConfiguration()
            var features = try XCTUnwrap(config["features"] as? [String: Bool])
            features[name] = false
            config["features"] = features
            XCTAssertThrowsError(try SkydiveCodexPolicy.validate(config))
        }
        var inherited = isolatedSkydiveConfiguration()
        inherited["project_doc_max_bytes"] = 1024
        XCTAssertThrowsError(try SkydiveCodexPolicy.validate(inherited))
    }

    private func exchange(
        _ text: String, tools: SkydiveTools, issue: SkydiveCodexIssue? = nil,
        approval: String = "never", sandbox: String = "dangerFullAccess", model: String = "gpt-6.1-terra",
        requested: String = "gpt-6.1-terra", fast: Bool = true,
        effort: SkydiveReasoningEffort = .low, openedEffort: SkydiveReasoningEffort? = nil,
        warm: Bool = false, more: [String] = [], firstNotifications: [String] = [], firstItemTypes: [String] = [],
        callbacks: [[String]] = [], report: SkydiveCodexReporter? = nil, beforeMainReplies: [[String]] = [],
        beforeMain: (@MainActor (IntentAgentConnection) async throws -> Void)? = nil
    ) async throws
        -> (Result<String, Error>, [[String: Any]])
    {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = root.appending(path: "intent-fixture")
        var config = isolatedSkydiveConfiguration()
        if issue == .isolation { config["web_search"] = "cached" }
        let configuration = try jsonText(config)
        let auth = issue == .signIn ? "null" : #""chatgpt""#
        let tier = fast ? "fast" : "default"
        let tiers = issue == .model || !fast ? "[]" : #"[{"id":"priority"}]"#
        let answer = callbacks.isEmpty ? #"ACTION {"tool":"desktop_launch","arguments":{"app":"示例"}}"# : "Finished"
        let item = try jsonText(["type": "agentMessage", "text": answer])
        func reply(_ index: Int, items: String = "[]") -> [String] {
            [
                #"{"method":"item/completed","params":{"threadId":"test","turnId":"run\#(index)","item":\#(item)}}"#,
                #"{"method":"turn/completed","params":{"threadId":"test","turn":{"id":"run\#(index)","status":"completed","items":\#(items)}}}"#,
            ]
        }
        let items = try jsonText(firstItemTypes.enumerated().map { ["type": $0.element, "id": String($0.offset)] })
        let final = reply(0, items: items)
        var script: [[String]] = [
            [#"{"id":1,"result":{}}"#], [],
            [#"{"id":2,"result":{"authMethod":\#(auth),"requiresOpenaiAuth":true}}"#],
            [
                #"{"id":3,"result":{"data":[{"model":"\#(requested)","serviceTiers":\#(tiers),"supportedReasoningEfforts":[{"reasoningEffort":"\#(effort.rawValue)"}]}]}}"#
            ],
            [#"{"id":4,"result":{"config":\#(configuration)}}"#],
            [
                #"{"id":5,"result":{"thread":{"id":"test"},"model":"\#(model)","approvalPolicy":"\#(approval)","sandbox":{"type":"\#(sandbox)"},"reasoningEffort":"\#((openedEffort ?? effort).rawValue)","serviceTier":"\#(tier)"}}"#
            ],
        ]
        script.append(contentsOf: beforeMainReplies)
        script.append(contentsOf: callbacks)
        script.append(firstNotifications + final)
        for index in more.indices {
            // A duplicate from an earlier turn must never settle the next one.
            script.append(Array(final.suffix(1)) + reply(index + 1))
        }
        try IntentAgentFixture.install(at: cli, responses: script)
        let client = IntentAgentConnection(
            kind: .codex, process: AgentProcess(wrapper: coreHelperURL()), timeout: 5, cwd: root
        ) { delay, expire in
            Task {
                try await Task.sleep(for: delay)
                expire()
            }
        }
        defer { client.close() }
        client.reportActivity = report
        try client.start(
            launch: .init(executable: cli.path, node: nil, searchPath: "/usr/bin:/bin"),
            environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"],
            skydive: .init(configTools: .dedicated, servers: ["mcp_servers.test.enabled=false"]),
            onExit: {})
        let selection = SkydiveCodexSelection(model: requested, effort: effort, fast: fast)
        let options = SkydiveCodexSession.options(for: selection)
        let instructions = try SkydiveCodexPolicy.planInstructions(definitions: tools.plannerDefinitions)
        let result = await Task {
            try await client.checkSkydive(selection)
            try await client.beginSkydivePlanning(
                options: options, instructions: instructions, definitions: tools.plannerDefinitions)
            if warm {
                try await client.beginSkydivePlanning(
                    options: options, instructions: instructions, definitions: tools.plannerDefinitions)
            }
            try await beforeMain?(client)
            if !callbacks.isEmpty, client.desktopHost == nil {
                client.desktopHost = { token, name, data in
                    XCTAssertTrue(token.hasPrefix("native-"))
                    XCTAssertEqual(name, "desktop_launch")
                    let args = try JSONDecoder().decode([String: String].self, from: data)
                    return ("Observed " + (try XCTUnwrap(args["app"])), nil, false)
                }
            }
            var answer = ""
            for (index, input) in ([text] + more).enumerated() {
                XCTAssertEqual(client.hasPlanningHistory, index > 0)
                answer = try await client.complete(options: options, instructions: instructions, messages: [input]).text
            }
            return answer
        }.result
        client.close()
        await client.finished?.value
        let arguments = try String(contentsOf: root.appending(path: "arguments"), encoding: .utf8)
        XCTAssertTrue(arguments.contains("mcp_servers.test.enabled=false"))
        XCTAssertTrue(arguments.contains("features.plugins=false"))
        XCTAssertTrue(arguments.contains("features.shell_tool=true"))
        XCTAssertTrue(arguments.contains("features.unified_exec=true"))
        XCTAssertTrue(arguments.contains("web_search=\"live\""))
        let calls = try Data(contentsOf: root.appending(path: "calls")).split(separator: 10)
        return (result, try calls.map { try jsonObject(Data($0)) })
    }
}
