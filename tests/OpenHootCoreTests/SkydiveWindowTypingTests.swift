import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication

struct SkydiveWindowTypingTests {
    private typealias Object = [String: Any]
    private let type = "desktop_type"

    private func catalog(
        required: [String] = ["ref_id"], text: String? = "string", nativeWindow: Bool = false
    ) throws -> SkydiveMCPCatalog {
        var properties = ["ref_id": "string", "timeout_ms": "integer"]
        properties["text"] = text
        if nativeWindow { properties["window_id"] = "string" }
        let tools: [Object] = [
            [
                "name": type, "description": "Insert",
                "inputSchema": [
                    "type": "object", "properties": properties.mapValues { ["type": $0] },
                    "required": required,
                ] as Object,
            ],
            [
                "name": "desktop_batch", "description": "Group",
                "inputSchema": [
                    "type": "object", "properties": ["commands_json": ["type": "string"]],
                    "required": ["commands_json"],
                ] as Object,
            ],
        ]
        return try SkydiveMCPCatalog(JSONSerialization.data(withJSONObject: tools))
    }

    @MainActor @Test func onlyMainThreadCanRequestWindowTypingAndItNeverReachesMCP() throws {
        let catalog = try catalog()
        let tools = try SkydiveResponsePolicy(definitions: catalog.nativeDefinitions)
        let main = try #require(tools.mainFunctions.first?["parameters"] as? Object)
        let draft = try #require(tools.predictionFunctions.first?["parameters"] as? Object)
        #expect((main["properties"] as? Object)?["window_id"] != nil)
        #expect(main["required"] as? [String] == ["text"])
        #expect((draft["properties"] as? Object)?["window_id"] == nil)
        #expect(draft["required"] as? [String] == ["ref_id", "text"])
        let fields = ["window_id": "w-8", "text": "Test"]
        let input = try JSONSerialization.data(withJSONObject: fields)
        #expect(catalog.wireArguments(type, arguments: input) == input)
        #expect(!catalog.accepts(type, arguments: input))
        let native = Data(#"{"ref_id":"@s:e1","text":"One\nTwo","timeout_ms":500}"#.utf8)
        #expect(catalog.accepts(type, arguments: native))
        #expect(catalog.acceptsAction(type, arguments: native))
        let encoded = try JSONSerialization.data(withJSONObject: [["command": "type", "args": fields] as Object])
        let compact = [["type", fields] as [Any]]
        for steps in [String(decoding: encoded, as: UTF8.self), compact] as [Any] {
            let batch = try JSONSerialization.data(withJSONObject: ["commands_json": steps])
            #expect(catalog.wireArguments("desktop_batch", arguments: batch) == nil)
            #expect(!catalog.acceptsAction("desktop_batch", arguments: batch))
        }
    }

    @Test func validatesWindowAndSingleLineTextWithoutAcceptingOtherFields() throws {
        let catalog = try catalog(required: ["ref_id", "text"])
        let limit = String(repeating: "😃", count: 256)
        func accepts(_ fields: Object) throws -> Bool {
            catalog.acceptsAction(type, arguments: try JSONSerialization.data(withJSONObject: fields))
        }
        #expect(try accepts(["window_id": "w-4294967295", "text": limit]))
        #expect(try accepts(["window_id": "w-1", "text": "世界"]))
        for id in ["w-0", "w-01", "w-4294967296", "w-+3", "3", "x-1", "w-1\n"] {
            #expect(try !accepts(["window_id": id, "text": "Hello"]))
        }
        for text in ["", " ", "a\nb", "a\rb", "a\tb", "a\u{00}b", "a\u{2028}b", "a\u{2029}b", limit + "a"] {
            #expect(try !accepts(["window_id": "w-5", "text": text]))
        }
        let invalid: [Object] = [
            ["window_id": "w-5"], ["text": "Test"], ["window_id": "w-5", "text": false],
            ["window_id": "w-5", "text": "Test", "ref_id": "@s:e1"],
            ["window_id": "w-5", "text": "Test", "timeout_ms": 10],
            ["window_id": "w-5", "text": "Test", "enter": true],
        ]
        for fields in invalid { #expect(try !accepts(fields)) }
    }

    @Test func extensionRequiresACompatibleNativeEditor() throws {
        let args = Data(#"{"window_id":"w-4","text":"Hi"}"#.utf8)
        for catalog in try [
            catalog(required: []), catalog(text: nil), catalog(text: "integer"), catalog(nativeWindow: true),
        ] {
            #expect(!catalog.supportsWindowTyping)
            #expect(!catalog.acceptsAction(type, arguments: args))
        }
    }
}
