import Darwin
import Foundation
import OpenHootContracts

/// Coordinates are global Quartz points, measured from the top left of the main display.
package struct SkydivePointerEvent: Sendable {
    package enum Kind: Sendable { case move, click, typing, scroll, key, mouse, working, success, failure, hidden }
    package enum Button: String, Sendable, Equatable { case left, right, middle }
    package enum Mouse: Sendable, Equatable {
        case down(Button)
        case up(Button)
        case click(Button, Int)
        case dragging(Button)
        case drag(Button)
        /// Screen direction, positive towards the right and bottom. Zero on both axes means direction unknown.
        case wheel(dx: Int, dy: Int)
    }

    package let mouse: Mouse?
    package let kind: Kind
    package let point: CGPoint?
    package let clickCount: Int
    package let keys: [String]
    /// A held event with no keys ends the previous chord. A plain key event without caps is private.
    package let held: Bool

    package init(
        _ kind: Kind, at point: CGPoint? = nil, clickCount: Int = 1, keys: [String] = [], held: Bool = false,
        mouse: Mouse? = nil
    ) {
        self.mouse = mouse
        self.kind = kind
        self.point = point
        self.clickCount = kind == .click ? min(3, max(1, clickCount)) : 1
        let caps = kind == .key ? Self.keycaps(keys, held: held) : []
        self.keys = caps
        self.held = kind == .key && held && (keys.isEmpty || !caps.isEmpty)
    }

    package var endsHold: Bool {
        if case .up = mouse { return true }
        return held && keys.isEmpty
    }

    /// Sanitize a requested input. Only publish it when its matching delivery arrives.
    static func feedback(for name: String, fields: [String: Any]) -> Self? {
        let input: Mouse
        switch name {
        case "desktop_press", "desktop_key_down", "desktop_key_up":
            guard let key = fields[name == "desktop_press" ? "combo" : "key"] as? String else { return nil }
            return .init(.key, keys: [key])
        case "desktop_click": input = .click(.left, 1)
        case "desktop_double_click": input = .click(.left, 2)
        case "desktop_triple_click": input = .click(.left, 3)
        case "desktop_right_click": input = .click(.right, 1)
        case "desktop_mouse_click", "desktop_mouse_down", "desktop_mouse_up":
            guard let raw = (fields["button"] ?? "left") as? String, let button = Button(rawValue: raw) else {
                return nil
            }
            if name == "desktop_mouse_down" {
                input = .down(button)
            } else if name == "desktop_mouse_up" {
                input = .up(button)
            } else {
                guard let count = SkydiveNativePointer.integer(fields["count"] ?? 1), (1...100).contains(count)
                else { return nil }
                input = .click(button, count)
            }
        case "desktop_drag": input = .drag(.left)
        case "desktop_mouse_wheel":
            guard let dx = SkydiveNativePointer.lines(fields["dx"] ?? 0),
                let dy = SkydiveNativePointer.lines(fields["dy"] ?? (fields["dx"] == nil ? -3 : 0)),
                dx != 0 || dy != 0
            else { return nil }
            input = .wheel(dx: Int(dx), dy: -Int(dy))
        case "desktop_scroll":
            guard let amount = SkydiveNativePointer.integer(fields["amount"] ?? 3), amount > 0 else { return nil }
            switch (fields["direction"] ?? "down") as? String {
            case "up": input = .wheel(dx: 0, dy: -amount)
            case "down": input = .wheel(dx: 0, dy: amount)
            case "left": input = .wheel(dx: -amount, dy: 0)
            case "right": input = .wheel(dx: amount, dy: 0)
            default: return nil
            }
        case "desktop_scroll_to": input = .wheel(dx: 0, dy: 0)
        default: return nil
        }
        return .init(.mouse, mouse: input)
    }

    private static let symbols = [
        "up": "↑", "down": "↓", "left": "←", "right": "→",
        "cmd": "⌘", "shift": "⇧", "ctrl": "⌃", "option": "⌥", "fn": "Fn", "capslock": "⇪",
        "escape": "Esc", "return": "↩", "enter": "⌤", "tab": "⇥", "space": "␣",
        "delete": "⌫", "forward_delete": "⌦", "home": "↖", "end": "↘", "page_up": "⇞", "page_down": "⇟",
    ]

    // Only discrete key names enter the strip. Never render an arbitrary argument as a fallback.
    private static func keycaps(_ keys: [String], held: Bool) -> [String] {
        guard (1...5).contains(keys.count), keys.allSatisfy({ $0.utf8.count <= 64 }) else { return [] }
        let names = keys.map { cap in symbols.first { $0.value == cap }?.key ?? cap.lowercased() }
        if held {
            guard names.count <= 2, names.allSatisfy(SkydiveKeyHold.directions.contains) else { return [] }
            return names.compactMap { symbols[$0] }
        }
        let spec = names.joined(separator: "+")
        if spec == "+" { return ["+"] }
        let parts = spec.components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count <= 5, !parts.contains("") else { return [] }
        if let chord = try? KeyChord(spec) {
            return chord.name.components(separatedBy: "+").map { symbols[$0] ?? $0.uppercased() }
        }
        // The desktop provider also accepts standalone and side-specific modifiers.
        var caps = [String]()
        for (index, part) in parts.enumerated() {
            if let modifier = KeyChord.modifierNames[part], let symbol = symbols[modifier] {
                caps.append(symbol)
            } else if part.hasPrefix("l") || part.hasPrefix("r"),
                let modifier = KeyChord.modifierNames[String(part.dropFirst())], let symbol = symbols[modifier]
            {
                caps.append(part.prefix(1).uppercased() + symbol)
            } else if part == "fn" {
                caps.append("Fn")
            } else if index == parts.count - 1, let key = try? KeyChord(part) {
                caps.append(symbols[key.key] ?? key.key.uppercased())
            } else if index == parts.count - 1, part == "capslock" || part == "caps_lock" {
                caps.append("⇪")
            } else if index == parts.count - 1, part.wholeMatch(of: #/f(?:1[3-9]|2[0-4])/#) != nil {
                caps.append(part.uppercased())
            } else {
                return []
            }
        }
        return caps
    }
}

