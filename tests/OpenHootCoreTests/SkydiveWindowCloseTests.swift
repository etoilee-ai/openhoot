import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication
@testable import OpenHootExecution

struct SkydiveWindowCloseTests {
    private typealias Object = [String: Any]
    private let click = "desktop_click"
    private let close = ["window_id": "w-14", "window_control": "close"]

    private func tools(
        required: [String] = ["ref_id"], ref: String = "string", extra: [String] = []
    ) throws -> SkydiveTools {
        var fields = ["ref_id": ref, "timeout_ms": "integer"]
        for key in extra { fields[key] = "string" }
        func tool(_ name: String, _ properties: [String: String], _ keys: [String]) -> Object {
            [
                "name": name, "description": name,
                "inputSchema": [
                    "type": "object", "properties": properties.mapValues { ["type": $0] },
                    "required": keys, "additionalProperties": false,
                ] as Object,
            ]
        }
        let entries = [
            tool(click, fields, required),
            tool("desktop_snapshot", ["window_id": "string", "timeout_ms": "integer"], []),
            tool("desktop_batch", ["commands_json": "string"], ["commands_json"]),
        ]
        return try SkydiveTools(catalog: JSONSerialization.data(withJSONObject: entries), previewCoordinates: true)
    }

    @MainActor @Test func onlyStandaloneClickCanRequestTheWindowControl() throws {
        let tools = try tools()
        let catalog = try #require(tools.catalog)
        #expect(catalog.supportsWindowClose)
        let definitions = try SkydiveNativeTools(tools.plannerDefinitions)
        let main = try #require(definitions.definitions.first?["inputSchema"] as? Object)
        let properties = try #require(main["properties"] as? [String: Object])
        #expect(properties["window_control"]?["enum"] as? [String] == ["close"])
        #expect(properties["window_id"]?["type"] as? String == "string")
        let draft = try #require(definitions.proposalDefinitions.first?["inputSchema"] as? Object)
        #expect(draft["required"] as? [String] == ["ref_id"])
        #expect((draft["properties"] as? Object)?.count == 1)
        let input = try JSONSerialization.data(withJSONObject: close)
        let action = try tools.parse(click, data: input, references: ["@s:e1"])
        #expect(action.arguments == input)
        #expect(!SkydiveDraft.grounded(action, references: ["@s:e1"]))
        #expect(!catalog.accepts(click, arguments: input))
        let native = Data(#"{"ref_id":"@s:e1","timeout_ms":500}"#.utf8)
        #expect(catalog.accepts(click, arguments: native))
        #expect(catalog.acceptsAction(click, arguments: native))

        let steps: [Object] = [["command": "click", "args": close]]
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: steps), as: UTF8.self)
        for commands in [encoded, steps, [["click", close] as [Any]]] as [Any] {
            let batch = try JSONSerialization.data(withJSONObject: ["commands_json": commands])
            #expect(catalog.wireArguments("desktop_batch", arguments: batch) == nil)
            #expect(!catalog.accepts("desktop_batch", arguments: batch))
        }
        let plan = try #require(tools.planCatalog)
        let data = Data(#"{"steps":[{"op":"click","label":"Close","window_control":"close","window_id":"w-14"}]}"#.utf8)
        #expect(throws: SkydiveTools.Invalid.self) { _ = try SkydivePlan(data, catalog: plan) }
    }

    @Test func closeRequiresExactlyOneCanonicalWindowAndNoOtherFields() throws {
        let tools = try tools()
        let catalog = try #require(tools.catalog)
        func accepts(_ fields: Object) throws -> Bool {
            catalog.acceptsAction(click, arguments: try JSONSerialization.data(withJSONObject: fields))
        }
        #expect(try accepts(["window_id": "w-4294967295", "window_control": "close"]))
        for id in ["w-0", "w-01", "w-4294967296", "w-+3", "3", "x-1", "w-1\n"] {
            #expect(try !accepts(["window_id": id, "window_control": "close"]))
        }
        let invalid: [Object] = [
            [:], ["window_control": "close"], ["window_id": "w-3"],
            ["window_control": "close", "ref_id": "@s:e1"],
            ["window_id": "w-3", "window_control": "minimize"],
            ["window_id": "w-3", "window_control": true],
            ["window_id": "w-3", "window_control": "close", "ref_id": "@s:e1"],
            ["window_id": "w-3", "window_control": "close", "timeout_ms": 20],
            ["window_id": "w-3", "window_control": "close", "frame_id": "abcdef123456"],
        ]
        for fields in invalid { #expect(try !accepts(fields)) }
    }

    @Test func unsupportedOrCollidingCatalogsCannotForwardWindowControls() throws {
        let input = try JSONSerialization.data(withJSONObject: close)
        for candidate in try [
            tools(required: []), tools(ref: "integer"), tools(required: ["ref_id", "timeout_ms"]),
            tools(extra: ["window_id"]), tools(extra: ["window_control"]),
            tools(required: [], extra: ["window_id", "window_control"]),
        ] {
            let catalog = try #require(candidate.catalog)
            #expect(!catalog.supportsWindowClose)
            #expect(!catalog.acceptsAction(click, arguments: input))
            #expect(!catalog.accepts(click, arguments: input))
        }
    }
}
