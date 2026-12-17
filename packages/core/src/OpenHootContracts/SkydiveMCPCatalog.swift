import Foundation

/// Build the planner definitions and validation rules from the same native tools/list response.
package struct SkydiveMCPCatalog: Sendable {
    package enum Problem: Error { case invalid }
    package let nativeDefinitions: Data
    private struct Schema: Sendable {
        struct Field: Sendable {
            let type: String?
            let choices: [String]?
        }
        let required: Set<String>
        let fields: [String: Field]
    }
    private let parameters: [String: Schema]
    private let batchCommands: Set<String>
    private let conditions: SkydiveBatchConditions?
    private let snapshotBounds: Bool
    private let supportsPaths: Bool

    package func contains(_ name: String) -> Bool { parameters[name] != nil }

    /// Keep constraints, defaults and platform-specific parameter help. Only
    /// shorten known boilerplate in the planner's copy of the native catalog.
    private static func plannerSchema(_ schema: [String: Any]) -> [String: Any] {
        guard var properties = schema["properties"] as? [String: [String: Any]] else { return schema }
        for (key, field) in properties {
            switch (key, field["description"] as? String) {
            case ("ref_id", "Qualified ref from snapshot (@<snapshot_id>:eN)"):
                properties[key]?["description"] = "Observed @snapshot:eN"
            case (
                "timeout_ms",
                "Maximum ref-resolution and transient-actionability wait in milliseconds; terminal failures return immediately"
            ):
                properties[key]?["description"] = "Ref/actionability wait. Terminal errors return immediately."
            case ("window_id", "Scope to a single window ID (from list-windows)"):
                properties[key]?["description"] = "ID from list-windows"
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

    package init(_ data: Data, screenshots: Bool = true, previewCoordinates: Bool = false) throws {
        guard data.count <= 512 * 1024,
            let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            (1...128).contains(entries.count)
        else { throw Problem.invalid }
        var native = [[String: Any]]()
        var schemas = [String: Schema]()
        let commands = Set(entries.compactMap(Self.batchCommand))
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
            let prefix =
                "agent-desktop " + name.dropFirst("desktop_".count).replacingOccurrences(of: "_", with: "-") + ": "
            var hostDescription =
                description.hasPrefix(prefix) ? String(description.dropFirst(prefix.count)) : description
            if name == "desktop_launch", properties["app"]?["type"] as? String == "string" {
                var adapted = properties
                adapted["app"]?["description"] =
                    "Application name or bundle ID. For the machine’s configured default, a bare URL scheme ending in a colon or a MIME type resolves to the registered application. No resource is opened."
                hostSchema["properties"] = adapted
                hostDescription = "Launch an app by name, bundle ID or system default association. " + hostDescription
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
            if name == "desktop_batch", let original = properties["commands_json"],
                original["type"] as? String == "string", !commands.isEmpty
            {
                hostDescription = """
                    Execute known operations in order in one round trip. Non-atomic. Each entry uses the command's \
                    native arguments. Stop at dependencies that require a new decision. Per-entry receipts distinguish \
                    delivery, failure and skipped work. A successful final snapshot or find can return fresh controls.
                    """
                var step: [String: Any] = [
                    "command": ["type": "string", "enum": commands.sorted()] as [String: Any],
                    "args": ["type": "object", "additionalProperties": true] as [String: Any],
                ]
                if let conditions {
                    step["before"] = conditions.schema(after: false)
                    step["after"] = conditions.schema(after: true)
                    hostDescription += """
                         Conditions run locally as wait entries, each counting toward 64 entries. They require \
                        stop_on_error. Keep uncertain effects and irreversible decisions separate.
                        """
                }
                let entry: [String: Any] = [
                    "type": "object", "additionalProperties": false, "required": ["command"],
                    "properties": step,
                ]
                let array: [String: Any] = ["type": "array", "minItems": 1, "maxItems": 64, "items": entry]
                var adapted = properties
                adapted["commands_json"] = ["anyOf": [array, original]]
                adapted["stop_on_error"]?["default"] = true
                hostSchema["properties"] = adapted
            }
            if screenshots, previewCoordinates, SkydiveActionPreview.pixelTools.contains(name),
                var adapted = hostSchema["properties"] as? [String: Any], adapted["frame_id"] == nil
            {
                adapted["frame_id"] = [
                    "type": "string",
                    "description":
                        "Latest preview ID for image pixel coordinates (origin top left) in xy, from_xy, to_xy or paths across this pointer operation or batch. Without it, coordinates are screen points.",
                ]
                hostSchema["properties"] = adapted
            }
            let function: [String: Any] = [
                "name": name, "description": hostDescription, "parameters": Self.plannerSchema(hostSchema),
            ]
            native.append(["type": "function", "function": function])
            schemas[name] = Schema(
                required: Set(required),
                fields: properties.mapValues {
                    .init(type: $0["type"] as? String, choices: $0["enum"] as? [String])
                })
        }
        parameters = schemas
        nativeDefinitions = try JSONSerialization.data(
            withJSONObject: native, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Keep the MCP contract intact, including the byte limit after JSON escaping.
    package func wireArguments(_ name: String, arguments: Data) -> Data? {
        var wire = arguments
        if name == "desktop_batch", arguments.count <= 16_384,
            var fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any]
        {
            let raw = fields["commands_json"]
            var entries: [[String: Any]]
            if let steps = raw as? [[String: Any]] {
                entries = steps
            } else if let string = raw as? String,
                let steps = try? JSONSerialization.jsonObject(with: Data(string.utf8)) as? [[String: Any]]
            {
                entries = steps
            } else {
                return nil
            }
            var changed = !(raw is String)
            if entries.contains(where: { $0["before"] != nil || $0["after"] != nil }) {
                guard let expanded = conditions?.expand(entries) else { return nil }
                if let flag = fields["stop_on_error"] {
                    guard let value = flag as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID(), value.boolValue
                    else { return nil }
                }
                fields["stop_on_error"] = true
                entries = expanded
                changed = true
            }
            if snapshotBounds, let last = entries.indices.last, entries[last]["command"] as? String == "snapshot",
                var args = (entries[last]["args"] ?? [:]) as? [String: Any], args["include_bounds"] == nil
            {
                args["include_bounds"] = true
                entries[last]["args"] = args
                changed = true
            }
            if !changed { return acceptsAction(name, arguments: arguments) ? arguments : nil }
            let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
            guard let data = try? JSONSerialization.data(withJSONObject: entries, options: options) else { return nil }
            fields["commands_json"] = String(decoding: data, as: UTF8.self)
            guard let encoded = try? JSONSerialization.data(withJSONObject: fields, options: options) else {
                return nil
            }
            wire = encoded
        }
        return acceptsAction(name, arguments: wire) ? wire : nil
    }

    /// Only a top-level host call may use a gesture extension. Never forward
    /// the extended arguments to tools/call or accept them in a native batch.
    package func acceptsAction(_ name: String, arguments: Data) -> Bool {
        if name == "desktop_drag", supportsPaths, arguments.count <= 16_384,
            let fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any], fields["paths"] != nil
        {
            return SkydiveDragPaths(fields) != nil
        }
        return accepts(name, arguments: arguments)
    }

    package func accepts(_ name: String, arguments: Data) -> Bool {
        guard arguments.count <= 16_384,
            let args = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any]
        else { return false }
        return accepts(name, fields: args)
    }

    private func accepts(_ name: String, fields args: [String: Any]) -> Bool {
        guard let schema = parameters[name], schema.required.isSubset(of: args.keys) else { return false }
        if name == "desktop_batch" {
            guard let raw = args["commands_json"] as? String,
                let steps = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]],
                (1...64).contains(steps.count)
            else { return false }
            for step in steps {
                guard Set(step.keys).isSubset(of: ["command", "args"]), let item = step["command"] as? String,
                    batchCommands.contains(item),
                    let values = (step["args"] ?? [String: Any]()) as? [String: Any],
                    !values.keys.contains(where: { $0.contains("screenshot") || $0.contains("trace") }),
                    accepts("desktop_" + item.replacingOccurrences(of: "-", with: "_"), fields: values)
                else { return false }
            }
        }
        for (key, value) in args {
            guard let property = schema.fields[key] else { return false }
            if let values = property.choices, !values.contains(value as? String ?? "") { return false }
            switch property.type {
            case "string": guard let text = value as? String, !text.utf8.contains(0) else { return false }
            case "boolean":
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
            case "integer", "number":
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                    property.type != "integer" || value is Int
                else { return false }
            case "array": guard value is [Any] else { return false }
            case "object": guard value is [String: Any] else { return false }
            default: return false
            }
        }
        return true
    }
}
