import Foundation
import OpenHootContracts

/// The same observation rules apply to a hardware click and a delivered desktop
/// action. Never join events by time alone. Require the next target to have
/// appeared or acquired focus. Only static controls can enter the stored path.
struct SkydiveWorkflow {
    typealias Control = SkydiveAffordance
    typealias Surface = SkydiveSurfaceInfo
    typealias Step = SkydiveGuideRecord.Step

    private struct Pending {
        let surface: Surface
        let role: String?
        let focused: Control?
        let time: ContinuousClock.Instant
        let target: Control
    }

    private var pending: Pending?
    private var transition: Pending?
    private var reachable = [Control]()
    private var lastChange = ContinuousClock.Instant.now
    private(set) var steps = [Step]()
    private(set) var origin: Surface?
    private(set) var effect: String?
    private(set) var focusedTarget: Control?
    private(set) var value: String?
    var confirmed: Bool { !steps.isEmpty && pending == nil && effect != nil }

    static func role(_ context: SkydiveScreenContext) -> String? {
        context.focus?.split(separator: " ").first?.lowercased().replacingOccurrences(of: "_", with: "")
    }

    static func unique(_ controls: [Control], role: String, label: String) -> Control? {
        let targets = controls.filter { $0.role == role && $0.label == label }
        return targets.count == 1 ? targets.first : nil
    }

    static func focused(_ context: SkydiveScreenContext) -> Control? {
        guard let role = role(context), let controls = context.knowledge?.controls,
            let label = context.focus?.split(separator: " ", maxSplits: 1).dropFirst().first
        else { return nil }
        return unique(controls, role: role, label: String(label))
    }

    /// Transient references and keyboard input are resolved against the current
    /// inventory. An unmatched contact or row must never become a static label.
    static func target(
        _ action: SkydiveAction, reference: String?, observedClick: Control?, context: SkydiveScreenContext
    ) -> Control? {
        guard let controls = context.knowledge?.controls else { return nil }
        if action.target == "desktop_mouse_click" {
            guard let observedClick, controls.contains(observedClick),
                unique(controls, role: observedClick.role, label: observedClick.label) != nil
            else { return nil }
            return observedClick
        }
        if let reference, let role = reference.split(separator: " ").first {
            let label = String(reference.dropFirst(role.count + 1)).components(separatedBy: " [").first ?? ""
            return unique(controls, role: role.lowercased().replacingOccurrences(of: "_", with: ""), label: label)
        }
        let fields = action.arguments.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        if action.target == "desktop_type", fields?["ref_id"] == nil { return focused(context) }
        if action.target == "desktop_press", let combo = fields?["combo"] as? String,
            let shortcut = shortcut(combo)
        {
            let matches = controls.filter { $0.region == "menu" && $0.shortcut == shortcut }
            return matches.count == 1 ? matches.first : nil
        }
        return nil
    }

    private static func shortcut(_ combo: String) -> String? {
        let parts = combo.lowercased().split(separator: "+", omittingEmptySubsequences: false)
        guard let key = parts.last, key.count == 1, parts.count > 1 else { return nil }
        let names = ["ctrl": "⌃", "control": "⌃", "alt": "⌥", "option": "⌥", "shift": "⇧", "cmd": "⌘", "command": "⌘"]
        let modifiers = Set(parts.dropLast().compactMap { names[String($0)] })
        guard modifiers.count == parts.count - 1 else { return nil }
        return ["⌃", "⌥", "⇧", "⌘"].filter(modifiers.contains).joined() + key.uppercased()
    }