/// Presentation only. The action still uses its original ref or coordinates and never waits for the overlay.
@MainActor
final class SkydivePointerTargets {
    var onPointer: (@MainActor (SkydivePointerEvent) -> Void)?
    private(set) var nativePointerVisible = false
    private(set) var session: String?
    private var windows = [String: CGRect]()
    private var points = [String: CGPoint]()
    private(set) var observation: Task<Void, Never>?
    private var inFlight = false
    private var pending: (kind: SkydivePointerEvent.Kind, ref: String)?
    private var pendingFeedback: (tool: String, event: SkydivePointerEvent, point: CGPoint?)?
    private var destination: CGPoint?

    private func clearObservation() {
        observation?.cancel()
        observation = nil
        points.removeAll()
        pending = nil
    }

    func reset(restoring targets: [String: CGPoint] = [:]) {
        clearObservation()
        points = targets
        windows.removeAll()
        inFlight = false
        pendingFeedback = nil
        destination = nil
    }

    func close() {
        reset()
        session = nil
        nativePointerVisible = false
    }

    /// Called when the serialized MCP request starts, after queueing and before writing to stdin.
    func begin(_ name: String?, arguments: Data, headed: Bool = true) {
        pendingFeedback = nil
        guard let name, let onPointer else { return }
        let kind: SkydivePointerEvent.Kind
        switch name {
        case "desktop_press", "desktop_key_down", "desktop_key_up":
            kind = .key
        case "desktop_click", "desktop_double_click", "desktop_triple_click", "desktop_right_click",
            "desktop_mouse_down", "desktop_mouse_click", "desktop_select", "desktop_check", "desktop_uncheck",
            "desktop_toggle", "desktop_expand", "desktop_collapse", "desktop_scroll", "desktop_scroll_to",
            "desktop_mouse_wheel", "desktop_hover", "desktop_mouse_move", "desktop_mouse_up", "desktop_focus",
            "desktop_drag":
            // Approach immediately. A click ripple or wheel flash needs a receipt.
            kind = .move
        case "desktop_type", "desktop_set_value", "desktop_clear": kind = .typing
        default:
            guard !nativePointerVisible else { return }
            switch name {
            case "desktop_snapshot", "desktop_find": clearObservation()
            case "desktop_list_windows", "desktop_resize_window", "desktop_move_window", "desktop_minimize",
                "desktop_maximize", "desktop_restore", "desktop_close_app":
                reset()
            default: break
            }
            inFlight = true
            onPointer(.init(.working))
            return
        }
        let fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any]
        // A semantic AX activation can still indicate its target, but never
        // implies a physical left-button press.
        if headed, let fields, let event = SkydivePointerEvent.feedback(for: name, fields: fields) {
            pendingFeedback = (name, event, nil)
        }
        // A native cursor replaces the virtual pointer, never the input strip.
        guard !nativePointerVisible, kind != .key else { return }
        inFlight = true
        let args = fields ?? [:]
        let ref = args[name == "desktop_drag" ? "from" : "ref_id"] as? String
        let point: CGPoint?
        if let ref {
            point = points[ref]
            if point == nil, observation != nil { pending = (kind, ref) }
        } else if let id = args["window_id"] as? String, let xy = PointerGeometry.xy(args["window_xy"]) {
            point = PointerGeometry.absolute(xy, in: windows[id])
        } else if name == "desktop_mouse_wheel" {
            point = PointerGeometry.point(args)
        } else {
            point = PointerGeometry.xy(args[name == "desktop_drag" ? "from_xy" : "xy"])
        }
        if name == "desktop_drag" {
            destination = (args["to"] as? String).flatMap { points[$0] } ?? PointerGeometry.xy(args["to_xy"])
        }
        pendingFeedback?.point = point
        onPointer(.init(kind, at: point))
    }

    func finish(_ name: String?, result: Data?, home: URL?) {
        let feedback = pendingFeedback
        pendingFeedback = nil
        defer {
            pending = nil
            inFlight = false
            destination = nil
        }
        guard let name, let result else { return }
        if let feedback {
            guard feedback.tool == name, !Task.isCancelled || feedback.event.endsHold,
                let receipt = try? JSONSerialization.jsonObject(with: result) as? [String: Any],
                let ok = receipt["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
                let command = receipt["command"] as? String,
                name == "desktop_" + command.replacingOccurrences(of: "-", with: "_"),
                let data = receipt["data"] as? [String: Any],
                let disposition = data["disposition"] as? [String: Any],
                let delivery = disposition["delivery"] as? String,
                delivery == "delivered_verified" || delivery == "delivered_unverified"
            else { return }
            switch (feedback.point, feedback.event.mouse) {
            case (let point?, .click(_, let count)):
                onPointer?(.init(.click, at: point, clickCount: count, mouse: feedback.event.mouse))
            case (let point?, .wheel):
                onPointer?(.init(.scroll, at: point, mouse: feedback.event.mouse))
            default:
                onPointer?(feedback.event)
            }
        }
        switch name {
        case "desktop_session_start", "desktop_cursor_overlay_enable", "desktop_session_end",
            "desktop_cursor_overlay_disable":
            guard let data = PointerGeometry.data(result) as? [String: Any] else { return }
            let id = data["session_id"] as? String
            if name == "desktop_session_end", session != id { return }
            reset()
            session = name == "desktop_session_end" ? nil : id
            let overlay = data["cursor_overlay"] as? [String: Any]
            nativePointerVisible = data["rendered"] as? Bool == true && overlay?["enabled"] as? Bool == true
            if nativePointerVisible { onPointer?(.init(.hidden)) }
        case "desktop_list_windows" where inFlight:
            for entry in PointerGeometry.data(result) as? [[String: Any]] ?? [] {
                guard let id = entry["id"] as? String, entry["visible"] as? Bool != false,
                    entry["minimized"] as? Bool != true
                else { continue }
                windows[id] = PointerGeometry.rect(entry["bounds"])
            }
        case "desktop_get" where inFlight:
            if let data = PointerGeometry.data(result) as? [String: Any], data["live"] as? Bool == true,
                data["property"] as? String == "bounds", let ref = data["ref"] as? String,
                let bounds = PointerGeometry.rect(data["value"])
            {
                points[ref] = CGPoint(x: bounds.midX, y: bounds.midY)
            }
        case "desktop_snapshot", "desktop_find":
            guard inFlight else { return }
            // Do not await disk access or tree traversal on the call path, even for a large snapshot.
            observation = Task.detached(priority: .userInitiated) { [weak self, windows, session] in
                let geometry = PointerGeometry.points(
                    result, windows: windows, home: name == "desktop_find" ? home : nil, session: session)
                await self?.update(geometry)
            }
        case "desktop_drag" where inFlight:
            if let destination { onPointer?(.init(.move, at: destination)) }
        default: break
        }
    }

    private func update(_ geometry: [String: CGPoint]) {
        guard !Task.isCancelled else { return }
        points.merge(geometry) { current, _ in current }
        observation = nil
        // The action may have started while the lookup was running. Never replay a finished action.
        if let pending, let point = points[pending.ref] {
            pendingFeedback?.point = point
            onPointer?(.init(pending.kind, at: point))
        }
    }
}

