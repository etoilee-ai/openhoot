import Foundation

/// Build the planner definitions and validation rules from the same native tools/list response.
package struct SkydiveMCPCatalog: Sendable {
    private typealias Object = [String: Any]
    package enum Problem: Error { case invalid }
    package let nativeDefinitions: Data
    private struct Schema: Sendable {
        struct Field: Sendable {
            let type: String?
            let choices: [String]?
            let stringItems: Bool
        }
        let required: Set<String>
        let fields: [String: Field]
    }
    private let parameters: [String: Schema]
    private let batchCommands: [String: [String]]
    private let conditions: SkydiveBatchConditions?
    private let snapshotBounds: Bool
    private let supportsPaths: Bool
    package let supportsWindowTyping: Bool
    package let supportsWindowClose: Bool

    package func contains(_ name: String) -> Bool { parameters[name] != nil }

    // MCP takes typed JSON in headed mode. The CLI's shell quoting rules don't apply.
    private static func plannerHelp(_ text: String) -> String {
        let content = text.prefix(
            upTo: text.range(of: "; write a negative value with = (--")?.lowerBound ?? text.endIndex)
        return content.replacingOccurrences(of: " (requires --headed)", with: "")
            .replacingOccurrences(of: "; requires --headed", with: "")
    }

    /// Keep the complete schema for each tool. Explain identical common fields
    /// once in the catalog, retaining distinct meanings and per-action warnings.
    private static func plannerSchema(_ schema: Object, explained: inout [String: Set<String>]) -> Object {
        guard var properties = schema["properties"] as? [String: [String: Any]] else { return schema }
        for (key, field) in properties {
            guard let text = field["description"] as? String else { continue }
            switch (key, text) {
            case ("ref_id", "Qualified ref from snapshot (@<snapshot_id>:eN)"):
                properties[key]?["description"] = "Observed @snapshot:eN"
            case (
                "timeout_ms",
                "Maximum ref-resolution and transient-actionability wait in milliseconds; terminal failures return immediately"
            ):
                properties[key]?["description"] = "Ref/actionability wait. Terminal errors return immediately."
            case ("window_id", "Scope to a single window ID (from list-windows)"):
                properties[key]?["description"] = "ID from list-windows"
            default: properties[key]?["description"] = plannerHelp(text)
            }
            switch key {
            case "ref_id", "timeout_ms", "app", "window_id", "xy", "modifiers", "button", "name", "combo":
                if !explained[key, default: []].insert(text).inserted {
                    properties[key]?.removeValue(forKey: "description")
                }
            default: break
            }
        }
        var result = schema
        result["properties"] = properties
        return result
    }

    /// MCP function names use underscores. The batch parser consumes CLI names.
    /// Session controls, permission changes, traces and captures must stay outside a batch.
    private static func batchCommand(_ entry: [String: Any]) -> String? {
        guard let name = entry["name"] as? String, name.hasPrefix("desktop_") else { return nil }
        let command = name.dropFirst("desktop_".count).replacingOccurrences(of: "_", with: "-")
        guard command.wholeMatch(of: #/[a-z]+(?:-[a-z]+)*/#) != nil,
            !["screenshot", "session", "trace", "batch", "sandbox", "permissions", "cursor-overlay", "skills"]
                .contains(where: command.hasPrefix)
        else { return nil }
        return command
    }

    /// One source of truth for compact step signatures and decoding. Positional
    /// arguments are strings only. All other fields keep their native names and types.
    private static func batchSignatures(_ entries: [Object]) -> [String: [String]] {
        var signatures = [String: [String]]()
        for entry in entries {
            guard let command = batchCommand(entry), let schema = entry["inputSchema"] as? Object,
                let properties = schema["properties"] as? [String: Object]
            else { continue }
            let required = schema["required"] as? [String] ?? []
            var keys = required.allSatisfy { properties[$0]?["type"] as? String == "string" } ? required : []
            // Native editors may allow omitted content. A positional edit must
            // always carry its literal payload, including an explicit empty string.
            if keys == ["ref_id"] {
                let payloads = ["text", "value"].filter { properties[$0]?["type"] as? String == "string" }
                if payloads.count == 1 { keys += payloads }
            }
            signatures[command] = keys
        }
        return signatures
    }

    private static func batchSteps(_ commands: [String: [String]], conditions: SkydiveBatchConditions?) -> Object {
        let signatures = Dictionary(grouping: commands.keys, by: { commands[$0] ?? [] })
            .map { keys, names in
                names.sorted().joined(separator: "|") + (keys.isEmpty ? "" : "(" + keys.joined(separator: ",") + ")")
            }.sorted().joined(separator: " ")
        let step: Object = [
            "type": "array", "minItems": 1,
            "items": ["anyOf": [["type": "string"], ["type": "object", "additionalProperties": true]] as [Object]],
        ]
        let format = """
            Each step is [command, ...strings] in signature order, or [command, {native fields}] for any \
            desktop tool options. Omit empty arguments. \(signatures)
            """
        return [
            "type": "array", "minItems": 1, "maxItems": 64, "items": step,
            "description": format + (conditions?.help ?? ""),
        ]
    }

    /// Prepare the read-only predictor's view once, from the same schemas used
    /// to validate execution. Most native options cannot be bound to a draft.
    package static func proposalTools(_ tools: [[String: Any]]) -> [[String: Any]] {
        // Only the main planner may target a native window. Restore the
        // original ref requirement before deriving draft batch signatures.
        let tools = tools.map { tool -> Object in
            guard let name = tool["name"] as? String, name == "desktop_type" || name == "desktop_click",
                var schema = tool["inputSchema"] as? Object,
                let fields = schema["properties"] as? [String: Object],
                fields["window_id"] != nil, fields["ref_id"] != nil,
                let required = schema["required"] as? [String], !required.contains("ref_id")
            else { return tool }
            var result = tool
            schema["required"] = ["ref_id"] + required
            result["inputSchema"] = schema
            return result
        }
        let signatures = batchSignatures(tools).filter {
            $0.value.contains("ref_id") || $0.key == "snapshot"
        }
        return tools.compactMap { tool in
            guard let name = tool["name"] as? String, SkydiveProposal.tools.contains(name),
                var schema = tool["inputSchema"] as? Object, var fields = schema["properties"] as? [String: Object]
            else { return nil }
            let description: String
            switch name {
            case "desktop_batch":
                guard fields["commands_json"]?["type"] as? String == "array",
                    signatures.values.contains(where: { $0.contains("ref_id") })
                else { return nil }
                fields = ["commands_json": batchSteps(signatures, conditions: nil)]
                description = "Group steps on stable observed controls with one final check. Stop on failure."
            case "desktop_launch":
                fields = fields.filter { $0.key == "app" }
                description = "Launch or activate the explicitly named application."
            default:
                guard fields["ref_id"] != nil else { return nil }
                fields = fields.filter { ["ref_id", "text", "value"].contains($0.key) }
                description = "Use an exact current @snapshot:eN reference."
            }
            let required = schema["required"] as? [String] ?? []
            guard !fields.isEmpty, required.allSatisfy({ fields[$0] != nil }) else { return nil }
            schema["properties"] = fields
            schema["additionalProperties"] = false
            var result = tool
            result["description"] = description
            result["inputSchema"] = schema
            return result
        }
    }

    package init(_ data: Data, screenshots: Bool = true, previewCoordinates: Bool = false) throws {
        guard data.count <= 512 * 1024,
            let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            (1...128).contains(entries.count)
        else { throw Problem.invalid }
        var native = [[String: Any]]()
        var schemas = [String: Schema]()
        var windowTyping = false
        var windowClose = false
        var explained = [String: Set<String>]()
        let commands = Self.batchSignatures(entries)
        batchCommands = commands
        conditions = SkydiveBatchConditions(entries: entries)
        snapshotBounds = entries.contains { entry in
            guard entry["name"] as? String == "desktop_snapshot",
                let schema = entry["inputSchema"] as? [String: Any],
                let properties = schema["properties"] as? [String: [String: Any]]
            else { return false }
            return properties["include_bounds"]?["type"] as? String == "boolean"
        }
        supportsPaths = entries.contains { entry in
            guard entry["name"] as? String == "desktop_drag", let schema = entry["inputSchema"] as? [String: Any],
                let properties = schema["properties"] as? [String: [String: Any]]
            else { return false }
            return properties["from_xy"] != nil && properties["to_xy"] != nil && properties["paths"] == nil
        }
        for item in entries {
            guard let name = item["name"] as? String, SkydiveAction.isDesktopTool(name),
                schemas[name] == nil, let description = item["description"] as? String,
                let schema = item["inputSchema"] as? [String: Any], schema["type"] as? String == "object",
                let properties = schema["properties"] as? [String: [String: Any]],
                let required = (schema["required"] ?? []) as? [String]
            else { throw Problem.invalid }
            if !screenshots, name == "desktop_screenshot" { continue }
            var hostSchema = schema
            var hostDescription = Self.plannerHelp(description)
            if let prefix = hostDescription.prefixMatch(of: #/^agent-desktop ([a-z0-9- ]+): /#),
                "desktop_" + prefix.1.replacing(/[- ]/, with: "_") == name
            {
                hostDescription.removeSubrange(prefix.range)
            }
            if name == "desktop_launch", properties["app"]?["type"] as? String == "string" {
                var adapted = properties
                adapted["app"]?["description"] =
                    "Name, bundle ID, bare scheme with colon or MIME type for default handler. No resource opened."
                adapted["args"]?["description"] =
                    "Ordered launch arguments. Running instances forward them or refuse before delivery."
                adapted["no_attach"]?["description"] = "Require fresh instance. Refuse without delivery if running."
                adapted["timeout"]?["description"] = "Launch deadline in ms. 0 uses 5000."
                hostSchema["properties"] = adapted
                hostDescription = "Launch or activate an application. With cdp, verify the DevTools endpoint."
            }
            if name == "desktop_press", properties["combo"] != nil {
                hostDescription = "Send a key combo. Protected shortcuts can be refused. Prefer a scoped native action."
                var adapted = properties
                adapted["app"]?["description"] = "Focus this app before pressing."
                adapted["window_id"]?["description"] = "Instance owning this window from list-windows."
                adapted["combo"]?["description"] = "Keys joined by +. Prefix a modifier with l or r for one side."
                adapted["force"]?["description"] = "Only for a specific key combo explicitly requested by the user."
                hostSchema["properties"] = adapted
            }
            if name == "desktop_close_app" {
                hostDescription = "Quit an app gracefully. This affects the entire app, not just a tab or window."
            }
            if name == "desktop_click", required == ["ref_id"], properties["ref_id"]?["type"] as? String == "string",
                properties["window_id"] == nil, properties["window_control"] == nil
            {
                windowClose = true
                var adapted = properties
                adapted["window_id"] = ["type": "string", "pattern": "^w-[1-9][0-9]{0,9}$"]
                adapted["window_control"] = ["type": "string", "enum": ["close"]]
                hostSchema["properties"] = adapted
                hostSchema["required"] = [String]()
                hostDescription = """
                    Click a current ref_id, or use only window_id and window_control=close for the observed front \
                    window's native close button. Window controls require a standalone call.
                    """
            }
            if name == "desktop_type", properties["ref_id"] != nil {
                hostDescription =
                    "Insert text at a current editor ref. Establish focus first. A focus request alone does not deliver text."
                if required.contains("ref_id"), properties["ref_id"]?["type"] as? String == "string",
                    properties["text"]?["type"] as? String == "string", properties["window_id"] == nil
                {
                    windowTyping = true
                    var adapted = properties
                    adapted["window_id"] = ["type": "string", "pattern": "^w-[1-9][0-9]{0,9}$"]
                    hostSchema["properties"] = adapted
                    hostSchema["required"] = required.filter { $0 != "ref_id" }
                    hostDescription = """
                        Type at a focused ref_id. If unavailable, only after clicking the editor in that window, \
                        use window_id + text alone (1–512 UTF-16 units, one line, no Enter).
                        """
                }
            }
            if name == "desktop_drag", supportsPaths {
                var adapted = properties
                adapted["paths"] = SkydiveDragPaths.schema
                adapted["duration"]?["description"] =
                    "Explicit timing in milliseconds. Omit for automatic low-latency movement. For paths the duration covers the entire group."
                hostSchema["properties"] = adapted
                hostDescription = "Foreground drag between two endpoints or along one or more continuous pointer paths."
            }
            if name == "desktop_screenshot" {
                // Describe the host's actual output, including the optional document crop.
                hostDescription =
                    previewCoordinates
                    ? "Observe text and geometry. A verified foreground document can include an image preview. A saved capture returns a path only."
                    : "Observe text and geometry. No image preview is shared. A saved capture returns a path only."
                var adapted = properties
                if adapted["output_path"] != nil {
                    adapted["output_path"]?["description"] =
                        "Optional local export to a new PNG. No visual analysis is returned on export."
                }
                hostSchema["properties"] = adapted
            }
            if name == "desktop_batch", properties["commands_json"]?["type"] as? String == "string", !commands.isEmpty {
                hostDescription = """
                    Sequential, non-atomic. Use latest refs. Only a final snapshot or find returns fresh controls. \
                    Stop before targets change or effects become uncertain. Max 64 steps, 16 KiB encoded.
                    """
                var adapted = properties
                adapted["commands_json"] = Self.batchSteps(commands, conditions: conditions)
                adapted["stop_on_error"]?["default"] = true
                adapted["timeout_ms"]?["default"] = 38_000
                adapted["timeout_ms"]?["maximum"] = 38_000
                hostSchema["properties"] = adapted
            }
            if screenshots, previewCoordinates, SkydiveActionPreview.pixelTools.contains(name),
                var adapted = hostSchema["properties"] as? [String: Any], adapted["frame_id"] == nil
            {
                let help =
                    name == "desktop_batch"
                    ? "Latest preview ID for pixel coordinates, top level only. Only mouse-click/mouse-move with xy and drag with from_xy/to_xy. Bounded checks and one final snapshot/find may follow all pointers. No paths or refs."
                    : "Latest preview ID for image pixel coordinates (origin top left) in xy, from_xy, to_xy or paths. Without it, coordinates are screen points."
                adapted["frame_id"] = ["type": "string", "pattern": "^[0-9a-f]{12}$", "description": help]
                hostSchema["properties"] = adapted
            }
            let function: [String: Any] = [
                "name": name, "description": hostDescription,
                "parameters": Self.plannerSchema(hostSchema, explained: &explained),
            ]
            native.append(["type": "function", "function": function])
            schemas[name] = Schema(
                required: Set(required),
                fields: properties.mapValues {
                    .init(
                        type: $0["type"] as? String, choices: $0["enum"] as? [String],
                        stringItems: ($0["items"] as? Object)?["type"] as? String == "string")
                })
        }
        supportsWindowTyping = windowTyping
        supportsWindowClose = windowClose
        parameters = schemas
        nativeDefinitions = try JSONSerialization.data(
            withJSONObject: native, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    package func wireArguments(_ name: String, arguments: Data, references: Set<String> = []) -> Data? {
        if name == "desktop_batch" { return try? batchWire(arguments, native: false, references: references) }
        if !references.isEmpty, parameters[name]?.fields["ref_id"] != nil, arguments.count <= 16_384,
            var fields = try? JSONSerialization.jsonObject(with: arguments) as? Object,
            Self.restorePrefix(&fields, references: references)
        {
            guard
                let wire = try? JSONSerialization.data(
                    withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes]),
                acceptsAction(name, arguments: wire)
            else { return nil }
            return wire
        }
        return acceptsAction(name, arguments: arguments) ? arguments : nil
    }

    /// Models sometimes omit the sigil. Never infer a snapshot, renumber
    /// controls or rewrite literal text, even when it resembles a reference.
    private static func restorePrefix(_ fields: inout Object, references: Set<String>) -> Bool {
        guard let ref = fields["ref_id"] as? String, !ref.hasPrefix("@"), ref.contains(":e"),
            references.contains("@" + ref)
        else { return false }
        fields["ref_id"] = "@" + ref
        return true
    }

    private struct InvalidBatch: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    /// Reuse the exact validation path. Only catalog field names and step indices
    /// are included in diagnostics, never arbitrary keys or rejected values.
    package func batchRejection(_ arguments: Data) -> String? {
        do {
            _ = try batchWire(arguments, native: false)
            return nil
        } catch {
            return (error as? InvalidBatch)?.reason
        }
    }

    /// Only the planner uses compact steps. Expand them before applying exactly
    /// the same command, argument, condition and size checks as native steps.
    private func expand(_ parts: [Any], index: Int) throws -> Object {
        let path = "commands_json[\(index)]"
        guard let name = parts.first as? String, let keys = batchCommands[name] else {
            throw InvalidBatch("\(path) must start with a listed command.")
        }
        var step: Object = ["command": name]
        if parts.count == 2, var options = parts[1] as? Object {
            step["before"] = options.removeValue(forKey: "before")
            step["after"] = options.removeValue(forKey: "after")
            step["args"] = options
        } else if parts.count > 1 {
            guard parts.count == keys.count + 1, let strings = parts as? [String] else {
                throw InvalidBatch(
                    "\(path) requires \(keys.joined(separator: ", ")) as strings or one native argument object.")
            }
            var fields: Object = [:]
            for (key, value) in zip(keys, strings.dropFirst()) { fields[key] = value }
            step["args"] = fields
        }
        return step
    }

    /// Check the original steps before expansion so indices match the model's
    /// proposal. At the MCP boundary only the encoded, native form is accepted.
    private func batchWire(_ arguments: Data, native: Bool, references: Set<String> = []) throws -> Data {
        let size = InvalidBatch("Maximum 16 KiB including JSON escaping.")
        guard arguments.count <= 16_384 else { throw size }
        guard var fields = try JSONSerialization.jsonObject(with: arguments) as? Object else {
            throw InvalidBatch("Expected an object with commands_json.")
        }
        let raw = fields["commands_json"]
        let steps: [Object]
        if !native, let compact = raw as? [[Any]], compact.count <= 64 {
            steps = try compact.enumerated().map { try expand($0.element, index: $0.offset) }
        } else if !native, let array = raw as? [Object] {
            steps = array
        } else if let string = raw as? String,
            let array = try? JSONSerialization.jsonObject(with: Data(string.utf8)) as? [Object]
        {
            steps = array
        } else {
            throw InvalidBatch(
                "commands_json requires 1 to 64 steps, each [command, ...strings] or [command, {native fields}].")
        }
        let count = InvalidBatch("Expected 1 to 64 entries including each before/after check.")
        guard (1...64).contains(steps.count) else { throw count }
        var entries = [Object]()
        var changed = !(raw is String)
        for (index, var step) in steps.enumerated() {
            let path = "commands_json[\(index)]"
            let before = native ? nil : step.removeValue(forKey: "before")
            let after = native ? nil : step.removeValue(forKey: "after")
            guard Set(step.keys).isSubset(of: ["command", "args"]) else {
                throw InvalidBatch("\(path) takes command and args. Put native fields inside args.")
            }
            guard let command = step["command"] as? String, batchCommands[command] != nil else {
                throw InvalidBatch("\(path).command requires a listed hyphenated name without desktop_.")
            }
            guard var values = (step["args"] ?? Object()) as? Object,
                !values.keys.contains(where: { $0.contains("screenshot") || $0.contains("trace") })
            else { throw InvalidBatch("\(path).args requires a native object without capture or trace fields.") }
            if !native, Self.restorePrefix(&values, references: references) {
                step["args"] = values
                changed = true
            }
            if !native, snapshotBounds, index == steps.count - 1, after == nil, command == "snapshot",
                values["include_bounds"] == nil
            {
                values["include_bounds"] = true
                step["args"] = values
                changed = true
            }
            let name = "desktop_" + command.replacingOccurrences(of: "-", with: "_")
            if let issue = argumentIssue(name, fields: values) {
                throw InvalidBatch("\(path).args (\(command)): \(issue)")
            }
            if before != nil || after != nil {
                if let flag = fields["stop_on_error"] {
                    guard let value = flag as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID(), value.boolValue
                    else { throw InvalidBatch("\(path) conditions require stop_on_error=true.") }
                }
                fields["stop_on_error"] = true
                changed = true
            }
            if let before { entries.append(try wait(before, path: path, after: false)) }
            entries.append(step)
            if let after { entries.append(try wait(after, path: path, after: true)) }
            guard entries.count <= 64 else { throw count }
        }
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if changed {
            let data = try JSONSerialization.data(withJSONObject: entries, options: options)
            fields["commands_json"] = String(decoding: data, as: UTF8.self)
        }
        if let issue = argumentIssue("desktop_batch", fields: fields) { throw InvalidBatch(issue) }
        guard changed else { return arguments }
        let wire = try JSONSerialization.data(withJSONObject: fields, options: options)
        guard wire.count <= 16_384 else { throw size }
        return wire
    }

    private func wait(_ input: Any, path: String, after: Bool) throws -> Object {
        let field = path + (after ? ".after" : ".before")
        guard let conditions else { throw InvalidBatch("\(field) is unavailable for this catalog.") }
        guard let values = conditions.condition(input, after: after) else {
            throw InvalidBatch("\(field) requires one supported condition, compatible fields and timeout 1–5000 ms.")
        }
        if let issue = argumentIssue("desktop_wait", fields: values) { throw InvalidBatch("\(field): \(issue)") }
        return ["command": "wait", "args": values]
    }

    /// Only top-level calls can use host extensions. Never forward
    /// the extended arguments to tools/call or accept them in a native batch.
    package func acceptsAction(_ name: String, arguments: Data) -> Bool {
        if name == "desktop_drag", supportsPaths, arguments.count <= 16_384,
            let fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any], fields["paths"] != nil
        {
            return SkydiveDragPaths(fields) != nil
        }
        if (name == "desktop_type" && supportsWindowTyping) || (name == "desktop_click" && supportsWindowClose) {
            guard arguments.count <= 16_384,
                let fields = try? JSONSerialization.jsonObject(with: arguments) as? Object
            else { return false }
            if fields["window_id"] == nil { return argumentIssue(name, fields: fields) == nil }
            guard fields.count == 2, let id = fields["window_id"] as? String,
                let number = UInt32(id.dropFirst(2)), number > 0, id == "w-\(number)"
            else { return false }
            if name == "desktop_click" { return fields["window_control"] as? String == "close" }
            guard let text = fields["text"] as? String, (1...512).contains(text.utf16.count),
                !text.trimmingCharacters(in: .whitespaces).isEmpty,
                text.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil
            else { return false }
            return true
        }
        return accepts(name, arguments: arguments)
    }

    package func accepts(_ name: String, arguments: Data) -> Bool {
        if name == "desktop_batch" { return (try? batchWire(arguments, native: true)) != nil }
        guard arguments.count <= 16_384, let args = try? JSONSerialization.jsonObject(with: arguments) as? Object
        else { return false }
        return argumentIssue(name, fields: args) == nil
    }

    private func argumentIssue(_ name: String, fields args: Object) -> String? {
        guard let schema = parameters[name] else { return "Unavailable command." }
        if name == "desktop_click", args["window_control"] != nil {
            return "Window controls require a standalone desktop_click."
        }
        if !schema.required.isSubset(of: args.keys) {
            return "Missing " + schema.required.subtracting(args.keys).sorted().joined(separator: ", ") + "."
        }
        for (key, value) in args {
            guard let field = schema.fields[key] else {
                return "Unexpected field. Allowed: " + schema.fields.keys.sorted().prefix(24).joined(separator: ", ")
            }
            if let values = field.choices, !values.contains(value as? String ?? "") {
                return "\(key) requires a listed choice."
            }
            let valid: Bool
            switch field.type {
            case "string": valid = (value as? String)?.utf8.contains(0) == false
            case "boolean": valid = CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
            case "integer", "number":
                valid =
                    value is NSNumber && CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID()
                    && (field.type != "integer" || value is Int)
            case "array":
                if field.stringItems {
                    guard let items = value as? [String], items.allSatisfy({ !$0.utf8.contains(0) }) else {
                        return "\(key) requires an array of strings."
                    }
                }
                valid = value is [Any]
            case "object": valid = value is Object
            default: valid = false
            }
            if !valid { return "\(key) requires type \(field.type ?? "unknown")." }
        }
        return nil
    }
}
