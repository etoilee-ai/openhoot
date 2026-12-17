import Foundation
import OpenHootContracts

/// Short-lived observations from this listening session. The model receives
/// historical associations, never an executable plan or a reusable target.
struct SkydiveExperience {
    private struct Surface: Equatable {
        let app: Int
        let focus: String

        init?(_ context: SkydiveScreenContext) {
            guard !(context.bundle ?? context.app).isEmpty, let first = context.focus?.split(separator: " ").first,
                let role = SkydiveExperience.role(first)
            else { return nil }
            // A process-local lookup key, never serialized or shared with the planner.
            app = (context.bundle.map { "bundle/" + $0 } ?? "app/" + context.app).hashValue
            focus = role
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
    private static let inputs: Set<String> = [
        "desktop_click", "desktop_double_click", "desktop_mouse_click", "desktop_press", "desktop_focus",
        "desktop_hotkey", "desktop_key", "desktop_type", "desktop_scroll_to", "desktop_set_value",
    ]
    private static let roles: Set<String> = [
        "application", "window", "dialog", "sheet", "group", "toolbar", "splitgroup", "region", "navigation",
        "button", "link", "checkbox", "radio", "radiobutton", "slider", "switch", "menubutton", "menu", "menuitem",
        "tab", "tabgroup", "image", "webarea", "canvas", "scrollarea", "list", "outline", "row", "cell", "table",
        "text", "statictext", "heading", "textarea", "textfield", "searchfield", "combobox", "editor",
    ]

    private static func role(_ raw: Substring) -> String? {
        let role = raw.lowercased().replacingOccurrences(of: "_", with: "")
        return roles.contains(role) ? role : nil
    }

    private static func observedRoles(_ text: String) -> [String] {
        var found = [String]()
        for line in text.split(separator: "\n") where line.first == "@" {
            let fields = line.split(separator: " ", maxSplits: 2)
            guard fields.count > 1, fields[0].wholeMatch(of: #/@[a-zA-Z0-9_-]{1,64}:e[0-9]{1,10}/#) != nil,
                let role = role(fields[1]), !found.contains(role)
            else { continue }
            found.append(role)
            if found.count == 4 { break }
        }
        return found
    }

    mutating func record(
        _ action: SkydiveAction, result: SkydiveOutcome, before: SkydiveScreenContext?,
        after: SkydiveScreenContext?, now: ContinuousClock.Instant = .now
    ) {
        let tool = action.target
        guard Self.readers.contains(tool) || Self.inputs.contains(tool),
            let before, let after, let source = Surface(before), let destination = Surface(after),
            source.app == destination.app, before.title == after.title
        else { return }
        if let bytes = action.arguments {
            guard let fields = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                fields["window_id"] == nil, fields["pid"] == nil
            else { return }
            if let requested = fields["app"] {
                guard let app = requested as? String, app == before.app || app == before.bundle else { return }
            }
        }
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
        guard !ranked.isEmpty else { return nil }
        let facts = ranked.prefix(3).map(\.1).joined(separator: ". ")
        return "Historical observations in this app with \(surface.focus) focus. \(facts)."
    }

    mutating func clear() {
        history.removeAll()
    }
}
