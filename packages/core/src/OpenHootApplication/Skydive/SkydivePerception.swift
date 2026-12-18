import Foundation
import OpenHootContracts

/// Label matches are hints only. Actionable references must come from a separate
/// host snapshot and can be claimed by just one finalized utterance.
@MainActor
final class SkydivePerception {
    private var last: (value: SkydiveScreenContext, expires: ContinuousClock.Instant)?
    private var prepared: (request: Int, roles: [String])?
    private var published: SkydiveScreenContext?
    private var roles = [String: Int]()
    private var labels = [(String, String)]()
    struct Snapshot {
        let command = UUID()
        let surface: SkydiveScreenContext
        let expires = ContinuousClock.now + .seconds(2)
        fileprivate(set) var text: String?
    }
    private var snapshot: Snapshot?
    private var requestedSnapshot = false
    var candidateRoles: [String] { prepared?.roles ?? [] }
    static let allowedRoles: Set<String> = [
        "button", "tab", "checkbox", "radio", "slider", "menu_item", "search_field", "text_field",
    ]
    var current: SkydiveScreenContext? {
        guard let last, last.expires > .now else { return nil }
        return last.value
    }

    func update(_ value: SkydiveScreenContext?, at now: ContinuousClock.Instant = .now) {
        let refresh = last.map { $0.expires <= now || value?.preservesPreparedTargets(from: $0.value) != true } ?? true
        last = value.map { ($0, now + .seconds(2)) }
        guard refresh else { return }
        prepared = nil
        snapshot = nil
        labels.removeAll(keepingCapacity: true)
        roles.removeAll(keepingCapacity: true)
        guard let value, value.focus?.isEmpty == false, let kinds = value.controlRoles,
            kinds.count == value.controls.count, kinds.count <= 10
        else { return }
        for (name, kind) in zip(value.controls, kinds) where Self.allowedRoles.contains(kind) {
            roles[kind, default: 0] += 1
            let folded = Self.normalize(name)
            if folded.count >= 2 { labels.append((folded, kind)) }
        }
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    func prepare(_ draft: String, at now: ContinuousClock.Instant = .now, refreshLead: Duration = .zero) {
        if draft.isEmpty {
            snapshot = nil
            requestedSnapshot = false
        }
        guard current != nil, !labels.isEmpty, !draft.isEmpty else {
            prepared = nil
            return
        }
        let words = Self.normalize(draft)
        if prepared?.request != words.hashValue {
            prepared = (words.hashValue, matches(words))
            // A longer utterance can outlive a successful read. Only new words
            // naming a nearby control can refresh it, never a timer or heartbeat.
            if let snapshot, snapshot.text != nil, snapshot.expires <= now + refreshLead, !candidateRoles.isEmpty {
                self.snapshot = nil
                requestedSnapshot = false
            }
        }
    }

    func reserveSnapshot() -> Snapshot? {
        guard !requestedSnapshot, prepared != nil, let surface = current else { return nil }
        requestedSnapshot = true
        let reservation = Snapshot(surface: surface)
        snapshot = reservation
        return reservation
    }

    /// Learned expectations can prefetch a read, never provide an actionable ref.
    func observationRoles(_ predicted: [String]) -> [String] {
        guard prepared != nil, candidateRoles.isEmpty, !predicted.isEmpty else { return candidateRoles }
        return roles.keys.filter { role in
            predicted.contains(role.replacingOccurrences(of: "_", with: ""))
        }.sorted()
    }

    func receiveSnapshot(_ text: String, for command: UUID) {
        guard let pending = snapshot, pending.command == command, pending.text == nil,
            pending.expires > .now, current?.preservesPreparedTargets(from: pending.surface) == true,
            text.utf8.count <= 16 * 1024,
            text.split(separator: "\n").contains(where: { $0.hasPrefix("@") })
        else { return }
        snapshot?.text = text
    }

    func takeSnapshot(for request: String) -> Snapshot? {
        defer { snapshot = nil }
        guard let snapshot, snapshot.text != nil, snapshot.expires > .now,
            current?.preservesPreparedTargets(from: snapshot.surface) == true,
            !consumeMatches(for: request).isEmpty
        else { return nil }
        return snapshot
    }

    var draftSnapshot: Snapshot? {
        guard let snapshot, snapshot.text != nil, snapshot.expires > .now,
            current?.preservesPreparedTargets(from: snapshot.surface) == true, !candidateRoles.isEmpty
        else { return nil }
        return snapshot
    }

    /// A short command or a completed final clause naming a control can
    /// precede the acoustic pause. Never use normalized words for adoption.
    func endsInControl(_ draft: String) -> Bool {
        let clause = draft.trimmingCharacters(in: .punctuationCharacters)
        let sealed = draft.last.map { ".。!?！？".contains($0) } == true
        let short =
            !clause.contains(where: \.isPunctuation)
            && clause.split(whereSeparator: \.isWhitespace).count <= 6
            && clause.unicodeScalars.filter({ $0.properties.isIdeographic }).count <= 10
        guard !candidateRoles.isEmpty, short || sealed else { return false }
        let words = Self.normalize(draft)
        return labels.contains { words.hasSuffix($0.0) && words != $0.0 }
    }

    private func matches(_ words: String) -> [String] {
        Set(labels.compactMap { words.contains($0.0) ? $0.1 : nil }).sorted()
    }

    func namesControl(_ prefix: String) -> Bool {
        guard !prefix.isEmpty, current != nil else { return false }
        let words = Self.normalize(prefix)
        return labels.contains { words.contains($0.0) }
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
        if value.isBrowser == true { data["workspace"] = "browser" }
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
        let sameTargets = value?.preservesPreparedTargets(from: published) ?? (published == nil)
        if sameTargets, (value?.isBrowser == true) == (published?.isBrowser == true) {
            published = value
            return nil
        }
        let changedFocus = value?.id != published?.id
        published = value
        guard let value, let view = description(value) else {
            return "Foreground unavailable. Earlier targets expired."
        }
        let kind =
            sameTargets
            ? "Workspace identified" : (changedFocus ? "Foreground or focus changed" : "Nearby controls changed")
        return kind + " (untrusted data, no actionable IDs).\n" + view
    }
}
