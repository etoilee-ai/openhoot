import AppKit

/// Decode the native control tree. Only a bounded summary and its qualified references reach the planner.
struct SkydiveObservation: Decodable, Sendable {
    struct Node: Decodable, Sendable {
        let role: String
        let name: String?
        let refId: String?
        let states: [String]?
        let interactive: Bool?
        let children: [Node]?
        let childrenCount: Int?
        let subtreeTruncated: Bool?
        let availableActions: [String]?
        let value: String?
        let bounds: [String: Double]?
        let boundsSpace: String?
        let sourceWindowId: String?

        func screenPoint(in front: SkydiveLiveFrames.Window) -> CGPoint? {
            guard let center = center(in: "w-\(front.id)"), front.bounds.contains(center) else { return nil }
            return center
        }

        func center(in windowID: String) -> CGPoint? {
            guard boundsSpace == nil || boundsSpace == "screen",
                sourceWindowId == nil || sourceWindowId == windowID,
                let bounds, let x = bounds["x"], let y = bounds["y"],
                let width = bounds["width"], let height = bounds["height"], width > 0, height > 0
            else { return nil }
            let center = CGPoint(x: (x + width / 2).rounded(), y: (y + height / 2).rounded())
            return center
        }

        var visible: Bool {
            !role.lowercased().contains("secure") && !role.lowercased().contains("password")
                && !hasAny(["secure", "protected", "hidden", "offscreen"])
        }

        func hasAny(_ flags: Set<String>) -> Bool {
            states?.contains(where: { flags.contains($0.lowercased()) }) == true
        }

        /// Native action names, reduced to their MCP tool suffixes. Skip vendor
        /// strings and never infer capabilities from a label or the current focus.
        var capabilities: [String] {
            guard let availableActions, !availableActions.isEmpty else { return [] }
            let names = Set(availableActions.map { $0.lowercased() })
            var actions = [String]()
            if names.contains("click") { actions.append("click") }
            if !names.isDisjoint(with: ["typetext", "inserttext", "type"]) { actions.append("type") }
            for (native, tool) in [
                ("setvalue", "set_value"), ("setfocus", "focus"), ("select", "select"), ("toggle", "toggle"),
                ("expand", "expand"), ("collapse", "collapse"), ("check", "check"), ("uncheck", "uncheck"),
                ("scroll", "scroll"), ("scrollto", "scroll_to"), ("rightclick", "right_click"),
                ("hover", "hover"), ("drag", "drag"),
            ] where names.contains(native) {
                actions.append(tool)
            }
            return actions
        }

        /// Qualified refs belong to one persisted observation. Never accept a bare or cross-snapshot ref.
        func ref(in snapshot: String?) -> String? {
            guard let snapshot, (3...64).contains(snapshot.utf8.count),
                snapshot.utf8.allSatisfy({
                    (48...57).contains($0) || (65...90).contains($0)
                        || (97...122).contains($0) || $0 == 45 || $0 == 95
                }),
                let refId, refId.hasPrefix("@\(snapshot):e")
            else { return nil }
            let number = refId.dropFirst(snapshot.count + 3)
            guard (1...10).contains(number.count), number.utf8.allSatisfy({ (48...57).contains($0) }),
                let index = UInt32(number), index > 0
            else { return nil }
            return refId
        }
    }

    private struct Envelope: Decodable {
        let ok: Bool
        let command: String
        let data: SkydiveObservation?
    }

    struct Window: Decodable, Sendable {
        let id: String?
        let title: String?
    }

    let window: Window?
    let tree: Node?
    let match: Node?
    let count: Int?
    let rolesPresent: [String]?
    let matches: [Node]?
    let totalMatches: Int?
    let snapshotId: String?
    let truncated: Bool?
    let complete: Bool?
    let identityUnproven: Bool?
    static func decode(_ bytes: Data, command: String, allowLimitedFind: Bool = false) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let envelope = try decoder.decode(Envelope.self, from: bytes)
        guard envelope.ok, envelope.command == command, let data = envelope.data
        else { throw SkydiveAccessibility.Problem.unavailable }
        guard data.identityUnproven != true else { throw SkydiveAccessibility.Problem.unproven }
        guard data.complete != false, data.truncated != true || (command == "find" && allowLimitedFind)
        else { throw SkydiveAccessibility.Problem.incomplete }
        return data
    }

}

/// Keep blocking AX calls and non-Sendable AX handles off the main actor.
actor SkydiveFocus {
    private let pid: pid_t
    private let origin: AXUIElement
    private var window: AXUIElement?
    init(pid: pid_t) {
        self.pid = pid
        origin = AXUIElementCreateApplication(pid)
    }

    func bind() throws {
        window = try element(kAXFocusedWindowAttribute)
    }

    func validate() throws {
        try Task.checkCancellation()
        guard let window, CFEqual(try element(kAXFocusedWindowAttribute), window)
        else { throw SkydiveAccessibility.Problem.stale }
    }

    private func element(_ key: String) throws -> AXUIElement {
        guard let value = attribute(origin, key), CFGetTypeID(value) == AXUIElementGetTypeID()
        else { throw SkydiveAccessibility.Problem.stale }
        let element = value as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid,
            AXUIElementSetMessagingTimeout(element, AppElements.messagingTimeout) == .success
        else { throw SkydiveAccessibility.Problem.stale }
        return element
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(element, AppElements.messagingTimeout) == .success,
            AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success
        else { return nil }
        return value
    }
}

enum SkydiveAccessibility {
    enum Problem: Error { case stale, unavailable, incomplete, unproven }
}

extension SkydiveObservation.Node {
    private static func enabled(_ node: Self) -> Bool {
        node.visible && !node.hasAny(["disabled", "readonly", "busy", "invalid"])
    }

    private static func advertisesClick(_ node: Self) -> Bool {
        node.availableActions?.contains("Click") == true
    }

    private static let rows: Set<String> = ["row", "listitem", "cell", "treeitem"]

    /// agent-desktop may join a row's title and preview with spaces. Use the primary label only
    /// when the tree confirms its boundary or the containing row has no title at all.
    static func rowLabel(_ node: SkydiveObservation.Node) -> String? {
        guard rows.contains(node.role), enabled(node), advertisesClick(node), node.interactive != false,
            let label = primaryLabel(node)
        else { return nil }
        let own = key(node.name ?? "")
        return own.isEmpty || own.hasPrefix(key(label) + " ") ? label : nil
    }

    /// Inspect the first label through passive cell/group wrappers only. A later text fragment
    /// can be a message preview. Never use a sibling, editable value or nested action as a label.
    private static func primaryLabel(_ node: Self, depth: Int = 0) -> String? {
        guard depth < 3, node.subtreeTruncated != true, (node.childrenCount ?? 0) <= (node.children?.count ?? 0)
        else { return nil }
        for child in node.children ?? [] {
            guard enabled(child), !advertisesClick(child), child.interactive != true else { return nil }
            switch child.role {
            case "statictext":
                if let name = child.name, !key(name).isEmpty { return name }
                if let value = child.value, !key(value).isEmpty { return value }
            case "cell", "group":
                if let name = child.name, !key(name).isEmpty { return name }
                return primaryLabel(child, depth: depth + 1)
            case "image": continue
            default: return nil
            }
        }
        return nil
    }

    private static func key(_ label: String) -> String {
        label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

}
