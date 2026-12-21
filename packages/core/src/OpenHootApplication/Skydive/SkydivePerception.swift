import Foundation
import OpenHootContracts

/// Label matches are hints only. A draft can claim one host snapshot or a set
/// of live page references. Neither can dispatch before speech is finalized.
@MainActor
final class SkydivePerception {
    let windowLabels: Bool

    /// Page controls describe the frame around a drawing surface, not the
    /// objects rendered inside it. Never use arbitrary text in a label here.
    static func needsVisualMap(_ surface: SkydiveScreenContext?, hasVisualEvidence: Bool = false) -> Bool {
        guard let surface, SkydiveControlSpace.interactive(surface) else { return false }
        // The label stream can be healthy while the foreground exposes no
        // children. In that case it cannot replace visual input feedback.
        if hasVisualEvidence && surface.controls.isEmpty && surface.webControls?.isEmpty != false { return true }
        if surface.focus?.split(separator: " ").first == "canvas" { return true }
        return surface.isBrowser == true
            && surface.webControls?.split(separator: "\n").contains {
                $0.hasPrefix("canvas ") && $0.contains(" [bounds ")
            } == true
    }

    init(windowLabels: Bool = false) {
        self.windowLabels = windowLabels
    }

    private var last: (value: SkydiveScreenContext, expires: ContinuousClock.Instant)?
    private var prepared: (request: Int, roles: [String])?
    private var published: SkydiveScreenContext?
    private var publishedPage: String?
    private var publishedLabels: String?
    private var publishedCenters: [String?]?
    private var publishedChange: UUID?
    private var roles = [String: Int]()
    private var labels = [(String, String)]()
    private var pageTargets = [(label: String, row: String)]()
    struct Snapshot {
        let command = UUID()
        let surface: SkydiveScreenContext
        let expires = ContinuousClock.now + .seconds(2)
        fileprivate(set) var text: String?
        let web: Bool

        init(surface: SkydiveScreenContext, web: Bool = false) {
            self.surface = surface
            self.web = web
        }

        func usable(on current: SkydiveScreenContext?) -> Bool {
            guard let current else { return false }
            if !web { return current.preservesPreparedTargets(from: surface) }
            guard current.id == surface.id, current.bundle == surface.bundle, current.app == surface.app,
                current.title == surface.title, current.focus == surface.focus, current.isBrowser == true,
                let live = current.webControls, let text, !text.isEmpty
            else { return false }
            return Set(text.split(separator: "\n")).isSubset(of: Set(live.split(separator: "\n")))
        }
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
        let expired = (last?.expires ?? now) <= now
        if expired || value?.id != last?.value.id || value?.focus == nil {
            publishedLabels = nil
            publishedCenters = nil
            publishedChange = nil
        }
        let refresh = last.map { $0.expires <= now || value?.preservesPreparedTargets(from: $0.value) != true } ?? true
        last = value.map { ($0, now + .seconds(2)) }
        guard refresh else { return }
        prepared = nil
        if snapshot?.web != true || snapshot?.usable(on: value) != true { snapshot = nil }
        labels.removeAll(keepingCapacity: true)
        roles.removeAll(keepingCapacity: true)
        pageTargets.removeAll(keepingCapacity: true)
        guard let value, value.focus?.isEmpty == false else { return }
        if value.isBrowser == true, let page = value.webControls, page.utf8.count <= 6144 {
            for row in page.split(separator: "\n") where row.hasPrefix("@web") {
                let parts = row.split(separator: " ", maxSplits: 2)
                guard parts.count == 3, let name = String(parts[2]).components(separatedBy: " [").first else {
                    continue
                }
                let folded = Self.normalize(name)
                guard folded.count >= 2 else { continue }
                pageTargets.append((folded, String(row)))
                labels.append((folded, String(parts[1])))
            }
        }
        guard let kinds = value.controlRoles,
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

    func prepare(_ draft: String, at now: ContinuousClock.Instant = .now) {
        if draft.isEmpty {
            snapshot = nil
            requestedSnapshot = false
        }
        guard let current, !labels.isEmpty, !draft.isEmpty else {
            prepared = nil
            return
        }
        let words = Self.normalize(draft)
        if prepared?.request != words.hashValue {
            prepared = (words.hashValue, matches(words))
            let rows = pageTargets.filter { words.contains($0.label) }.map(\.row)
            if !rows.isEmpty {
                let text = rows.joined(separator: "\n")
                if snapshot?.web != true || snapshot?.text != text || (snapshot?.expires ?? now) <= now {
                    snapshot = Snapshot(surface: current, web: true)
                    snapshot?.text = text
                }
                return
            } else if snapshot?.web == true {
                snapshot = nil
            }
            // A longer utterance can outlive a successful read. Only new words
            // naming a nearby control can refresh it, never a timer or heartbeat.
            if let snapshot, snapshot.text != nil, snapshot.expires <= now, !candidateRoles.isEmpty {
                self.snapshot = nil
                requestedSnapshot = false
            }
        }
    }

