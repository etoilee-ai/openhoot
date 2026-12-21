import Foundation

/// Only explicitly reviewed desktop operations can enter a model's interaction catalog.
/// A native MCP update may add commands to the client, never to a listening session.
package enum SkydiveCapabilities {
    package enum Owner: String, Sendable { case eye, hand }

    /// Host capabilities have their own validation and cannot be registered by MCP.
    package static func owner(of name: String) -> Owner? {
        switch name {
        case "desktop_vision": return .eye
        case "desktop_control", "desktop_plan", SkydiveKeyHold.name: return .hand
        default: return nativeOwner(of: name)
        }
    }

    /// Resolve ownership after validation. A clipboard or screenshot request
    /// can write a file, including an implicit export of a clipboard image.
    package static func owner(of name: String, arguments: Data?) -> Owner? {
        let capability = owner(of: name)
        guard capability == .eye, let arguments else { return capability }
        return SkydiveAction(target: name, arguments: arguments).isObservation ? .eye : .hand
    }

    /// Presentation only. Dedicated transports and historical native events
    /// may appear in history without being valid desktop function names.
    package static func source(of name: String, arguments: Data? = nil) -> Owner? {
        if let owner = owner(of: name, arguments: arguments) { return owner }
        switch name {
        case "desktop_context", "web_search": return .eye
        case "desktop_permissions":
            return SkydiveAction(target: name, arguments: arguments).isObservation ? .eye : .hand
        case "Shell", "shell", "desktop_key_down", "desktop_key_up", "desktop_mouse_down", "desktop_mouse_up":
            return .hand
        default: return SkydiveAction.readOnlyTools.contains(name) ? .eye : nil
        }
    }

    fileprivate static func nativeOwner(of name: String) -> Owner? {
        switch name {
        case "desktop_snapshot", "desktop_screenshot", "desktop_find", "desktop_get", "desktop_is", "desktop_wait",
            "desktop_list_apps", "desktop_list_displays", "desktop_list_windows", "desktop_list_surfaces",
            "desktop_list_notifications", "desktop_clipboard_get":
            return .eye
        case "desktop_launch", "desktop_close_app", "desktop_focus_window", "desktop_move_window",
            "desktop_resize_window", "desktop_maximize", "desktop_minimize", "desktop_restore",
            "desktop_open_system_surface", "desktop_notification_action", "desktop_dismiss_notification",
            "desktop_dismiss_all_notifications", "desktop_clipboard_set", "desktop_clipboard_clear",
            "desktop_click", "desktop_double_click", "desktop_triple_click", "desktop_right_click",
            "desktop_hover", "desktop_drag", "desktop_mouse_click", "desktop_mouse_move", "desktop_mouse_wheel",
            "desktop_scroll", "desktop_scroll_to", "desktop_focus", "desktop_press", "desktop_type", "desktop_clear",
            "desktop_set_value", "desktop_select", "desktop_toggle", "desktop_check", "desktop_uncheck",
            "desktop_expand", "desktop_collapse", "desktop_batch":
            return .hand
        default: return nil
        }
    }
}

