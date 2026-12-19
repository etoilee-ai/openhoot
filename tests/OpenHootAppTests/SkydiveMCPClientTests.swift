import ApplicationServices
import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

struct SkydiveMCPClientTests {
    @MainActor @Test func editorPauseRetainsOnlyTheSameUnchangedDestinationWithoutExtendingTheClick() {
        let window = SkydiveLiveFrames.Window(pid: 42, id: 38, bounds: CGRect(x: 0, y: 0, width: 300, height: 400))
        let click = SkydiveWindowTyping(window: window, clicked: .now)
        let command = UUID()
        let focus = UUID()
        let pause = SkydiveWindowTyping.Pause(click: click, command: command, context: focus, revision: 3)
        #expect(pause.resume(command, context: focus, revision: 3)?.clicked == click.clicked)
        #expect(pause.resume(nil, context: focus, revision: 3) == nil)
        #expect(pause.resume(UUID(), context: focus, revision: 3) == nil)
        #expect(pause.resume(command, context: UUID(), revision: 3) == nil)
        #expect(pause.resume(command, context: focus, revision: 4) == nil)
    }

    @MainActor @Test func aRejectedRetargetCannotAuthorizeTypingAtThePreviousClick() {
        let host = SkydiveLiveFrames.Window(pid: 42, id: 38, bounds: CGRect(x: 0, y: 0, width: 300, height: 400))
        let target = SkydiveWindowTyping(window: host, clicked: .now)
        let type = SkydiveAction(target: "desktop_type")
        for name in ["desktop_mouse_click", "desktop_click", "desktop_focus_window", "desktop_batch"] {
            var click: SkydiveWindowTyping? = target
            #expect(SkydiveWindowTyping.take(&click, for: .init(target: name)) == nil)
            #expect(SkydiveWindowTyping.take(&click, for: type) == nil)
        }
        var click: SkydiveWindowTyping? = target
        for name in ["desktop_snapshot", "desktop_screenshot", "desktop_find"] {
            #expect(SkydiveWindowTyping.take(&click, for: .init(target: name)) == nil)
        }
        #expect(SkydiveWindowTyping.take(&click, for: type)?.window == host)
        #expect(SkydiveWindowTyping.take(&click, for: type) == nil)
    }

    @MainActor @Test func speechParksInputAndRevokesOnlyTheOldWriter() async {
        let server = SkydiveDesktopServer()
        let original = server.input
        server.speechBegan()
        #expect(!original.allowsInput)
        let waiting = Task { await original.wait() }
        await Task.yield()
        server.inputSettled(changed: false)
        #expect(await waiting.value)
        server.speechBegan()
        let press = Task { await original.wait() }
        await Task.yield()
        server.inputSettled(changed: true)
        #expect(await !press.value)
        #expect(server.input.allowsInput)
        let action = SkydiveAction(target: "desktop_press")
        let result = await SkydiveDesktop.perform(action, server: server, permit: original) { true }
        guard case .retryableObservation = result else {
            Issue.record("Expired input reached dispatch")
            return
        }
        let second = server.input
        server.resetTurn()
        #expect(!original.allowsInput && !second.allowsInput && server.input.allowsInput)
    }

    @MainActor @Test func keyTargetNarrowingPreservesArgumentsAndRespectsTheNativeSchema() throws {
        let window = SkydiveLiveFrames.Window(pid: 42, id: 38, bounds: CGRect(x: 0, y: 0, width: 300, height: 400))
        let fields: [String: Any] = ["app": "Editor", "combo": "cmd+f", "force": false]
        func catalog(supportsWindow: Bool) throws -> SkydiveMCPCatalog {
            var properties = ["combo": ["type": "string"], "app": ["type": "string"], "force": ["type": "boolean"]]
            if supportsWindow { properties["window_id"] = ["type": "string"] }
            let schema: [String: Any] = ["type": "object", "properties": properties, "required": ["combo"]]
            let data = try JSONSerialization.data(withJSONObject: [
                ["name": "desktop_press", "description": "Press", "inputSchema": schema] as [String: Any]
            ])
            return try SkydiveMCPCatalog(data)
        }
        let current = try catalog(supportsWindow: true)
        let old = try catalog(supportsWindow: false)
        let data = try #require(SkydiveDesktopServer.focusedKeyArguments(fields, window: window, catalog: current))
        let args = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(args["window_id"] as? String == "w-38" && args["app"] == nil)
        #expect(args["combo"] as? String == "cmd+f" && args["force"] as? Bool == false)
        #expect(SkydiveDesktopServer.focusedKeyArguments(fields, window: window, catalog: old) == nil)
        var explicit = fields
        explicit["window_id"] = "w-99"
        #expect(SkydiveDesktopServer.focusedKeyArguments(explicit, window: window, catalog: current) == nil)
    }

