import Foundation
import OpenHootContracts

/// A finite list of decisions over native AX observations. No model-supplied
/// references, coordinates, scripts, jumps, or inferred substitute controls.
struct SkydivePlan {
    typealias Object = [String: Any]
    static let untilMilliseconds = 2000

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
            operations = ops + ["expect", "until"]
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
            let condition = object(selector, required: ["role", "label"])
            var step = selector
            step["op"] = ["type": "string", "enum": operations + ["yield"]] as Object
            if operations.contains("type") { step["text"] = string }
            let arm: Object = [
                "type": "array", "items": object(step, required: ["op"]), "maxItems": 16,
            ]
            for key in ["when", "unless", "verify"] { step[key] = condition }
            step["op"] = ["type": "string", "enum": operations + ["branch", "yield"]] as Object
            step["then"] = arm
            step["otherwise"] = arm
            let steps: Object = [
                "type": "array", "minItems": 1, "maxItems": 16,
                "items": object(step, required: ["op"]),
            ]
            var description =
                """
                Run up to 16 dependent steps in the foreground window. Reads first, then waits and rebinds \
                after each input. Each target needs role + exact label, optional state. expect tests now, \
                until awaits a state. At top level, when/unless guard a step, verify checks an effect, \
                branch chooses then or otherwise steps by when. \
                yield returns the view for replanning. Ambiguity or uncertain delivery stops input. \
                Alternatively supply only a skill ID offered for this request to rebind its verified steps.
                """
            if operations.contains("type") { description += " text only for type into a focused empty field." }
            let function: Object = [
                "name": "desktop_plan", "description": description,
                "parameters": object(["steps": steps, "skill": string], required: []),
            ]
            list.append(["type": "function", "function": function])
            let data = try JSONSerialization.data(
                withJSONObject: list, options: [.sortedKeys, .withoutEscapingSlashes])
            guard data.count <= 128 * 1024 else { throw SkydiveTools.Invalid.tool }
            return data
        }
    }

    struct Selector {
        static let states = SkydivePlanWait.states
        let role: String
        let label: String
        let state: String?

        init(_ fields: Object) throws {
            guard Set(fields.keys).isSubset(of: ["role", "label", "state"]),
                let role = fields["role"] as? String, let label = fields["label"] as? String,
                fields["state"] == nil || fields["state"] is String,
                SkydivePlanWait.validSelector(role: role, label: label, state: fields["state"] as? String)
            else { throw SkydiveTools.Invalid.arguments }
            self.role = role.lowercased()
            self.label = label
            state = fields["state"] as? String
        }

        func matches(_ page: SkydivePlanPage) throws -> Bool {
            if try resolve(in: page) != nil { return true }
            guard page.complete else { throw Stop("Cannot establish absence from partial controls.") }
            return false
        }

        func wait(milliseconds: Int) -> SkydivePlanWait {
            .init(role: role, label: label, state: state, timeoutMilliseconds: milliseconds)
        }

        func resolve(in page: SkydivePlanPage, checkingState: Bool = true) throws -> SkydivePlanPage.Control? {
            let matches = page.controls.filter { $0.role == role && $0.label == label }
            guard let control = matches.first else { return nil }
            guard matches.count == 1, !control.states.contains("ambiguous") else {
                throw Stop("Ambiguous control.", .ambiguous)
            }
            if checkingState, let state, !control.states.contains(state) { return nil }
            return control
        }
    }

    struct Stop: Error {
        let reason: String
        let issue: SkydiveGuideRecord.Issue?
        init(_ reason: String, _ issue: SkydiveGuideRecord.Issue? = nil) {
            self.reason = reason
            self.issue = issue
        }
    }

    struct Step {
        let op: String
        let target: Selector
        let when: Selector?
        let unless: Selector?
        let effect: Selector?
        let text: String?

        init(_ fields: Object, catalog: Catalog) throws {
            let keys: Set<String> = ["label", "role", "state"]
            guard let op = fields["op"] as? String, catalog.operations.contains(op),
                keys.union(["op", "text", "when", "unless", "verify"]).isSuperset(of: fields.keys)
            else { throw SkydiveTools.Invalid.arguments }
            self.op = op
            target = try Selector(fields.filter { keys.contains($0.key) })
            func selector(_ key: String) throws -> Selector? {
                guard let raw = fields[key] else { return nil }
                guard let object = raw as? Object else { throw SkydiveTools.Invalid.arguments }
                return try Selector(object)
            }
            when = try selector("when")
            unless = try selector("unless")
            effect = try selector("verify")
            guard !(when != nil && unless != nil), effect == nil || (op != "expect" && op != "until")
            else { throw SkydiveTools.Invalid.arguments }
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

        var untilCondition: SkydivePlanWait? {
            op == "until" ? target.wait(milliseconds: SkydivePlan.untilMilliseconds) : nil
        }

        func enabled(on page: SkydivePlanPage) throws -> Bool {
            if let when { return try when.matches(page) }
            if let unless { return try !unless.matches(page) }
            return true
        }

        func decide(on page: SkydivePlanPage) throws -> Decision {
            guard try enabled(on: page) else { return .skipped }
            guard let control = try target.resolve(in: page) else { return .missing }
            if op == "expect" || op == "until" { return .satisfied }
            if op == "check" && control.states.contains("checked") {
                try verify(on: page)
                return .satisfied
            }
            var fields = ["ref_id": control.ref]
            if let text {
                guard control.states.contains("focused"), control.states.contains("empty") else {
                    throw Stop("The target is not a focused empty field.", .changed)
                }
                fields["text"] = text
            }
            return .input(try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys))
        }

        func verify(on page: SkydivePlanPage) throws {
            if let effect, try effect.resolve(in: page) == nil {
                throw Stop("Input dispatched. Expected effect not observed. Reassess without replaying it.", .uncertain)
            }
            guard op == "type" || op == "check" else { return }
            guard let current = try target.resolve(in: page, checkingState: false),
                current.states.contains(op == "check" ? "checked" : "valueMatched")
            else { throw Stop("Input dispatched. Expected state not verified. Do not replay.", .uncertain) }
        }

        enum Change: String {
            case disappeared = "target disappeared"
            case partial = "target outside partial view"
            case ambiguous = "target now ambiguous"
            case moved = "target moved"
            case state = "target state changed"
            case unchanged = "no visible change"
            case other = "other controls changed"

            var targetChanged: Bool { self == .moved || self == .state || self == .disappeared }
        }

        /// Report the observed difference, without claiming that a click caused it.
        func change(from before: SkydivePlanPage, to after: SkydivePlanPage) -> Change {
            let matches = after.controls.filter { $0.role == target.role && $0.label == target.label }
            if matches.isEmpty { return after.complete ? .disappeared : .partial }
            guard matches.count == 1, let new = matches.first, !new.states.contains("ambiguous"),
                let old = try? target.resolve(in: before)
            else { return .ambiguous }
            if let start = old.center, let end = new.center, start != end { return .moved }
            if Set(old.states) != Set(new.states) { return .state }
            return before.sameBindings(as: after) ? .unchanged : .other
        }
    }

    enum Instruction {
        case step(Step)
        case branch(Selector, [Instruction], [Instruction])
        case yield

        var required: Step? {
            guard case .step(let step) = self, step.when == nil, step.unless == nil else { return nil }
            return step
        }
    }

    /// A look-ahead is only a wake-up hint. Guards and branches must be
    /// evaluated from the actual result, never by predicting a preferred arm.
    static func wake(after step: Step, next: Instruction?, milliseconds: Int) -> SkydivePlanWait? {
        if let effect = step.effect { return effect.wait(milliseconds: milliseconds) }
        if step.op == "check" {
            return .init(
                role: step.target.role, label: step.target.label, state: "checked", timeoutMilliseconds: milliseconds)
        }
        guard let next = next?.required, next.op != "expect" else { return nil }
        if next.op == "type" {
            return .init(
                role: next.target.role, label: next.target.label, state: "focused", timeoutMilliseconds: milliseconds)
        }
        return next.untilCondition ?? next.target.wait(milliseconds: milliseconds)
    }

    let steps: [Instruction]

    init(_ data: Data, catalog: Catalog) throws {
        guard data.count <= 16_384, let fields = try? JSONSerialization.jsonObject(with: data) as? Object,
            fields.count == 1, let entries = fields["steps"] as? [Object], (1...16).contains(entries.count)
        else { throw SkydiveTools.Invalid.arguments }
        // Both arms are validated before the first read or input, even an arm that never runs.
        var remaining = 16
        func parse(_ entries: [Object], nested: Bool) throws -> [Instruction] {
            remaining -= entries.count
            guard remaining >= 0 else { throw SkydiveTools.Invalid.arguments }
            return try entries.map { fields in
                switch fields["op"] as? String {
                case "yield":
                    guard fields.count == 1 else { throw SkydiveTools.Invalid.arguments }
                    return .yield
                case "branch":
                    guard !nested, Set(fields.keys).isSubset(of: ["op", "when", "then", "otherwise"]),
                        let condition = fields["when"] as? Object, let yes = fields["then"] as? [Object],
                        let no = (fields["otherwise"] ?? [Object]()) as? [Object], !yes.isEmpty || !no.isEmpty
                    else { throw SkydiveTools.Invalid.arguments }
                    return try .branch(Selector(condition), parse(yes, nested: true), parse(no, nested: true))
                default:
                    guard !nested || Set(fields.keys).isDisjoint(with: ["when", "unless", "verify"]) else {
                        throw SkydiveTools.Invalid.arguments
                    }
                    return try .step(Step(fields, catalog: catalog))
                }
            }
        }
        steps = try parse(entries, nested: false)
    }
}
