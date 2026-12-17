import Foundation
import OpenHootContracts

/// Short-lived associations, optionally supplemented by verified cross-session
/// role sequences. Neither source can grant access to a control.
struct SkydiveExperience {
    private var learning: SkydiveLearning?
    private var scoped = false

    init() {}

    init(memory: Data?, scoped: Bool = false) throws {
        self.scoped = scoped
        learning = try memory.map { try SkydiveLearning(data: $0) }
    }

    mutating func observeControls(_ text: String, in context: SkydiveScreenContext) {
        guard !scoped else { return }
        learning?.observeControls(text, in: context)
    }

    mutating func correct(context: SkydiveScreenContext?) {
        learning?.correct(context: context)
        if let context, let surface = Surface(context) {
            history.removeAll { $0.surface.app == surface.app }
        }
    }

    mutating func finish(verified: Bool) { learning?.finish(verified: verified) }
    mutating func archive() -> Data? { learning?.archive() }

    func predictedWait(tool: String, target: String, next: String, in context: SkydiveScreenContext) -> Int? {
        guard !scoped || context.knowledge != nil else { return nil }
        return learning?.predictedWait(tool: tool, target: target, next: next, in: context)
    }

    mutating func recordVerifiedWait(
        tool: String, target: String, next: String, in context: SkydiveScreenContext, milliseconds: Int
    ) {
        guard !scoped || context.knowledge != nil else { return }
        learning?.recordVerifiedWait(tool: tool, target: target, next: next, in: context, milliseconds: milliseconds)
    }

    mutating func invalidateWait(tool: String, target: String, next: String, in context: SkydiveScreenContext) {
        guard !scoped || context.knowledge != nil else { return }
        learning?.invalidateWait(tool: tool, target: target, next: next, in: context)
    }

    private struct Surface: Equatable {
        let app: Int
        let focus: String

        init?(_ context: SkydiveScreenContext) {
            guard !(context.bundle ?? context.app).isEmpty, let first = context.focus?.split(separator: " ").first,
                let role = SkydiveExperience.role(first)
            else { return nil }
            // A process-local lookup key, never serialized or shared with the planner.
            var identity = Hasher()
            identity.combine(context.bundle.map { "bundle/" + $0 } ?? "app/" + context.app)
            identity.combine(context.appVersion)
            identity.combine(context.knowledge?.scope)
            identity.combine(context.knowledge?.page)
            app = identity.finalize()
            focus = role.rawValue
        }
    }

    private struct Observation {
        let surface: Surface
        let tool: String
        let roles: [String]
        let expires: ContinuousClock.Instant
    }

    private var history = [Observation]()
    private static let readers: Set<String> = ["desktop_find", "desktop_snapshot"]

    static func role(_ raw: Substring) -> SkydiveMemory.Role? {
        SkydiveMemory.Role(rawValue: raw.lowercased().replacingOccurrences(of: "_", with: ""))
    }

    static func control(_ line: Substring) -> (id: Int, role: SkydiveMemory.Role)? {
        guard line.first == "@" else { return nil }
        let fields = line.split(separator: " ", maxSplits: 2)
        guard fields.count > 1, fields[0].wholeMatch(of: #/@[a-zA-Z0-9_-]{1,64}:e[0-9]{1,10}/#) != nil,
            let role = role(fields[1])
        else { return nil }
        return (fields[0].hashValue, role)
    }

    private static func observedRoles(_ text: String) -> [String] {
        var found = [String]()
        for line in text.split(separator: "\n") {
            guard let role = control(line)?.role.rawValue, !found.contains(role) else { continue }
            found.append(role)
            if found.count == 4 { break }
        }
        return found
    }

    mutating func record(
        _ action: SkydiveAction, result: SkydiveOutcome, before: SkydiveScreenContext?,
        after: SkydiveScreenContext?, now: ContinuousClock.Instant = .now
    ) {
        // Guides supersede generic role sequences. Keep their independent wait
        // measurements, and never fall back to a browser-wide association.
        guard !scoped else { return }
        let tool = action.target
        guard let before, let after, let source = Surface(before), let destination = Surface(after),
            source.app == destination.app, before.title == after.title
        else {
            learning?.reset()
            return
        }
        if !Self.readers.contains(tool), SkydiveMemory.Tool(rawValue: tool) == nil {
            // Read-only diagnostics carry no evidence of an effect, but need
            // not discard observations that have already been verified.
            if before.id != after.id || !(SkydiveAction.readOnlyTools.contains(tool) || action.isScreenshot) {
                learning?.reset()
            }
            return
        }
        var fields = [String: Any]()
        if let bytes = action.arguments {
            guard let parsed = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                parsed["window_id"] == nil, parsed["pid"] == nil
            else {
                learning?.reset()
                return
            }
            fields = parsed
            if let requested = fields["app"] {
                guard let app = requested as? String, app == before.app || app == before.bundle
                else {
                    learning?.reset()
                    return
                }
            }
        }
        learning?.record(action, result: result, before: before, after: after, fields: fields)
        let roles: [String]
        switch result {
        case .verified(let text) where Self.readers.contains(tool):
            guard before.id == after.id, source == destination else { return }
            roles = Self.observedRoles(text)
            guard !roles.isEmpty else { return }
        case .verified:
            // Delivery alone says nothing about an effect. Only describe a
            // separately observed change of focus, without inferring causation.
            guard source.focus != destination.focus else { return }
            roles = [destination.focus]
        case .blocked, .retryableObservation:
            guard before.id == after.id, source == destination else { return }
            roles = []
        case .delivered, .uncertain, .focusOnly, .partialInput, .partialGesture, .inputObserved, .screenshot:
            return
        }
        history.removeAll { $0.expires <= now }
        history.append(.init(surface: source, tool: tool, roles: roles, expires: now + .seconds(300)))
        if history.count > 48 { history.removeFirst() }
    }

    func hints(for context: SkydiveScreenContext?, now: ContinuousClock.Instant = .now) -> String? {
        guard let context, let surface = Surface(context) else { return nil }
        let matches = history.filter { $0.expires > now && $0.surface == surface }
        let ranked = Dictionary(grouping: matches, by: \.tool).compactMap { tool, entries -> (Int, String)? in
            let hits = entries.filter { !$0.roles.isEmpty }
            let score = hits.count - (entries.count - hits.count)
            guard score > 0 else { return nil }
            // Keep recurring roles first. Within a tie prefer the freshest evidence.
            var frequency = [String: Int]()
            var roles = [String]()
            for hit in hits.reversed() {
                for role in hit.roles {
                    if frequency[role] == nil { roles.append(role) }
                    frequency[role, default: 0] += 1
                }
            }
            roles.sort { frequency[$0, default: 0] > frequency[$1, default: 0] }
            let relation = Self.readers.contains(tool) ? " returned " : " was followed by focus on "
            return (score, tool + relation + roles.prefix(4).joined(separator: ", "))
        }.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 > $1.0 }
        let prior = learning?.hint(for: context)
        guard !ranked.isEmpty else { return prior }
        let facts = ranked.prefix(3).map(\.1).joined(separator: ". ")
        return "Historical observations in this app with \(surface.focus) focus. \(facts)."
            + (prior.map { " " + $0 } ?? "")
    }

    mutating func clear() {
        learning?.reset()
        history.removeAll()
    }
}