    @Test func escapeRequiresAnExactExecutableAndTheCurrentServerFamily() {
        let cli = URL(fileURLWithPath: "/Bundle/Contents/MacOS/agent-desktop")
        let helper = "/Bundle/Contents/MacOS/agent-desktop-macos-helper"
        let processes: [Int32: (parent: Int32, path: String)] = [
            20: (10, cli.path), 21: (20, cli.path), 22: (21, helper), 23: (20, helper),
            30: (10, cli.path), 31: (30, cli.path), 32: (31, helper),
            40: (20, "/Other/agent-desktop"), 41: (40, helper), 42: (21, "/Other/agent-desktop-macos-helper"),
            50: (20, "/usr/bin/other"), 51: (50, helper), 52: (99, helper),
        ]
        func owned(_ source: Int32, server: Int32 = 20) -> Bool {
            SkydiveMCPClient.ownsKeySource(source, server: server, cli: cli) { processes[$0] }
        }
        for pid: Int32 in [20, 21, 22, 23] { #expect(owned(pid)) }
        for pid: Int32 in [-1, 0, 30, 31, 32, 40, 41, 42, 50, 51, 52, 99] { #expect(!owned(pid)) }
        #expect(!owned(21, server: 0))
        #expect(owned(32, server: 30))
    }

    @MainActor @Test func aClientWithoutLiveServersOnlyRecognizesItsOwnTaggedEscape() {
        let client = SkydiveMCPClient()
        #expect(!client.generatedEscape(sourcePID: 0))
        #expect(!client.generatedEscape(sourcePID: ProcessInfo.processInfo.processIdentifier))
        #expect(client.generatedEscape(sourcePID: getpid(), tag: SkydiveWindowKey.escapeTag))
        #expect(!client.generatedEscape(sourcePID: 0, tag: SkydiveWindowKey.escapeTag))
        #expect(!client.generatedEscape(sourcePID: getpid() + 1, tag: SkydiveWindowKey.escapeTag))
    }

    @MainActor @Test func ongoingWorkStaysOnReferencesWithinTheForegroundWindow() {
        #expect(SkydiveDesktopServer.inCurrentWindow("desktop_snapshot", fields: ["compact": true]))
        #expect(SkydiveDesktopServer.inCurrentWindow("desktop_type", fields: ["ref_id": "@s123:e2", "text": "123"]))
        #expect(SkydiveDesktopServer.inCurrentWindow("desktop_drag", fields: ["from": "@s123:e1", "to": "@s123:e2"]))
        #expect(!SkydiveDesktopServer.inCurrentWindow("desktop_click", fields: [:]))
        #expect(!SkydiveDesktopServer.inCurrentWindow("desktop_snapshot", fields: ["app": "other"]))
        #expect(!SkydiveDesktopServer.inCurrentWindow("desktop_drag", fields: ["from_xy": "1,2", "to_xy": "3,4"]))
        #expect(!SkydiveDesktopServer.inCurrentWindow("desktop_press", fields: ["combo": "return"]))
        #expect(!SkydiveDesktopServer.inCurrentWindow("desktop_launch", fields: ["app": "other"]))
    }

    private let body: [String: Any] = ["ok": true, "command": "version", "data": ["version": "1.4.1"]]

    @Test func validatesEveryReplyAgainstThePendingRequest() throws {
        let result = try SkydiveMCPResponse.result(
            Data("{\"jsonrpc\":\"2.0\",\"id\":\"a\",\"result\":{}}\n".utf8), id: "a")
        #expect(result.isEmpty)
        for invalid in [
            #"{"jsonrpc":"2.0","id":"b","result":{}}"#,
            #"{"jsonrpc":"2.0","id":1,"result":{}}"#,
            #"{"jsonrpc":"2.0","result":{}}"#,
            #"{"jsonrpc":"1.0","id":"a","result":{}}"#,
            #"{"jsonrpc":"2.0","id":"a","error":{"code":-32602}}"#,
            #"{"jsonrpc":"2.0","id":"a","result":[]}"#,
            "{}\n{}", "malformed",
        ] {
            #expect(throws: (any Error).self) { try SkydiveMCPResponse.result(Data((invalid + "\n").utf8), id: "a") }
        }
    }

    private func rejected(
        _ code: String, delivery: String = "not_delivered", cause: String = "",
        retry: String? = nil, started: Any? = nil, extra: [String: Any] = [:]
    ) -> any Error {
        var disposition = ["delivery": delivery]
        disposition["retry"] = retry
        var details = extra
        details["cause"] = cause
        details["physical_delivery_started"] = started
        let failure: [String: Any] = [
            "code": code, "message": "private diagnostic", "details": details, "disposition": disposition,
        ]
        do {
            _ = try SkydiveMCPResponse.envelope([
                "isError": true, "structuredContent": ["ok": false, "error": failure],
            ])
            Issue.record("Accepted a failed tool result")
            return CancellationError()
        } catch { return error }
    }

    @MainActor @Test func protectedShortcutOnlyReopensPlanningForAnExactPreflightRefusal() {
        func press(
            tool: String = "desktop_press", combo: String = "cmd+q", force: Bool = false,
            changes: [String: Any] = [:]
        ) -> SkydiveOutcome {
            var failure: [String: Any] = [
                "code": "POLICY_DENIED", "message": "Key combo 'cmd+q' is blocked for safety; pass --force to override",
                "suggestion": "Pass --force only if the user asked for this key combo",
                "recovery": ["strategy": "request_explicit_policy_then_retry_original"],
                "disposition": ["delivery": "not_delivered", "retry": "safe"],
            ]
            failure.merge(changes) { _, new in new }
            let body: [String: Any] = ["ok": false, "version": "2.7", "command": "press", "error": failure]
            do {
                _ = try SkydiveMCPResponse.envelope(
                    ["isError": true, "structuredContent": body], tool: tool,
                    arguments: ["combo": combo, "force": force])
                Issue.record("Accepted a failed shortcut")
                return .verified("")
            } catch { return SkydiveDesktopServer.inputFailure(error, action: .init(target: tool)) }
        }
        guard case .retryableObservation(let reason) = press() else {
            Issue.record("A blocked keyboard shortcut must leave room for another permitted action")
            return
        }
        #expect(reason.hasPrefix("SHORTCUT_BLOCKED ") && !reason.contains("cmd+q") && !reason.contains("--force"))
        let denied = SkydiveOutcome.blocked(MCPRefusal.policy.message)
        #expect(press(tool: "desktop_batch") == denied)
        #expect(press(combo: "return") == denied)
        #expect(press(force: true) == denied)
        #expect(press(changes: ["message": "private policy"]) == denied)
        #expect(press(changes: ["suggestion": "private suggestion"]) == denied)
        #expect(press(changes: ["details": ["physical_delivery_started": true]]) == denied)
        #expect(press(changes: ["disposition": ["delivery": "not_delivered", "retry": "unsafe"]]) == denied)
        #expect(press(changes: ["code": "PERM_DENIED"]) == .blocked(MCPRefusal.permission.message))
        #expect(!(rejected("SHORTCUT_BLOCKED") is MCPRefusal))
    }

    @Test func processFocusRequiresAnExactUndeliveredPressReceipt() {
        typealias Object = [String: Any]
        func classify(
            tool: String? = "desktop_press", body: Object = [:], failure: Object = [:],
            details: Object = [:], disposition: Object = [:]
        ) -> (any Error) {
            let checks: Object = ["check": "process_focus", "physical_delivery_started": false]
            let delivery: Object = ["delivery": "not_delivered", "retry": "safe"]
            let rejection: Object = [
                "code": "ACTION_FAILED", "message": "Application has no verified focused element for keyboard delivery",
                "details": checks.merging(details) { _, new in new },
                "disposition": delivery.merging(disposition) { _, new in new },
            ]
            let receipt: Object = [
                "version": "2.7", "ok": false, "command": "press",
                "error": rejection.merging(failure) { _, new in new },
            ]
            let reply = Result {
                try SkydiveMCPResponse.envelope(
                    ["isError": true, "structuredContent": receipt.merging(body) { _, new in new }], tool: tool)
            }
            if case .failure(let reason) = reply { return reason }
            Issue.record("A refused press must not succeed")
            return CancellationError()
        }
        #expect(classify() as? MCPRefusal == .processFocus)
        #expect(classify(failure: ["suggestion": "Check focus"]) as? MCPRefusal == .processFocus)
        #expect(MCPRefusal(rawValue: MCPRefusal.processFocus.rawValue) == nil)
        #expect(MCPRefusal(failure: ["code": MCPRefusal.processFocus.rawValue]) == nil)
        for batch in [false, true] {
            #expect(
                MCPRefusal.processFocus.canReviseProposal(batch: batch)
                    == MCPRefusal.actionFailed.canReviseProposal(batch: batch))
        }
        for other in [
            classify(tool: nil), classify(tool: "desktop_batch"), classify(tool: "desktop_type"),
            classify(body: ["version": "2.8"]), classify(body: ["command": "type"]), classify(body: ["data": [:]]),
            classify(failure: ["message": "Other"]), classify(failure: ["code": "TIMEOUT"]),
            classify(failure: ["code": MCPRefusal.processFocus.rawValue]), classify(failure: ["nested": true]),
            classify(failure: ["details": ["check": "process_focus"]]), classify(details: ["check": "focus"]),
            classify(failure: ["disposition": ["delivery": "not_delivered"]]),
            classify(disposition: ["extra": "unknown"]), classify(details: ["extra": true]),
        ] {
            #expect(other as? MCPRefusal != .processFocus)
        }
        for conflict in [
            classify(disposition: ["delivery": "delivered_unverified"]), classify(disposition: ["retry": "unsafe"]),
            classify(details: ["physical_delivery_started": true]), classify(details: ["physical_delivery_started": 0]),
            classify(details: ["typed_keystrokes": 1]), classify(details: ["after_action": ["action": "press"]]),
        ] {
            #expect(conflict is MCPUnconfirmedFailure)
            #expect((conflict as? MCPUnconfirmedFailure)?.reason == .actionFailed)
        }
    }

    @MainActor @Test func typingPreflightCanOnlyBeRecoveredForTheOriginalUnpacedCommand() throws {
        let message = "Target element did not become focused before keyboard delivery"
        func receipt(
            _ message: String, version: String = "2.7", command: String = "type", tool: String = "desktop_type",
            details: [String: Any]? = nil, paced: Bool = false, code: String = "TIMEOUT",
            delivery: String = "delivered_unverified"
        ) throws -> SkydiveOutcome {
            var args: [String: Any] = ["ref_id": "@abc:e1", "text": "a🎵b"]
            if paced { args["interval_ms"] = 5 }
            var failure: [String: Any] = [
                "code": code, "message": message, "disposition": ["delivery": delivery, "retry": "unsafe"],
            ]
            failure["details"] = details
            let body: [String: Any] = ["ok": false, "version": version, "command": command, "error": failure]
            let action = SkydiveAction(target: tool, arguments: try JSONSerialization.data(withJSONObject: args))
            do {
                _ = try SkydiveMCPResponse.envelope(
                    ["isError": true, "structuredContent": body], tool: tool, arguments: args)
                Issue.record("Accepted a failed type request")
                return .verified("")
            } catch { return SkydiveDesktopServer.inputFailure(error, action: action) }
        }
        guard case .focusOnly(let reason) = try receipt(message) else {
            Issue.record("Keyboard preparation did not dispatch the text")
            return
        }
        #expect(!reason.contains(message))
        let state: [String: Any] = ["role": "textfield", "value": "private", "states": ["focused"]]
        let inspected: [String: Any] = ["post_state": state, "postcondition_satisfied": false]
        #expect(try receipt(message, details: inspected) == .focusOnly(reason))
        let mismatch: [String: Any] = [
            "kind": "post_action_verification", "post_state": state,
            "after_action": [
                "action": "type", "disposition": ["delivery": "delivered_unverified", "retry": "unsafe"],
            ] as [String: Any],
        ]
        #expect(
            try receipt("private", details: mismatch, code: "ACTION_FAILED")
                == .partialInput(confirmed: nil, requested: 4))
        let drop: [String: Any] = [
            "typing": ["echo": "dropped", "confirmed_units": 1, "chunks": 2] as [String: Any],
            "confirmed_units": 1, "requested_units": 4,
        ]
        #expect(
            try receipt("private", details: drop, code: "TEXT_DROPPED") == .partialInput(confirmed: 1, requested: 4))
        var wrongLength = drop
        wrongLength["requested_units"] = 3
        var conflicting = drop
        conflicting["confirmed_units"] = true
        for result in try [
            receipt(message, details: ["post_state": state, "postcondition_satisfied": true]),
            receipt(message, details: ["post_state": state, "postcondition_satisfied": 0]),
            receipt(message, details: ["post_state": state, "after_action": ["action": "type"]]),
            receipt(message, details: mismatch), receipt("private", details: mismatch, code: "PERM_DENIED"),
            receipt(message, paced: true), receipt(message, tool: "desktop_batch"),
            receipt(message, command: "press"), receipt(message, version: "3.0"),
            receipt(message, details: ["typed_keystrokes": 1]), receipt(message + " more"),
            receipt(message, details: ["preparatory_scroll": true]), receipt(message, delivery: "delivery_uncertain"),
            receipt(message, details: ["physical_delivery_started": true]), receipt(message, code: "ACTION_FAILED"),
            receipt("private", details: wrongLength, code: "TEXT_DROPPED"),
            receipt("private", details: conflicting, code: "TEXT_DROPPED"),
            receipt("private", tool: "desktop_press", details: drop, code: "TEXT_DROPPED"),
        ] {
            guard case .uncertain = result else {
                Issue.record("Unexpected write authorization for a conflicting receipt")
                continue
            }
        }
    }

    @Test func focusFailureCannotHidePartialInputOrAChangedSurface() {
        let progress: [[String: Any]] = [
            ["typed_keystrokes": 2], ["delivered_chunks": 1], ["confirmed_units": 1],
            ["typing": ["chunks": 1, "confirmed_units": 0]], ["preparatory_scroll": "may_have_changed_view"],
            ["after_action": ["action": "type"]], ["postcondition_satisfied": true],
            ["typed_keystrokes": false], ["delivered_chunks": "0"],
        ]
        for var details in progress {
            details["kind"] = "focus_verification"
            for delivery in ["delivered_unverified", "not_delivered"] {
                let error = rejected("TIMEOUT", delivery: delivery, started: false, extra: details)
                #expect((error as? MCPUnconfirmedFailure)?.focusOnly == false)
                #expect(!SkydiveMCPResponse.canRefineObservation(error))
            }
        }
        let clean = rejected(
            "TIMEOUT", delivery: "delivered_unverified", started: false,
            extra: ["kind": "focus_verification", "delivered_chunks": 0])
        #expect((clean as? MCPUnconfirmedFailure)?.focusOnly == true)
    }

    @Test func targetDiagnosticsUseOnlyNamedChecksAndNeverEchoScreenText() {
        let cases: [(String, String, MCPRefusal)] = [
            ("visible", "fail", .targetHidden), ("stable", "unknown", .targetUnstable),
            ("enabled", "fail", .targetDisabled), ("editable", "fail", .targetNotEditable),
            ("supported_action", "fail", .targetActionUnsupported), ("receives_events", "unknown", .targetHitUnknown),
            ("receives_events", "fail", .targetOccluded),
        ]
        for (check, status, expected) in cases {
            var entry: [String: Any] = ["check": check, "status": status, "reason": "private diagnostic"]
            if expected == .targetOccluded { entry["occluder"] = ["name": "private label"] }
            let report: [String: Any] = [
                "actionable": false, "checks": [["check": "visible", "status": "pass"], entry],
            ]
            let failures: [(String, [String: Any])] = [
                ("ACTION_FAILED", report),
                (
                    "TIMEOUT",
                    ["kind": "actionability_timeout", "last_report": ["phase": "preflight", "report": report]]
                ),
                ("TIMEOUT", ["refusal": ["code": "ACTION_FAILED", "details": report]]),
            ]
            for (code, details) in failures {
                let error = rejected(code, extra: details)
                #expect(error as? MCPRefusal == expected)
                #expect(!SkydiveMCPResponse.readFailure(error).contains("private"))
                #expect(SkydiveMCPResponse.canRefineObservation(error))
                #expect(!expected.canReviseProposal(batch: true))
            }
            #expect(!(rejected(expected.rawValue) is MCPRefusal))
        }
    }

    @Test func targetChecksCannotOverridePermissionOrDeliveryDecisions() {
        let mixed: [String: Any] = [
            "check": "receives_events", "status": "unknown", "hit_test": ["occluded": 2, "unknown": 3],
        ]
        let report: [String: Any] = ["checks": [mixed]]
        #expect(rejected("ACTION_FAILED", extra: report) as? MCPRefusal == .targetOccluded)
        let finalHit = ["occluder_role": "private role", "occluder_name": "private label"]
        #expect(rejected("ACTION_FAILED", extra: finalHit) as? MCPRefusal == .targetOccluded)
        #expect(rejected("ACTION_FAILED", extra: ["covering_window": "w-42"]) as? MCPRefusal == .targetOccluded)
        #expect(rejected("PERM_DENIED", extra: report) as? MCPRefusal == .permission)
        #expect(rejected("POLICY_DENIED", extra: report) as? MCPRefusal == .policy)
        let refused = ["refusal": ["code": "PERM_DENIED", "details": report] as [String: Any]]
        #expect(rejected("TIMEOUT", extra: refused) as? MCPRefusal == .permission)
        let policy = ["check": "policy", "status": "fail"]
        #expect(rejected("ACTION_FAILED", extra: ["checks": [mixed, policy]]) as? MCPRefusal == .policy)
        #expect(!(rejected("ACTION_FAILED", started: true, extra: report) is MCPRefusal))
        #expect(!(rejected("TIMEOUT", delivery: "delivery_uncertain", extra: report) is MCPRefusal))
        #expect(!(rejected("ACTION_NOT_SUPPORTED", retry: "unsafe", extra: report) is MCPRefusal))
        let resolver = ["last_report": ["phase": "resolve", "report": report] as [String: Any]]
        #expect(rejected("TIMEOUT", extra: resolver) as? MCPRefusal == .timeout)
        #expect(
            rejected("ACTION_FAILED", extra: ["checks": [["check": "visible", "status": "pass"]]]) as? MCPRefusal
                == .actionFailed)
    }

    @Test @MainActor func interceptedPointerCanReplanOnlyBeforeASingleMouseDown() {
        func result(
            _ extra: [String: Any] = [:], tool: String = "desktop_click", delivery: String = "delivered_unverified",
            arguments: [String: Any] = ["ref_id": "@s1:e7"], version: String = "2.7"
        ) -> SkydiveOutcome {
            var details: [String: Any] = [
                "physical_delivery_started": false, "occluder_role": "group", "occluder_name": "private label",
            ]
            details.merge(extra) { _, new in new }
            let error: [String: Any] = [
                "code": "ACTION_FAILED",
                "message": "Physical input point is intercepted by another accessibility element",
                "details": details, "disposition": ["delivery": delivery, "retry": "unsafe"],
            ]
            let body: [String: Any] = ["version": version, "ok": false, "command": "click", "error": error]
            do {
                _ = try SkydiveMCPResponse.envelope(
                    ["isError": true, "structuredContent": body], tool: tool, arguments: arguments)
                Issue.record("Accepted an intercepted click")
                return .verified("")
            } catch { return SkydiveDesktopServer.inputFailure(error, action: .init(target: tool)) }
        }
        guard case .retryableObservation(let message) = result() else {
            Issue.record("A cursor move alone must not lock the task")
            return
        }
        #expect(message.hasPrefix("TARGET_OCCLUDED ") && !message.contains("private label"))
        for outcome in [
            result(["physical_delivery_started": true]), result(["physical_delivery_started": 0]),
            result(["after_action": ["action": "click"]]), result(["preparatory_scroll": "may_have_changed_view"]),
            result(delivery: "delivery_uncertain"), result(arguments: ["ref_id": "@s1:e7", "count": 2]),
            result(tool: "desktop_batch"), result(version: "2.8"),
        ] {
            guard case .uncertain = outcome else {
                Issue.record("Ambiguous dispatch must remain protected")
                continue
            }
        }
    }

    @Test func focusOnlyRequiresExplicitEvidenceThatPhysicalInputNeverStarted() {
        for (physical, delivery, expected) in [
            (false as Any, "delivered_unverified", true), (true as Any, "delivered_unverified", false),
            (0 as Any, "delivered_unverified", false), (false as Any, "unknown", false),
            (false as Any, "delivery_uncertain", false),
        ] {
            let failure: [String: Any] = [
                "code": "TIMEOUT", "disposition": ["delivery": delivery],
                "details": ["kind": "focus_verification", "physical_delivery_started": physical],
            ]
            do {
                _ = try SkydiveMCPResponse.envelope([
                    "isError": true, "structuredContent": ["ok": false, "error": failure],
                ])
                Issue.record("A timeout is not proof of success")
            } catch {
                #expect((error as? MCPUnconfirmedFailure)?.focusOnly == expected)
            }
        }
    }

    @Test func classifiesOnlyKnownUndeliveredErrorsAndNeverEchoesDiagnosticText() {
        let cases: [(String, MCPRefusal, Bool)] = [
            ("APP_NOT_FOUND", .missingApp, true), ("WINDOW_NOT_FOUND", .missingWindow, true),
            ("PERM_DENIED", .permission, false), ("POLICY_DENIED", .policy, false),
            ("STALE_REF", .staleRef, true), ("SNAPSHOT_NOT_FOUND", .missingSnapshot, true),
            ("AMBIGUOUS_TARGET", .ambiguous, true), ("TIMEOUT", .timeout, true),
            ("APP_UNRESPONSIVE", .unresponsive, true), ("ELEMENT_NOT_FOUND", .missingElement, true),
            ("INVALID_ARGS", .invalidArguments, true), ("TREE_TOO_LARGE", .treeTooLarge, true),
        ]
        for (code, reason, refinable) in cases {
            let error = rejected(code)
            #expect(error as? MCPRefusal == reason)
            #expect(SkydiveMCPResponse.readFailure(error) == reason.message)
            #expect(SkydiveMCPResponse.canRefineObservation(error) == refinable)
            #expect(!reason.message.contains("private diagnostic"))
        }
        #expect(rejected("TIMEOUT", cause: "traversal_limit") as? MCPRefusal == .treeTooLarge)
        #expect(rejected("TIMEOUT", cause: "unreadable_elements") as? MCPRefusal == .unreadable)
        for delivery in ["unknown", "delivery_uncertain", "delivered_unverified", "delivered_verified"] {
            let error = rejected("TIMEOUT", delivery: delivery)
            #expect(!(error is MCPRefusal))
            #expect(!SkydiveMCPResponse.canRefineObservation(error))
            #expect(SkydiveMCPResponse.readFailure(error) == MCPRefusal.timeout.message)
        }
        #expect(MCPRefusal.invalidArguments.canReviseProposal(batch: false))
        #expect(MCPRefusal.missingApp.canReviseProposal(batch: false))
        #expect(!(rejected("INVALID_ARGS", delivery: "unknown") is MCPRefusal))
        let unknown = rejected("private code")
        #expect(!(unknown is MCPRefusal))
        #expect(!SkydiveMCPResponse.canRefineObservation(unknown))
        #expect(!SkydiveMCPResponse.readFailure(unknown).contains("private"))
    }

    @MainActor @Test func ordinaryReadsCanReconsiderMissingTargetsButCannotCrossFocusOrPermissionBoundaries() {
        for tool in ["desktop_find", "desktop_snapshot", "desktop_get", "desktop_list_windows"] {
            let action = SkydiveAction(target: tool)
            let bound = SkydiveAction(target: tool, focusID: UUID())
            for reason in [MCPRefusal.missingWindow, .missingApp, .ambiguous, .unsupported] {
                let error = rejected(reason.rawValue)
                let reply = SkydiveDesktopServer.readFailure(error, action: action)
                #expect(reply == .retryableObservation(reason.rawValue + " " + reason.message))
                #expect(SkydiveDesktopServer.readFailure(error, action: bound) == .blocked(reason.message))
            }
            for reason in [MCPRefusal.permission, .policy] {
                let error = rejected(reason.rawValue)
                #expect(SkydiveDesktopServer.readFailure(error, action: action) == .blocked(reason.message))
            }
            let unknown = rejected("WINDOW_NOT_FOUND", delivery: "unknown")
            #expect(
                SkydiveDesktopServer.readFailure(unknown, action: action) == .blocked(MCPRefusal.missingWindow.message))
        }
    }

    @MainActor @Test func onlyIndividualUndeliveredInputCanRecoverFromTransientFailures() {
        let single = SkydiveAction(target: "desktop_click")
        let ongoing = SkydiveAction(target: single.target, continuousID: UUID())
        let batch = SkydiveAction(target: "desktop_batch")
        let failures: [(String, String, MCPRefusal)] = [
            ("ACTION_FAILED", "", .actionFailed), ("APP_UNRESPONSIVE", "", .unresponsive),
            ("TIMEOUT", "", .timeout), ("TREE_TOO_LARGE", "", .treeTooLarge),
            ("TIMEOUT", "traversal_limit", .treeTooLarge), ("TIMEOUT", "unreadable_elements", .unreadable),
        ]
        for (code, cause, reason) in failures {
            let error = rejected(code, cause: cause, retry: "safe", started: false)
            let outcome = SkydiveDesktopServer.inputFailure(error, action: single)
            #expect(outcome == .retryableObservation(reason.rawValue + " " + reason.message))
            #expect(SkydiveDesktopServer.inputFailure(error, action: ongoing) == .blocked(reason.message))
            #expect(SkydiveDesktopServer.inputFailure(error, action: batch) == .blocked(reason.message))
        }
        for reason in [MCPRefusal.permission, .policy] {
            let error = rejected(reason.rawValue, retry: "unsafe")
            #expect(SkydiveDesktopServer.inputFailure(error, action: single) == .blocked(reason.message))
        }
    }

    @MainActor @Test func conflictingOrMissingDeliveryEvidenceNeverReopensInput() {
        let action = SkydiveAction(target: "desktop_click")
        let errors: [any Error] = [
            URLError(.timedOut), rejected("TIMEOUT", delivery: "unknown"),
            rejected("ACTION_FAILED", delivery: "delivered_unverified"),
            rejected("TIMEOUT", retry: "unsafe"), rejected("TIMEOUT", started: true),
            rejected("TIMEOUT", started: 0), rejected("TIMEOUT", started: "false"),
        ]
        for error in errors {
            guard case .uncertain = SkydiveDesktopServer.inputFailure(error, action: action) else {
                Issue.record("An unconfirmed action must stay read-only")
                continue
            }
        }
    }

    private func controls(_ data: [String: Any], command: String = "find", single: Bool = false) throws
        -> SkydiveMCPControls
    {
        let bytes = try JSONSerialization.data(withJSONObject: ["ok": true, "command": command, "data": data])
        return try SkydiveMCPControls(bytes, command: command, pid: 123, single: single)
    }

    @Test func aFindRefNeedsAnExplicitClickActionOnTheSameWindow() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let directory = home.appending(path: "snapshots/abc")
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let cache = PointerGeometry.Snapshot(home: home, session: nil)
        let window = SkydiveLiveFrames.Window(pid: 123, id: 7, bounds: CGRect(x: 0, y: 0, width: 400, height: 200))
        let data = Data(
            #"{"ok":true,"command":"find","data":{"snapshot_id":"abc","total_matches":1,"matches":[{"role":"button","name":"Next","ref_id":"@abc:e1","interactive":true}]}}"#
                .utf8)
        for (pid, id, action) in [(123, 7, "Click"), (321, 7, "Click"), (123, 8, "Click"), (123, 7, "SetFocus")] {
            let node: [String: Any] = [
                "pid": pid, "source_window_id": "w-\(id)", "role": "button", "available_actions": [action],
            ]
            try JSONSerialization.data(withJSONObject: ["inner": ["@e1": node]]).write(
                to: directory.appending(path: "refmap.json"))
            let result = try SkydiveMCPControls(data, command: "find", pid: 123, frontWindow: window, snapshot: cache)
            let eligible = pid == 123 && id == 7 && action == "Click"
            #expect(result.canPressButton(["ref_id": "@abc:e1"], in: window) == eligible)
            #expect(!result.canPressButton(["ref_id": "@abc:e1"], in: nil))
            #expect(!result.canPressButton(["ref_id": "@abc:e1", "click_count": 2], in: window))
        }
    }

    @Test func countSingleAndLimitedResultsKeepOnlyVisibleReferencesAndNeverImplyUniqueness() throws {
        let button: [String: Any] = [
            "role": "button", "name": "Search", "ref_id": "@abc:e1", "value": "private contents",
            "interactive": true, "path": ["window", "toolbar"],
        ]
        let window = SkydiveLiveFrames.Window(pid: 123, id: 7, bounds: CGRect(x: 0, y: 0, width: 400, height: 200))
        let selected = try controls(["snapshot_id": "abc", "match": button], single: true)
        #expect(selected.outcome == .verified("@abc:e1 button Search"))
        #expect(selected.labels == ["@abc:e1": "Search"])
        #expect(!selected.canPressButton(["ref_id": "@abc:e1"], in: window))
        let count = try controls(["count": 42])
        guard case .verified(let result) = count.outcome else {
            Issue.record("Expected a count")
            return
        }
        #expect(result.contains("42"))
        #expect(count.labels.isEmpty)
        let limited = try controls(["snapshot_id": "abc", "matches": [button], "total_matches": 9, "truncated": true])
        guard case .verified(let summary) = limited.outcome else {
            Issue.record("Expected a partial list")
            return
        }
        #expect(summary.hasPrefix("@abc:e1 button Search\n"))
        #expect(!summary.contains("private contents"))
        let exact = try controls(["snapshot_id": "abc", "matches": [button], "total_matches": 1, "truncated": false])
        #expect(exact.labels == selected.labels)
        var content = button
        content["path"] = ["window", "table", "row"]
        let nested = try controls(["snapshot_id": "abc", "matches": [content], "total_matches": 1, "truncated": false])
        #expect(nested.labels == selected.labels)
    }

    @Test func distinguishesAnEmptyOrIncompleteObservationFromAnUnprovenWindow() throws {
        let empty = try controls([
            "matches": [], "total_matches": 0, "truncated": false, "roles_present": ["row", "private data"],
        ])
        guard case .retryableObservation(let message) = empty.outcome else {
            Issue.record("Expected new search criteria")
            return
        }
        #expect(message.contains("row") && !message.contains("private data"))
        let unreadable = try controls(["complete": false, "truncated": true], command: "snapshot")
        let notActionable = try controls([
            "matches": [["role": "text", "name": "private data"]], "total_matches": 1, "truncated": false,
        ])
        let none = try controls(["match": NSNull()], single: true)
        for item in [none, unreadable, notActionable] {
            guard case .retryableObservation(let message) = item.outcome else {
                Issue.record("Expected a recoverable read")
                return
            }
            #expect(!message.contains("private data"))
            #expect(item.labels.isEmpty)
        }
        let unknown = try controls(["complete": false, "identity_unproven": true], command: "snapshot")
        guard case .blocked = unknown.outcome else {
            Issue.record("Unverified target must stop")
            return
        }
        #expect(unknown.labels.isEmpty)
        #expect(throws: (any Error).self) { try controls(["unexpected": "value"]) }
    }

    @Test func onlyPublishesRefsThatFitTheSummaryInNativeOrder() throws {
        let nodes = (1...80).map { ["role": "button", "name": "Test \($0)", "ref_id": "@abc:e\($0)"] }
        let batch = try controls(["snapshot_id": "abc", "matches": nodes, "total_matches": 80, "truncated": false])
        guard case .verified(let text) = batch.outcome else {
            Issue.record("Expected a control list")
            return
        }
        #expect(text.hasPrefix("@abc:e1 button Test 1\n@abc:e2 button Test 2"))
        #expect(batch.labels.count == 60)
        #expect(batch.labels["@abc:e61"] == nil)
        #expect(!text.contains("@abc:e61"))
    }

    @Test func rowSummaryUsesOneTitleAndOmitsPreviewSecureAndReadOnlyContent() throws {
        let row: [String: Any] = [
            "role": "row", "name": "Sample title private preview", "ref_id": "@abc:e1", "available_actions": ["Click"],
            "children": [
                ["role": "statictext", "value": "Sample title"],
                ["role": "statictext", "name": "private preview", "ref_id": "@abc:e2"],
            ],
        ]
        let children: [[String: Any]] = [
            row,
            ["role": "textfield", "ref_id": "@abc:e3", "states": ["readonly"], "name": "private text"],
            ["role": "securetextfield", "ref_id": "@abc:e4", "name": "private data"],
            ["role": "group", "states": ["hidden"], "children": [row]],
        ]
        let data: [String: Any] = [
            "snapshot_id": "abc", "complete": true, "tree": ["role": "window", "children": children],
        ]
        let result = try controls(data, command: "snapshot")
        #expect(result.outcome == .verified("@abc:e1 row Sample title [can click]"))
        #expect(result.labels == ["@abc:e1": "Sample title"])
    }

    @Test func extractsTheCliEnvelopeFromStructuredContentOrText() throws {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        let content = [["type": "text", "text": text]]
        for result: [String: Any] in [
            ["structuredContent": body, "isError": false],
            ["content": content],
            ["structuredContent": body, "content": [["type": "text", "text": "ignored"]]],
        ] {
            let data = try SkydiveMCPResponse.envelope(result)
            let decoded = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
            #expect(decoded.isEqual(to: body))
        }
        for invalid: [String: Any] in [
            ["structuredContent": body, "isError": true],
            ["structuredContent": body, "isError": "false"],
            ["content": content, "isError": true],
            ["structuredContent": ["ok": false], "content": content],
            ["structuredContent": ["command": "version", "ok": 1, "data": [:]]],
            ["content": [["type": "text", "text": "denied"]]],
            ["content": []],
        ] {
            #expect(throws: (any Error).self) { try SkydiveMCPResponse.envelope(invalid) }
        }
    }

    @Test @MainActor func cancellationAndProcessExitFailWithoutRetry() async {
        let client = SkydiveMCPClient(executable: URL(filePath: "/usr/bin/false"))
        defer { client.close() }
        let cancelled = Task { try await client.tools() }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        await #expect(throws: (any Error).self) { try await client.tools() }
        client.close()
    }

    @Test @MainActor func launchDefaultsToForegroundEvenWithAdditionalArguments() {
        let launch: [String: Any] = ["app": "Example", "args": ["example.txt"]]
        let defaults = SkydiveDesktopServer.checked("desktop_launch", fields: launch)
        #expect(defaults?["activate"] as? Bool == true)
        #expect(defaults?["args"] as? [String] == ["example.txt"])
        let background = SkydiveDesktopServer.checked("desktop_launch", fields: ["app": "Example", "activate": false])
        #expect(background?["activate"] as? Bool == false)
    }

    @Test @MainActor func activationWaitsForForegroundWithoutRepeatingTheLaunch() async throws {
        var probes = 0
        let name = try await SkydiveDesktop.waitForActivation {
            probes += 1
            return probes == 2 ? "Verified" : nil
        }
        #expect(name == "Verified")
        #expect(probes == 2)
        let missing = try await SkydiveDesktop.waitForActivation({ nil }, timeout: .zero)
        #expect(missing == nil)
    }

    /// Opt in with the pinned binary. The synthetic launch target is intentionally nonexistent.
    @Test @MainActor func localVersionAndOriginalToolDescriptors() async throws {
        guard let path = ProcessInfo.processInfo.environment["OPENHOOT_SKYDIVE_MCP_EXECUTABLE"] else { return }
        let executable = URL(filePath: path)
        let client = SkydiveMCPClient(executable: executable)
        let server = SkydiveDesktopServer(client: client)
        defer { server.close() }
        let data = try await server.discover()
        let tools = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let version = try #require(tools.first(where: { $0["name"] as? String == "desktop_version" }))
        #expect(version["inputSchema"] is [String: Any])
        #expect(version["description"] is String)
        #expect(tools.contains(where: { $0["name"] as? String == "desktop_snapshot" }))
        let arguments = Data("{}".utf8)
        let catalog = try SkydiveMCPCatalog(data)
        let schemas = try #require(JSONSerialization.jsonObject(with: catalog.nativeDefinitions) as? [[String: Any]])
        #expect(tools.count == 75)
        let planned = schemas.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        #expect(planned == tools.compactMap { $0["name"] as? String })
        #expect(catalog.accepts("desktop_version", arguments: arguments))
        #expect(catalog.accepts("desktop_screenshot", arguments: arguments))
        #expect(catalog.accepts("desktop_trace_show", arguments: arguments))
        #expect(catalog.accepts("desktop_trace_export", arguments: arguments))
        // Read-only native integration. A nonexistent fixture window must stop
        // the sequence before the second version query.
        let proposal = Data(
            #"{"commands_json":[{"command":"version","after":{"window":"SkydiveMissingFixture","app":"org.example.OpenHootNoSuchApplicationFixture","timeout":50}},{"command":"version"}]}"#
                .utf8)
        let wire = try #require(catalog.wireArguments("desktop_batch", arguments: proposal))
        let bytes = try await client.call("desktop_batch", arguments: wire)
        let envelope = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let body = try #require(envelope["data"] as? [String: Any])
        #expect(body["completed_entries"] as? Int == 2)
        #expect(body["not_started_entries"] as? Int == 1)
        guard case .retryableObservation(let report) = try SkydiveDesktopServer.batchResult(body).receipt else {
            Issue.record("Failed native guard was not reported")
            return
        }
        #expect(report.contains(#""failed_condition_index":1"#))
        try await exerciseTemporaryTrace(server)
        let launch = Data(
            #"{"app":"org.example.OpenHootNoSuchApplicationFixture","activate":true,"timeout":3500}"#.utf8)
        var progress = [String]()
        client.willCall = { name, _ in
            progress.append(name)
            return { ok, ms, summary in
                #expect(ms >= 0)
                #expect(!summary.isEmpty)
                progress.append(ok ? "returned" : "failed")
            }
        }
        await #expect(throws: MCPRefusal.missingApp) {
            try await client.call("desktop_launch", arguments: launch)
        }
        _ = try await client.call("desktop_version", arguments: arguments)
        #expect(progress == ["desktop_launch", "failed", "desktop_version", "returned"])
        client.willCall = nil
        await #expect(throws: (any Error).self) { try await client.call("desktop_version", arguments: Data("[]".utf8)) }
        await #expect(throws: (any Error).self) {
            try await client.call("desktop_version", arguments: Data(#"{"extra":1}"#.utf8))
        }
        await #expect(throws: (any Error).self) { try await client.call("nonexistent", arguments: arguments) }
        async let first = client.call("desktop_version", arguments: arguments)
        async let second = client.call("desktop_version", arguments: arguments)
        async let third = client.call("desktop_version", arguments: arguments)
        for reply in try await [first, second, third] {
            let envelope = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            #expect(envelope["command"] as? String == "version")
            #expect(envelope["ok"] as? Bool == true)
            #expect((envelope["data"] as? [String: Any])?["version"] as? String == "1.4.1")
        }
        let expiring = SkydiveMCPClient(executable: executable, timeout: .zero)
        defer { expiring.close() }
        await #expect(throws: (any Error).self) { try await expiring.tools() }
    }

    @MainActor private func exerciseTemporaryTrace(_ server: SkydiveDesktopServer) async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        func action(_ name: String, _ fields: [String: Any] = [:]) throws -> SkydiveAction {
            .init(target: name, arguments: try JSONSerialization.data(withJSONObject: fields))
        }
        func object(_ result: SkydiveOutcome) throws -> [String: Any] {
            guard case .verified(let text) = result else { throw SkydiveMCPCatalog.Problem.invalid }
            return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        }
        var calls = [String]()
        server.client.willCall = { name, _ in
            calls.append(name)
            return nil
        }
        defer { server.client.willCall = nil }
        let start = try action("desktop_session_start", ["no_trace": false])
        let stale = await server.perform(start) { false }
        #expect(calls.isEmpty)
        guard case .blocked = stale else {
            Issue.record("Started tracing after the turn ended")
            return
        }
        server.resetTurn()
        let session = await server.perform(start) { true }
        let manifest = try object(session)
        #expect(manifest["artifacts"] as? String == "events")
        #expect(manifest["trace"] as? String == "on")
        let version = await server.perform(try action("desktop_version")) { true }
        #expect(try object(version)["version"] as? String == "1.4.1")
        let shown = await server.perform(try action("desktop_trace_show", ["event": "command"])) { true }
        let events = try #require(try object(shown)["events"] as? [[String: Any]])
        // v1.4.1 returns version before opening a trace context. The trace reader's own
        // command.start is the first event in this otherwise empty session.
        #expect(events.contains { $0["event"] as? String == "command.start" && $0["command"] as? String == "trace" })
        let destination = directory.appending(path: "events.html")
        let exported = await server.perform(try action("desktop_trace_export", ["out": destination.path])) { true }
        guard case .verified(let message) = exported else {
            Issue.record("Could not export the isolated trace")
            return
        }
        #expect(message.contains(destination.path))
        let html = try String(contentsOf: destination, encoding: .utf8)
        guard let start = html.range(of: #"<script id="trace-data" type="application/json">"#)?.upperBound,
            let end = html[start...].range(of: "</script>")?.lowerBound
        else {
            Issue.record("Missing HTML trace data")
            return
        }
        let payload = try #require(JSONSerialization.jsonObject(with: Data(html[start..<end].utf8)) as? [String: Any])
        let recorded = try #require(payload["events"] as? [[String: Any]])
        #expect(recorded.contains { $0["event"] as? String == "command.end" && $0["command"] as? String == "trace" })
        #expect(payload["session_id"] as? String == manifest["session_id"] as? String)
        #expect(payload["screenshots_embedded"] as? Int == 0)
        #expect(payload["screenshots_skipped"] as? Int == 0)
        #expect((payload["screenshots"] as? [String: Any])?.isEmpty == true)
        let other = directory.appending(path: "cancelled.html")
        let refused = await server.perform(try action("desktop_trace_export", ["out": other.path])) { false }
        guard case .blocked = refused else {
            Issue.record("Exported after the turn ended")
            return
        }
        #expect(!files.fileExists(atPath: other.path))
        server.resetTurn()
        let existing = await server.perform(try action("desktop_trace_export", ["out": destination.path])) { true }
        guard case .blocked = existing else {
            Issue.record("Accepted an existing destination")
            return
        }
        #expect(calls == ["desktop_session_start", "desktop_version", "desktop_trace_show", "desktop_trace_export"])
        let ordinary = await server.perform(try action("desktop_session_start")) { true }
        let plain = try object(ordinary)
        #expect(plain["trace"] as? String == "off")
        #expect(plain["artifacts"] as? String == "events")
        let none = await server.perform(try action("desktop_trace_show")) { true }
        guard case .blocked = none else {
            Issue.record("The next session exposed previous events")
            return
        }
    }
}

