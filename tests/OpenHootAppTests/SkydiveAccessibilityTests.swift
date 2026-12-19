import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

/// Synthetic responses shaped like agent-desktop. No foreground apps or keyboard events.
struct SkydiveAccessibilityTests {
    private func controls(_ command: String, _ data: [String: Any], expectedInput: String? = nil) throws
        -> SkydiveMCPControls
    {
        let json: [String: Any] = ["ok": true, "command": command, "data": data]
        return try SkydiveMCPControls(
            JSONSerialization.data(withJSONObject: json), command: command, pid: 17, expectedInput: expectedInput)
    }

    @Test func ambiguousControlsRetainTheirNearestContainerAfterSorting() throws {
        func section(_ title: String, ref: Int, focused: Bool) -> [String: Any] {
            let control: [String: Any] = [
                "role": "button", "ref_id": "@abc:e\(ref)", "name": "Edit", "states": focused ? ["focused"] : [],
            ]
            let wrapper: [String: Any] = ["role": "group", "children": [control], "value": "Private field"]
            return ["role": "group", "name": title, "children": [wrapper], "interactive": false]
        }
        let children: [[String: Any]] = [
            section("Billing", ref: 1, focused: false), section("Delivery", ref: 2, focused: true),
            ["role": "button", "ref_id": "@abc:e3", "name": "Close"],
        ]
        let tree: [String: Any] = ["role": "window", "children": children]
        let result = try controls("snapshot", ["tree": tree, "snapshot_id": "abc", "complete": true])
        guard case .verified(let body) = result.outcome else {
            Issue.record("Missing observation")
            return
        }
        #expect(body.contains("@abc:e2 button Edit [in Delivery] [focused]"))
        #expect(body.contains("@abc:e1 button Edit [in Billing]"))
        #expect(!body.contains("Private field") && !body.contains("Close [in"))
        #expect(result.labels == ["@abc:e1": "Edit", "@abc:e2": "Edit", "@abc:e3": "Close"])
    }

    @Test func inspectedWindowIsDistinctFromForegroundInputDestination() throws {
        let data = Data(
            #"{"command":"snapshot","ok":true,"data":{"window":{"id":"w-11","title":"Document"},"snapshot_id":"abc","complete":true,"tree":{"role":"window","children":[{"role":"button","name":"Next","ref_id":"@abc:e7"}]}}}"#
                .utf8)
        let result = try SkydiveMCPControls(
            data, command: "snapshot", pid: 17,
            frontWindow: .init(pid: 17, id: 22, bounds: CGRect(x: 0, y: 0, width: 300, height: 200)))
        guard case .verified(let body) = result.outcome else {
            Issue.record("Missing observation")
            return
        }
        #expect(body.contains("Window w-11 Document") && body.contains("Frontmost window is w-22"))
        #expect(body.contains("bounds [0,0,300,200]"))
        #expect(result.labels == ["@abc:e7": "Next"])
    }

