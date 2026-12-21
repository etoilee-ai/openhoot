import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

final class SkydiveArgumentTests: XCTestCase {
    typealias Object = [String: Any]

    private func tools(previewCoordinates: Bool = true) throws -> SkydiveTools {
        var entries = [Object]()
        func tool(_ name: String, _ strings: [String], _ required: [String] = [], extra: [String: String] = [:]) {
            var fields = extra.mapValues { ["type": $0] }
            for key in strings { fields[key] = ["type": "string"] }
            if strings.contains("xy") { fields["xy"]?["description"] = "Absolute coordinates as x,y" }
            if strings.contains("ref_id") {
                fields["ref_id"]?["description"] = "Qualified ref from snapshot (@<snapshot_id>:eN)"
            }
            let schema: Object = ["type": "object", "properties": fields, "required": required]
            entries.append(["name": "desktop_" + name, "description": name, "inputSchema": schema])
        }
        tool("type", ["ref_id", "text"], ["ref_id"])
        tool("set_value", ["ref_id", "value"], ["ref_id"])
        tool("hover", ["ref_id", "xy"], extra: ["duration": "integer"])
        tool("mouse_click", ["xy", "window_id", "window_xy", "button"], extra: ["count": "integer"])
        tool("mouse_wheel", [], ["x", "y"], extra: ["x": "number", "y": "number"])
        tool("focus_window", ["app", "title", "window_id"])
        tool("drag", ["from_xy", "to_xy", "from", "to"])
        tool("batch", ["commands_json"], ["commands_json"], extra: ["stop_on_error": "boolean"])
        tool(
            "wait", ["text", "event", "app", "window", "window_id", "element", "predicate", "value", "action"],
            extra: ["timeout": "integer", "notification": "boolean"])
        for name in ["get", "clear", "focus", "check"] { tool(name, ["ref_id"], ["ref_id"]) }
        return try SkydiveTools(
            catalog: JSONSerialization.data(withJSONObject: entries), previewCoordinates: previewCoordinates)
    }

    @MainActor func testMainSchemasKeepRequiredPayloadAndStandaloneSyntax() throws {
        let bridge = try SkydiveResponsePolicy(definitions: tools().plannerDefinitions)
        func schema(_ tools: [Object], _ name: String) throws -> Object {
            try XCTUnwrap(tools.first { $0["name"] as? String == "desktop_" + name }?["parameters"] as? Object)
        }
        let main = try schema(bridge.mainFunctions, "type")
        XCTAssertEqual(main["required"] as? [String], ["text"])
        for (name, key) in [("hover", "ref_id"), ("mouse_click", "xy")] {
            let fields = try XCTUnwrap(schema(bridge.mainFunctions, name)["properties"] as? [String: Object])
            XCTAssertNotNil(fields[key]?["description"])
        }
        let click = try XCTUnwrap(schema(bridge.mainFunctions, "mouse_click")["properties"] as? [String: Object])
        let windowHelp = try XCTUnwrap(click["window_xy"]?["description"] as? String)
        XCTAssertTrue(windowHelp.contains("window points"))
        XCTAssertTrue(windowHelp.contains("Never copy image pixels"))
        let batch = try XCTUnwrap(schema(bridge.mainFunctions, "batch")["properties"] as? [String: Object])
        XCTAssertTrue(try XCTUnwrap(batch["frame_id"]?["description"] as? String).contains("window coordinates"))
        let help = try XCTUnwrap(batch["commands_json"]?["description"] as? String)
        for part in [
            "type(ref_id,text)", "mouse-click{xy|window_id+window_xy:string}", "mouse-wheel{x:number,y:number}",
            "timeout:integer",
        ] {
            XCTAssertTrue(help.contains(part), part)
        }
    }

    func testWindowRelativeClicksRemainAvailableWithoutPreviews() throws {
        let native = try tools(previewCoordinates: false)
        let point = #"{"window_id":"w-3","window_xy":"7,2"}"#
        let batch = #"{"commands_json":[["mouse-click",\#(point)]]}"#
        XCTAssertNil(try native.parse("desktop_mouse_click", data: Data(point.utf8)).frameID)
        XCTAssertNil(try native.parse("desktop_batch", data: Data(batch.utf8)).frameID)
    }