/// This fixture never touches WindowPictures, NSWorkspace or a live MCP client. The PNG is a
/// checked-in illustration from the public project documentation.
@MainActor
private final class ScreenshotFixture {
    typealias JSON = [String: Any]
    var pid: pid_t = 42
    var permission = true
    var accessibility = true
    var displayID = "17"
    var processInstance = "fixture-instance"
    var windowID = "w-5"
    var window: SkydiveLiveFrames.Window?
    var focusAfterCapture = false
    var calls = [String]()
    var captured: JSON?
    var tempFile: URL?
    var afterLookup: (() -> Void)?
    var includeWindowBounds = false
    var lookup: SkydiveScreenshot.AreaLookup = { _ in nil }
    var readText: SkydiveScreenshot.ReadText = { _ in
        Issue.record("Unexpected text recognition")
        throw CancellationError()
    }
    lazy var operation = SkydiveScreenshot(
        front: { [unowned self] in pid }, allowed: { [unowned self] in permission },
        accessible: { [unowned self] in accessibility }, binding: { _ in nil },
        frontWindow: { [unowned self] in window }, area: { [unowned self] in await lookup($0) },
        readText: { [unowned self] in try await readText($0) })

    func liveFrame(at time: ContinuousClock.Instant = .now) throws -> SkydiveLiveFrames.Frame {
        // A scaled stream image, with the window on a secondary display.
        let context = try #require(
            CGContext(
                data: nil, width: 600, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bounds = CGRect(x: -300, y: 20, width: 400, height: 300)
        window = .init(pid: pid, id: 5, bounds: bounds)
        return .init(image: try #require(context.makeImage()), pid: pid, windowID: 5, bounds: bounds, capturedAt: time)
    }

    static var sample: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "docs/images/how-it-works.png")
    }

