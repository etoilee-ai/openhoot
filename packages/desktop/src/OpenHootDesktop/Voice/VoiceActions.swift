import CoreFoundation
import Foundation
import OpenHootConnectorContracts

/// Translate one complete model decision into one native operation. The connector still
/// owns target resolution, freshness checks, approval, execution and interruption.
struct VoiceActions {
    static let name = "computer_actions"
    let tool: String?
    let arguments: [String: Any]
    let ids: [String]

    private static let invalid = LocalToolError(
        "Invalid action sequence. Check IDs, target, order and fields. No actions ran. Use a single native tool if needed."
    )

    private enum Kind: String, CaseIterable {
        case move, click, drag, scroll, press, hotkey, text, focus, inspect, ink, wait
    }

    private static let actionRules = """
        Up to six ordered commands, one target. Give each command an id and type. Omit op for ready.
        For controls use move + click on the same element (e.g. e5), click alone or scroll to reveal it. Omit view and app.
        For a single input name app. Use text with text, press with key or hotkey with key (e.g. cmd+l).
        """

    private static let standardRules = """
        Use confirm first for sensitive input and give its approval.
        For reviewed focus + text or text + key give the latest view and same element on each. Key or click must be last.
        """

    private static let continuousRules = """
        For focus + text or text + key give the latest view and same element on each. Key or click must be last.
        """

    private static let viewRules = """
        For a single canvas click, scroll or drag give view, x,y, summary and lines or end_x,end_y as appropriate.
        inspect reads a picture. wait with view and ms returns a changed picture if available.
        move or ink alone previews pixels on view. For ink or text, begin with type, delta with x,y or append,
        then ready with id only. cancelled on an open id discards the whole call. Seal within one call.
        """

