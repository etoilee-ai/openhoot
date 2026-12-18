import CoreFoundation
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
            if Step.directions.allSatisfy({
                accepts("desktop_scroll", ["ref_id": "@s:e1", "direction": $0, "amount": 3])
            }) {
                ops.append("scroll")
            }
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
            if operations.contains("scroll") {
                step["direction"] = ["type": "string", "enum": Step.directions] as Object
                step["amount"] = ["type": "integer", "minimum": 1, "maximum": Step.maxAmount] as Object
            }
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
                Up to 16 dependent actions in one window. Reads and rebinds after each input. \
                Use exact Accessibility labels, role to disambiguate, optional state. No visual-only targets. \
                expect tests now, until waits (role required). Top-level when/unless guard, verify checks effect, \
                branch selects then/otherwise by when. yield, ambiguity or uncertain delivery stops input. \
                Or pass an offered skill ID alone.
                """
            if operations.contains("type") { description += " type text into the focused empty field. Label optional." }
            if operations.contains("scroll") {
                description += " scroll by direction and amount (default 3) on a named or unique scroll region."
            }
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
        private enum Target { case named, editor, scrollRegion }
        private let target: Target
        let role: String
        let label: String
        let state: String?

        init(_ fields: Object, operation: String? = nil) throws {
            let role = fields["role"] as? String
            let label = fields["label"] as? String
            guard Set(fields.keys).isSubset(of: ["role", "label", "state"]),
                fields["role"] == nil || role != nil, fields["label"] == nil || label != nil,
                role != nil || (operation != nil && operation != "until"),
                fields["state"] == nil || fields["state"] is String,
                SkydivePlanWait.validSelector(
                    role: role ?? "control", label: label ?? "_", state: fields["state"] as? String)
            else { throw SkydiveTools.Invalid.arguments }
            let normalizedRole = role?.lowercased() ?? ""
            if label != nil {
                target = .named
            } else if operation == "type", role == nil || SkydivePlanPage.Control.editorRoles.contains(normalizedRole) {
                target = .editor
            } else if operation == "scroll", role == nil || SkydivePlanPage.Control.scrollRoles.contains(normalizedRole)
            {
                target = .scrollRegion
            } else {
                throw SkydiveTools.Invalid.arguments
            }
            self.role = normalizedRole
            self.label = label ?? ""
            state = fields["state"] as? String
        }

        func matches(_ page: SkydivePlanPage) throws -> Bool {
            if try resolve(in: page) != nil { return true }
            guard page.complete else { throw Stop("Cannot establish absence from partial controls.") }
            return false
        }

        func wait(milliseconds: Int) -> SkydivePlanWait? {
            guard !role.isEmpty, !label.isEmpty else { return nil }
            return .init(role: role, label: label, state: state, timeoutMilliseconds: milliseconds)
        }

        func resolve(in page: SkydivePlanPage, checkingState: Bool = true) throws -> SkydivePlanPage.Control? {
            let matches = page.controls.filter { control in
                guard role.isEmpty || role == control.role else { return false }
                switch target {
                case .named: return control.label == label
                case .editor:
                    return control.states.contains("focused")
                        && SkydivePlanPage.Control.editorRoles.contains(control.role)
                case .scrollRegion:
                    return SkydivePlanPage.Control.scrollRoles.contains(control.role)
                }
            }
            guard let control = matches.first else { return nil }
            // The host counts duplicates before shortening its display. Never
            // infer uniqueness from the visible portion of a truncated list.
            let unique =
                page.complete || target == .editor
                || (target == .scrollRegion && control.states.contains("uniqueScroll"))
                || (target == .named && (!role.isEmpty || control.states.contains("uniqueLabel")))
            // Two unnamed fields can share a role. Only the single editor
            // certified by the host can carry empty or valueMatched.
            let focused =
                target == .editor && control.label.isEmpty
                && (control.states.contains("empty") || control.states.contains("valueMatched"))
            guard unique, matches.count == 1, focused || !control.states.contains("ambiguous") else {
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
        static let directions = ["up", "down", "left", "right"]
        static let maxAmount = 30
        let op: String
        let target: Selector
        let when: Selector?
        let unless: Selector?
        let effect: Selector?
        let text: String?
        let scroll: (direction: String, amount: Int)?

        init(_ fields: Object, catalog: Catalog) throws {
            let keys: Set<String> = ["label", "role", "state"]
            guard let op = fields["op"] as? String, catalog.operations.contains(op),
                keys.union(["op", "text", "when", "unless", "verify", "direction", "amount"]).isSuperset(
                    of: fields.keys)
            else { throw SkydiveTools.Invalid.arguments }
            self.op = op
            target = try Selector(fields.filter { keys.contains($0.key) }, operation: op)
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
            if op == "scroll" {
                guard let direction = fields["direction"] as? String, Self.directions.contains(direction),
                    let number = (fields["amount"] ?? 3) as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                    let amount = number as? Int, (1...Self.maxAmount).contains(amount)
                else { throw SkydiveTools.Invalid.arguments }
                scroll = (direction, amount)
            } else {
                guard fields["amount"] == nil, fields["direction"] == nil else { throw SkydiveTools.Invalid.arguments }
                scroll = nil
            }
        }

        enum Decision {
            case skipped, satisfied, missing
            case input(Data, SkydivePlanPage.Control)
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
            var fields: Object = ["ref_id": control.ref]
            if let text {
                guard control.states.contains("focused"), control.states.contains("empty") else {
                    throw Stop("The target is not a focused empty field.", .changed)
                }
                fields["text"] = text
            }
            if let scroll {
                fields["direction"] = scroll.direction
                fields["amount"] = scroll.amount
            }
            return .input(try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys), control)
        }

        /// An unnamed insertion after a click must follow that editor or a
        /// genuine transfer of focus, never the stale field behind a button.
        func checkFocus(
            _ bound: SkydivePlanPage.Control, afterClick clicked: SkydivePlanPage.Control,
            before: SkydivePlanPage
        ) throws {
            guard op == "type", target.label.isEmpty else { return }
            if SkydivePlanPage.Control.editorRoles.contains(clicked.role) {
                guard clicked.role == bound.role, clicked.label == bound.label else {
                    throw Stop("The clicked editor did not acquire focus.", .changed)
                }
            } else if before.controls.contains(where: {
                $0.states.contains("focused") && $0.role == bound.role && $0.label == bound.label
            }) {
                throw Stop("The previous editor still has focus. Inspect the target before typing.", .changed)
            }
        }

        func verify(on page: SkydivePlanPage, bound: SkydivePlanPage.Control? = nil) throws {
            if let effect, try effect.resolve(in: page) == nil {
                throw Stop("Input dispatched. Expected effect not observed. Reassess without replaying it.", .uncertain)
            }
            guard op == "type" || op == "check" else { return }
            guard let current = try target.resolve(in: page, checkingState: false),
                bound == nil || (bound?.role == current.role && bound?.label == current.label),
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
            guard let old = try? target.resolve(in: before) else { return .ambiguous }
            let matches = after.controls.filter { $0.role == old.role && $0.label == old.label }
            if matches.isEmpty { return after.complete ? .disappeared : .partial }
            guard matches.count == 1, let new = matches.first, !new.states.contains("ambiguous")
            else { return .ambiguous }
            if let start = old.center, let end = new.center, start != end { return .moved }
            // Identity metadata is not evidence that a click took effect.
            let states = Set(Selector.states)
            if states.intersection(old.states) != states.intersection(new.states) { return .state }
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
    static func wake(
        after step: Step, next: Instruction?, milliseconds: Int, bound: SkydivePlanPage.Control? = nil,
        before: SkydivePlanPage? = nil
    ) -> SkydivePlanWait? {
        if let effect = step.effect { return effect.wait(milliseconds: milliseconds) }
        if step.op == "check" {
            let role = bound?.role ?? step.target.role
            guard !role.isEmpty else { return nil }
            return .init(
                role: role, label: step.target.label, state: "checked", timeoutMilliseconds: milliseconds)
        }
        guard let next = next?.required, next.op != "expect" else { return nil }
        if next.op == "type" {
            if next.target.role.isEmpty || next.target.label.isEmpty {
                guard step.op == "click", let bound, SkydivePlanPage.Control.editorRoles.contains(bound.role),
                    !bound.label.isEmpty,
                    next.target.role.isEmpty || next.target.role == bound.role,
                    next.target.label.isEmpty || next.target.label == bound.label
                else { return nil }
                return .init(role: bound.role, label: bound.label, state: "focused", timeoutMilliseconds: milliseconds)
            }
            return .init(
                role: next.target.role, label: next.target.label, state: "focused", timeoutMilliseconds: milliseconds)
        }
        if let condition = next.untilCondition { return condition }
        // A nearby AX probe can miss controls outside the current focus
        // subtree. Do not await an arrival if the control was already here.
        // The post-input snapshot is still mandatory and owns the next ref.
        if let before, (try? next.target.resolve(in: before)) != nil { return nil }
        return next.target.wait(milliseconds: milliseconds)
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