    static func response(_ command: String, _ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["ok": true, "command": command, "data": value])
    }

    static func imageReply(_ file: URL, width: Int = 2720, height: Int = 1530) throws -> Data {
        try response("screenshot", ["width": width, "height": height, "format": "png", "path": file.path])
    }

    func run(
        _ fields: JSON = [:], stream: SkydiveScreenshot.LiveRead? = nil, permit: SkydiveInputPermit? = nil,
        isCurrent: SkydiveDesktop.CurrentTurn = { true }
    ) async -> SkydiveOutcome {
        await operation.perform(
            fields, isCurrent: isCurrent, temporaryRoot: { FileManager.default.temporaryDirectory },
            stream: stream, writePermit: permit, call: send)
    }

    private func send(_ name: String, _ data: Data) async throws -> Data {
        calls.append(name)
        defer { if calls.count == 1 { afterLookup?() } }
        let request = try #require(JSONSerialization.jsonObject(with: data) as? JSON)
        switch name {
        case "desktop_list_displays":
            let bounds = ["x": 0, "y": 0, "width": 1360, "height": 765]
            let first: JSON = ["id": displayID, "is_primary": true, "bounds": bounds, "scale": 2.0]
            let second: JSON = ["id": "18", "is_primary": false, "bounds": bounds, "scale": 2.0]
            return try Self.response("list-displays", [first, second])
        case "desktop_list_windows":
            var window: JSON = [
                "app_name": "Example", "id": windowID, "pid": 42, "process_instance": processInstance,
                "is_focused": true, "visible": true, "minimized": false, "accessible": true,
            ]
            if includeWindowBounds { window["bounds"] = ["x": 0, "y": 0, "width": 1360, "height": 765] }
            return try Self.response("list-windows", [window])
        case "desktop_screenshot":
            captured = request
            let file = URL(fileURLWithPath: try #require(request["output_path"] as? String))
            tempFile = file
            let attributes = try FileManager.default.attributesOfItem(atPath: file.deletingLastPathComponent().path)
            #expect(attributes[.posixPermissions] as? Int == 0o700)
            try FileManager.default.copyItem(at: Self.sample, to: file)
            if focusAfterCapture { pid += 1 }
            return try Self.imageReply(file)
        default:
            Issue.record("Unexpected tool \(name)")
            throw CocoaError(.fileReadUnknown)
        }
    }
}

