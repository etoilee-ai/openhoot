import Foundation
import OpenHootContracts

/// Compile only the fully observed, unconditional portion of one verified goal.
/// Never flatten a branch, parameterize a selector, or store the user's words.
struct SkydiveSkill {
    typealias Record = SkydiveGuideRecord
    let steps: [Record.Step]
    let value: String?
    let effect: String
    private var advisory = false

    init?(observed workflow: SkydiveWorkflow) {
        guard workflow.confirmed, let effect = workflow.effect else { return nil }
        steps = workflow.steps
        value = workflow.value
        self.effect = effect
        advisory = true
    }

    init?(
        _ plan: SkydivePlan, page: SkydivePlanPage, source: SkydiveSurfaceInfo, initial: SkydivePlanPage? = nil,
        discovered: Set<SkydiveAffordance> = []
    ) {
        var result = [Record.Step]()
        var value: String?
        var observed: String?
        // Controls can appear after a previous step opens a pane. They must
        // still have passed the desktop's static-label filter in this turn.
        let controls = Set(source.controls).union(discovered)
        func resolve(_ selector: SkydivePlan.Selector) -> SkydiveAffordance? {
            let matches = controls.filter { $0.label == selector.label && $0.role == selector.role }
            return matches.count == 1 ? matches.first : nil
        }
        for instruction in plan.steps {
            guard let step = instruction.required,
                let target = resolve(step.target)
            else { return nil }
            result.append(.init(operation: step.op, control: target, state: step.target.state))
            if let text = step.text {
                guard value == nil, ["searchfield", "textfield"].contains(target.role) else { return nil }
                value = text
            }
            if let effect = step.effect {
                guard let control = resolve(effect) else { return nil }
                result.append(.init(operation: "until", control: control, state: effect.state))
                observed = control.role
            } else if step.op == "click" {
                observed = nil
            } else {
                observed = target.role
            }
        }
        // A click receipt alone confirms delivery, never a selected view.
        // Infer a postcondition only from a unique, newly observed state.
        if observed == nil, let last = result.last, let initial, initial.complete,
            last.operation == "click", let state = Self.observedState(for: last.control, before: initial, after: page)
        {
            result.append(.init(operation: "until", control: last.control, state: state))
            observed = last.control.role
        }
        guard let last = result.last, let observed, result.count <= 16,
            result.contains(where: { ["click", "check", "type"].contains($0.operation) }),
            page.complete,
            page.satisfies(
                .init(
                    role: last.control.role, label: last.control.label,
                    state: ["until", "expect"].contains(last.operation) ? last.state : nil, timeoutMilliseconds: 1))
        else { return nil }
        self.steps = result
        self.value = value
        effect = observed
    }

    private static func observedState(
        for target: SkydiveAffordance, before: SkydivePlanPage,
        after: SkydivePlanPage
    ) -> String? {
        guard ["tab", "textfield", "searchfield"].contains(target.role) else { return nil }
        let state = target.role == "tab" ? "selected" : "focused"
        let check = SkydivePlanWait(role: target.role, label: target.label, state: state, timeoutMilliseconds: 1)
        return !before.satisfies(check) && after.satisfies(check) ? state : nil
    }

    init?(focused control: SkydiveAffordance, effect: String) {
        guard control.role == effect, ["searchfield", "textfield"].contains(effect) else { return nil }
        steps = [
            .init(operation: "click", control: control), .init(operation: "until", control: control, state: "focused"),
        ]
        self.effect = effect
        value = nil
    }

    /// Combine only at an explicit observed dependency. Unrelated actions
    /// in one utterance must never become an implicit macro.
    init?(joining first: Self, to next: Self) {
        guard let last = first.steps.last, ["until", "expect"].contains(last.operation),
            last.state != nil, last.control == next.steps.first?.control,
            first.steps.count + next.steps.count <= 16, first.value == nil || next.value == nil
        else { return nil }
        steps = first.steps + next.steps
        value = next.value ?? first.value
        effect = next.effect
        advisory = first.advisory || next.advisory
    }