extension SkydiveLiveObserver {
    package func observedClick(arguments: Data) -> SkydiveAffordance? {
        guard learningEnabled,
            let fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any],
            (fields["count"] as? Int ?? 1) == 1, fields["window_xy"] == nil,
            let point = PointerGeometry.xy(fields["xy"])
        else { return nil }
        return observedClick(at: point)
    }
}

enum PointerGeometry {
    typealias Object = [String: Any]

    static func data(_ result: Data) -> Any? {
        (try? JSONSerialization.jsonObject(with: result) as? Object)?["data"]
    }

    static func xy(_ value: Any?) -> CGPoint? {
        guard let raw = value as? String else { return nil }
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
            let y = Double(parts[1].trimmingCharacters(in: .whitespaces)), x.isFinite, y.isFinite
        else { return nil }
        return CGPoint(x: x, y: y)
    }

    static func point(_ object: Object) -> CGPoint? {
        guard let x = object["x"] as? NSNumber, let y = object["y"] as? NSNumber,
            CFGetTypeID(x) != CFBooleanGetTypeID(), CFGetTypeID(y) != CFBooleanGetTypeID(),
            x.doubleValue.isFinite, y.doubleValue.isFinite
        else { return nil }
        return CGPoint(x: x.doubleValue, y: y.doubleValue)
    }