extension SkydiveMCPClientTests {
    @Test @MainActor func oneShotPreviewSkipsWindowTextAndRejectsDocumentChanges() async throws {
        for changed in [false, true] {
            let scene = ScreenshotFixture()
            let window = SkydiveLiveFrames.Window(
                pid: scene.pid, id: 5, bounds: CGRect(x: 0, y: 0, width: 1360, height: 765))
            scene.window = window
            scene.includeWindowBounds = true
            var checks = 0
            scene.lookup = { current in
                checks += 1
                let owner = changed && checks > 1 ? current.pid + 1 : current.pid
                return .init(
                    window: current, node: AXUIElementCreateApplication(owner),
                    bounds: CGRect(x: 0, y: 80, width: 1360, height: 685))
            }
            var delivered: Data?
            let stream = SkydiveScreenshot.LiveRead(
                window: window, current: { true },
                read: { nil },
                deliver: {
                    delivered = $0.png
                    return true
                })
            let result = await scene.run(["window_id": scene.windowID], stream: stream)
            #expect(checks == 2)
            #expect(scene.calls == ["desktop_list_windows", "desktop_list_windows", "desktop_screenshot"])
            #expect(scene.operation.evidenceText == nil && scene.operation.previewSource == nil)
            if changed {
                guard case .blocked = result else {
                    Issue.record("Document changed during capture")
                    return
                }
                #expect(delivered == nil)
            } else {
                let cropped = try #require(delivered)
                #expect(result == .screenshot(cropped))
                let original = try Data(contentsOf: ScreenshotFixture.sample)
                #expect(cropped != original)
            }
        }
    }

