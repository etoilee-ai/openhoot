import Foundation

/// Compile optional conditions into native wait entries. The MCP server can
/// evaluate them between actions, including capturing a pre-action event baseline.
struct SkydiveBatchConditions: Sendable {
    typealias Object = [String: Any]
    private let fields: [String: String]
    private static let modes = ["element", "text", "window", "surface", "event"]
    private static let predicates = ["exists", "enabled", "visible", "actionable", "value"]
    private static let events = [
        "window-opened", "window-closed", "app-launched", "app-terminated",
        "focus-changed", "surface-appeared", "surface-dismissed",
    ]

    init?(entries: [Object]) {
        func properties(_ name: String) -> [String: Object]? {
            let entry = entries.first { $0["name"] as? String == name }
            let schema = entry?["inputSchema"] as? Object
            return schema?["properties"] as? [String: Object]
        }
        guard properties("desktop_batch")?["stop_on_error"]?["type"] as? String == "boolean",
            let fields = properties("desktop_wait"), fields["timeout"]?["type"] as? String == "integer",
            Self.modes.contains(where: { fields[$0]?["type"] as? String == "string" })
        else { return nil }
        self.fields = fields.compactMapValues { $0["type"] as? String }
    }

    var help: String {
        let modes = Self.modes.filter { fields[$0] != nil }.joined(separator: "|")
        var text =
            " Named fields can include before/after guards. Each adds one wait requiring stop_on_error. "
            + "Use one of \(modes) and optional timeout 1–5000 ms."
        if fields["predicate"] != nil { text += " Element predicates: " + Self.predicates.joined(separator: "|") + "." }
        if fields["event"] != nil { text += " Events (after only): " + Self.events.joined(separator: "|") + "." }
        return text
    }

    func condition(_ input: Any, after: Bool) -> Object? {
        guard var args = input as? Object else { return nil }
        let modes = Self.modes.filter { args[$0] != nil }
        guard modes.count == 1, let mode = modes.first, let name = args[mode] as? String,
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        var allowed: Set<String> = [mode, "timeout"]
        switch mode {
        case "element":
            allowed.insert("predicate")
            let predicate = args["predicate"] as? String ?? "exists"
            guard Self.predicates.contains(predicate) else { return nil }
            if predicate == "value" {
                guard args["value"] is String else { return nil }
                allowed.insert("value")
            } else if predicate == "actionable" {
                allowed.insert("action")
                if let action = args["action"] as? String, !["click", "type", "set-value", "clear"].contains(action) {
                    return nil
                }
            }
        case "text", "surface", "event", "window":
            if mode == "event", !after || !Self.events.contains(name) { return nil }
            if mode == "surface", !["popover", "sheet", "alert", "menu", "any"].contains(name) { return nil }
            allowed.insert("app")
            if mode != "window", args["app"] == nil { allowed.insert("window_id") }
        default: return nil
        }
        guard Set(args.keys).isSubset(of: allowed), args.keys.allSatisfy({ fields[$0] != nil }) else { return nil }
        if let timeout = args["timeout"] {
            guard let timeout = timeout as? Int, (1...5000).contains(timeout) else { return nil }
        } else {
            args["timeout"] = 800
        }
        // All native field types and availability are checked again on both sides.
        return args
    }
}