    static func rect(_ value: Any?) -> CGRect? {
        guard let object = value as? Object, let origin = point(object),
            let w = object["width"] as? Double, let h = object["height"] as? Double,
            w > 0, h > 0, (origin.x + w).isFinite, (origin.y + h).isFinite
        else { return nil }
        return CGRect(origin: origin, size: CGSize(width: w, height: h))
    }

    static func absolute(_ local: CGPoint, in frame: CGRect?) -> CGPoint? {
        guard let frame, local.x >= 0, local.y >= 0, local.x < frame.width, local.y < frame.height else { return nil }
        return CGPoint(x: frame.minX + local.x, y: frame.minY + local.y)
    }

    private static func visible(_ node: Object) -> Bool {
        let role = (node["role"] as? String)?.lowercased() ?? ""
        let states = node["states"] as? [String] ?? []
        return !role.contains("secure") && !role.contains("password")
            && !states.contains { ["secure", "protected", "hidden", "offscreen"].contains($0.lowercased()) }
    }

    private static func center(_ node: Object, windows: [String: CGRect]) -> CGPoint? {
        guard let rect = rect(node["bounds"]) else { return nil }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        switch node["bounds_space"] as? String {
        case nil, "screen": return center
        case "window":
            guard let id = node["source_window_id"] as? String else { return nil }
            return absolute(center, in: windows[id])
        default: return nil
        }
    }