    func testStandaloneAndBatchShareTargetAndPayloadRules() throws {
        let tools = try tools()
        let catalog = try XCTUnwrap(tools.catalog)
        func check(_ command: String, _ args: Object, valid: Bool) throws {
            let name = "desktop_" + command.replacingOccurrences(of: "-", with: "_")
            let data = try JSONSerialization.data(withJSONObject: args)
            let step: [Any] = [command, args]
            let batch = try JSONSerialization.data(withJSONObject: ["commands_json": [step]])
            XCTAssertEqual(catalog.accepts(name, arguments: data), valid, command)
            XCTAssertEqual((try? tools.parse(name, data: data)) != nil, valid, command)
            XCTAssertEqual((try? tools.parse("desktop_batch", data: batch)) != nil, valid, command)
            if !valid {
                let reason = tools.rejection("desktop_batch", data: batch)
                XCTAssertTrue(reason.contains("commands_json[0]"), reason)
                XCTAssertFalse(reason.contains("PRIVATE"))
            }
        }
        for (command, key) in [("type", "text"), ("set-value", "value")] {
            try check(command, ["ref_id": "@s:e1"], valid: false)
            try check(command, ["ref_id": "@s:e1", key: ""], valid: true)
        }
        try check("mouse-click", ["xy": "-3.5, 1", "count": 2], valid: true)
        try check("mouse-click", ["window_id": "w-3", "window_xy": "7,2"], valid: true)
        try check("mouse-click", ["window_id": "w-3", "xy": "7,2"], valid: false)
        try check("mouse-click", ["window_xy": "7,2"], valid: false)
        try check("mouse-click", ["xy": "NaN,2"], valid: false)
        try check("mouse-click", ["xy": "7,2", "count": true], valid: false)
        try check("hover", ["ref_id": "@s:e1", "xy": "7,2"], valid: false)
        try check("drag", ["from": "@s:e2", "to_xy": "2,4"], valid: true)
        try check("drag", ["from_xy": "2,4", "to": "@s:e2"], valid: true)
        try check("drag", ["from": "@s:e1", "from_xy": "1,2", "to": "@s:e2"], valid: false)
        try check("focus-window", ["app": "Sample", "title": "Report"], valid: true)
        try check("focus-window", ["window_id": "w-3", "app": "Sample"], valid: true)
        try check("wait", ["event": "window-opened", "window": "Report"], valid: true)
        try check("wait", ["notification": true, "text": "Report"], valid: true)
        try check("wait", ["event": "surface-appeared"], valid: false)
        try check("wait", ["element": "@s:e1", "predicate": "value"], valid: false)
        try check("wait", ["text": "PRIVATE", "element": "@s:e1"], valid: false)
        for name in ["mouse-click", "hover", "drag", "focus-window", "wait"] { try check(name, [:], valid: false) }
    }

    func testRejectedTargetsAndGuardsExplainTheConditionWithoutEchoingInput() throws {
        let tools = try tools()
        for (name, arguments, hint) in [
            (
                "desktop_mouse_click", #"{"window_xy":"2,4","window_id":"PRIVATE","frame_id":"0123456789ab"}"#,
                "frame_id"
            ),
            ("desktop_type", #"{"ref_id":"PRIVATE"}"#, "text:string"),
            (
                "desktop_batch", #"{"commands_json":[["hover",{"xy":"3,4","after":{"event":"surface-appeared"}}]]}"#,
                "app:string"
            ),
            (
                "desktop_batch", #"{"commands_json":[["hover",{"xy":"3,4","after":{"text":"PRIVATE","timeout":-1}}]]}"#,
                "timeout:integer"
            ),
        ] {
            let data = Data(arguments.utf8)
            XCTAssertThrowsError(try tools.parse(name, data: data))
            let reason = tools.rejection(name, data: data)
            XCTAssertTrue(reason.contains(hint), reason)
            XCTAssertFalse(reason.contains("PRIVATE"))
        }
    }
}
