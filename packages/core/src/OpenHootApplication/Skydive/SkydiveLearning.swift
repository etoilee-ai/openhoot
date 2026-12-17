import Foundation
import OpenHootContracts

/// Learns short, observed role transitions. Bindings and pending effects last
/// at most one command. A saved association can inform a decision, never run one.
struct SkydiveLearning {
    typealias Surface = SkydiveMemory.Surface
    typealias Role = SkydiveMemory.Role
    typealias Step = SkydiveMemory.Step
    typealias Tool = SkydiveMemory.Tool
    typealias Transition = SkydiveMemory.Transition

    private struct Action {
        let surface: Surface
        let tool: Tool
        let target: Role
    }

    private struct Pending {
        let source: Action
        let window: UUID
        let roles: Set<Role>?
    }

    private var memory: SkydiveMemory
    private var dirty = false
    private var observations: [(action: Action, step: Step)] = []
    private var measured = [Transition: Int]()
    private var pending: Pending?
    private var scope: UUID?
    private var bindings = [Int: Role]()
    private var roles: Set<Role>?
    private let today: () -> Int

    init(data: Data, today: @escaping () -> Int = { Int(Date.now.timeIntervalSince1970 / 86_400) }) throws {
        memory = data.isEmpty ? SkydiveMemory() : try SkydiveMemory.decode(data)
        self.today = today
    }

    private func surface(_ context: SkydiveScreenContext) -> Surface? {
        guard let app = context.bundle, !app.isEmpty, let build = context.appVersion, !build.isEmpty,
            let raw = context.focus?.split(separator: " ").first, let focus = SkydiveExperience.role(raw)
        else { return nil }
        let nearby = (context.controlRoles ?? []).prefix(10).compactMap { SkydiveExperience.role($0[...]) }
        if let source = context.knowledge {
            guard source.valid, !source.transient, !source.page.hasPrefix("public.") else { return nil }
        }
        let identity = context.knowledge.map { $0.scope + "|" + $0.page } ?? app
        return .init(
            app: memory.digest(identity), build: memory.digest(context.knowledge?.revision ?? build), focus: focus,
            nearby: Set(nearby).sorted { $0.rawValue < $1.rawValue })
    }

    private func transition(
        _ tool: String, _ target: String, _ next: String, _ context: SkydiveScreenContext
    ) -> Transition? {
        guard let tool = Tool(rawValue: tool), let target = SkydiveExperience.role(target[...]),
            let next = SkydiveExperience.role(next[...]), let surface = surface(context)
        else { return nil }
        return Transition(surface: surface, tool: tool, target: target, next: next)
    }

    /// A timeout, never a delay. Require two independent successful commands
    /// and leave a quarter of the predicted interval plus 40 ms for jitter.
    func predictedWait(tool: String, target: String, next: String, in context: SkydiveScreenContext) -> Int? {
        guard let timings = memory.timings, let key = transition(tool, target, next, context),
            let estimate = timings.first(where: { $0.transition == key }), estimate.repeated,
            (0..<30).contains(today() - estimate.day)
        else { return nil }
        return min(1500, max(100, estimate.ticks * 25 + 40))
    }

    /// The caller has observed a newly satisfied condition on the same window.
    /// Multiple matching steps in one command contribute just one sample.
    mutating func recordVerifiedWait(
        tool: String, target: String, next: String, in context: SkydiveScreenContext, milliseconds: Int
    ) {
        guard (0...2000).contains(milliseconds), let key = transition(tool, target, next, context),
            measured.count < SkydiveMemory.maximumTimings || measured[key] != nil
        else { return }
        let ticks = max(1, (milliseconds + 19) / 20)
        measured[key] = max(ticks, measured[key] ?? 0)
    }

    /// A missed deadline invalidates the estimate, not the route. The next
    /// observation starts with the normal budget instead of that short timeout.
    mutating func invalidateWait(tool: String, target: String, next: String, in context: SkydiveScreenContext) {
        guard let key = transition(tool, target, next, context) else { return }
        measured[key] = nil
        guard let index = memory.timings?.firstIndex(where: { $0.transition == key }) else { return }
        memory.timings?.remove(at: index)
        if memory.timings?.isEmpty == true { memory.timings = nil }
        dirty = true
    }