    @Test @MainActor func explicitLiveReadSkipsThreeMCPCallsAndNeverReusesItsGeometryOnFallback() async throws {
        let scene = ScreenshotFixture()
        let window = SkydiveLiveFrames.Window(
            pid: scene.pid, id: 5, bounds: CGRect(x: 0, y: 0, width: 1360, height: 765))
        scene.window = window
        let source = try Data(contentsOf: ScreenshotFixture.sample)
        let encoded = await SkydiveWorkspaceImage.encode(
            source, window: window, bounds: CGRect(x: 0, y: 80, width: 1360, height: 685))
        let preview = try #require(encoded)
        var delivered = [String]()
        let stream = SkydiveScreenshot.LiveRead(
            window: window, current: { true }, read: { .document(preview) },
            deliver: { image in
                delivered.append(image.id)
                return true
            })
        let fields = ["window_id": scene.windowID]
        let result = await scene.run(fields, stream: stream)
        #expect(result == .screenshot(preview.png))
        #expect(scene.calls.isEmpty && scene.tempFile == nil)
        #expect(scene.operation.evidenceText == nil && scene.operation.previewSource == nil)
        #expect(delivered == [preview.id])

        let missing = SkydiveScreenshot.LiveRead(
            window: window, current: { true }, read: { nil }, deliver: stream.deliver)
        let fallback = await scene.run(fields, stream: missing)
        #expect(fallback == .screenshot(source))
        #expect(scene.calls == ["desktop_list_windows", "desktop_list_windows", "desktop_screenshot"])
        #expect(delivered == [preview.id])
    }