    static func declaration(continuous: Bool) -> [String: Any] {
        let pixel: [String: Any] = ["type": "integer", "minimum": 0, "maximum": 1599]
        let item: [String: Any] = [
            "id": ["type": "string", "minLength": 1, "maxLength": 48] as [String: Any],
            "op": ["type": "string", "enum": ["begin", "delta", "ready", "cancelled"]] as [String: Any],
            "type": ["type": "string", "enum": Kind.allCases.map(\.rawValue)] as [String: Any],
            "element": ["type": "string"], "key": ["type": "string"], "text": ["type": "string"],
            "append": ["type": "string"], "summary": ["type": "string"],
            "x": pixel, "y": pixel, "end_x": pixel, "end_y": pixel,
            "lines": ["type": "integer", "minimum": -12, "maximum": 12] as [String: Any],
            "ms": ["type": "integer", "minimum": 1, "maximum": 2000] as [String: Any],
        ]
        let update: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["id"], "properties": item,
        ]
        var fields: [String: Any] = [
            "app": ["type": "string"], "view": ["type": "string"],
            "batch": ["type": "integer", "minimum": 1, "maximum": 128] as [String: Any],
            "updates": ["type": "array", "items": update, "minItems": 1, "maxItems": 64] as [String: Any],
        ]
        if !continuous { fields["approval"] = ["type": "string"] }
        let description = [actionRules, continuous ? continuousRules : standardRules, viewRules].joined(separator: "\n")
        return VoiceModelRequest.function(
            name, description,
            ["type": "object", "additionalProperties": false, "required": ["updates"], "properties": fields]
                as [String: Any])
    }

    init(_ raw: [String: Any]) throws {
        var options = raw
        guard let rows = options.removeValue(forKey: "updates") as? [[String: Any]], (1...64).contains(rows.count),
            Set(options.keys).isSubset(of: ["app", "view", "batch", "approval"])
        else { throw Self.invalid }
        for key in ["app", "view", "approval"] where options[key] != nil {
            guard let value = options[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                value.utf8.count <= 200, key != "view" || UUID(uuidString: value) != nil
            else { throw Self.invalid }
        }
        if let batch = options["batch"] { _ = try Self.integer(batch, in: 1...128) }
        let commands = try Self.seal(rows)
        ids = commands.map(\.id)
        guard !commands.isEmpty else {
            tool = nil
            arguments = [:]
            return
        }
        let call = try Self.resolve(commands, options: options)
        tool = call.0
        arguments = call.1
    }

    private static func integer(_ value: Any?, in range: ClosedRange<Int>) throws -> Int {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            let n = number as? Int, range.contains(n)
        else { throw invalid }
        return n
    }

    private struct Command {
        let id: String
        let kind: Kind
        var fields: [String: Any]
        var points: [[String: Any]] = []

        var element: String? { fields["element"] as? String }

        mutating func append(_ update: [String: Any]) throws {
            if kind == .ink {
                try VoiceActions.checkPoint(update)
                points.append(update)
            } else {
                guard kind == .text, update.count == 1, let part = update["append"] as? String else { throw invalid }
                fields["text"] = (fields["text"] as? String ?? "") + part
            }
        }
    }

    private static func checkPoint(_ point: [String: Any]) throws {
        guard point.count == 2 else { throw invalid }
        _ = try integer(point["x"], in: 0...1599)
        _ = try integer(point["y"], in: 0...1599)
    }

    /// Validation is atomic. An invalid suffix never releases a previously sealed prefix.
    private static func seal(_ rows: [[String: Any]]) throws -> [Command] {
        var seen: Set<String> = []
        var sealed: [Command] = []
        var draft: Command?
        for (index, row) in rows.enumerated() {
            var fields = row
            guard let id = fields.removeValue(forKey: "id") as? String, (1...48).contains(id.utf8.count),
                id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
                let op = (fields.removeValue(forKey: "op") ?? "ready") as? String
            else { throw invalid }
            if var current = draft {
                guard current.id == id else { throw invalid }
                switch op {
                case "delta":
                    try current.append(fields)
                    draft = current
                case "ready":
                    guard fields.isEmpty else { throw invalid }
                    sealed.append(current)
                    draft = nil
                case "cancelled":
                    guard fields.isEmpty, index == rows.count - 1 else { throw invalid }
                    return []
                default: throw invalid
                }
                continue
            }
            guard seen.insert(id).inserted, seen.count <= 6, let type = fields.removeValue(forKey: "type") as? String,
                let kind = Kind(rawValue: type), op == "begin" || op == "ready"
            else { throw invalid }
            if let element = fields["element"] {
                guard let ref = element as? String, (2...16).contains(ref.utf8.count), ref.first == "e",
                    ref.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber })
                else { throw invalid }
            }
            if let text = fields["text"], !(text is String) { throw invalid }
            let next = Command(id: id, kind: kind, fields: fields)
            if op == "begin" {
                guard kind == .ink || kind == .text else { throw invalid }
                draft = next
            } else {
                sealed.append(next)
            }
        }
        guard draft == nil else { throw invalid }
        return sealed
    }

    private typealias Call = (String, [String: Any])

    private static func resolve(_ commands: [Command], options: [String: Any]) throws -> Call {
        var steps = commands
        // Native AX presses and gestures already approach the exact target. Fold only a
        // matching lead-in. Never reinterpret a coordinate as an element or vice versa.
        if steps.count == 2, steps[0].kind == .move, [.click, .drag, .scroll].contains(steps[1].kind) {
            let origin = steps.removeFirst().fields
            if let element = origin["element"] as? String {
                guard origin.count == 1, steps[0].element == element else { throw invalid }
            } else {
                try checkPoint(origin)
                for axis in ["x", "y"] {
                    guard try integer(origin[axis], in: 0...1599) == integer(steps[0].fields[axis], in: 0...1599)
                    else { throw invalid }
                }
            }
        }
        if steps.allSatisfy({ $0.kind == .move || $0.kind == .ink }) {
            return try preview(steps, options: options)
        }
        guard let last = steps.last else { throw invalid }
        var args = options
        let keys = Set(last.fields.keys)
        if last.kind == .inspect || last.kind == .wait {
            guard Set(options.keys).isSubset(of: ["app", "view"]) else { throw invalid }
            let waiting = steps[0].kind == .wait
            if waiting {
                guard steps.count == 1 || (steps.count == 2 && last.kind == .inspect && keys.isEmpty),
                    let view = args.removeValue(forKey: "view"), steps[0].fields.count == 1
                else { throw invalid }
                args["after"] = view
                args["timeout_ms"] = try integer(steps[0].fields["ms"], in: 1...2000)
            } else {
                guard steps.count == 1, keys.isEmpty, args["view"] == nil else { throw invalid }
            }
            return ("inspect", args)
        }
        if last.element == nil && [.click, .drag, .scroll].contains(last.kind) {
            guard steps.count == 1, Set(options.keys) == ["view"], let summary = last.fields["summary"] as? String,
                !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, summary.count <= 300
            else { throw invalid }
            var required: Set<String> = ["x", "y", "summary"]
            if last.kind == .drag {
                required.formUnion(["end_x", "end_y"])
            } else if last.kind == .scroll {
                required.insert("lines")
                guard try integer(last.fields["lines"], in: -12...12) != 0 else { throw invalid }
            }
            guard keys == required else { throw invalid }
            for key in required.subtracting(["summary", "lines"]) {
                args[key] = try integer(last.fields[key], in: 0...1599)
            }
            args["action"] = last.kind.rawValue
            args["summary"] = summary
            args["lines"] = last.fields["lines"]
            return ("gesture", args)
        }
        if steps.count == 1, options["view"] == nil {
            switch last.kind {
            case .focus, .click, .scroll:
                guard keys == ["element"], options.isEmpty || (last.kind == .click && Set(options.keys) == ["approval"])
                else { throw invalid }
                args["element"] = last.element
                args["action"] = last.kind == .click ? "press" : last.kind == .scroll ? "scroll_to" : "focus"
                return ("act", args)
            case .press, .hotkey, .text:
                guard options["app"] != nil, options["batch"] == nil,
                    last.kind != .text || options["approval"] == nil, last.element == nil
                else { throw invalid }
                let argument = try input(last)
                args[argument.key] = argument.value
                return (last.kind == .text ? "type_text" : "press_key", args)
            default: throw invalid
            }
        }
        return try reviewed(steps, options: options)
    }

    private static func input(_ step: Command) throws -> (key: String, value: String) {
        let isText = step.kind == .text
        let key = isText ? "text" : "key"
        guard step.fields.count == (step.element == nil ? 1 : 2),
            let value = step.fields[key] as? String, !value.isEmpty, value.utf8.count <= (isText ? 20_000 : 40)
        else { throw invalid }
        if !isText {
            let chord = try KeyChord(value)
            guard chord.modifiers.isEmpty == (step.kind == .press) else { throw invalid }
        }
        return (key, value)
    }

    private static func preview(_ steps: [Command], options: [String: Any]) throws -> Call {
        guard options["approval"] == nil else { throw invalid }
        var updates: [[String: Any]] = []
        for step in steps {
            try checkPoint(step.fields)
            let ink = step.kind == .ink
            guard ink == !step.points.isEmpty else { throw invalid }
            var first = step.fields
            first["id"] = step.id
            first["action"] = step.kind.rawValue
            first["phase"] = ink ? "begin" : "ready"
            updates.append(first)
            if ink {
                for var point in step.points {
                    point["id"] = step.id
                    point["phase"] = "delta"
                    updates.append(point)
                }
                updates.append(["id": step.id, "phase": "ready"])
            }
        }
        return try batch("preview_commands", updates, options: options)
    }

    /// Multi-step writes use the original review, checked view and per-id receipts.
    /// No navigation may be followed by further input, even on the same element.
    private static func reviewed(_ steps: [Command], options: [String: Any]) throws -> Call {
        guard let target = steps.first?.element else { throw invalid }
        var updates: [[String: Any]] = []
        for (index, step) in steps.enumerated() {
            guard step.element == target else { throw invalid }
            let last = index == steps.count - 1
            var update = ["id": step.id, "phase": "ready", "element": target]
            switch step.kind {
            case .focus:
                guard index == 0, step.fields.count == 1 else { throw invalid }
                update["action"] = "focus"
            case .click:
                guard last, step.fields.count == 1 else { throw invalid }
                update["action"] = "press"
            case .text, .press, .hotkey:
                guard last || step.kind == .text else { throw invalid }
                let argument = try input(step)
                update["action"] = step.kind == .text ? "type" : "key"
                update[argument.key] = argument.value
            default: throw invalid
            }
            updates.append(update)
        }
        return try batch("computer_commands", updates, options: options)
    }

    private static func batch(_ tool: String, _ updates: [[String: Any]], options: [String: Any]) throws -> Call {
        guard options["view"] != nil, options["app"] == nil else { throw invalid }
        let data = try JSONSerialization.data(withJSONObject: updates)
        guard data.count <= 32_768 else { throw invalid }
        var args = options
        args["batch"] = options["batch"] ?? 1
        args["updates"] = String(decoding: data, as: UTF8.self)
        return (tool, args)
    }
}