/// Build the planner definitions and validation rules from the same native tools/list response.
package struct SkydiveMCPCatalog: Sendable {
    private typealias Object = [String: Any]
    package enum Problem: Error { case invalid }
    package enum Scope { case native, interaction }
    // Leave room for transport and verification before the helper's 45s deadline.
    package static let maxWaitMS = 38_000
    package let nativeDefinitions: Data
    private struct Schema: Sendable {
        struct Field: Sendable {
            let type: String?
            let choices: [String]?
            let stringItems: Bool
        }
        let required: Set<String>
        let fields: [String: Field]
        let target: SkydiveTargetRule?
    }
    private let parameters: [String: Schema]
    private struct Signature: Sendable {
        let positional: [String]
        let help: String
    }
    private let batchCommands: [String: Signature]
    private let conditions: SkydiveBatchConditions?
    private let snapshotBounds: Bool
    package let supportsPaths: Bool
    package let supportsWindowTyping: Bool
    package let supportsWindowClose: Bool

    package func contains(_ name: String) -> Bool { parameters[name] != nil }

    package var supportsPointClick: Bool {
        guard let click = parameters["desktop_mouse_click"] else { return false }
        return click.fields["xy"]?.type == "string" && click.required.isSubset(of: ["xy"])
    }

    package var supportsVisualControl: Bool {
        supportsPaths && contains("desktop_snapshot") && contains("desktop_press")
    }

    // MCP takes typed JSON in headed mode. The CLI's shell quoting rules don't apply.
    private static func plannerHelp(_ text: String) -> String {
        let content = text.prefix(
            upTo: text.range(of: "; write a negative value with = (--")?.lowerBound ?? text.endIndex)
        return content.replacingOccurrences(of: " (requires --headed)", with: "")
            .replacingOccurrences(of: "; requires --headed", with: "")
    }

    /// A tool may be loaded on its own. Keep the actual input syntax on every
    /// definition, even when another tool has the same field.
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
            case "timeout_ms", "app", "name":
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

    /// Restore constraints from the native argument parser that tools/list
    /// omits. Preserve explicit choices supplied by other native versions.
    private static func normalized(_ entry: Object) -> Object {
        guard let name = entry["name"] as? String, var schema = entry["inputSchema"] as? Object,
            var fields = schema["properties"] as? [String: Object],
            let required = (schema["required"] ?? []) as? [String]
        else { return entry }
        func choices(_ key: String, _ values: [String]) {
            if fields[key]?["type"] as? String == "string", fields[key]?["enum"] == nil {
                fields[key]?["enum"] = values
            }
        }
        switch name {
        case "desktop_type", "desktop_set_value":
            // Only the CLI can take a missing payload from stdin. Keep "" valid.
            let key = name == "desktop_type" ? "text" : "value"
            if fields[key]?["type"] as? String == "string" {
                // The main tool's window alternative removes ref_id. Keep
                // compact native steps in the same order as ref-only drafts.
                schema["required"] = required.filter { $0 != key } + [key]
            }
        case "desktop_get": choices("property", ["text", "value", "title", "bounds", "role", "states"])
        case "desktop_is": choices("property", ["visible", "enabled", "checked", "focused", "expanded", "selected"])
        case "desktop_scroll": choices("direction", ["up", "down", "left", "right"])
        case "desktop_drag": choices("wait_for_scope", ["from", "to"])
        case "desktop_mouse_click", "desktop_mouse_down", "desktop_mouse_up":
            choices("button", ["left", "right", "middle"])
        default: return entry
        }
        schema["properties"] = fields
        var result = entry
        result["inputSchema"] = schema
        return result
    }

    private static func targetRule(_ name: String, _ fields: [String: Object]) -> SkydiveTargetRule? {
        SkydiveTargetRule(name, fields: Set(fields.keys.filter { fields[$0]?["type"] as? String == "string" }))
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
    private static func batchSignatures(_ entries: [Object]) -> [String: Signature] {
        var signatures = [String: Signature]()
        for entry in entries {
            guard let command = batchCommand(entry), let name = entry["name"] as? String,
                let schema = entry["inputSchema"] as? Object,
                let properties = schema["properties"] as? [String: Object]
            else { continue }
            let required = schema["required"] as? [String] ?? []
            if name == "desktop_wait", required.isEmpty {
                let fields = properties.compactMapValues { $0["type"] as? String }
                signatures[command] = Signature(
                    positional: [], help: "{" + SkydiveBatchConditions.signature(fields) + "}")
            } else if required.isEmpty, let rule = targetRule(name, properties) {
                signatures[command] = Signature(positional: [], help: "{\(rule.signature):string}")
            } else if required.allSatisfy({ properties[$0]?["type"] as? String == "string" }) {
                let help = required.isEmpty ? "" : "(" + required.joined(separator: ",") + ")"
                signatures[command] = Signature(positional: required, help: help)
            } else {
                let fields = required.map { $0 + ":" + (properties[$0]?["type"] as? String ?? "value") }
                signatures[command] = Signature(positional: [], help: "{" + fields.joined(separator: ",") + "}")
            }
        }
        return signatures
    }

    private static func batchSteps(_ commands: [String: Signature], conditions: SkydiveBatchConditions?) -> Object {
        let signatures = Dictionary(grouping: commands.keys, by: { commands[$0]?.help ?? "" })
            .map { help, names in names.sorted().joined(separator: "|") + help }.sorted().joined(separator: " ")
        let step: Object = [
            "type": "array", "minItems": 1,
            "items": ["anyOf": [["type": "string"], ["type": "object", "additionalProperties": true]] as [Object]],
        ]
        let format = """
            [command, ...strings] for (positional) or [command, {native fields}] for named arguments and options. \
            + joins fields, | separates alternatives. xy fields are "x,y" strings. Omit empty arguments. \(signatures)
            """
        return [
            "type": "array", "minItems": 1, "maxItems": 64, "items": step,
            "description": format + (conditions?.help ?? ""),
        ]
    }

    private static func interactive(_ entry: Object) -> Bool {
        guard let name = entry["name"] as? String, SkydiveAction.isDesktopTool(name)
        else { return true }  // Reject malformed entries during schema validation.
        return SkydiveCapabilities.nativeOwner(of: name) != nil
    }

    package init(
        _ data: Data, scope: Scope = .native, screenshots: Bool = true, previewCoordinates: Bool = false
    ) throws {
        guard data.count <= 512 * 1024,
            let raw = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            (1...128).contains(raw.count)
        else { throw Problem.invalid }
        // Filter before deriving compact batch signatures and validation rules.
        let entries = (scope == .interaction ? raw.filter(Self.interactive) : raw).map(Self.normalized)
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
            guard let name = item["name"] as? String, SkydiveAction.isDesktopTool(name), name != SkydiveKeyHold.name,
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
                    "Name, bundle ID, bare scheme with colon or MIME type for default handler. Use browser for the system default web browser. No resource opened."
                adapted["args"]?["description"] =
                    "Ordered launch arguments. Running instances forward them or refuse before delivery."
                adapted["no_attach"]?["description"] = "Require fresh instance. Refuse without delivery if running."
                adapted["timeout"]?["description"] = "Launch deadline in ms. 0 uses 5000."
                hostSchema["properties"] = adapted
                hostDescription = "Launch or activate an application. With cdp, verify the DevTools endpoint."
            }
            if name == "desktop_press", properties["combo"] != nil {
                hostDescription =
                    "Press a key or shortcut. Target the foreground app or window for direct key delivery. Protected shortcuts can be refused."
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
            if name == "desktop_wait" {
                let fields = properties.compactMapValues { $0["type"] as? String }
                hostDescription =
                    "Wait for one mode: " + SkydiveBatchConditions.signature(fields)
                    + ". Prefer a condition that returns as soon as the target is ready. Elapsed time alone does not verify an effect."
                var adapted = properties
                if fields["ms"] == "integer" {
                    adapted["ms"]?["description"] = "Fixed pause in milliseconds only for a user-requested delay."
                }
                for key in ["ms", "timeout"] where fields[key] == "integer" {
                    let maximum = adapted[key]?["maximum"] as? Int ?? Self.maxWaitMS
                    adapted[key]?["maximum"] = min(maximum, Self.maxWaitMS)
                }
                hostSchema["properties"] = adapted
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
                        Type text at a focused ref_id (required for browsers). Native apps without an editor ref: \
                        window_id + text alone only immediately after a single mouse click in that editor \
                        (1–512 UTF-16 units, one line, no Enter).
                        """
                }
            }
            if name == "desktop_drag", supportsPaths {
                var adapted = properties
                adapted["paths"] = SkydiveDragPaths.schema
                adapted["duration"]?["description"] =
                    "Omit for automatic pace. Milliseconds for one drag, or an upper bound for a group."
                adapted["exact_duration"] = [
                    "type": "boolean",
                    "description": "Only with paths and duration when the task requires exact timing across the group.",
                ]
                hostSchema["properties"] = adapted
                hostDescription =
                    "Foreground drag between endpoints or along paths. Start paths inside the window, clear of its 5-point resize border."
            }
            if name == "desktop_screenshot" {
                // Describe the host's actual output, including the optional document crop.
                hostDescription =
                    previewCoordinates
                    ? "Request a factual survey of the current workspace with pixel centers. A saved capture returns a path only."
                    : "Only save a new PNG to output_path. No image is shared."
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
                var adapted = hostSchema["properties"] as? [String: Object], adapted["frame_id"] == nil
            {
                // The native server only sees mapped screen points. Its absolute-only
                // descriptions do not describe the image input accepted by the host.
                if name == "desktop_mouse_click" {
                    hostDescription = "Click a point. Use xy with frame_id for a preview."
                } else if name == "desktop_mouse_move" {
                    hostDescription = "Move to a point. Use xy with frame_id for a preview."
                }
                for key in ["xy", "from_xy", "to_xy"] where adapted[key] != nil {
                    adapted[key]?["description"] =
                        "x,y string. Image pixels with frame_id, otherwise observed screen points."
                }
                adapted["window_xy"]?["description"] =
                    "x,y in window points with window_id. After a preview, use only a current control's window point. Never copy image pixels."
                let help =
                    name == "desktop_batch"
                    ? "Required for preview pixels, top level only. Only mouse-click/mouse-move with xy and drag with from_xy/to_xy. Bounded checks and one final snapshot/find may follow all pointers. No paths, refs or window coordinates."
                    : "Required for preview points or paths. Use the latest frame ID and pixels from the image's top left, including margins."
                adapted["frame_id"] = ["type": "string", "pattern": "^[0-9a-f]{12}$", "description": help]
                hostSchema["properties"] = adapted
            }
            let target = Self.targetRule(name, properties)
            if let target {
                hostDescription +=
                    " " + target.help
                    + (name == "desktop_drag" && supportsPaths ? " Or paths alone with optional duration." : "")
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
                }, target: target)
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
        guard let name = parts.first as? String, let signature = batchCommands[name] else {
            throw InvalidBatch("\(path) must start with a listed command.")
        }
        var step: Object = ["command": name]
        if parts.count == 2, var options = parts[1] as? Object {
            step["before"] = options.removeValue(forKey: "before")
            step["after"] = options.removeValue(forKey: "after")
            step["args"] = options
        } else if parts.count > 1 {
            let keys = signature.positional
            guard !keys.isEmpty else {
                throw InvalidBatch("\(path) takes one named argument object for \(name)\(signature.help).")
            }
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
            throw InvalidBatch("\(field) is invalid." + conditions.help)
        }
        if let issue = argumentIssue("desktop_wait", fields: values) { throw InvalidBatch("\(field): \(issue)") }
        return ["command": "wait", "args": values]
    }

    /// Only top-level calls can use host extensions. Never forward
    /// the extended arguments to tools/call or accept them in a native batch.
    package func acceptsAction(_ name: String, arguments: Data) -> Bool {
        if name == "desktop_batch" { return accepts(name, arguments: arguments) }
        return actionRejection(name, arguments: arguments) == nil
    }

    package func actionRejection(_ name: String, arguments: Data) -> String? {
        if name == SkydiveKeyHold.name {
            guard supportsVisualControl else { return "Visual controls unavailable." }
            return SkydiveKeyHold(data: arguments) == nil
                ? "Use one arrow or two perpendicular arrows in keys and an integer duration_ms from 40 to 2500." : nil
        }
        guard arguments.count <= 16_384, let fields = try? JSONSerialization.jsonObject(with: arguments) as? Object
        else { return "Expected a JSON object up to 16 KiB." }
        if name == "desktop_drag", supportsPaths, fields["paths"] != nil {
            guard SkydiveDragPaths(fields) != nil else {
                return
                    "Use paths (1–64 arrays of at least two [x,y] number pairs, 1024 total). Optional duration (1–30000 ms). exact_duration=true requires duration."
            }
            return nil
        }
        if (name == "desktop_type" && supportsWindowTyping) || (name == "desktop_click" && supportsWindowClose) {
            if fields["window_id"] == nil, fields["window_control"] == nil, fields["ref_id"] != nil {
                return argumentIssue(name, fields: fields)
            }
            let hint =
                name == "desktop_click"
                ? "Use ref_id or only window_id (w-N) and window_control=close."
                : "Use ref_id with text, or only window_id (w-N) and text (one line, 1–512 UTF-16 units) after clicking the editor."
            guard fields.count == 2, let id = fields["window_id"] as? String,
                let number = UInt32(id.dropFirst(2)), number > 0, id == "w-\(number)"
            else { return hint }
            if name == "desktop_click" { return fields["window_control"] as? String == "close" ? nil : hint }
            guard let text = fields["text"] as? String, (1...512).contains(text.utf16.count),
                !text.trimmingCharacters(in: .whitespaces).isEmpty,
                text.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil
            else { return hint }
            return nil
        }
        return argumentIssue(name, fields: fields)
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
            let missing = schema.required.subtracting(args.keys).sorted()
            return "Missing " + missing.map { $0 + ":" + (schema.fields[$0]?.type ?? "value") }.joined(separator: ", ")
                + "."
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
            if ["xy", "window_xy", "from_xy", "to_xy"].contains(key), let point = value as? String {
                let pair = point.components(separatedBy: ",")
                guard pair.count == 2,
                    pair.allSatisfy({ Double($0.trimmingCharacters(in: .whitespacesAndNewlines))?.isFinite == true })
                else { return "\(key) requires a string 'x,y' with two finite numbers." }
            }
        }
        switch name {
        case "desktop_wait": return SkydiveBatchConditions.waitIssue(args)
        case "desktop_mouse_click":
            if let count = args["count"] as? Int, !(1...100).contains(count) { return "count requires integer 1–100." }
        case "desktop_hover":
            if let duration = args["duration"] as? Int, duration != 0 { return "Omit duration or use integer 0." }
        case "desktop_type":
            if let interval = args["interval_ms"] as? Int, !(1...2000).contains(interval) {
                return "interval_ms requires integer 1–2000."
            }
        default: break
        }
        return schema.target?.issue(args)
    }
}