    @Test @MainActor func liveWindowTextReturnsOnlyCurrentCoordinatesWithoutImageOrMCP() async throws {
        for fields in [["app": "example"], ["window_id": "w-5"]] {
            let scene = ScreenshotFixture()
            let frame = try scene.liveFrame()
            let window = try #require(scene.window)
            let first = SkydiveWindowText(
                size: window.bounds.size,
                labels: [.init(text: "First", rect: CGRect(x: 10, y: 5, width: 40, height: 20))])
            scene.readText = { _ in first }
            let stream = SkydiveScreenshot.LiveRead(
                window: window, current: { true }, read: { .localText(frame) },
                deliver: { _ in
                    Issue.record("Shared whole-window pixels")
                    return false
                }, app: "Example")
            let result = await scene.run(fields, stream: stream)
            guard case .verified(let observation) = result else {
                Issue.record("Missing text-only result")
                continue
            }
            #expect(scene.calls.isEmpty && scene.tempFile == nil)
            #expect(observation.contains(#"["-270,35","First"]"#))
            let capture = scene.operation
            #expect(capture.previewSource == nil)
            #expect(capture.canUseCoordinates(["xy": "-270,35"]))
            capture.invalidatePoints()
            #expect(capture.registerText(first, from: frame) == nil)
            let next = try scene.liveFrame()
            let second = SkydiveWindowText(
                size: window.bounds.size,
                labels: [.init(text: "Second", rect: CGRect(x: 50, y: 5, width: 40, height: 20))])
            let response = try #require(capture.registerText(second, from: next))
            #expect(response.contains(#"["-230,35","Second"]"#))
            #expect(!capture.canUseCoordinates(["xy": "-270,35"]))
            #expect(capture.canUseCoordinates(["xy": "-230,35"]))
            scene.window = nil
            #expect(!capture.canUseCoordinates(["xy": "-230,35"]))
        }
    }

    @Test @MainActor func localPreparationIsBoundToPixelsAndDoesNotRepeatRecognition() async throws {
        let scene = ScreenshotFixture()
        let frame = try scene.liveFrame()
        let window = try #require(scene.window)
        let id = UUID()
        let text = SkydiveWindowText(
            size: window.bounds.size,
            labels: [.init(text: "Toolbar", rect: CGRect(x: 10, y: 20, width: 35, height: 12))])
        let prepared = SkydiveLiveObserver.PreparedText(
            context: id, window: window, capturedAt: frame.capturedAt, imageID: ObjectIdentifier(frame.image),
            expires: .now + .seconds(3), text: text)
        #expect(prepared.matches(frame, context: id))
        #expect(!prepared.matches(frame, context: UUID()))
        #expect(!prepared.matches(frame, context: id, now: prepared.expires))
        let differentPixels = try scene.liveFrame(at: frame.capturedAt)
        #expect(!prepared.matches(differentPixels, context: id))
        scene.readText = { _ in
            Issue.record("Repeated local recognition for a prepared frame")
            return text
        }
        let stream = SkydiveScreenshot.LiveRead(
            window: window, current: { true }, read: { .localText(frame, prepared: prepared.text) },
            deliver: { _ in false }, app: "Editor")
        let result = await scene.run(["app": "Editor"], stream: stream)
        guard case .verified(let output) = result else {
            Issue.record("Prepared text did not reach the model")
            return
        }
        #expect(output.contains("Toolbar") && scene.calls.isEmpty)
    }

    @Test @MainActor func liveTextRechecksAfterRecognitionAndPinsAppFallbackToTheSameWindow() async throws {
        for reason in ["permission", "context", "window", "expired", "wrong app"] {
            let scene = ScreenshotFixture()
            let frame = try scene.liveFrame(at: .now - (reason == "expired" ? .seconds(15) : .zero))
            let window = try #require(scene.window)
            var current = true
            scene.readText = { [unowned scene] _ in
                switch reason {
                case "permission": scene.permission = false
                case "context": current = false
                case "window": scene.window = nil
                default: Issue.record("Read a stale or unrelated frame")
                }
                return .init(
                    size: window.bounds.size,
                    labels: [.init(text: "Private", rect: CGRect(x: 1, y: 1, width: 30, height: 10))])
            }
            let stream = SkydiveScreenshot.LiveRead(
                window: window, current: { current }, read: { .localText(frame) }, deliver: { _ in false },
                app: "Example")
            scene.windowID = "w-9"
            let result = await scene.run(["app": reason == "wrong app" ? "Other" : "Example"], stream: stream)
            guard case .blocked = result else {
                Issue.record("Accepted \(reason)")
                continue
            }
            #expect(scene.calls == (reason == "expired" ? ["desktop_list_windows"] : []))
            #expect(scene.operation.evidenceText == nil && scene.captured == nil)
        }
    }

    @Test @MainActor func liveReadCannotOutliveItsFocusPermissionOrTurn() async {
        for change in ["expired", "permission", "accessibility", "context", "window", "turn", "cancel"] {
            let scene = ScreenshotFixture()
            let window = SkydiveLiveFrames.Window(pid: 42, id: 5, bounds: CGRect(x: 0, y: 0, width: 400, height: 300))
            scene.window = window
            var current = true
            var read = false
            let stream = SkydiveScreenshot.LiveRead(
                window: window, current: { current },
                read: {
                    read = true
                    switch change {
                    case "permission": scene.permission = false
                    case "accessibility": scene.accessibility = false
                    case "context": current = false
                    case "window": scene.window = nil
                    case "turn": scene.operation.resetTurn()
                    case "cancel": withUnsafeCurrentTask { $0?.cancel() }
                    default: break
                    }
                    return nil
                },
                deliver: { _ in
                    Issue.record("Delivered a revoked image")
                    return false
                })
            let task = Task { @MainActor in
                await scene.run(["window_id": "w-5"], stream: stream) { change != "expired" }
            }
            guard case .blocked = await task.value else {
                Issue.record("Unexpected fallback after \(change)")
                continue
            }
            #expect(read == (change != "expired"))
            #expect(scene.calls.isEmpty)
        }
    }

    @Test @MainActor func liveReadNeverSubstitutesAnotherTargetOrExport() async {
        let scene = ScreenshotFixture()
        let window = SkydiveLiveFrames.Window(
            pid: scene.pid, id: 5, bounds: CGRect(x: 0, y: 0, width: 400, height: 300))
        scene.window = window
        let stream = SkydiveScreenshot.LiveRead(
            window: window, current: { true },
            read: {
                Issue.record("Unexpected live frame")
                return nil
            }, deliver: { _ in false })
        let otherTargets: [[String: Any]] = [
            ["screen": 0], ["window_id": "w-6"], ["window_id": "w-5", "app": "Example"],
            ["window_id": "w-5", "output_path": "capture.png"],
        ]
        for fields in otherTargets {
            guard case .blocked = await scene.run(fields, stream: stream) else {
                Issue.record("Replaced explicit capture parameters")
                continue
            }
        }
        #expect(scene.calls.isEmpty)
    }

    @Test @MainActor func aMissingWindowCanBeRefinedBeforeCaptureOnly() async {
        let scene = ScreenshotFixture()
        let missing = await scene.run(["window_id": "w-6"])
        #expect(missing == .retryableObservation("WINDOW_NOT_FOUND " + MCPRefusal.missingWindow.message))
        #expect(scene.calls == ["desktop_list_windows"])
    }

    @Test @MainActor func expiredTurnCannotCaptureAfterLookingUpTheWindow() async {
        let scene = ScreenshotFixture()
        var current = true
        scene.afterLookup = { current = false }
        let result = await scene.run(["window_id": scene.windowID]) { current }
        guard case .blocked = result else {
            Issue.record("A cancelled turn kept access to the window")
            return
        }
        #expect(scene.calls == ["desktop_list_windows"])
        #expect(scene.captured == nil && scene.operation.evidenceText == nil)
    }

    @Test @MainActor func eachExplicitCallCapturesItsOwnTargetAndCleansUp() async throws {
        let scene = ScreenshotFixture()
        let result = await scene.run()
        guard case .screenshot(let png) = result else {
            Issue.record("Missing PNG \(result), calls \(scene.calls)")
            return
        }
        #expect(png == (try Data(contentsOf: ScreenshotFixture.sample)))
        #expect(scene.captured?["screen"] as? Int == 0)
        let path = try #require(scene.tempFile)
        #expect(!FileManager.default.fileExists(atPath: path.deletingLastPathComponent().path))
        #expect(scene.calls == ["desktop_list_displays", "desktop_list_displays", "desktop_screenshot"])
        _ = await scene.run(["screen": 1]) { false }
        #expect(scene.calls.filter { $0 == "desktop_screenshot" }.count == 1)
        let next = await scene.run(["screen": 1])
        guard case .screenshot = next else {
            Issue.record("The previous call blocked a new observation")
            return
        }
        #expect(scene.calls.filter { $0 == "desktop_screenshot" }.count == 2)
        #expect(scene.captured?["screen"] as? Int == 1)
        let nextPath = try #require(scene.tempFile)
        #expect(nextPath != path)
        #expect(!FileManager.default.fileExists(atPath: nextPath.deletingLastPathComponent().path))
    }

    @Test @MainActor func concurrentCaptureIsRejectedAndResetDiscardsLateReply() async {
        let scene = ScreenshotFixture()
        let result = await scene.operation.perform(
            [:],
            isCurrent: { true },
            temporaryRoot: { FileManager.default.temporaryDirectory },
            call: { _, _ in
                let overlap = await scene.run()
                guard case .blocked = overlap else {
                    Issue.record("Concurrent request entered the capture")
                    throw CancellationError()
                }
                #expect(scene.calls.isEmpty)
                scene.operation.resetTurn()
                let fresh = await scene.run(["screen": 1])
                guard case .screenshot = fresh else {
                    Issue.record("A reset kept the previous capture in flight")
                    throw CancellationError()
                }
                return try ScreenshotFixture.response(
                    "list-displays",
                    [["id": "17", "is_primary": true, "bounds": ["x": 0], "scale": 2.0] as [String: Any]])
            })
        guard case .blocked = result else {
            Issue.record("A late reply from the old command was accepted")
            return
        }
        #expect(scene.captured?["screen"] as? Int == 1)
        #expect(scene.calls.filter { $0 == "desktop_screenshot" }.count == 1)
    }

