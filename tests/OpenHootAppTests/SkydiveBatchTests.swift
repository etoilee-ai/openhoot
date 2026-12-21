import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct SkydiveBatchTests {
    private typealias Object = [String: Any]
    private let front = SkydiveLiveFrames.Window(
        pid: 48, id: 17, bounds: CGRect(x: 0, y: 0, width: 400, height: 360))

    private func step(
        _ index: Int, _ command: String, delivery: String? = nil, error: String? = nil,
        skipped: Bool = false, data: Object = [:]
    ) -> Object {
        var result = data
        if let delivery {
            result["disposition"] = ["delivery": delivery, "retry": delivery == "not_delivered" ? "safe" : "unsafe"]
        }
        if let error {
            result["code"] = error
            result["message"] = "private error"
        }
        return [
            "version": "2.7", "command": command, "index": index, "execution": skipped ? "not_started" : "completed",
            "ok": error == nil, (error == nil ? "data" : "error"): result,
        ]
    }

    private func receipt(_ entries: [Object], total: Int? = nil, stop: String? = nil) -> Object {
        let completed = entries.filter { $0["execution"] as? String == "completed" }.count
        let total = total ?? entries.count
        var body: Object = [
            "total_entries": total, "completed_entries": completed,
            "not_started_entries": total - completed, "results": entries,
        ]
        if let stop { body["stopped"] = ["reason": stop] }
        return body
    }

    @Test func batchedKeycapsReflectOnlyDeliveredPressesFromMatchingCommandArguments() throws {
        let commands = """
            [{"command":"press","args":{"combo":"cmd+f"}},
             {"command":"type","args":{"text":"private"}},
             {"command":"press","args":{"combo":"1"}},
             {"command":"press","args":{"combo":"return"}},
             {"command":"press","args":{"combo":"escape"}}]
            """
        let body = receipt(
            [
                step(0, "press", delivery: "delivered_verified", data: ["combo": "private"]),
                step(1, "type", delivery: "delivered_unverified"),
                step(2, "press", delivery: "delivered_unverified"),
                step(3, "press", delivery: "not_delivered", error: "STALE_REF"),
                step(4, "press", delivery: "not_delivered", error: "SKIPPED", skipped: true),
            ], stop: "stop_on_error")
        let reply = try SkydiveDesktopServer.batchResult(body, commands: commands)
        #expect(reply.inputEvents.map(\.keys) == [["⌘", "F"], ["1"]])
        #expect(try SkydiveDesktopServer.batchResult(body, commands: "[]").inputEvents.isEmpty)
    }

    @Test func deliveredMouseAndKeyStepsShareOneOrderedStrip() throws {
        let commands = """
            [{"command":"mouse-click","args":{"button":"middle"}},
             {"command":"press","args":{"combo":"tab"}},
             {"command":"mouse-wheel","args":{"dy":-4}},
             {"command":"click","args":{"ref_id":"@x:e2"}}]
            """
        let body = receipt(
            [
                step(0, "mouse-click", delivery: "delivered_verified", data: ["button": "right"]),
                step(1, "press", delivery: "delivered_unverified"),
                step(2, "mouse-wheel", delivery: "delivered_verified"),
                step(3, "click", delivery: "not_delivered", error: "STALE_REF"),
            ], stop: "stop_on_error")
        let inputs = try SkydiveDesktopServer.batchResult(body, commands: commands).inputEvents
        #expect(inputs.map(\.kind) == [.mouse, .key, .mouse])
        #expect(inputs.compactMap(\.mouse) == [.click(.middle, 1), .wheel(dx: 0, dy: 4)])
    }

    @Test func incompleteInputDoesNotFlashACompleteClick() throws {
        let body = receipt(
            [step(0, "click", delivery: "delivered_unverified", error: "ACTION_FAILED")],
            stop: "stop_on_error")
        let commands = #"[{"command":"click","args":{"ref_id":"@x:e1"}}]"#
        let result = try SkydiveDesktopServer.batchResult(body, commands: commands)
        #expect(result.inputEvents.isEmpty)
    }

    @Test func completedBatchPreservesTheLeastCertainDelivery() throws {
        let action = step(0, "click", delivery: "delivered_verified")
        let wait = step(1, "wait", data: ["found": true])
        guard case .verified(let result) = try SkydiveDesktopServer.batchResult(receipt([action, wait])).receipt else {
            Issue.record("Missing confirmed delivery")
            return
        }
        #expect(result.contains("delivered_verified") && result.contains("found"))
        let input = step(2, "press", delivery: "delivered_unverified")
        guard
            case .delivered(let summary) = try SkydiveDesktopServer.batchResult(receipt([action, wait, input])).receipt
        else {
            Issue.record("An unverified input needs a fresh observation")
            return
        }
        #expect(summary.contains("delivered_unverified"))
    }

    @Test func notDeliveredInsideASuccessfulEnvelopeStillNeedsRecovery() throws {
        let skipped = step(0, "press", delivery: "not_delivered")
        let read = step(1, "find", data: ["count": 1])
        guard
            case .retryableObservation(let all) = try SkydiveDesktopServer.batchResult(receipt([skipped, read])).receipt,
            case .delivered(let some) = try SkydiveDesktopServer.batchResult(
                receipt([skipped, step(1, "click", delivery: "delivered_verified")])
            ).receipt
        else {
            Issue.record("A skipped input is a gap")
            return
        }
        #expect(all.contains(#""status":"failed""#))
        #expect(some.contains(#""status":"partial""#))
    }

    @Test func shortcutDenialLeavesTheAlreadyDeliveredBatchPrefixIntact() throws {
        let first = step(0, "click", delivery: "delivered_verified")
        var refused = step(1, "press", delivery: "not_delivered", error: "POLICY_DENIED")
        var error = try #require(refused["error"] as? Object)
        error["message"] = "Key combo 'cmd+q' is blocked for safety; pass --force to override"
        error["suggestion"] = "Pass --force only if the user asked for this key combo"
        error["recovery"] = ["strategy": "request_explicit_policy_then_retry_original"]
        refused["error"] = error
        let batch = receipt([first, refused], total: 3, stop: "stop_on_error")
        guard case .delivered(let text) = try SkydiveDesktopServer.batchResult(batch).receipt else {
            Issue.record("A protected shortcut must not erase a delivered click")
            return
        }
        #expect(text.contains(#""status":"partial""#) && text.contains("delivered_verified"))
        #expect(text.contains(#"[1,"press","not_delivered","SHORTCUT_BLOCKED"]"#))
        #expect(!text.contains("cmd+q") && !text.contains("--force"))
        error["disposition"] = ["delivery": "delivery_uncertain", "retry": "unsafe"]
        refused["error"] = error
        guard case .uncertain(let uncertain) = try SkydiveDesktopServer.batchResult(receipt([first, refused])).receipt
        else {
            Issue.record("Uncertain delivery must remain uncertain")
            return
        }
        #expect(uncertain.contains("POLICY_DENIED") && !uncertain.contains("SHORTCUT_BLOCKED"))
    }

    @Test func earlyStopDistinguishesDeliveredFailedAndSkippedEntries() throws {
        let failure = step(1, "type", delivery: "not_delivered", error: "STALE_REF")
        let partial = receipt(
            [step(0, "click", delivery: "delivered_verified"), failure],
            total: 4, stop: "stop_on_error")
        guard case .delivered(let text) = try SkydiveDesktopServer.batchResult(partial).receipt else {
            Issue.record("A failed batch must preserve the earlier click")
            return
        }
        let report = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object)
        #expect(report["completed"] as? Int == 2)
        #expect(report["not_started"] as? Int == 2)
        #expect(report["failed"] as? Int == 1)
        #expect(report["refused_control_index"] as? Int == 1)
        #expect(text.contains("STALE_REF") && !text.contains("private error"))
        let skipped = step(0, "type", delivery: "not_delivered", error: "TIMEOUT", skipped: true)
        guard
            case .retryableObservation(let reason) = try SkydiveDesktopServer.batchResult(
                receipt([skipped], total: 2, stop: "deadline")
            ).receipt
        else {
            Issue.record("No input started")
            return
        }
        #expect(reason.contains("deadline") && reason.contains("not_started"))
    }

    @Test func onlyALastUndeliveredControlRefusalCanRequestFreshControls() throws {
        let miss = step(0, "click", delivery: "not_delivered", error: "STALE_REF")
        guard
            case .retryableObservation(let refusal) = try SkydiveDesktopServer.batchResult(
                receipt([miss], total: 2, stop: "stop_on_error")
            ).receipt
        else {
            Issue.record("The first input never ran")
            return
        }
        #expect(refusal.contains(#""refused_control_index":0"#))
        for entries in [
            [miss, step(1, "snapshot")],
            [step(0, "click", delivery: "not_delivered", error: "PERM_DENIED")],
            [step(0, "click", delivery: "not_delivered", error: "POLICY_DENIED")],
            [step(0, "click", delivery: "unknown", error: "STALE_REF")],
            [step(0, "click", delivery: "delivered_unverified"), step(1, "snapshot", error: "STALE_REF")],
        ] {
            let result = try SkydiveDesktopServer.batchResult(receipt(entries)).receipt
            switch result {
            case .retryableObservation(let text), .delivered(let text), .uncertain(let text):
                #expect(!text.contains("refused_control_index"))
            default: Issue.record("Unexpected batch outcome")
            }
        }
    }

    @Test func unknownDeliveryAndBrokenAccountingCannotBeReportedAsSuccess() throws {
        let known = step(0, "press", delivery: "delivered_verified")
        for body in [
            receipt([known, step(1, "click", delivery: "delivery_uncertain", error: "TIMEOUT")]),
            receipt([known, step(1, "click")]),
            receipt([known, known]),
            receipt([known], total: 2),
            receipt([known]).merging(["completed_entries": true]) { _, new in new },
        ] {
            guard case .uncertain = try SkydiveDesktopServer.batchResult(body).receipt else {
                Issue.record("Ambiguous batch result was accepted")
                continue
            }
        }
    }

    @Test func largeObservationsCannotHideALaterFailureOrExposeAPrivateTree() throws {
        let data: Object = ["ref_count": 250, "tree": ["name": String(repeating: "private", count: 1800)]]
        var entries = (0..<63).map { step($0, "snapshot", data: data) }
        entries.append(step(63, "mouse-click", delivery: "not_delivered", error: "ACTION_NOT_SUPPORTED"))
        guard case .retryableObservation(let text) = try SkydiveDesktopServer.batchResult(receipt(entries)).receipt
        else {
            Issue.record("A rejected action was reported as delivered")
            return
        }
        let report = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object)
        #expect((report["results"] as? [[Any]])?.count == 64)
        #expect(text.utf8.count <= 8192 && !text.contains("private") && text.contains("ACTION_NOT_SUPPORTED"))
    }

    @Test func finalSnapshotPublishesOnlyTheSameControlsAsAnIndependentRead() throws {
        let read = SkydiveDesktopServer.BatchRead(
            #"[{"command":"find"},{"command":"click"},{"command":"snapshot","args":{"include_bounds":true}}]"#)
        let old = step(
            0, "find",
            data: [
                "snapshot_id": "old", "match": ["ref_id": "@old:e1", "role": "button", "name": "Previous"],
            ])
        let click = step(1, "click", delivery: "delivered_unverified")
        let nodes: [Object] = [
            [
                "role": "button", "name": "Next", "ref_id": "@new:e1", "available_actions": ["Click"],
                "bounds": ["x": 20, "y": 30, "width": 60, "height": 40],
            ],
            ["role": "textfield", "ref_id": "@new:e2", "states": ["focused"], "value": "private input"],
            ["role": "textfield", "ref_id": "@new:e3", "states": ["protected"], "name": "private field"],
        ]
        let snapshot = step(
            2, "snapshot",
            data: [
                "window": ["id": "w-17"], "tree": ["role": "window", "children": nodes] as Object,
                "snapshot_id": "new", "complete": true, "ref_count": 3,
            ])
        let expected = try SkydiveMCPControls(
            JSONSerialization.data(withJSONObject: snapshot), command: "snapshot", pid: front.pid, frontWindow: front)
        let result = try SkydiveDesktopServer.batchResult(
            receipt([old, click, snapshot]), change: "10,20,30,40", read: read, front: front)
        let current = try #require(result.observation)
        guard case .delivered(let text) = current.outcome, case .verified(let controls) = expected.outcome,
            case .delivered(let plain) = result.receipt
        else {
            Issue.record("Reading controls cannot verify a preceding input")
            return
        }
        let report = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object)
        #expect(report["controls"] as? String == controls)
        #expect(report["window_changes_during_input_xywh"] as? String == "10,20,30,40")
        #expect((report["results"] as? [[Any]])?.count == 3)
        #expect(!text.contains("Previous") && !text.contains("@old:") && !text.contains("private"))
        #expect(!plain.contains("@new:") && plain.contains("delivered_unverified"))
        #expect(current.controls.pid == front.pid && current.controls.labels == expected.labels)
        #expect(current.controls.labels["@new:e1"] == "Next" && current.controls.labels.count == 2)
        #expect(current.controls.nonTextControls == ["@new:e1"] && current.controls.targets != nil)
    }

    @Test func finalFindUsesItsOwnReferenceNamespaceAndPreservesLimitedResults() throws {
        let node = ["role": "button", "ref_id": "@now:e1", "name": "Apply"]
        for single in [false, true] {
            let read = SkydiveDesktopServer.BatchRead(
                single
                    ? #"[{"command":"find","args":{"first":true}}]"# : #"[{"command":"find","args":{"limit":1}}]"#)
            let data: Object =
                single
                ? ["snapshot_id": "now", "match": node]
                : ["snapshot_id": "now", "matches": [node], "total_matches": 3, "truncated": true]
            let result = try SkydiveDesktopServer.batchResult(
                receipt([step(0, "find", data: data)]), read: read, front: front)
            let current = try #require(result.observation)
            guard case .verified(let text) = current.outcome else {
                Issue.record("Expected a successful read")
                return
            }
            #expect(current.controls.labels == ["@now:e1": "Apply"])
            #expect(text.contains("@now:e1") && text.contains("no_write"))
        }
    }

    @Test func onlyTheRequestedFinalReadInACompleteBatchCanProvideTargets() throws {
        let read = SkydiveDesktopServer.BatchRead(#"[{"command":"press"},{"command":"find"}]"#)
        let data: Object = [
            "snapshot_id": "now", "matches": [["role": "button", "ref_id": "@now:e1"]], "total_matches": 1,
        ]
        let find = step(1, "find", data: data)
        let press = step(0, "press", delivery: "delivered_verified")
        #expect(SkydiveDesktopServer.BatchRead(#"[{"command":"snapshot"},{"command":"click"}]"#) == nil)
        for body in [
            receipt([press, find], stop: "output_limit"),
            receipt([press, find], total: 3, stop: "deadline"),
            receipt([step(0, "click", delivery: "delivered_verified"), find]),
            receipt([step(0, "press", delivery: "not_delivered"), find]),
            receipt([step(0, "press", delivery: "not_delivered", error: "STALE_REF"), find]),
            receipt([step(0, "press", delivery: "delivery_uncertain"), find]),
            receipt([press, step(1, "find", data: ["identity_unproven": true])]),
            receipt([press, step(1, "find", data: ["unexpected": "value"])]),
        ] {
            let reply = try SkydiveDesktopServer.batchResult(body, read: read, front: front)
            #expect(reply.observation == nil)
        }
        let valid = receipt([press, find])
        #expect(try SkydiveDesktopServer.batchResult(valid, read: read).observation == nil)
        #expect(try SkydiveDesktopServer.batchResult(valid, front: front).observation == nil)
    }

    @Test func oversizedControlsNeverAuthorizeInvisibleReferences() throws {
        let read = SkydiveDesktopServer.BatchRead(#"[{"command":"find"}]"#)
        let large = String(repeating: "🧑‍🚀", count: 95)
        let matches = (1...16).map { ["role": "button", "ref_id": "@now:e\($0)", "name": large] }
        let find = step(0, "find", data: ["snapshot_id": "now", "matches": matches, "total_matches": matches.count])
        let reply = try SkydiveDesktopServer.batchResult(receipt([find]), read: read, front: front)
        #expect(reply.observation == nil)
        guard case .verified(let text) = reply.receipt else {
            Issue.record("Lost receipt")
            return
        }
        #expect(text.utf8.count <= 8192 && !text.contains("@now:") && text.contains("total_matches"))
    }

    @Test func batchValidatesTheSameReferencesAndStopsAtFailureByDefault() throws {
        let entries =
            #"[{"command":"click","args":{"ref_id":"@a:e1"}},{"command":"type","args":{"ref_id":"@a:e2","text":"@b:e5"}},{"command":"drag","args":{"from":"@a:e3","to":"@a:e4"}},{"command":"find","args":{"root":"@a:e5"}}]"#
        var fields: Object = ["commands_json": entries]
        let refs = SkydiveDesktopServer.ControlReferences("desktop_batch", fields: fields)
        #expect(refs.all == (1...5).map { "@a:e\($0)" })
        #expect(refs.typing == ["@a:e2"])
        let standard = try #require(SkydiveDesktopServer.checked("desktop_batch", fields: fields))
        #expect(standard["stop_on_error"] as? Bool == true)
        fields["stop_on_error"] = false
        let independent = try #require(SkydiveDesktopServer.checked("desktop_batch", fields: fields))
        #expect(independent["stop_on_error"] as? Bool == false)
    }

    @Test func nativeBatchDeadlineLeavesRoomForTheHelperReceipt() {
        let client = SkydiveMCPClient()
        #expect(client.callTimeout("desktop_batch") == .seconds(40))
        #expect(client.callTimeout("desktop_snapshot") == .seconds(8))
        let custom = SkydiveMCPClient(executable: URL(fileURLWithPath: "/fixture"), timeout: .milliseconds(10))
        #expect(custom.callTimeout("desktop_batch") == .milliseconds(10))
        let delay = Data(#"{"ms":20000}"#.utf8)
        #expect(client.callTimeout("desktop_wait", arguments: delay) == .seconds(22))
        #expect(
            client.callTimeout("desktop_wait", arguments: Data(#"{"text":"ready","timeout":8800}"#.utf8))
                == .milliseconds(10800))
        #expect(client.callTimeout("desktop_wait", arguments: Data(#"{"ms":80000}"#.utf8)) == .seconds(40))
        #expect(custom.callTimeout("desktop_wait", arguments: delay) == .milliseconds(10))
    }
}

extension SkydiveBatchTests {
    @Test func failedConditionPreservesExactlyTheDispatchedPrefix() throws {
        for written in [true, false] {
            var entries = written ? [step(0, "click", delivery: "delivered_unverified")] : []
            entries.append(step(entries.count, "wait", error: "TIMEOUT"))
            let result = try SkydiveDesktopServer.batchResult(
                receipt(entries, total: entries.count + 1, stop: "stop_on_error")
            ).receipt
            let message: String
            switch result {
            case .delivered(let text) where written: message = text
            case .retryableObservation(let text) where !written: message = text
            default:
                Issue.record("Incorrect delivery classification for stopped segment")
                return
            }
            let fields = try #require(JSONSerialization.jsonObject(with: Data(message.utf8)) as? Object)
            #expect(fields["failed_condition_index"] as? Int == entries.count - 1)
            #expect(fields["not_started"] as? Int == 1)
            #expect(!message.contains("private"))
        }
        let refs = SkydiveDesktopServer.ControlReferences(
            "desktop_batch",
            fields: [
                "commands_json": #"[{"command":"wait","args":{"element":"@x:e4"}}]"#
            ])
        #expect(refs.all == ["@x:e4"])
    }
}
