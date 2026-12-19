import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication

struct SkydiveBatchConditionsTests {
    typealias Object = [String: Any]

    private func catalog(wait: Bool = true) throws -> SkydiveMCPCatalog {
        var definitions: [String: [String: String]] = [
            "desktop_batch": ["commands_json": "string", "stop_on_error": "boolean"],
            "desktop_click": ["ref_id": "string"],
            "desktop_snapshot": ["include_bounds": "boolean"],
        ]
        if wait {
            definitions["desktop_wait"] = [
                "element": "string", "predicate": "string", "text": "string", "app": "string",
                "timeout": "integer", "event": "string", "value": "string", "window_id": "string", "ms": "integer",
            ]
        }
        let descriptors = definitions.map { name, fields -> Object in
            [
                "name": name, "description": name,
                "inputSchema": [
                    "type": "object",
                    "properties": fields.mapValues { ["type": $0] },
                ] as Object,
            ]
        }
        return try SkydiveMCPCatalog(JSONSerialization.data(withJSONObject: descriptors))
    }

    private func encode(_ entries: [Object], flag: Any? = nil, string: Bool = false) throws -> Data {
        var fields: Object = ["commands_json": entries]
        if string {
            fields["commands_json"] = String(
                decoding: try JSONSerialization.data(withJSONObject: entries), as: UTF8.self)
        }
        fields["stop_on_error"] = flag
        return try JSONSerialization.data(withJSONObject: fields)
    }