    mutating func start(
        _ target: Control, on context: SkydiveScreenContext, operation: String = "click",
        text: String? = nil, now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard let surface = context.knowledge, surface.controls.contains(target), pending == nil,
            origin.map({ $0.sameWindow(as: surface) }) ?? true,
            steps.count < 16,
            steps.isEmpty
                || (now - lastChange < .seconds(12)
                    && reachable.contains(where: { $0.sameTarget(as: target) }))
        else { return false }
        if operation == "type" {
            guard ["textfield", "searchfield"].contains(target.role), target.visual == nil,
                !steps.contains(where: { $0.operation == "type" })
            else { return false }
            value = text
        }
        steps.append(Step(operation: operation, control: target))
        if origin == nil { origin = surface }
        transition = nil
        pending = Pending(
            surface: surface, role: Self.role(context), focused: Self.focused(context), time: now, target: target)
        return true
    }

    /// An empty or partial scan is not evidence of disappearance. Appearance
    /// data is compared by identity, so merely moving a button is not success.
    @discardableResult
    mutating func observe(
        _ context: SkydiveScreenContext, verifiedEdit: Bool = false,
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard let surface = context.knowledge else { return false }
        let role = Self.role(context)
        let focus = Self.focused(context)
        guard let pending else {
            // The fast focus sample often precedes the slower control scan.
            // Fill in that one transition without counting another success.
            if let transition, now - lastChange < .seconds(1), surface.sameWindow(as: transition.surface) {
                let added = newlyVisible(on: surface, since: transition)
                if !added.isEmpty { reachable = added }
                if let focus, role == effect, focus != transition.focused {
                    focusedTarget = focus
                    if !reachable.contains(focus) { reachable.append(focus) }
                }
            }
            return false
        }
        guard surface.sameWindow(as: pending.surface) else { return false }
        let edited = surface.edited == pending.target && steps.last?.operation == "click"
        guard now - pending.time < .seconds(edited ? 8 : 4) else { return false }
        let changed = role != nil && (role != pending.role || (focus != nil && focus != pending.focused))
        var next = newlyVisible(on: surface, since: pending)
        if let focus, changed { next.append(focus) }
        if edited {
            effect = pending.target.role
            next.append(pending.target)
        } else if verifiedEdit, steps.last?.operation == "type" {
            effect = pending.target.role
        } else if changed, let role, SkydiveMemory.Role(rawValue: role) != nil {
            effect = role
        } else if let role = next.first?.role {
            effect = role
        } else {
            return false
        }
        reachable = next
        focusedTarget = changed ? focus : nil
        lastChange = now
        transition = pending
        self.pending = nil
        return true
    }

    private func newlyVisible(on surface: Surface, since step: Pending) -> [Control] {
        surface.controls.filter { item in
            item.region != "menu" && !step.surface.controls.contains(where: { $0.sameTarget(as: item) })
        }
    }
}

extension SkydiveSurfaceInfo {
    func sameWindow(as other: Self) -> Bool {
        guard scope == other.scope, revision == other.revision, windowID == other.windowID,
            kind == other.kind, transient == other.transient
        else { return false }
        if page == other.page { return true }
        // A native visual-only window can acquire an AX field after a click.
        // Never join different sites, windows, or a bare menu to a workflow.
        return kind == .desktop && windowID != nil && page != Self.menuPage && other.page != Self.menuPage
            && (page == Self.visualPage || other.page == Self.visualPage)
    }
}

extension SkydiveAffordance {
    func sameTarget(as other: Self) -> Bool {
        label == other.label && role == other.role && region == other.region && shortcut == other.shortcut
    }

    /// No geometrical target is returned. A label collision needs a unique,
    /// similar live appearance before it can even be suggested.
    func located(in controls: [Self]) -> Self? {
        let matches = controls.filter { sameTarget(as: $0) }
        if matches.count == 1 { return matches[0] }
        guard let visual, let hash = UInt64(visual.fingerprint, radix: 16) else { return nil }
        let similar = matches.filter { candidate in
            guard let cue = candidate.visual, let other = UInt64(cue.fingerprint, radix: 16) else { return false }
            return (hash ^ other).nonzeroBitCount <= 6
        }
        return similar.count == 1 ? similar.first : nil
    }
}
