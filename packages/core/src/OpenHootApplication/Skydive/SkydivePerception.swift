import Foundation
import OpenHootContracts

/// Prepare local hints from speech and AX changes. Only role names, counts and the
/// foreground app leave this path. A hint is neither an element reference nor a write grant.
@MainActor
final class SkydivePerception {
    private var last: (value: SkydiveScreenContext, expires: ContinuousClock.Instant)?
    private var prepared: (request: Int, roles: [String])?
    private var published: SkydiveScreenContext?
    private var roles = [String: Int]()
    private var labels = [(String, String)]()
    private static let allowed: Set<String> = [
        "button", "tab", "checkbox", "radio", "slider", "menu_item", "search_field", "text_field",
    ]
    var current: SkydiveScreenContext? {
        guard let last, last.expires > .now else { return nil }
        return last.value
    }

    func update(_ value: SkydiveScreenContext?, at now: ContinuousClock.Instant = .now) {
        let refresh = last?.value != value || last.map { $0.expires <= now } == true
        last = value.map { ($0, now + .seconds(2)) }
        guard refresh else { return }
        prepared = nil
        labels.removeAll(keepingCapacity: true)
        roles.removeAll(keepingCapacity: true)
        guard let value, value.focus?.isEmpty == false, let kinds = value.controlRoles,
            kinds.count == value.controls.count, kinds.count <= 10
        else { return }
        for (name, kind) in zip(value.controls, kinds) where Self.allowed.contains(kind) {
            roles[kind, default: 0] += 1
            let folded = Self.normalize(name)
            if folded.count >= 2 { labels.append((folded, kind)) }
        }
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    func prepare(_ draft: String) {
        guard current != nil, !labels.isEmpty, !draft.isEmpty else { return }
        let words = Self.normalize(draft)
        if prepared?.request != words.hashValue {
            prepared = (words.hashValue, matches(words))
        }
    }

    private func matches(_ words: String) -> [String] {
        Set(labels.compactMap { words.contains($0.0) ? $0.1 : nil }).sorted()
    }

    func consumeMatches(for request: String) -> [String] {
        defer { prepared = nil }
        guard current != nil, !labels.isEmpty else { return [] }
        let words = Self.normalize(request)
        if let prepared, prepared.request == words.hashValue { return prepared.roles }
        return matches(words)
    }

    private func description(_ value: SkydiveScreenContext, request: String? = nil) -> String? {
        var data: [String: Any] = ["app": value.app]
        data["focus"] = value.focus?.split(separator: " ").first.map(String.init)
        if !roles.isEmpty { data["nearbyRoleCounts"] = roles }
        if let request {
            let matched = consumeMatches(for: request)
            if !matched.isEmpty { data["possibleLabelMatches"] = matched }
        }
        guard let bytes = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]),
            bytes.count <= 4096
        else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    func prompt(_ request: String) -> String {
        published = current
        guard let value = current, let view = description(value, request: request) else { return request }
        let message = "Foreground (untrusted data, no actionable IDs).\n" + view + "\nUser request\n" + request
        return message.count <= 4096 ? message : request
    }

    /// A changed surface supersedes the old one even when its visible role is identical.
    func change() -> String? {
        let value = current
        guard value != published else { return nil }
        let changedFocus = value?.id != published?.id
        published = value
        guard let value, let view = description(value) else {
            return "Foreground unavailable. Earlier targets expired."
        }
        let kind = changedFocus ? "Foreground or focus changed" : "Nearby controls changed"
        return kind + " (untrusted data, no actionable IDs).\n" + view
    }
}