    @Test func waitsFitTheTransportDeadlineBeforeDispatch() throws {
        let catalog = try catalog()
        func accepts(_ fields: Object) throws -> Bool {
            catalog.wireArguments("desktop_wait", arguments: try JSONSerialization.data(withJSONObject: fields)) != nil
        }
        #expect(try accepts(["ms": 38_000]))
        #expect(try !accepts(["ms": 38_001]))
        #expect(try accepts(["text": "ready", "timeout": 10_000]))
        #expect(try !accepts(["text": "ready", "timeout": 60_000]))
        let entries = try #require(JSONSerialization.jsonObject(with: catalog.nativeDefinitions) as? [Object])
        let wait = try #require(
            entries.compactMap { $0["function"] as? Object }.first { $0["name"] as? String == "desktop_wait" })
        let schema = try #require(wait["parameters"] as? Object)
        let properties = try #require(schema["properties"] as? [String: Object])
        #expect((properties["ms"]?["description"] as? String)?.contains("user-requested delay") == true)
        #expect((wait["description"] as? String)?.contains("condition") == true)
    }

    @Test func nativeGuardsAndBoundsInOneCall() throws {
        let catalog = try catalog()
        let proposal: [Object] = [
            [
                "command": "click", "args": ["ref_id": "@abc:e1"],
                "before": ["element": "@abc:e1", "predicate": "enabled"],
                "after": ["event": "window-opened", "timeout": 1250] as Object,
            ],
            ["command": "snapshot"],
        ]
        let compact = Data(
            #"""
            {"commands_json":[["click",{"ref_id":"@abc:e1","before":{"element":"@abc:e1","predicate":"enabled"},
             "after":{"event":"window-opened","timeout":1250}}],["snapshot"]]}
            """#.utf8)
        for string in [true, false] {
            let input = try encode(proposal, string: string)
            let data = try #require(catalog.wireArguments("desktop_batch", arguments: input))
            #expect(catalog.wireArguments("desktop_batch", arguments: compact) == data)
            #expect(catalog.accepts("desktop_batch", arguments: data))
            #expect(catalog.wireArguments("desktop_batch", arguments: data) == data)
            let body = try #require(JSONSerialization.jsonObject(with: data) as? Object)
            #expect(body["stop_on_error"] as? Bool == true)
            let raw = try #require(body["commands_json"] as? String)
            let steps = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [Object])
            #expect(steps.compactMap { $0["command"] as? String } == ["wait", "click", "wait", "snapshot"])
            #expect((steps[0]["args"] as? Object)?["timeout"] as? Int == 800)
            #expect((steps[2]["args"] as? Object)?["timeout"] as? Int == 1250)
            #expect((steps[3]["args"] as? Object)?["include_bounds"] as? Bool == true)
            #expect(!raw.contains("before") && !raw.contains("after"))
        }
        let snapshot = try encode([["command": "snapshot", "args": ["include_bounds": false]]])
        let native = try #require(catalog.wireArguments("desktop_batch", arguments: snapshot))
        let fields = try #require(JSONSerialization.jsonObject(with: native) as? Object)
        #expect((fields["commands_json"] as? String)?.contains(#""include_bounds":false"#) == true)
    }

    @Test func unsupportedOrAmbiguousConditionsNeverBecomeUnguardedActions() throws {
        let catalog = try catalog()
        let flags: [Any] = [false, 1, "true"]
        let step: Object = ["command": "click", "before": ["text": "Ready"]]
        for flag in flags {
            let input = try encode([step], flag: flag)
            #expect(catalog.wireArguments("desktop_batch", arguments: input) == nil)
        }
        let invalid: [Object] = [
            [:], ["ms": 1000], ["text": ""], ["text": "Ready", "timeout": true], ["text": "Ready", "timeout": 0],
            ["text": "Ready", "timeout": 5001], ["element": "@a:e1", "predicate": "value"],
            ["text": "OK", "element": "@a:e1"], ["event": "focus-changed"], ["text": "Ready", "unsafe": true],
            ["text": "Ready", "window_id": "w-1", "app": "Example"],
        ]
        for bad in invalid {
            let proposal = try encode([["command": "click", "before": bad]])
            #expect(catalog.wireArguments("desktop_batch", arguments: proposal) == nil)
            let compact = try JSONSerialization.data(withJSONObject: [
                "commands_json": [["click", ["before": bad]] as [Any]]
            ])
            #expect(catalog.wireArguments("desktop_batch", arguments: compact) == nil)
        }
        let oversized = try encode(Array(repeating: step, count: 33))
        #expect(catalog.wireArguments("desktop_batch", arguments: oversized) == nil)
        let old = try self.catalog(wait: false)
        let input = try encode([step])
        #expect(old.wireArguments("desktop_batch", arguments: input) == nil)
        #expect(!String(decoding: old.nativeDefinitions, as: UTF8.self).contains(#""before""#))
    }

    @Test func rejectionPointsToTheSubmittedStepEvenAfterEarlierWaits() throws {
        let catalog = try catalog()
        let guarded: Object = [
            "command": "click", "before": ["text": "Ready"], "after": ["event": "window-opened"],
        ]
        for (step, path) in [
            (["command": "click", "args": ["ref_id": 1]] as Object, "args"),
            (["command": "click", "before": ["event": "window-opened"]], "before"),
            (["command": "click", "after": ["text": "Ready", "timeout": 0] as Object], "after"),
        ] {
            let data = try encode([guarded, step])
            #expect(catalog.wireArguments("desktop_batch", arguments: data) == nil)
            #expect(catalog.batchRejection(data)?.contains("commands_json[1].\(path)") == true)
        }
        let encoded = try encode([guarded], string: true)
        #expect(!catalog.accepts("desktop_batch", arguments: encoded))
        #expect(catalog.batchRejection(encoded) == nil)
    }

    @Test func changingTheConditionTimeoutCannotReplayAWrite() throws {
        let catalog = try catalog()
        var progress = SkydiveProgress()
        for timeout in [300, 900] {
            let proposal = try encode([["command": "click", "after": ["text": "Ready", "timeout": timeout] as Object]])
            let data = try #require(catalog.wireArguments("desktop_batch", arguments: proposal))
            let action = SkydiveAction(target: "desktop_batch", arguments: data)
            if timeout == 300 {
                #expect(progress.refusal(action) == nil)
                _ = progress.record(action, result: .verified("ok"), context: nil)
            } else {
                #expect(progress.refusal(action) != nil)
            }
        }
    }
}