    @MainActor @Test func speechPreparationBindsOneCommandAndRestoresOnlyVisiblePointerTargets() throws {
        let command = UUID()
        let focus = UUID()
        let reservation = SkydiveMCPControls.Reservation(command: command, focus: focus)
        #expect(reservation.matches(command, focus: focus, now: reservation.created + .milliseconds(1999)))
        #expect(!reservation.matches(command, focus: focus, now: reservation.created + .seconds(2)))
        #expect(!reservation.matches(UUID(), focus: focus))
        #expect(!reservation.matches(command, focus: UUID()))
        #expect(!reservation.matches(command, focus: nil))

        let front = SkydiveLiveFrames.Window(pid: 17, id: 23, bounds: CGRect(x: 0, y: 0, width: 600, height: 400))
        let data = Data(
            """
            {"command":"snapshot","ok":true,"data":{"window":{"id":"w-23"},"snapshot_id":"abc","complete":true,
            "tree":{"role":"window","children":[
              {"role":"button","ref_id":"@abc:e1","name":"Next","bounds":{"x":40,"y":80,"width":20,"height":20}},
              {"role":"button","ref_id":"@abc:e2","states":["hidden"],"bounds":{"x":10,"y":10,"width":20,"height":20}}
            ]}}}
            """.utf8)
        let controls = try SkydiveMCPControls(
            data, command: "snapshot", pid: 17, frontWindow: front, reservation: reservation)
        #expect(controls.targets?.window == front)
        #expect(controls.outcome == .verified("Window w-23\n@abc:e1 button Next"))
        #expect(controls.pointerTargets == ["@abc:e1": CGPoint(x: 50, y: 90)])
        let pointer = SkydivePointerTargets()
        var position: CGPoint?
        pointer.onPointer = { position = $0.point }
        let click = Data(#"{"ref_id":"@abc:e1"}"#.utf8)
        pointer.reset(restoring: controls.pointerTargets)
        pointer.begin("desktop_click", arguments: click)
        #expect(position == CGPoint(x: 50, y: 90))
        pointer.reset()
        pointer.begin("desktop_click", arguments: click)
        #expect(position == nil)
    }

    @Test func controlCoordinatesRequireTheSameFrontWindowAndScreenSpace() throws {
        let data = Data(
            #"{"command":"snapshot","ok":true,"data":{"window":{"id":"w-33"},"snapshot_id":"abc","complete":true,"tree":{"role":"window","children":[{"role":"button","name":"Next","ref_id":"@abc:e7","bounds":{"x":-91,"y":8,"width":20,"height":40}},{"role":"button","name":"Back","ref_id":"@abc:e9","bounds_space":"window","bounds":{"x":11,"y":8,"width":20,"height":40}}]}}}"#
                .utf8)
        for id: UInt32 in [33, 44] {
            let front = SkydiveLiveFrames.Window(
                pid: 17, id: id, bounds: CGRect(x: -100, y: 0, width: 300, height: 200))
            let result = try SkydiveMCPControls(data, command: "snapshot", pid: 17, frontWindow: front)
            guard case .verified(let body) = result.outcome else {
                Issue.record("Missing observation")
                return
            }
            #expect(body.contains("[xy -81,28]") == (id == 33))
            #expect(!body.contains("[xy 21,28]"))
            #expect((result.targets?.references(["xy": "-81,28"]) == true) == (id == 33))
        }
    }

    @Test func onlyOneVisibleFocusedEditorInTheFrontSnapshotCanSkipWindowActivation() throws {
        let window = SkydiveLiveFrames.Window(pid: 17, id: 33, bounds: CGRect(x: 0, y: 0, width: 400, height: 300))
        func snapshot(_ fields: [[String: Any]], id: String = "w-33", expected: String? = nil) throws
            -> SkydiveMCPControls
        {
            let body: [String: Any] = [
                "window": ["id": id], "snapshot_id": "abc", "complete": true,
                "tree": ["role": "window", "children": fields] as [String: Any],
            ]
            let data = try JSONSerialization.data(withJSONObject: ["command": "snapshot", "ok": true, "data": body])
            return try SkydiveMCPControls(
                data, command: "snapshot", pid: 17, expectedInput: expected, frontWindow: window)
        }
        let field: [String: Any] = [
            "role": "textfield", "ref_id": "@abc:e1", "states": ["focused"],
            "bounds": ["x": 30, "y": 15, "width": 200, "height": 30],
        ]
        let editor = try snapshot([field])
        #expect(editor.focusedEditor == "@abc:e1")
        #expect(editor.editorValue == nil)
        var typed = field
        typed["value"] = ""
        #expect(try snapshot([typed]).editorValue == .empty)
        typed["value"] = "private"
        #expect(try snapshot([typed], expected: "private").editorValue == .matchesInput)
        #expect(try snapshot([typed], expected: "priv").editorValue == .other)
        #expect(try snapshot([typed], id: "w-4", expected: "private").editorValue == nil)
        typed["states"] = ["focused", "protected"]
        #expect(try snapshot([typed], expected: "private").editorValue == nil)
        #expect(try snapshot([typed], id: "w-4").keyboardOnlyEditor == nil)
        let covered = try snapshot([field], id: "w-4")
        #expect(covered.focusedEditor == nil)
        #expect(covered.keyboardOnlyEditor?.windowID == "w-4")
        #expect(covered.keyboardOnlyEditor?.point == CGPoint(x: 130, y: 30))
        #expect(covered.pointerTargets.isEmpty)
        #expect(covered.targets == nil)
        var noBounds = field
        noBounds["bounds"] = nil
        #expect(try snapshot([noBounds]).keyboardOnlyEditor == nil)
        noBounds["available_actions"] = ["TypeText"]
        #expect(try snapshot([noBounds]).keyboardOnlyEditor?.ref == "@abc:e1")
        noBounds["source_window_id"] = "w-99"
        #expect(try snapshot([noBounds]).keyboardOnlyEditor == nil)
        var other = field
        other["ref_id"] = "@abc:e2"
        other["value"] = "private"
        #expect(try snapshot([field, other], expected: "private").editorValue == nil)
        #expect(try snapshot([field, other]).focusedEditor == nil)
        #expect(try snapshot([field, other], id: "w-4").keyboardOnlyEditor == nil)
        for states in [["focused", "protected"], ["focused", "readonly"], ["selected"]] {
            other["states"] = states
            #expect(try snapshot([other, ["role": "button", "ref_id": "@abc:e3"]]).focusedEditor == nil)
        }
        let action = SkydiveAction(
            target: "desktop_click", arguments: Data(#"{"ref_id":"@abc:e1"}"#.utf8))
        #expect(editor.remainingPoints(after: .targetActionUnsupported, action: action, front: window) != nil)
        #expect(editor.remainingPoints(after: .targetActionUnsupported, action: action, front: nil) == nil)
        for reason in [MCPRefusal.timeout, .targetOccluded, .staleRef, .targetHidden, .targetHitUnknown, .permission] {
            #expect(editor.remainingPoints(after: reason, action: action, front: window) == nil)
        }
        let batch = SkydiveAction(target: "desktop_batch", arguments: action.arguments)
        #expect(editor.remainingPoints(after: .unsupported, action: batch, front: window) == nil)
    }

    @Test func legacyActionsCannotReachTheDesktop() {
        for name in ["search", "message", "open_app", "press", "codex", "type_text"] {
            let data = Data("{\"kind\":\"\(name)\",\"target\":\"Sample\"}".utf8)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(SkydiveAction.self, from: data) }
        }
    }

    @Test func focusedAndSelectedStatesReachThePlannerWithoutExposingValues() throws {
        let fields: [[String: Any]] = [
            [
                "role": "textfield", "name": "Search", "ref_id": "@abc:e1", "interactive": true,
                "states": ["focused", "unknown state"], "value": "private",
            ],
            ["role": "row", "name": "Sample", "ref_id": "@abc:e2", "states": ["selected"]],
            ["role": "textfield", "name": "Other", "ref_id": "@abc:e3", "states": ["protected"]],
        ]
        let result = try controls(
            "find", ["snapshot_id": "abc", "matches": fields, "total_matches": fields.count, "truncated": false])
        #expect(result.outcome == .verified("@abc:e1 textfield Search [focused]\n@abc:e2 row Sample [selected]"))
        #expect(result.labels == ["@abc:e1": "Search", "@abc:e2": "Sample"])
    }

    @Test func genuineFocusedAndSelectedActionsSurviveLongSidebars() throws {
        var nodes: [[String: Any]] = (1...80).map {
            ["role": "button", "name": "Item \($0)", "ref_id": "@abc:e\($0)"]
        }
        nodes.append([
            "role": "row", "name": "Selected", "ref_id": "@abc:e81", "states": ["selected"],
            "available_actions": ["Click", "SetFocus", "Click", "vendor private"],
        ])
        nodes.append([
            "role": "textfield", "name": "Search", "ref_id": "@abc:e82", "states": ["focused"],
            "available_actions": ["SetValue", "TypeText"], "value": "private",
        ])
        nodes.append([
            "role": "textfield", "name": "private", "ref_id": "@abc:e83", "states": ["protected", "focused"],
        ])
        nodes.append([
            "role": "statictext", "name": "private", "ref_id": "@abc:e84", "states": ["selected"], "interactive": false,
        ])
        let tree: [String: Any] = ["role": "window", "children": nodes]
        let results = [
            try controls("snapshot", ["snapshot_id": "abc", "tree": tree, "complete": true]),
            try controls("find", ["snapshot_id": "abc", "matches": nodes, "total_matches": nodes.count]),
        ]
        for result in results {
            guard case .verified(let body) = result.outcome else {
                Issue.record("No verified observation")
                continue
            }
            #expect(
                body.hasPrefix(
                    "@abc:e82 textfield Search [focused] [can type,set_value]\n@abc:e81 row Selected [selected] [can click,focus]\n@abc:e1 button Item 1"
                ))
            #expect(!body.contains("private"))
            #expect(result.labels.count == 60)
            #expect(result.labels["@abc:e59"] == nil)
            #expect(result.labels["@abc:e82"] == "Search")
        }
    }

    @Test func unreferencedFocusPrioritizesNestedActionsAndEditorsWithoutTransferringFocus() throws {
        let toolbar: [[String: Any]] = (1...80).map {
            ["role": "button", "name": String(repeating: "X", count: 96), "ref_id": "@abc:e\($0)"]
        }
        let nested: [[String: Any]] = [
            ["role": "button", "name": "Nested", "ref_id": "@abc:e81", "available_actions": ["Click"]],
            [
                "role": "group", "name": "Editor", "ref_id": "@abc:e82", "available_actions": ["TypeText"],
                "value": "private",
            ],
            ["role": "textfield", "name": "private", "ref_id": "@abc:e83", "states": ["readonly"]],
            [
                "role": "group", "states": ["hidden"],
                "children": [
                    ["role": "textfield", "name": "private", "ref_id": "@abc:e84", "states": ["focused"]]
                ],
            ],
        ]
        let children: [[String: Any]] =
            toolbar + [
                [
                    "role": "group", "states": ["focused"], "interactive": false,
                    "children": [
                        ["role": "group", "children": nested]
                    ],
                ],
                ["role": "group", "name": "Other", "ref_id": "@abc:e85", "states": ["editable"]],
                ["role": "textfield", "name": "Input", "ref_id": "@abc:e86"],
                ["role": "row", "name": "Selected", "ref_id": "@abc:e87", "states": ["selected"]],
            ]
        let tree: [String: Any] = ["role": "window", "states": ["focused"], "children": children]
        let result = try controls(
            "snapshot", ["snapshot_id": "abc", "tree": tree, "complete": true], expectedInput: "private")
        guard case .verified(let body) = result.outcome else {
            Issue.record("No verified observation")
            return
        }
        let first = body.split(separator: "\n").prefix(5).compactMap { $0.split(separator: " ").first }
        #expect(first == ["@abc:e87", "@abc:e82", "@abc:e81", "@abc:e85", "@abc:e86"])
        #expect(!body.contains("private") && !body.contains("[focused]") && !body.contains("last input"))
        #expect(body.count <= 2200)
        #expect(result.labels["@abc:e80"] == nil)
        #expect(result.labels["@abc:e83"] == nil && result.labels["@abc:e84"] == nil)
    }

    @Test func readbackComparesOnlyFocusedEditableValuesAndNeverIncludesTheirContents() throws {
        for (value, status) in [
            ("token", "value matches last input"),
            ("tok", "value matches first 3 of 5 UTF-16 units of last input"),
            ("private token", "value contains last input] [extra text present, not an exact match"),
            ("private", "last input absent"),
        ] {
            let nodes: [[String: Any]] = [
                ["role": "group", "ref_id": "@abc:e1", "states": ["focused", "editable"], "value": value],
                ["role": "textfield", "ref_id": "@abc:e2", "states": ["editable"], "value": "token"],
                ["role": "button", "ref_id": "@abc:e3", "states": ["focused"], "value": "token"],
                ["role": "textfield", "ref_id": "@abc:e4", "states": ["focused", "protected"], "value": "token"],
            ]
            let data: [String: Any] = ["snapshot_id": "abc", "matches": nodes, "total_matches": nodes.count]
            let result = try controls("find", data, expectedInput: "token")
            guard case .verified(let body) = result.outcome,
                case .verified(let plain) = try controls("find", data).outcome
            else {
                Issue.record("No verified observation")
                return
            }
            #expect(body.split(separator: "\n").first?.hasSuffix("[\(status)]") == true)
            #expect(body.components(separatedBy: "last input").count == 2)
            #expect(!body.contains("private") && !body.contains("token") && !plain.contains("last input"))
        }
    }

    @MainActor @Test func uncertainDeliveryRequiresNewEvidenceAndCannotBeReplayed() throws {
        let receipt = ["disposition": ["delivery": "delivered_unverified"]]
        guard case .delivered = try SkydiveDesktopServer.toolResult(receipt) else {
            Issue.record("Preserve observed dispatch separately from its unverified effect.")
            return
        }
        let rejected = ["disposition": ["delivery": "not_delivered", "retry": "safe"]]
        guard case .retryableObservation = try SkydiveDesktopServer.toolResult(rejected) else {
            Issue.record("Explicit non-delivery should allow replanning.")
            return
        }
        for delivery in ["delivery_uncertain", "unknown", "not_delivered"] {
            let receipt = ["disposition": ["delivery": delivery]]
            guard case .uncertain = try SkydiveDesktopServer.toolResult(receipt) else {
                Issue.record("Only an observation may follow an unverified write.")
                continue
            }
        }
        let verified = ["disposition": ["delivery": "delivered_verified"]]
        guard case .verified = try SkydiveDesktopServer.toolResult(verified) else {
            Issue.record("The native delivery status was lost.")
            return
        }
    }

    @MainActor @Test func verifiedActivationPreservesNativeLaunchEvidence() throws {
        let result = try SkydiveDesktopServer.toolResult(["pid": 42, "window_id": "w-12"], foreground: "Fixture")
        #expect(result == .verified(#"{"foreground":"Fixture","result":{"pid":42,"window_id":"w-12"}}"#))
    }

    @Test func buttonLabelsDoNotInferFocusOrChangeRouting() throws {
        for name in ["Search", "Send", "查找", "开放", "Unknown"] {
            let node = ["role": "button", "name": name, "ref_id": "@abc:e1"]
            let result = try controls("find", ["snapshot_id": "abc", "match": node])
            #expect(result.outcome == .verified("@abc:e1 button \(name)"))
        }
    }

    @Test func typeChecksUseControlRolesAndExplicitCapabilitiesRatherThanNames() throws {
        let nodes: [[String: Any]] = [
            ["role": "button", "ref_id": "@abc:e1", "name": "Text field"],
            ["role": "textfield", "ref_id": "@abc:e2", "name": "Button"],
            ["role": "group", "ref_id": "@abc:e3", "name": "Editor"],
            ["role": "button", "ref_id": "@abc:e4", "available_actions": ["Type"]],
        ]
        let result = try controls(
            "find", ["snapshot_id": "abc", "matches": nodes, "total_matches": nodes.count, "truncated": false])
        #expect(result.nonTextControls == ["@abc:e1"])
        #expect(result.labels.count == nodes.count)
    }

    @Test func staleRefsCannotAuthorizeASecondControl() throws {
        for ref in ["@e1", "@other:e1", "@abc:e0", "@abc:e-1", "@abc:e4294967296", "@abc:e3x"] {
            let node = ["role": "button", "name": "Sample", "ref_id": ref]
            let result = try controls("find", ["snapshot_id": "abc", "match": node])
            #expect(result.labels.isEmpty)
        }
        let duplicate = ["role": "button", "name": "Sample", "ref_id": "@abc:e1"]
        #expect(throws: (any Error).self) {
            try controls(
                "find",
                ["snapshot_id": "abc", "matches": [duplicate, duplicate], "total_matches": 2, "truncated": false])
        }
    }

    @Test func hiddenAndSecureAncestorsNeverExposeChildActions() throws {
        let button = ["role": "button", "name": "Example", "ref_id": "@abc:e1"]
        for state in ["secure", "protected", "disabled", "hidden", "offscreen"] {
            let tree: [String: Any] = ["role": "group", "states": [state], "children": [button]]
            let result = try controls("snapshot", ["snapshot_id": "abc", "tree": tree, "complete": true])
            #expect(result.labels.isEmpty)
        }
    }

    @Test func rejectsInvalidObservationsAndCrossCommandReplies() throws {
        let error = Data(#"{"ok":false,"command":"find","error":{"code":"STALE_REF"}}"#.utf8)
        #expect(throws: (any Error).self) { try SkydiveObservation.decode(error, command: "find") }
        let otherCommand = Data(#"{"ok":true,"command":"click","data":{}}"#.utf8)
        #expect(throws: (any Error).self) { try SkydiveObservation.decode(otherCommand, command: "snapshot") }
    }
}