    private mutating func finishTimings(verified: Bool, day: Int) {
        var entries = memory.timings ?? []
        entries.removeAll { !(0..<30).contains(day - $0.day) }
        if entries.count != (memory.timings?.count ?? 0) { dirty = true }
        if verified {
            for (key, ticks) in measured {
                let previous = entries.first { $0.transition == key }
                entries.removeAll {
                    let surface = $0.transition.surface
                    return $0.transition == key
                        || (surface.app == key.surface.app && surface.build != key.surface.build)
                }
                // Follow slower transitions immediately. Let an isolated slow
                // event decay across subsequent verified observations.
                let estimate = max(ticks, (previous?.ticks ?? 0) * 4 / 5)
                entries.append(.init(transition: key, ticks: estimate, repeated: previous != nil, day: day))
                if entries.count > SkydiveMemory.maximumTimings { entries.removeFirst() }
                dirty = true
            }
        }
        memory.timings = entries.isEmpty ? nil : entries
    }

    /// Index roles only. An input consumes the mapping, as does a new observation.
    mutating func observeControls(_ text: String, in context: SkydiveScreenContext, snapshot: Bool = true) {
        bindings.removeAll(keepingCapacity: true)
        scope = context.id
        for line in text.split(separator: "\n") {
            guard let control = SkydiveExperience.control(line) else { continue }
            bindings[control.id] = control.role
        }
        roles = snapshot && !bindings.isEmpty ? Set(bindings.values) : nil
    }

    mutating func record(
        _ action: SkydiveAction, result: SkydiveOutcome, before: SkydiveScreenContext, after: SkydiveScreenContext,
        fields: [String: Any]
    ) {
        guard let source = surface(before), let destination = surface(after),
            source.app == destination.app, source.build == destination.build
        else {
            reset()
            return
        }
        if action.target == "desktop_snapshot" || action.target == "desktop_find" {
            guard before.id == after.id, source.focus == destination.focus else {
                reset()
                return
            }
            switch result {
            case .verified(let text), .inputObserved(let text):
                observeControls(text, in: after, snapshot: action.target == "desktop_snapshot")
                guard let pending else { return }
                self.pending = nil
                guard pending.window == before.id, pending.source.surface.app == source.app,
                    pending.source.surface.build == source.build
                else {
                    observations.removeAll()
                    return
                }
                if case .inputObserved = result, [.type, .setValue].contains(pending.source.tool) {
                    confirm(pending.source, .inputObserved, destination.focus)
                } else if pending.source.surface.focus != destination.focus {
                    confirm(pending.source, .focused, destination.focus)
                } else if let previous = pending.roles, let roles,
                    roles.subtracting(previous).count == 1, let role = roles.first(where: { !previous.contains($0) })
                {
                    confirm(pending.source, .appeared, role)
                } else {
                    // Never stitch a path across a step with no observed effect.
                    observations.removeAll()
                }
            default: reset()
            }
            return
        }
        defer {
            bindings.removeAll()
            scope = nil
            roles = nil
        }
        guard let tool = Tool(rawValue: action.target) else {
            reset()
            return
        }
        let target: Role
        if let ref = fields["ref_id"] as? String {
            guard scope == before.id, let role = bindings[ref.hashValue] else {
                reset()
                return
            }
            target = role
        } else {
            guard [.press, .key, .hotkey, .type].contains(tool) else {
                reset()
                return
            }
            target = source.focus
        }
        let input = Action(surface: source, tool: tool, target: target)
        if pending != nil { observations.removeAll() }
        pending = nil
        switch result {
        case .verified where source.focus != destination.focus:
            confirm(input, .focused, destination.focus)
        case .verified, .delivered:
            pending = Pending(source: input, window: after.id, roles: scope == before.id ? roles : nil)
        case .blocked, .retryableObservation:
            discount(input, includePrefix: true)
            reset()
        default: reset()
        }
    }

