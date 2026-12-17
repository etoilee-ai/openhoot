import Foundation
import OpenHootContracts

/// A finite list of decisions over native AX observations. No model-supplied
/// references, coordinates, scripts, jumps, or inferred substitute controls.
struct SkydivePlan {
    typealias Object = [String: Any]

    struct Catalog {
        let operations: [String]
        let snapshot: Data
        let canWait: Bool

        init?(_ catalog: SkydiveMCPCatalog) {
            func accepts(_ name: String, _ fields: Object) -> Bool {
                guard let data = try? JSONSerialization.data(withJSONObject: fields) else { return false }
                return catalog.accepts(name, arguments: data)
            }
            var read: Object = ["window_id": "w-1", "timeout_ms": 450, "include_bounds": true]
            let bounds = accepts("desktop_snapshot", read)
            if !bounds { read["include_bounds"] = nil }
            guard !catalog.contains("desktop_plan"), accepts("desktop_snapshot", read) else { return nil }
            read["window_id"] = nil
            guard let arguments = try? JSONSerialization.data(withJSONObject: read, options: .sortedKeys),
                catalog.accepts("desktop_snapshot", arguments: arguments)
            else { return nil }
            snapshot = arguments
            let ref = ["ref_id": "@s:e1"]
            var ops = ["click", "check"].filter { accepts("desktop_" + $0, ref) }
            if bounds, accepts("desktop_type", ["ref_id": "@s:e1", "text": "a"]) { ops.append("type") }
            guard !ops.isEmpty else { return nil }
            operations = ops + ["expect"]
            canWait =
                accepts("desktop_wait", ["window_id": "w-1", "text": "a", "timeout": 500])
                && accepts("desktop_wait", ["text": "a", "timeout": 500])
        }

        func addingDefinition(to native: Data) throws -> Data {
            guard var list = try JSONSerialization.jsonObject(with: native) as? [Object], list.count < 128 else {
                throw SkydiveTools.Invalid.tool
            }
            let string = ["type": "string"]
            let selector: Object = [
                "role": string, "label": string,
                "state": ["type": "string", "enum": Selector.states] as Object,
            ]
            func object(_ properties: Object, required: [String]) -> Object {
                ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
            }
            var step = selector
            step["op"] = ["type": "string", "enum": operations] as Object
            step["unless"] = object(selector, required: ["role", "label"])
            if operations.contains("type") { step["text"] = string }
            let steps: Object = [
                "type": "array", "minItems": 1, "maxItems": 16,
                "items": object(step, required: ["op", "role", "label"]),
            ]
            var description =
                "Dependent steps in one foreground window. Each uses a fresh unique AX role + exact label and optional state. Skip if unless matches. expect verifies only. Stops on ambiguity or missing evidence."
            if operations.contains("type") { description += " text only for type into a focused empty field." }
            let function: Object = [
                "name": "desktop_plan", "description": description,
                "parameters": object(["steps": steps], required: ["steps"]),
            ]
            list.append(["type": "function", "function": function])
            let data = try JSONSerialization.data(
                withJSONObject: list, options: [.sortedKeys, .withoutEscapingSlashes])
            guard data.count <= 128 * 1024 else { throw SkydiveTools.Invalid.tool }
            return data
        }
    }

    struct Selector {
        static let states = ["focused", "selected", "checked", "expanded", "collapsed", "empty"]
        let role: String
        let label: String
        let state: String?

        init(_ fields: Object) throws {
            guard let role = fields["role"] as? String, role.wholeMatch(of: #/[a-zA-Z][a-zA-Z0-9_-]{0,31}/#) != nil,
                let label = fields["label"] as? String, label.count <= 96,
                !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                label.rangeOfCharacter(from: .controlCharacters) == nil,
                fields["state"] == nil || Self.states.contains(fields["state"] as? String ?? "")
            else { throw SkydiveTools.Invalid.arguments }
            self.role = role.lowercased()
            self.label = label
            state = fields["state"] as? String
        }

        func resolve(in page: SkydivePlanPage, checkingState: Bool = true) throws -> SkydivePlanPage.Control? {
            let matches = page.controls.filter { $0.role == role && $0.label == label }
            guard let control = matches.first else { return nil }
            guard matches.count == 1, !control.states.contains("ambiguous") else { throw Stop("Ambiguous control.") }
            if checkingState, let state, !control.states.contains(state) { return nil }
            return control
        }
    }

    struct Stop: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    struct Step {
        let op: String
        let target: Selector
        let unless: Selector?
        let text: String?

        init(_ fields: Object, catalog: Catalog) throws {
            let keys: Set<String> = ["label", "role", "state"]
            guard let op = fields["op"] as? String, catalog.operations.contains(op),
                keys.union(["op", "text", "unless"]).isSuperset(of: fields.keys)
            else { throw SkydiveTools.Invalid.arguments }
            self.op = op
            target = try Selector(fields)
            if let condition = fields["unless"] {
                guard let selector = condition as? Object, keys.isSuperset(of: selector.keys) else {
                    throw SkydiveTools.Invalid.arguments
                }
                unless = try Selector(selector)
            } else {
                unless = nil
            }
            if op == "type" {
                guard let value = fields["text"] as? String, (1...4096).contains(value.utf8.count),
                    value.rangeOfCharacter(from: .controlCharacters) == nil
                else { throw SkydiveTools.Invalid.arguments }
                text = value
            } else {
                guard fields["text"] == nil else { throw SkydiveTools.Invalid.arguments }
                text = nil
            }
        }

        enum Decision {
            case skipped, satisfied, missing
            case input(Data)
        }

        func decide(on page: SkydivePlanPage) throws -> Decision {
            if let unless {
                if try unless.resolve(in: page) != nil { return .skipped }
                guard page.complete else { throw Stop("Cannot establish absence from partial controls.") }
            }
            guard let control = try target.resolve(in: page) else { return .missing }
            if op == "expect" || op == "check" && control.states.contains("checked") { return .satisfied }
            var fields = ["ref_id": control.ref]
            if let text {
                guard control.states.contains("focused"), control.states.contains("empty") else {
                    throw Stop("The target is not a focused empty field.")
                }
                fields["text"] = text
            }
            return .input(try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys))
        }

        func verify(on page: SkydivePlanPage) throws {
            guard op == "type" || op == "check" else { return }
            guard let current = try target.resolve(in: page, checkingState: false),
                current.states.contains(op == "check" ? "checked" : "valueMatched")
            else { throw Stop("Input dispatched. Expected state not verified. Do not replay.") }
        }
    }

    let steps: [Step]

    init(_ data: Data, catalog: Catalog) throws {
        guard data.count <= 16_384, let fields = try? JSONSerialization.jsonObject(with: data) as? Object,
            fields.count == 1, let entries = fields["steps"] as? [Object], (1...16).contains(entries.count)
        else { throw SkydiveTools.Invalid.arguments }
        steps = try entries.map { try Step($0, catalog: catalog) }
    }
}
