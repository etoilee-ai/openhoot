import AppKit
import Carbon.HIToolbox
import OpenHootContracts

/// DOM data is advisory. Only the intersection of the browser's visible viewport
/// and the locally observed accessibility document can produce input targets.
struct SkydiveWebPage: Equatable {
    struct Scope: Equatable {
        let pid: pid_t
        let navigation: Int
        let viewport: CGRect
    }

    struct Report: Decodable {
        struct Box: Decodable {
            let x, y, w, h: Int
            var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
        }

        struct Item: Decodable, Equatable {
            let id, x, y, w, h: Int
            let role, label: String
            let focused, disabled: Bool
            let checked: Bool?
        }

        let tab: Int
        let document, url, revision: String
        let width, height: Int
        let zoom: Double
        let window: Box
        let items: [Item]

        func matches(_ scope: Scope, _ front: SkydiveLiveFrames.Window) -> Bool {
            let area = scope.viewport
            let outer = window.rect
            return front.pid == scope.pid && front.bounds.contains(area) && area.minY > front.bounds.minY
                && abs(front.bounds.minX - outer.minX) <= 1 && abs(front.bounds.minY - outer.minY) <= 1
                && abs(front.bounds.width - outer.width) <= 1 && abs(front.bounds.height - outer.height) <= 1
                && SkydiveLocation.Site(url)?.navigation == scope.navigation
                && abs(Double(width) * zoom - area.width) <= max(2, zoom)
                && abs(Double(height) * zoom - area.height) <= max(2, zoom)
        }
    }

    struct Target: Equatable {
        let item: Report.Item
        let center: CGPoint
        let bounds: CGRect
        var editor: Bool { item.focused && ["textfield", "searchfield", "spinbutton"].contains(item.role) }

        func property(_ name: String) -> String? {
            switch name {
            case "role": return item.role
            case "states":
                var states = [item.focused ? "focused" : "unfocused", item.disabled ? "disabled" : "enabled"]
                if let checked = item.checked { states.append(checked ? "checked" : "unchecked") }
                return states.joined(separator: " ")
            case "bounds":
                let parts = [bounds.minX, bounds.minY, bounds.width, bounds.height].map { String(Int($0)) }
                return "Screen x,y,w,h " + parts.joined(separator: ",")
            default: return nil
            }
        }
    }
    let revision: String
    let tab: Int
    let document: String
    let window: SkydiveLiveFrames.Window
    let controls: String
    let targets: [String: Target]

    /// A change elsewhere may reorder the list while a hit test is in flight.
    /// Preserve only the selected target in the same document and projection.
    func preserves(_ target: Target, from source: Self?) -> Bool {
        guard let source else { return false }
        return revision == source.revision && document == source.document && tab == source.tab
            && window == source.window
            && targets["@web\(revision):e\(target.item.id)"] == target
    }

