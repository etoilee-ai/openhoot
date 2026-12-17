import CryptoKit
import Foundation
import OpenHootContracts

/// Learns short, observed role transitions. Bindings and pending effects last
/// at most one command. A saved association can inform a decision, never run one.
struct SkydiveLearning {
    typealias Surface = SkydiveMemory.Surface
    typealias Role = SkydiveMemory.Role
    typealias Step = SkydiveMemory.Step
    typealias Tool = SkydiveMemory.Tool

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
    private var pending: Pending?
    private var scope: UUID?
    private var bindings = [Int: Role]()
    private var roles: Set<Role>?
    private let today: () -> Int

    init(data: Data, today: @escaping () -> Int = { Int(Date.now.timeIntervalSince1970 / 86_400) }) throws {
        memory = data.isEmpty ? SkydiveMemory() : try SkydiveMemory.decode(data)
        self.today = today
    }

    private func digest(_ value: String) -> UInt64 {
        var hash = SHA256()
        withUnsafeBytes(of: memory.salt.uuid) { hash.update(bufferPointer: $0) }
        hash.update(data: Data(value.utf8))
        return hash.finalize().prefix(8).reduce(0) { ($0 << 8) | UInt64($1) }
    }

    private func surface(_ context: SkydiveScreenContext) -> Surface? {
        guard let app = context.bundle, !app.isEmpty, let build = context.appVersion, !build.isEmpty,
            let raw = context.focus?.split(separator: " ").first, let focus = SkydiveExperience.role(raw)
        else { return nil }
        let nearby = (context.controlRoles ?? []).prefix(10).compactMap { SkydiveExperience.role($0[...]) }
        return .init(
            app: digest(app), build: digest(build), focus: focus,
            nearby: Set(nearby).sorted { $0.rawValue < $1.rawValue })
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