    func record(for request: String, on source: SkydiveSurfaceInfo, id: UUID) -> Record? {
        let words = value == nil ? Self.words(request) : SkydiveUtterance.request(request)
        guard !words.isEmpty, words.count <= 512, let first = steps.first else { return nil }
        var row = Record(
            id: id, scope: source.scope, name: source.name, page: source.page, revision: source.revision,
            kind: .skill, control: first.control, steps: steps, effect: effect)
        if advisory { row.advisory = true }
        if let value {
            guard !value.isEmpty, let range = words.range(of: value), !words[range.upperBound...].contains(value)
            else { return nil }
            let prefix = words[..<range.lowerBound]
            let suffix = words[range.upperBound...]
            guard prefix.count >= 2, prefix.count <= 256, suffix.count <= 256 else { return nil }
            row.prefix = prefix.count
            row.suffix = suffix.count
            row.intent = row.fingerprint(String(prefix), String(suffix))
        } else {
            row.intent = row.fingerprint(words, "")
        }
        return row
    }

    static func words(_ text: String) -> String {
        SkydiveUtterance.request(text).trimmingCharacters(
            in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。.!！")))
    }
}

extension SkydiveGuideRecord {
    fileprivate func fingerprint(_ head: String, _ tail: String) -> String {
        SkydiveSurfaceInfo.digest(id.uuidString + "|" + head.lowercased() + "\u{0}" + tail.lowercased())
    }

    /// A typed value must be a contiguous slice of the current finalized command.
    /// Exact matches without a slot return an empty string, not a guessed value.
    func match(_ request: String) -> String? {
        guard kind == .skill, let intent, !steps.isEmpty else { return nil }
        if let prefix, let suffix {
            let words = SkydiveUtterance.request(request)
            guard words.count > prefix + suffix, prefix >= 2,
                fingerprint(String(words.prefix(prefix)), String(words.suffix(suffix))) == intent,
                steps.filter({ $0.operation == "type" }).count == 1
            else { return nil }
            let value = String(words.dropFirst(prefix).dropLast(suffix))
            guard value.count <= 256, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                value.rangeOfCharacter(from: .controlCharacters) == nil
            else { return nil }
            return value
        }
        return fingerprint(SkydiveSkill.words(request), "") == intent && !steps.contains { $0.operation == "type" }
            ? "" : nil
    }

    func planData(value: String) -> Data? {
        let items = steps.map { step in
            var item = ["op": step.operation, "label": step.control.label, "role": step.control.role]
            item["state"] = step.state
            if step.operation == "type" { item["text"] = value }
            return item
        }
        return try? JSONSerialization.data(withJSONObject: ["steps": items], options: .sortedKeys)
    }

    /// Autonomous local completion is intentionally narrow. Verify focus on
    /// a named edit control or a selected, read-only view. Typing, arbitrary
    /// buttons, shortcuts and external effects require a fresh model decision.
    func localResult(_ request: String) -> String? {
        guard canBind, status == .practiced, successes >= 3, issue == nil, steps.count == 2,
            steps[0].operation == "click",
            steps[1].control == control, steps[0].control == control,
            ["expect", "until"].contains(steps[1].operation),
            SkydiveSkill.words(request).localizedCaseInsensitiveContains(control.label),
            !SkydiveContinuation.incomplete(request)
        else { return nil }
        let chinese = request.contains(#/\p{Han}/#)
        if ["textfield", "searchfield"].contains(control.role), steps[1].state == "focused" {
            return chinese ? "已聚焦「\(control.label)」。" : "Focused \(control.label)."
        }
        if control.role == "tab", steps[1].state == "selected" {
            return chinese ? "已选中「\(control.label)」。" : "Selected \(control.label)."
        }
        return nil
    }
}