    private mutating func confirm(_ input: Action, _ evidence: Step.Evidence, _ effect: Role) {
        if let previous = observations.last?.action.surface,
            previous.app != input.surface.app || previous.build != input.surface.build
        {
            observations.removeAll()
        }
        let step = Step(tool: input.tool, target: input.target, evidence: evidence, effect: effect)
        observations.append((input, step))
        if observations.count > 3 { observations.removeFirst() }
    }

    mutating func reset() {
        measured.removeAll(keepingCapacity: true)
        bindings.removeAll()
        scope = nil
        roles = nil
        pending = nil
        observations.removeAll()
    }

    private mutating func discount(_ input: Action, includePrefix: Bool = false) {
        // A failed later step also weakens the sequence that led to it, but
        // leaves other sequences starting with the same action intact.
        let length = includePrefix ? min(observations.count, 2) : 0
        for index in memory.routes.indices.reversed() {
            let route = memory.routes[index]
            let matched = (0...length).contains { count in
                let prefix = observations.suffix(count)
                guard route.surface == (prefix.first?.action.surface ?? input.surface), route.steps.count > count,
                    route.steps[count].tool == input.tool, route.steps[count].target == input.target
                else { return false }
                return zip(route.steps, prefix).allSatisfy { $0 == $1.step }
            }
            guard matched else { continue }
            if route.support <= 2 { memory.routes.remove(at: index) } else { memory.routes[index].support -= 2 }
            dirty = true
        }
    }

    mutating func correct(context: SkydiveScreenContext?) {
        defer { reset() }
        guard let context, let current = surface(context) else { return }
        for input in observations.map(\.action) + [pending?.source].compactMap({ $0 })
        where input.surface.app == current.app && input.surface.build == current.build {
            discount(input)
        }
    }

    private static func support(_ route: SkydiveMemory.Route, on day: Int) -> Int {
        let age = day - route.day
        guard (0..<30).contains(age) else { return 0 }
        return max(0, route.support - age / 7)
    }

    mutating func finish(verified: Bool) {
        defer { reset() }
        let day = today()
        finishTimings(verified: verified, day: day)
        let count = memory.routes.count
        memory.routes.removeAll { Self.support($0, on: day) == 0 }
        if count != memory.routes.count { dirty = true }
        guard verified, pending == nil, !observations.isEmpty else { return }
        for i in observations.indices {
            let surface = observations[i].action.surface
            let steps = observations[i...].map(\.step)
            let previous = memory.routes.first { $0.surface == surface && $0.steps == steps }
            let support = previous.map { Self.support($0, on: day) } ?? 0
            memory.routes.removeAll {
                ($0.surface.app == surface.app && $0.surface.build != surface.build)
                    || ($0.surface == surface && $0.steps == steps)
            }
            memory.routes.append(.init(surface: surface, steps: steps, support: min(8, support + 1), day: day))
            if memory.routes.count > SkydiveMemory.maximumRoutes { memory.routes.removeFirst() }
            dirty = true
        }
    }

    mutating func archive() -> Data? {
        guard dirty, let data = try? memory.encoded() else { return nil }
        dirty = false
        return data
    }

    func hint(for context: SkydiveScreenContext) -> String? {
        guard !memory.routes.isEmpty, let current = surface(context) else { return nil }
        let day = today()
        let matched = memory.routes.filter { route in
            guard route.surface == current, let first = route.steps.first else { return false }
            let visible =
                first.target == current.focus || current.nearby.contains(first.target)
                || (scope == context.id && bindings.values.contains(first.target))
            return visible && Self.support(route, on: day) > 0
        }
        guard
            let best = matched.max(by: {
                (Self.support($0, on: day), $0.steps.count, $0.day) < (
                    Self.support($1, on: day), $1.steps.count, $1.day
                )
            })
        else { return nil }
        let path = best.steps.map { step in
            "\(step.tool.rawValue) on \(step.target.rawValue) → \(step.evidence.rawValue) \(step.effect.rawValue)"
        }
        return "Prior observed sequence here, only if relevant. Rebind and verify current targets. "
            + path.joined(separator: ", ") + "."
    }
}
