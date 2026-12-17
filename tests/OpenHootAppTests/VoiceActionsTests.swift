import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import XCTest

@testable import OpenHootDesktop

final class VoiceActionsTests: XCTestCase {
    private let view = DesktopView(
        picture: WindowPicture(
            jpeg: Data([1, 2, 3]), width: 800, height: 600, windowID: 42,
            frame: CGRect(x: 0, y: 0, width: 400, height: 300)),
        app: RunningApp(pid: 17, name: "Canvas", bundleID: nil), title: "Study", ticket: 9)

    private func native(_ plan: VoiceActions, _ name: String, review: Bool = false) throws -> LocalToolArguments {
        XCTAssertEqual(plan.tool, name)
        let tool = try XCTUnwrap(ConnectorLibrary.voiceTools.first { $0.name == name })
        XCTAssertEqual(tool.policy.requiresConfirmation, review)
        return try tool.arguments(plan.arguments)
    }

    func testOnlyFinalSpeechOffersTheSequence() throws {
        for draft: Int? in [nil, 2] {
            let request = VoiceModelRequest(input: [], draft: draft, canNavigate: true)
            XCTAssertTrue(JSONSerialization.isValidJSONObject(request.declarations))
            let names = request.declarations.compactMap { $0["name"] as? String }
            XCTAssertEqual(names.filter { $0 == "computer_actions" }.count, draft == nil ? 1 : 0)
        }
    }

    func testSameElementApproachAndClickHaveOnlyOneNativeTarget() throws {
        let move = ["id": "m", "type": "move", "element": "e5"]
        let click = ["id": "c", "type": "click", "element": "e5"]
        let plan = try VoiceActions(["updates": [move, click], "approval": "one-use"])
        let args = try native(plan, "act")
        XCTAssertEqual(plan.ids, ["m", "c"])
        XCTAssertEqual(args.strings, ["action": "press", "element": "e5", "approval": "one-use"])
        XCTAssertThrowsError(
            try VoiceActions(["updates": [move, ["id": "c", "type": "click", "element": "e4"]]]))
        XCTAssertThrowsError(try VoiceActions(["updates": [click, click]]))
        XCTAssertThrowsError(try VoiceActions(["updates": [click], "draft": 3]))
    }

    func testTextDeltasAreSealedOnceAndPressKeepsNativeApproval() throws {
        let begin = ["id": "t", "type": "text", "op": "begin", "text": "Open"]
        let delta = ["id": "t", "op": "delta", "append": " Hoot"]
        let ready = ["id": "t", "op": "ready"]
        let plan = try VoiceActions(["updates": [begin, delta, ready], "app": "Canvas"])
        let args = try native(plan, "type_text")
        XCTAssertEqual(args.strings, ["text": "Open Hoot", "app": "Canvas"])
        XCTAssertEqual(plan.ids, ["t"])
        for (type, key) in [("press", "return"), ("hotkey", "cmd+l")] {
            let request = try VoiceActions([
                "app": "Canvas", "approval": "once", "updates": [["id": "k", "type": type, "key": key]],
            ])
            let keyArgs = try native(request, "press_key")
            XCTAssertEqual(keyArgs.strings, ["app": "Canvas", "approval": "once", "key": key])
        }
        for bad in [[begin], [delta], [begin, delta], [begin, ["id": "x", "op": "ready"]], [begin, ready, ready]] {
            XCTAssertThrowsError(try VoiceActions(["updates": bad, "app": "Canvas"]))
        }
    }

    func testBatchReviewBindsOneViewOneTargetAndRespectsNavigation() throws {
        let focus = ["id": "f", "type": "focus", "element": "e4"]
        let text = ["id": "t", "type": "text", "element": "e4", "text": "Hello"]
        let key = ["id": "k", "type": "press", "element": "e4", "key": "tab"]
        let plan = try VoiceActions(["view": view.id, "updates": [focus, text, key]])
        let args = try native(plan, "computer_commands", review: true)
        XCTAssertEqual(args.integers["batch"], 1)
        var stream = DesktopCommands(viewID: try args.text("view"))
        let updates = try args.text("updates")
        let steps = try stream.accept(batch: 1, updates: updates, for: view)
        XCTAssertEqual(steps.map(\.id), ["f", "t", "k"])
        XCTAssertEqual(steps[1].action, .type(element: "e4", text: "Hello"))
        XCTAssertEqual(steps[2].action, .key(element: "e4", chord: try KeyChord("tab")))
        XCTAssertThrowsError(try stream.accept(batch: 1, updates: updates, for: view))
        XCTAssertThrowsError(try VoiceActions(["updates": [focus, text]]))
        XCTAssertThrowsError(try VoiceActions(["view": view.id, "updates": [focus, key, text]]))
        XCTAssertThrowsError(
            try VoiceActions(["view": view.id, "updates": [text, ["id": "x", "type": "click", "element": "e2"]]]))
        let cancel = try VoiceActions([
            "view": view.id,
            "updates": [focus, ["id": "t", "op": "begin", "type": "text"], ["id": "t", "op": "cancelled"]],
        ])
        XCTAssertNil(cancel.tool)
        XCTAssertTrue(cancel.arguments.isEmpty && cancel.ids.isEmpty)
    }

    func testPixelGesturesAlwaysKeepTheViewAndReview() throws {
        let start: [String: Any] = ["id": "m", "type": "move", "x": 16, "y": 40]
        for type in ["click", "drag", "scroll"] {
            var action: [String: Any] = ["id": "g", "type": type, "x": 16, "y": 40, "summary": "Canvas"]
            if type == "drag" {
                action["end_x"] = 22
                action["end_y"] = 30
            }
            if type == "scroll" { action["lines"] = -4 }
            let plan = try VoiceActions(["view": view.id, "updates": [start, action]])
            let args = try native(plan, "gesture", review: true)
            XCTAssertEqual(args.strings["view"], view.id)
            let gesture = try DesktopGesture(args, view: view)
            XCTAssertEqual(gesture.start, try view.point(x: 16, y: 40))
            XCTAssertThrowsError(try VoiceActions(["updates": [start, action]]))
            action["x"] = true
            XCTAssertThrowsError(try VoiceActions(["view": view.id, "updates": [action]]))
        }
    }

    func testInkOnlyPreviewsAndWaitInspectsChangesLocally() throws {
        let rows: [[String: Any]] = [
            ["id": "i", "type": "ink", "op": "begin", "x": 5, "y": 8],
            ["id": "i", "op": "delta", "x": 30, "y": 50],
            ["id": "i", "op": "ready"],
        ]
        let plan = try VoiceActions(["view": view.id, "updates": rows])
        let args = try native(plan, "preview_commands")
        var stream = DesktopCommands(viewID: view.id)
        let paths = try stream.preview(batch: 1, updates: args.text("updates"), for: view)
        XCTAssertEqual(paths, [[try view.point(x: 5, y: 8), try view.point(x: 30, y: 50)]])
        let wait: [String: Any] = ["id": "a", "type": "wait", "ms": 420]
        let inspect: [String: Any] = ["id": "b", "type": "inspect"]
        let pair = try VoiceActions(["view": view.id, "updates": [wait, inspect]])
        let comparison = try native(pair, "inspect")
        XCTAssertEqual(comparison.strings["after"], view.id)
        XCTAssertEqual(comparison.integers["timeout_ms"], 420)
        XCTAssertThrowsError(try VoiceActions(["updates": [wait, inspect]]))
    }
}