    @Test @MainActor func refusesCaptureWhenPermissionFocusOrIdentityChanges() async {
        for cause in ["permission", "accessibility", "expired", "reset", "focus", "window", "process", "screen"] {
            let scene = ScreenshotFixture()
            scene.permission = cause != "permission"
            scene.accessibility = cause != "accessibility"
            let fields: [String: Any] = cause == "screen" ? ["screen": 0] : ["app": "Example", "window_id": "w-5"]
            scene.afterLookup = { [unowned scene] in
                switch cause {
                case "reset": scene.operation.resetTurn()
                case "focus": scene.pid += 1
                case "window": scene.windowID = "w-6"
                case "process": scene.processInstance = "replaced"
                case "screen": scene.displayID = "25"
                default: break
                }
            }
            let result = await scene.run(fields) { cause != "expired" }
            guard case .blocked = result else {
                Issue.record("Accepted \(cause)")
                continue
            }
            #expect(scene.captured == nil)
            if ["permission", "accessibility"].contains(cause) {
                #expect(scene.calls.isEmpty)
            }
        }
    }

    @Test @MainActor func supersedingSpeechPreventsScreenshotPublication() async throws {
        let target = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(
            path: UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: target) }
        let scene = ScreenshotFixture()
        let permit = SkydiveInputPermit()
        scene.afterLookup = { permit.resolve(unchanged: false) }
        let fields = ["app": "Example", "output_path": target.path]
        let action = SkydiveAction(target: "desktop_screenshot", arguments: try JSONEncoder().encode(fields))
        #expect(!action.isObservation)
        guard case .blocked = await scene.run(fields, permit: permit) else {
            Issue.record("A revoked read must not save a file")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test @MainActor func explicitWindowSaveRequiresNewLocalFile() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let target = folder.appending(path: "captured.png")
        let scene = ScreenshotFixture()
        let fields = ["app": "Example", "output_path": target.path]
        let result = await scene.run(fields)
        guard case .verified(let status) = result else {
            Issue.record("Failed to save image \(result), calls \(scene.calls)")
            return
        }
        #expect(status.contains(target.path))
        #expect(scene.captured?["window_id"] as? String == "w-5")
        #expect(scene.captured?["app"] as? String == "Example")
        #expect(scene.captured?["output_path"] as? String != target.path)
        #expect(try files.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o600)
        #expect(files.contentsEqual(atPath: target.path, andPath: ScreenshotFixture.sample.path))
        scene.operation.resetTurn()
        guard case .retryableObservation = await scene.run(fields) else {
            Issue.record("Overwrote image")
            return
        }
        #expect(scene.calls.filter { $0 == "desktop_screenshot" }.count == 1)
    }

    @Test @MainActor func noImageReturnedAfterFocusChangesAndNoFileLeftBehind() async throws {
        let scene = ScreenshotFixture()
        scene.focusAfterCapture = true
        let result = await scene.run(["window_id": "w-5"])
        guard case .blocked = result else {
            Issue.record("Used stale image")
            return
        }
        let file = try #require(scene.tempFile)
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
    }

    @Test @MainActor func rejectsWrongSizeWrongPathSymlinkAndTruncatedImage() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let file = folder.appending(path: "invalid.png")
        let original = ScreenshotFixture.sample
        try files.createSymbolicLink(at: file, withDestinationURL: original)
        let response = try ScreenshotFixture.imageReply(file)
        await #expect(throws: (any Error).self) { try await SkydiveScreenshot.readImage(file, response: response) }
        try files.removeItem(at: file)
        try files.copyItem(at: original, to: file)
        for metadata in [
            try ScreenshotFixture.imageReply(file, width: 100),
            try ScreenshotFixture.imageReply(file, width: Int.max, height: Int.max),
            try ScreenshotFixture.imageReply(original),
        ] {
            await #expect(throws: (any Error).self) { try await SkydiveScreenshot.readImage(file, response: metadata) }
        }
        let writer = try FileHandle(forWritingTo: file)
        try writer.truncate(atOffset: 100)
        await #expect(throws: (any Error).self) { try await SkydiveScreenshot.readImage(file, response: response) }
        try writer.truncate(atOffset: UInt64(SkydiveRequest.maximumScreenshotBytes + 1))
        try writer.close()
        await #expect(throws: (any Error).self) { try await SkydiveScreenshot.readImage(file, response: response) }
    }
}

extension SkydiveMCPClientTests {
    @Test func planBindingsProveUniquenessBeforeShorteningTheControlList() throws {
        var children: [[String: Any]] = [
            ["role": "button", "name": "Filter", "ref_id": "@abc:e1"],
            ["role": "scrollarea", "ref_id": "@abc:e2"],
            [
                "role": "textfield", "value": "", "states": ["focused"], "ref_id": "@abc:e3",
                "bounds": ["x": 10, "y": 10, "width": 80, "height": 20],
            ],
            ["role": "textfield", "value": "", "ref_id": "@abc:e4"],
        ]
        func page() throws -> SkydivePlanPage {
            let data: [String: Any] = [
                "window": ["id": "w-23"], "complete": true, "snapshot_id": "abc",
                "tree": ["role": "window", "children": children] as [String: Any],
            ]
            let raw = try JSONSerialization.data(withJSONObject: ["ok": true, "command": "snapshot", "data": data])
            let window = SkydiveLiveFrames.Window(pid: 17, id: 23, bounds: CGRect(x: 0, y: 0, width: 600, height: 400))
            let result = try SkydiveMCPControls(raw, command: "snapshot", pid: 17, frontWindow: window, forPlan: true)
            return try #require(result.planPage)
        }
        let initial = try page()
        #expect(initial.controls.contains { $0.label.isEmpty && $0.states.contains("uniqueScroll") })
        #expect(
            initial.controls.contains {
                $0.label.isEmpty && $0.states.contains("empty") && !$0.states.contains("ambiguous")
            })
        for index in 5...80 {
            children.append(["role": "button", "name": "Action \(index)", "ref_id": "@abc:e\(index)"])
        }
        children.append(["role": "link", "name": "Filter", "ref_id": "@abc:e81"])
        children.append(["role": "table", "ref_id": "@abc:e82"])
        let shortened = try page()
        #expect(!shortened.complete)
        #expect(shortened.controls.first { $0.label == "Filter" }?.states.contains("uniqueLabel") == false)
        #expect(!shortened.controls.contains { $0.states.contains("uniqueScroll") })
    }

    @Test func planBindingsUseTheFullTreeAndSeparateAXStatesFromVisibleLabels() throws {
        var rows: [[String: Any]] = [
            ["role": "button", "name": "Apply", "ref_id": "@abc:e1"],
            ["role": "button", "name": "Next [checked]", "ref_id": "@abc:e2"],
            [
                "role": "textfield", "name": "Title", "ref_id": "@abc:e3", "value": "confidential",
                "states": ["focused"], "bounds": ["x": 40, "y": 40, "width": 180, "height": 30],
            ],
            ["role": "button", "name": "Hidden", "states": ["hidden"], "ref_id": "@abc:e4"],
        ]
        for index in 5...80 {
            rows.append(["role": "button", "name": "Action \(index)", "ref_id": "@abc:e\(index)"])
        }
        rows.append(["role": "button", "name": "Apply", "ref_id": "@abc:e81"])
        let tree: [String: Any] = ["role": "window", "children": rows]
        let fields: [String: Any] = [
            "window": ["id": "w-23"], "complete": true, "snapshot_id": "abc", "tree": tree,
        ]
        let data = try JSONSerialization.data(withJSONObject: ["ok": true, "command": "snapshot", "data": fields])
        let window = SkydiveLiveFrames.Window(pid: 17, id: 23, bounds: CGRect(x: 0, y: 0, width: 600, height: 400))
        let result = try SkydiveMCPControls(
            data, command: "snapshot", pid: 17, expectedInput: "confidential", frontWindow: window, forPlan: true)
        let page = try #require(result.planPage)
        #expect(!page.complete)
        #expect(page.controls.first { $0.label == "Apply" }?.states.contains("ambiguous") == true)
        #expect(page.controls.first { $0.label == "Next [checked]" }?.states == ["uniqueLabel"])
        #expect(page.controls.first { $0.label == "Apply" }?.states.contains("uniqueLabel") == false)
        #expect(page.controls.first { $0.label == "Title" }?.states.contains("valueMatched") == true)
        #expect(!page.controls.contains { $0.label == "Hidden" })
        #expect(!String(decoding: try JSONEncoder().encode(page), as: UTF8.self).contains("confidential"))
        let plain = try SkydiveMCPControls(data, command: "snapshot", pid: 17, frontWindow: window)
        #expect(plain.planPage == nil)
        var incomplete = fields
        incomplete["tree"] = ["role": "window", "children": [rows[0]], "subtree_truncated": true] as [String: Any]
        let raw = try JSONSerialization.data(
            withJSONObject: ["ok": true, "command": "snapshot", "data": incomplete])
        let resultWithGap = try SkydiveMCPControls(
            raw, command: "snapshot", pid: 17, frontWindow: window, forPlan: true)
        #expect(resultWithGap.planPage?.controls.isEmpty == true)
        #expect(resultWithGap.planPage?.complete == false)
    }
}