    init?(_ report: Report, scope: Scope, front: SkydiveLiveFrames.Window) {
        let area = scope.viewport
        guard report.revision.wholeMatch(of: #/[a-f0-9]{16}/#) != nil,
            report.tab >= 0, (1...128).contains(report.document.utf8.count),
            report.items.count <= 64, (1...65_536).contains(report.width),
            (1...65_536).contains(report.height), (0.25...5).contains(report.zoom),
            report.matches(scope, front)
        else { return nil }

        let sx = area.width / CGFloat(report.width)
        let sy = area.height / CGFloat(report.height)
        var rows = [String]()
        var targets = [String: Target]()
        var remaining = 6144
        let actions: Set<String> = [
            "button", "link", "checkbox", "radio", "slider", "textfield", "searchfield", "combobox", "tab", "menuitem",
            "option", "switch", "spinbutton",
        ]
        var seen = Set<Int>()
        for item in report.items {
            guard (1...Int(Int32.max)).contains(item.id), seen.insert(item.id).inserted,
                item.w > 2, item.h > 2, item.x >= 0, item.y >= 0,
                item.x <= report.width - item.w, item.y <= report.height - item.h,
                actions.contains(item.role) || ["dialog", "canvas", "image", "video"].contains(item.role),
                item.label.utf8.count <= 512
            else { return nil }
            let rect = CGRect(
                x: area.minX + CGFloat(item.x) * sx, y: area.minY + CGFloat(item.y) * sy,
                width: CGFloat(item.w) * sx, height: CGFloat(item.h) * sy)
            let center = CGPoint(x: rect.midX.rounded(.down), y: rect.midY.rounded(.down))
            let actionable = actions.contains(item.role) && !item.disabled && rect.contains(center)
            let ref = "@web\(report.revision):e\(item.id)"
            let label = item.label.components(separatedBy: .controlCharacters).joined(separator: " ")
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            var row = (actionable ? ref + " " : "") + item.role + " " + label
            if item.focused { row += " [focused]" }
            if item.disabled { row += " [disabled]" }
            if let checked = item.checked { row += checked ? " [checked]" : " [unchecked]" }
            row += " [xy \(Int(center.x)),\(Int(center.y))]"
            if !actionable {
                row += " [bounds \(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))]"
            }
            remaining -= row.utf8.count + 1
            if remaining < 0 { continue }
            rows.append(row)
            if actionable {
                targets[ref] = Target(item: item, center: center, bounds: rect)
            }
        }
        revision = report.revision
        tab = report.tab
        document = report.document
        window = front
        controls = rows.joined(separator: "\n")
        self.targets = targets
    }
}

@MainActor
final class SkydiveWebObserver {
    enum Hit: Sendable { case confirmed, stale, missed, timeout }

    private enum Unavailable: String {
        case waiting, restricted, inactive, mismatch, invalid
    }

    private let pipe = SkydiveWebPipe()
    private var peers = [UUID: pid_t]()
    private var prepared = Set<pid_t>()
    private var scope: SkydiveWebPage.Scope?
    private var watch = UUID()
    private var latest: (peer: UUID, page: SkydiveWebPage, expires: ContinuousClock.Instant)?
    private var pending: (id: UUID, target: SkydiveWebPage.Target, reply: AsyncStream<Hit>.Continuation)?
    private var unavailable = Unavailable.waiting
    private var nextReport: (id: UUID, reply: AsyncStream<Void>.Continuation)?
    var changed: (() -> Void)?
    var hasPeers: Bool { !peers.isEmpty }

    var current: SkydiveWebPage? {
        guard let latest, latest.expires > .now else { return nil }
        return latest.page
    }

    /// The history receives only a closed status code and the number of actionable targets.
    var status: String {
        guard scope != nil else { return "connected" }
        if let current { return "ready:\(current.targets.count)" }
        return latest == nil ? unavailable.rawValue : "expired"
    }

    func connected(_ pid: pid_t?) -> Bool {
        guard let pid else { return false }
        return peers.values.contains(pid)
    }

