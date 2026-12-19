import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

extension SkydiveResponsePolicy {
    var mainFunctions: [Object] { mainTools.first?["tools"] as? [Object] ?? [] }
    var predictionFunctions: [Object] { predictionTools.first?["tools"] as? [Object] ?? [] }
}

@MainActor
final class SkydiveResponsePolicyTests: XCTestCase {
    private typealias Policy = SkydiveResponsePolicy
    private typealias Object = [String: Any]

    private func policy(_ names: [String]) throws -> Policy {
        let definitions: [Object] = names.map { name in
            let schema: Object = [
                "type": "object",
                "properties": name == "desktop_launch"
                    ? ["app": ["type": "string"]] : ["ref_id": ["type": "string"], "window_id": ["type": "string"]],
                "required": [String](),
            ]
            return ["type": "function", "function": ["name": name, "parameters": schema] as Object]
        }
        return try Policy(definitions: JSONSerialization.data(withJSONObject: definitions))
    }

    private func functions(_ namespace: Object?) throws -> [Object] {
        let item = try XCTUnwrap(namespace)
        XCTAssertEqual(item["type"] as? String, "namespace")
        XCTAssertEqual(item["name"] as? String, "desktop")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(item))
        let tools = try XCTUnwrap(item["tools"] as? [Object])
        for tool in tools {
            XCTAssertEqual(tool["type"] as? String, "function")
            XCTAssertEqual(tool["strict"] as? Bool, false)
            XCTAssertNil(tool["inputSchema"])
        }
        return tools
    }

    func testViewportOptionsFollowTheAvailableActions() throws {
        let launch = try policy(["desktop_launch"])
        XCTAssertTrue(launch.instructions.contains("app=browser"))
        XCTAssertTrue((launch.predictionFunctions.first?["description"] as? String)?.contains("app=browser") == true)
        let visual = try policy(["desktop_screenshot", "desktop_press", "desktop_maximize"]).instructions
        XCTAssertTrue(visual.contains("If the view is insufficient"))
        XCTAssertFalse(visual.contains("zoom out") || visual.contains("enlarge the window"))
        XCTAssertFalse(try policy(["desktop_find"]).instructions.contains("If the view is insufficient"))
    }

    func testMainAndDraftExposeDistinctActionContracts() throws {
        let policy = try policy(["desktop_click", "desktop_snapshot", "desktop_control"])
        XCTAssertEqual(policy.names, ["desktop_click", "desktop_snapshot", "desktop_control", "shell"])
        XCTAssertTrue(policy.instructions.contains("desktop_control"))
        XCTAssertFalse(policy.instructions.contains("desktop_plan"))
        XCTAssertEqual(policy.mainTools.count, 2)
        XCTAssertEqual(policy.mainTools.last?["type"] as? String, "web_search")
        let main = try functions(policy.mainTools.first)
        XCTAssertEqual(Set(main.compactMap { $0["name"] as? String }), policy.names)
        let shell = try XCTUnwrap(main.first { $0["name"] as? String == "shell" }?["parameters"] as? Object)
        XCTAssertEqual(shell["additionalProperties"] as? Bool, false)
        XCTAssertEqual(shell["required"] as? [String], ["command"])
        let fields = try XCTUnwrap(shell["properties"] as? [String: Object])
        XCTAssertEqual(fields.count, 1)
        XCTAssertEqual(fields["command"]?["type"] as? String, "string")

        XCTAssertEqual(policy.predictionTools.count, 1)
        let draft = try functions(policy.predictionTools.first)
        XCTAssertEqual(draft.compactMap { $0["name"] as? String }, ["desktop_click"])
        let target = try XCTUnwrap(draft.first?["parameters"] as? Object)
        XCTAssertEqual(target["required"] as? [String], ["ref_id"])
        XCTAssertNil((target["properties"] as? Object)?["window_id"])
    }

    func testOnlyLongRunningMainToolsRequireAPublicMilestone() throws {
        let stages: Set<String> = [
            "desktop_control", "desktop_batch", "desktop_plan", "desktop_snapshot", "desktop_find",
            "desktop_screenshot", "desktop_hold", "desktop_click", "desktop_mouse_click", "desktop_press",
        ]
        let policy = try policy(stages.sorted() + ["desktop_list_windows"])
        for function in policy.mainFunctions {
            let name = try XCTUnwrap(function["name"] as? String)
            let schema = try XCTUnwrap(function["parameters"] as? Object)
            let fields = try XCTUnwrap(schema["properties"] as? [String: Object])
            XCTAssertEqual(fields["progress"] != nil, stages.contains(name))
            XCTAssertEqual(
                (schema["required"] as? [String] ?? []).contains("progress"),
                ["desktop_control", "desktop_batch", "desktop_plan"].contains(name))
        }
        for function in policy.predictionFunctions {
            let schema = try XCTUnwrap(function["parameters"] as? Object)
            XCTAssertNil((schema["properties"] as? Object)?["progress"])
        }
        let data = try JSONSerialization.data(withJSONObject: [SkydiveControlSpace.definition(pointer: true)])
        let control = try Policy(definitions: data)
        let schema = try XCTUnwrap(control.mainFunctions.first?["parameters"] as? Object)
        let variants = try XCTUnwrap(schema["anyOf"] as? [Object])
        XCTAssertEqual(schema["required"] as? [String], ["goal", "mode", "progress"])
        for variant in variants {
            let required = variant["required"] as? [String] ?? []
            XCTAssertEqual(variant["maxProperties"] as? Int, 3 + required.count)
        }
        let shortcuts = try XCTUnwrap(variants.first { ($0["required"] as? [String])?.contains("tap_keys") == true })
        XCTAssertEqual(shortcuts["required"] as? [String], ["tap_keys", "evidence"])
        let modes = try XCTUnwrap(shortcuts["properties"] as? [String: Object])
        XCTAssertEqual(modes["mode"]?["enum"] as? [String], ["motion"])
    }

    func testRejectsInjectedAndDuplicateFunctionsAndOmitsEmptyDraftNamespace() throws {
        for names in [["shell"], ["web_search"], ["desktop_bad-name"], ["desktop_click", "desktop_click"]] {
            XCTAssertThrowsError(try policy(names))
        }
        XCTAssertThrowsError(try Policy(definitions: Data(count: 128 * 1024 + 1)))
        let empty = try policy([])
        XCTAssertTrue(empty.predictionTools.isEmpty)
        XCTAssertEqual(empty.names, ["shell"])
    }

    func testStatusCannotPublishUnfinishedWorkOrReplayAnUncertainAction() throws {
        func result(_ state: String, _ barrier: String = "clear", _ remaining: String = "") throws -> SkydivePlanResult
        {
            try Policy.outcome(
                #"{"state":"\#(state)","barrier":"\#(barrier)","remaining":"\#(remaining)","message":"Result"}"#)
        }
        XCTAssertEqual(try result("completed"), .answer("Result"))
        XCTAssertEqual(try result("completed", "clear", "Unmet"), .inProgress("Unmet"))
        XCTAssertEqual(try result("blocked", "exhausted", "Check"), .inProgress("Check"))
        XCTAssertEqual(try result("waitingForSpeech"), .answer("WAIT_FOR_SPEECH"))
        XCTAssertEqual(try result("unrelated"), .answer("—"))
        for barrier in ["uncertainEffect", "missingInput", "access"] {
            XCTAssertThrowsError(try result("inProgress", barrier)) {
                XCTAssertEqual(($0 as? SkydivePlannerBlocked)?.message, "Result")
            }
        }
        XCTAssertThrowsError(try result("completed", "clear", "TOOL desktop_click"))
        XCTAssertThrowsError(try Policy.outcome(#"{"state":"completed","message":"Done"}"#))
    }

    func testOnlyAnUninspectedInformationGapCanReopenABlockedDecision() throws {
        let gap = #"{"state":"blocked","barrier":"missingInput","remaining":"Resolve target","message":"Unknown"}"#
        XCTAssertEqual(try Policy.outcome(gap, canInspect: true), .inProgress("Resolve target"))
        XCTAssertThrowsError(try Policy.outcome(gap))
        for barrier in ["uncertainEffect", "access"] {
            XCTAssertThrowsError(
                try Policy.outcome(gap.replacingOccurrences(of: "missingInput", with: barrier), canInspect: true))
        }
    }

    func testStructuredFormatsMatchEachConsumer() throws {
        func fields(_ format: Object) throws -> [String] {
            XCTAssertTrue(JSONSerialization.isValidJSONObject(format))
            XCTAssertEqual(format["type"] as? String, "json_schema")
            XCTAssertEqual(format["strict"] as? Bool, true)
            let schema = try XCTUnwrap(format["schema"] as? Object)
            XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
            let keys = try XCTUnwrap(schema["properties"] as? Object).keys.sorted()
            XCTAssertEqual(keys, schema["required"] as? [String])
            return keys
        }
        XCTAssertEqual(Policy.statusFormat["name"] as? String, "status")
        XCTAssertEqual(try fields(Policy.statusFormat), ["barrier", "message", "remaining", "state"])
        XCTAssertEqual(
            try fields(Policy.controlReviewFormat),
            ["checkpoint", "finding", "impact", "observedRules", "opportunity"])
        let tags = #"{"classify":["Control"]}"#
        XCTAssertEqual(try fields(Policy.observerFormat(hasImage: false, input: "{}")), ["description"])
        XCTAssertEqual(try fields(Policy.observerFormat(hasImage: false, input: tags)), ["description", "functions"])
        XCTAssertEqual(
            try fields(Policy.observerFormat(hasImage: true, input: tags)),
            ["criterion", "description", "missingEvidence", "verdict"])
        XCTAssertEqual(try fields(Policy.adviceFormat(.anticipate)), ["description"])
        XCTAssertEqual(try fields(Policy.adviceFormat(.recover)), ["description"])
        XCTAssertEqual(try fields(Policy.adviceFormat(.continuation)), ["steps"])
    }
}