    static func points(_ result: Data, windows: [String: CGRect], home: URL?, session: String?) -> [String: CGPoint] {
        guard !Task.isCancelled, let data = data(result) as? Object,
            data["identity_unproven"] as? Bool != true,
            let id = data["snapshot_id"] as? String, validID(id)
        else { return [:] }
        var points = [String: CGPoint]()
        var missing = [String: String]()
        var nodes = data["matches"] as? [Object] ?? []
        if let root = (data["tree"] ?? data["match"]) as? Object { nodes.append(root) }
        let prefix = "@\(id):e"
        while let node = nodes.popLast(), !Task.isCancelled {
            guard visible(node) else { continue }
            if let children = node["children"] as? [Object] { nodes.append(contentsOf: children) }
            guard let ref = node["ref_id"] as? String, ref.hasPrefix(prefix),
                let index = UInt32(ref.dropFirst(prefix.count)), index > 0,
                ref == "\(prefix)\(index)"
            else { continue }
            if let point = center(node, windows: windows) {
                points[ref] = point
            } else if node["bounds"] == nil {
                missing["@e\(index)"] = ref
            }
        }
        if !missing.isEmpty, let home, !Task.isCancelled,
            let entries = refMap(home: home, snapshot: id, session: session)
        {
            for (key, ref) in missing {
                guard let entry = entries[key], visible(entry) else { continue }
                points[ref] = center(entry, windows: windows)
            }
        }
        return points
    }

    private static func validID(_ id: String) -> Bool {
        (3...64).contains(id.utf8.count)
            && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
    }

    /// A search hit can be interactive without supporting semantic press.
    /// The private snapshot records which actions the native backend identified.
    struct Snapshot: Sendable {
        let home: URL
        let session: String?

        func clickableButtons(_ id: String?, in window: SkydiveLiveFrames.Window?) -> Set<String> {
            guard let window, let id, validID(id),
                let entries = refMap(home: home, snapshot: id, session: session)
            else { return [] }
            var result = Set<String>()
            for (key, node) in entries {
                guard key.hasPrefix("@e"), let index = UInt32(key.dropFirst(2)), index > 0,
                    key == "@e\(index)", node["role"] as? String == "button",
                    node["pid"] as? pid_t == window.pid, node["source_window_id"] as? String == "w-\(window.id)",
                    visible(node), (node["states"] as? [String])?.contains("disabled") != true,
                    (node["available_actions"] as? [String])?.contains("Click") == true
                else { continue }
                result.insert("@\(id):e\(index)")
            }
            return result
        }
    }

    /// v1.4.1 omits bounds on ref-addressable find matches. Use only that reply's private MCP snapshot.
    /// Reject links and large files. A missing or changed cache simply leaves the indicator unpositioned.
    private static func refMap(home: URL, snapshot: String, session: String?) -> [String: Object]? {
        var path = "snapshots/\(snapshot)/refmap.json"
        if let session {
            guard validID(session) else { return nil }
            path = "sessions/\(session)/" + path
        }
        let root = open(home.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { return nil }
        defer { close(root) }
        let fd = openat(root, path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
            (1...2_097_152).contains(info.st_size),
            let bytes = try? file.read(upToCount: Int(info.st_size) + 1), bytes.count == info.st_size,
            let map = try? JSONSerialization.jsonObject(with: bytes) as? Object
        else { return nil }
        return map["inner"] as? [String: Object]
    }
}
