import Foundation

/// Compile optional conditions into native wait entries. The MCP server can
/// evaluate them between actions, including capturing a pre-action event baseline.
struct SkydiveBatchConditions: Sendable {
    typealias Object = [String: Any]
    private let fields: [String: String]
    private static let modes = ["element", "text", "window", "surface", "event"]
    private static let predicates = ["exists", "enabled", "visible", "actionable", "value"]
    private static let actions = ["click", "type", "set-value", "clear"]
    private static let surfaces = ["popover", "sheet", "alert", "menu", "any"]
    private static let events = [
        "window-opened", "window-closed", "app-launched", "app-terminated",
        "focus-changed", "surface-appeared", "surface-dismissed",
    ]

    static func signature(_ fields: [String: String]) -> String {
        let keys = modes + ["ms", "menu", "menu_closed", "notification"]
        return keys.compactMap { key in fields[key].map { key + ":" + ($0 == "boolean" ? "true" : $0) } }
            .joined(separator: "|")
    }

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
        let modes = Self.modes.filter { fields[$0] == "string" }.joined(separator: "|")
        var text =
            " Named before/after: object with one string field (\(modes)) and optional timeout:integer 1–5000 ms. Each adds a wait, stop_on_error=true."
        if fields["predicate"] != nil {
            text += " element is a ref. predicate:string " + Self.predicates.joined(separator: "|") + "."
            if fields["value"] != nil { text += " value requires value:string." }
            if fields["action"] != nil {
                text += " actionable allows action:string " + Self.actions.joined(separator: "|") + "."
            }
        }
        if fields["surface"] != nil { text += " surface: " + Self.surfaces.joined(separator: "|") + "." }
        if fields["event"] != nil {
            text +=
                " event (after only): " + Self.events.joined(separator: "|") + ". Surface events require app:string."
        }
        return text
    }

    func condition(_ input: Any, after: Bool) -> Object? {
        guard var args = input as? Object else { return nil }
        let modes = Self.modes.filter { args[$0] != nil }
        guard modes.count == 1, let mode = modes.first, let name = args[mode] as? String,
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        guard after || mode != "event" else { return nil }
        var allowed: Set<String> = [mode, "timeout", "predicate", "action", "value", "app"]
        if args["app"] == nil { allowed.insert("window_id") }
        guard Set(args.keys).isSubset(of: allowed), args.keys.allSatisfy({ fields[$0] != nil }) else { return nil }
        if let timeout = args["timeout"] {
            guard let timeout = timeout as? Int, (1...5000).contains(timeout) else { return nil }
        } else {
            args["timeout"] = 800
        }
        // All native field types and availability are checked again on both sides.
        return args
    }

    /// Named guards are compiled to desktop_wait. Check that command's mode
    /// and dependent fields identically for guards, explicit steps and direct RPCs.
    static func waitIssue(_ args: Object) -> String? {
        for field in ["ms", "timeout", "count"] {
            if let number = args[field] as? Int, number < 0 { return "\(field) requires a nonnegative integer." }
        }
        for field in ["ms", "timeout"] {
            if let value = args[field] as? Int, value > SkydiveMCPCatalog.maxWaitMS {
                return "\(field) exceeds the wait deadline of \(SkydiveMCPCatalog.maxWaitMS) ms."
            }
        }
        let flags = ["menu", "menu_closed", "notification"].filter { args[$0] as? Bool == true }
        var selected = (modes + ["ms"]).filter { args[$0] != nil } + flags
        // A window can filter a lifecycle event and text can filter a notification.
        if args["event"] != nil { selected.removeAll { $0 == "window" } }
        if flags.contains("notification") { selected.removeAll { $0 == "text" } }
        guard selected.count == 1, let mode = selected.first else {
            return
                "Choose one wait mode: ms:integer, element|text|window|surface|event:string or menu|menu_closed|notification:true."
        }
        if mode != "element", args["value"] != nil || args["action"] != nil || args["predicate"] != nil {
            return "predicate, value and action require element:string."
        }
        if mode != "text", args["count"] != nil { return "count:integer requires a text wait." }
        if ["element", "ms"].contains(mode), args["app"] != nil { return "Omit app for this wait." }
        if ["element", "ms", "notification", "window"].contains(mode), args["window_id"] != nil {
            return "Omit window_id for this wait."
        }
        switch mode {
        case "element":
            let predicate = args["predicate"] as? String ?? "exists"
            guard predicates.contains(predicate) else {
                return "predicate must be " + predicates.joined(separator: "|") + "."
            }
            if (predicate == "value") != (args["value"] != nil) {
                return "predicate=value and value:string must be supplied together."
            }
            if let action = args["action"] as? String, predicate != "actionable" || !actions.contains(action) {
                return "action requires predicate=actionable and one of " + actions.joined(separator: "|") + "."
            }
        case "surface":
            guard let surface = args["surface"] as? String, surfaces.contains(surface) else {
                return "surface must be " + surfaces.joined(separator: "|") + "."
            }
        case "event":
            guard let event = args["event"] as? String, events.contains(event) else {
                return "event must be " + events.joined(separator: "|") + "."
            }
            if event.hasPrefix("surface-"), args["app"] == nil { return "Surface events require app:string." }
            if !event.hasPrefix("window-"), event != "focus-changed", args["window"] != nil || args["window_id"] != nil
            {
                return "Only window and focus events accept window or window_id."
            }
        default: break
        }
        return nil
    }
}