    /// Chrome can expose just a window until an accessibility client requests
    /// the document tree. Let it populate while the ordinary observer runs.
    func prepareIfNeeded(_ pid: pid_t?) {
        guard let pid, connected(pid), AXIsProcessTrusted(), prepared.insert(pid).inserted else { return }
        Task.detached(priority: .userInitiated) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, AppElements.messagingTimeout)
            AppElements.requestEnhancedInterface(app)
        }
    }

    func start() {
        pipe.start { [weak self] peer, data in self?.receive(peer, data) }
    }

    private func send(_ object: [String: Any], to peer: UUID) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        pipe.send(data, to: peer)
    }

    private func clear(_ reason: Unavailable = .waiting) {
        nextReport?.reply.finish()
        nextReport = nil
        pending?.reply.finish()
        pending = nil
        latest = nil
        unavailable = reason
    }

    func follow(_ next: SkydiveWebPage.Scope?) {
        guard scope != next else { return }
        let previous = scope
        scope = next
        watch = UUID()
        clear()
        for (id, pid) in peers {
            if pid == next?.pid {
                send(["type": "watch", "watch": watch.uuidString], to: id)
            } else if pid == previous?.pid {
                send(["type": "watch", "watch": NSNull()], to: id)
            }
        }
    }

    private struct Header: Decodable {
        let type: String
        let watch: UUID
        let request: UUID?
        let revision: String?
        let ok: Bool?
        let reason: String?
    }

    private func receive(_ peer: UUID, _ data: Data?) {
        guard let data else {
            guard let pid = peers.removeValue(forKey: peer) else { return }
            if !connected(pid) { prepared.remove(pid) }
            if latest?.peer == peer || (scope?.pid == pid && !connected(pid)) { clear() }
            changed?()
            return
        }
        guard let pid = peers[peer] else {
            guard let pid = pid_t(String(decoding: data, as: UTF8.self)), pid > 0 else { return }
            peers[peer] = pid
            if scope?.pid == pid { send(["type": "watch", "watch": watch.uuidString], to: peer) }
            changed?()
            return
        }
        guard let scope, scope.pid == pid, data.count <= 96 * 1024,
            let header = try? JSONDecoder().decode(Header.self, from: data), header.watch == watch
        else { return }
        if header.type == "located" {
            guard let pending, pending.id == header.request, latest?.peer == peer,
                header.revision == current?.revision
            else { return }
            pending.reply.yield(header.ok == true ? .confirmed : .missed)
            pending.reply.finish()
            self.pending = nil
            return
        }
        func reject(_ reason: Unavailable) {
            // Chrome profiles can share one application PID.
            guard current == nil || latest?.peer == peer else { return }
            let previous = status
            clear(reason)
            if status != previous { changed?() }
        }
        if header.type == "clear" {
            return reject(header.reason.flatMap(Unavailable.init(rawValue:)) ?? .waiting)
        }
        guard header.type == "page", let report = try? JSONDecoder().decode(SkydiveWebPage.Report.self, from: data)
        else { return reject(.invalid) }
        guard !IsSecureEventInputEnabled(), let front = SkydiveLiveFrames.front() else { return reject(.inactive) }
        guard let page = SkydiveWebPage(report, scope: scope, front: front) else {
            return reject(report.matches(scope, front) ? .invalid : .mismatch)
        }
        let previous = current
        let update = page != previous || peer != latest?.peer
        if let pending, peer != latest?.peer || !page.preserves(pending.target, from: previous) {
            clear()
        }
        latest = (peer, page, .now + .seconds(2))
        if update { changed?() }
        nextReport?.reply.yield(())
        nextReport?.reply.finish()
        nextReport = nil
    }

    /// A page report wakes an optional comparison. It is never proof of an edit.
    func receivedReport(after page: SkydiveWebPage, target: SkydiveWebPage.Target) async -> Bool {
        guard nextReport == nil, current?.preserves(target, from: page) == true else { return false }
        if current != page { return true }
        let id = UUID()
        let (stream, reply) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        nextReport = (id, reply)
        let timeout = Task {
            try? await Task.sleep(for: .milliseconds(120))
            reply.finish()
        }
        defer {
            timeout.cancel()
            if nextReport?.id == id { nextReport = nil }
        }
        for await _ in stream { return !Task.isCancelled && current?.preserves(target, from: page) == true }
        return false
    }

    /// Revalidate only the chosen element, never request a new page or wait for an image.
    func locate(_ target: SkydiveWebPage.Target, on page: SkydiveWebPage) async -> Hit {
        guard let peer = latest?.peer, current?.preserves(target, from: page) == true, pending == nil,
            !Task.isCancelled
        else { return .stale }
        let request = UUID()
        let (stream, reply) = AsyncStream<Hit>.makeStream()
        pending = (request, target, reply)
        send(
            [
                "type": "locate", "request": request.uuidString, "watch": watch.uuidString,
                "revision": page.revision, "tab": page.tab, "document": page.document, "id": target.item.id,
            ], to: peer)
        let timeout = Task {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            reply.yield(.timeout)
            reply.finish()
        }
        defer {
            timeout.cancel()
            if pending?.id == request { pending = nil }
        }
        for await result in stream {
            guard !Task.isCancelled, current?.preserves(target, from: page) == true else { return .stale }
            return result
        }
        return .stale
    }
}