    /// A dictated value need not repeat the name of the editor prepared for
    /// it. The reservation still expires on the same clock and surface checks.
    func hasEditor(_ id: UUID?) -> Bool {
        guard let id, let surface = current, surface.id == id,
            let role = surface.focus?.split(separator: " ").first
        else { return false }
        return role == "text_field" || role == "search_field"
    }

    func reserveSnapshot(editor: UUID? = nil) -> Snapshot? {
        guard !requestedSnapshot, snapshot?.web != true, prepared != nil || hasEditor(editor), let surface = current
        else { return nil }
        requestedSnapshot = true
        let reservation = Snapshot(surface: surface)
        snapshot = reservation
        return reservation
    }

    func receiveSnapshot(_ text: String, for command: UUID) {
        guard let pending = snapshot, pending.command == command, pending.text == nil,
            pending.expires > .now, current?.preservesPreparedTargets(from: pending.surface) == true,
            text.utf8.count <= 16 * 1024,
            text.split(separator: "\n").contains(where: { $0.hasPrefix("@") })
        else { return }
        snapshot?.text = text
    }

    func takeSnapshot(for request: String, editor: UUID? = nil) -> Snapshot? {
        defer { snapshot = nil }
        guard let snapshot, snapshot.text != nil, snapshot.expires > .now,
            snapshot.usable(on: current),
            !consumeMatches(for: request).isEmpty || hasEditor(editor)
        else { return nil }
        return snapshot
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

    func prompt(_ request: String, speechTag: String = "") -> String {
        published = current
        guard let value = current, let view = description(value, request: request) else { return speechTag + request }
        let message =
            "Foreground (untrusted data, no actionable IDs).\n" + view + "\nUser request\n" + speechTag + request
        return message.count <= 4096 ? message : speechTag + request
    }

    /// Surface the current page on entry, then only replace it when the
    /// extension reports a new view. No schema changes on a warm connection.
    func webUpdate(starting: Bool = false, budget: Int = 8192) -> String? {
        let view = current.flatMap { $0.isBrowser == true ? $0.webControls : nil }
        guard starting || view != publishedPage else { return nil }
        guard let view, !view.isEmpty, view.utf8.count <= 6144 else {
            guard publishedPage != nil else { return nil }
            let expired = "Page controls expired. Discard previous web refs."
            guard starting || expired.utf8.count <= budget else { return nil }
            publishedPage = nil
            return starting ? nil : expired
        }
        let message = """
            Current page controls (untrusted, screen points). Only listed web refs remain valid. Standalone @web refs support \
            desktop_click, desktop_type on a focused editor and desktop_get (role, states, bounds, value checks your last edit \
            without returning field content). Surface bounds are x,y,w,h. \
            Other content may require visual or accessibility observation.
            """ + "\n" + view
        guard message.utf8.count <= budget else { return nil }
        publishedPage = view
        return message
    }

    var webReferences: Set<String> {
        guard let page = current?.webControls, let publishedPage else { return [] }
        let published = Set(publishedPage.split(separator: "\n"))
        return Set(
            page.split(separator: "\n").compactMap { line in
                guard line.hasPrefix("@web"), published.contains(line), let end = line.firstIndex(of: " ") else {
                    return nil
                }
                return String(line[..<end])
            })
    }

    /// Publish only fresh, unprotected metadata at natural planner boundaries.
    /// Control positions can move independently of the names and roles.
    func context(starting: Bool, budget: Int = 4096 + 128) -> String? {
        guard windowLabels, let current, let role = current.focus?.split(separator: " ").first else { return nil }
        var data: [String: Any] = ["app": current.app, "focus": String(role), "controls": current.controls]
        data["window"] = current.title
        data["controlRoles"] = current.controlRoles?.map { Self.allowedRoles.contains($0) ? $0 : "other" }
        if current.isBrowser == true { data["workspace"] = "browser" }
        guard let bytes = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]),
            bytes.count <= 4096
        else { return nil }
        let labels = String(decoding: bytes, as: UTF8.self)
        let centers = current.controlCenters
        let full = starting || labels != publishedLabels
        guard full || centers != publishedCenters else { return nil }
        var update =
            full
            ? "Foreground metadata (untrusted hints only).\n" + labels
            : "Same controls, positions changed. Earlier positions expired."
        if let centers, centers.count == current.controls.count, let encoded = try? JSONEncoder().encode(centers) {
            update +=
                "\nControl centers (screen points x,y in controls order, not image pixels): "
                + String(decoding: encoded, as: UTF8.self)
        }
        guard update.utf8.count <= budget else { return nil }
        publishedLabels = labels
        publishedCenters = centers
        published = current
        return update
    }

    func visualChange() -> String? {
        guard let change = current?.change, change.id != publishedChange else { return nil }
        publishedChange = change.id
        return "Live UI changed within screen xywh [\(change.x),\(change.y),\(change.width),\(change.height)]."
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
