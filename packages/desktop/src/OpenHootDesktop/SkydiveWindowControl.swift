import AppKit
import OpenHootContracts

/// Only a window observed in this command can supply a native title bar action.
/// An app name, the main window or another window with the same title is insufficient.
struct SkydiveWindowControl {
    typealias Window = SkydiveLiveFrames.Window
    let window: Window
    let context: UUID
    let observedAt: ContinuousClock.Instant

    /// A character prefix of a large window list is invalid JSON. Keep whole
    /// records and reserve space for the front window even if it was listed last.
    static func summary(_ rows: [[String: Any]], front: Window?) throws -> String {
        var ordered = rows
        if let front,
            let index = rows.firstIndex(where: {
                $0["id"] as? String == "w-\(front.id)" && $0["pid"] as? pid_t == front.pid
            }), index != 0
        {
            ordered.insert(ordered.remove(at: index), at: 0)
        }
        var result = "["
        for var row in ordered {
            if let title = row["title"] as? String, title.count > 128 {
                row["title"] = String(title.prefix(127)) + "…"
            }
            let data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
            let entry = String(decoding: data, as: UTF8.self)
            let comma = result == "[" ? "" : ","
            guard result.count + comma.count + entry.count + 1 <= 2200 else { break }
            result += comma + entry
        }
        return result + "]"
    }

    init?(listed body: Any, front: Window?, context: UUID?, now: ContinuousClock.Instant = .now) {
        guard let front, let context, let rows = body as? [[String: Any]],
            let row = rows.first(where: { $0["id"] as? String == "w-\(front.id)" }),
            row["pid"] as? pid_t == front.pid, row["visible"] as? Bool == true,
            row["minimized"] as? Bool != true, row["accessible"] as? Bool == true,
            PointerGeometry.rect(row["bounds"]) == front.bounds
        else { return nil }
        self.window = front
        self.context = context
        observedAt = now
    }

    func current(in front: Window, context: UUID?, now: ContinuousClock.Instant = .now) -> Bool {
        self.context == context && window == front && now >= observedAt
            && now < observedAt + SkydiveObservedPoints.lifetime
    }

    /// AXMain is often false for auxiliary windows even when they have key focus.
    /// Require independent agreement from the window server and AXFocusedWindow.
    static func focused(
        _ fields: [String: Any], front: Window?, focusedBounds: (pid_t) -> CGRect?, isFront: (Window) -> Bool
    ) -> SkydiveOutcome? {
        guard fields.count == 1, let front, let id = fields["window_id"] as? String,
            id == "w-\(front.id)", focusedBounds(front.pid) == front.bounds, isFront(front)
        else { return nil }
        return .verified("Window \(id) is already focused and frontmost.")
    }

    static func destination(_ fields: [String: Any], observed: Bool, front: Window?) -> Window? {
        guard observed, fields.count == 2, fields["window_control"] as? String == "close",
            let front, fields["window_id"] as? String == "w-\(front.id)"
        else { return nil }
        return front
    }

    /// AX does not expose a public window number. A second window at exactly
    /// the same coordinates would make a join by PID and frame ambiguous.
    static func unique(_ window: Window, visible: [[String: Any]]?) -> Bool {
        guard let visible else { return false }
        var found = false
        for row in visible
        where row[kCGWindowOwnerPID as String] as? pid_t == window.pid
            && row[kCGWindowLayer as String] as? Int == 0
        {
            guard let fields = row[kCGWindowBounds as String] as? [String: CGFloat],
                let bounds = CGRect(dictionaryRepresentation: fields as CFDictionary)
            else { return false }
            guard bounds == window.bounds else { continue }
            guard !found, row[kCGWindowNumber as String] as? CGWindowID == window.id else { return false }
            found = true
        }
        return found
    }

    /// A sheet, a moved window or a switch of focus does not prove closure.
    /// Include offscreen windows so minimizing or hiding one cannot certify it.
    static func disappeared(_ id: CGWindowID, inventory: [[String: Any]]?) -> Bool {
        guard let inventory, !inventory.isEmpty else { return false }
        return inventory.allSatisfy { row in
            guard let value = row[kCGWindowNumber as String] as? CGWindowID else { return false }
            return value != id
        }
    }

    @MainActor static func close(
        _ window: Window, valid: () -> Bool, pointer: (@MainActor (SkydivePointerEvent) -> Void)?
    ) async -> SkydiveOutcome {
        let refused = SkydiveOutcome.retryableObservation(
            "No input delivered. The front window or its enabled native close button could not be verified.")
        guard valid(), AXIsProcessTrusted(),
            unique(
                window, visible: CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]),
            let (button, point) = closeButton(in: window), valid(), SkydiveLiveFrames.isFront(window)
        else { return refused }
        // Never synthesize a shortcut or click a coordinate. One press on the
        // bound button cannot fall through to a window appearing underneath it.
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        if result == .actionUnsupported || result == .invalidUIElement { return refused }
        if result == .success { pointer?(.init(.click, at: point)) }
        for delay in [0, 35, 90, 150] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled else { break }
            let rows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
            if disappeared(window.id, inventory: rows) {
                return .verified("Window w-\(window.id) closed.")
            }
        }
        return .uncertain(
            "Close requested for w-\(window.id). Closure unconfirmed. Inspect for a dialog or hidden window. Do not repeat."
        )
    }

    @MainActor private static func closeButton(in window: Window) -> (AXUIElement, CGPoint)? {
        let reader = SkydiveFocusContext.Reader(
            app: .init(pid: window.pid, app: "", bundle: nil), deadline: .now + .milliseconds(60))
        let app = AXUIElementCreateApplication(window.pid)
        guard let origin = reader.attributes(app, [kAXFocusedWindowAttribute]),
            let focused = reader.element(origin[0]),
            let frame = reader.attributes(focused, [kAXRoleAttribute, kAXModalAttribute, kAXCloseButtonAttribute]),
            frame[0] as? String == kAXWindowRole, frame[1] as? Bool == false,
            let button = reader.element(frame[2]),
            let info = reader.attributes(button, [kAXSubroleAttribute, kAXEnabledAttribute, kAXWindowAttribute]),
            info[0] as? String == kAXCloseButtonSubrole, info[1] as? Bool == true,
            let owner = reader.element(info[2]), CFEqual(owner, focused),
            reader.frameBounds(focused) == window.bounds, let box = reader.frameBounds(button),
            window.bounds.contains(box),
            let final = reader.attributes(app, [kAXFocusedWindowAttribute]),
            let latest = reader.element(final[0]), CFEqual(focused, latest)
        else { return nil }
        return (button, CGPoint(x: box.midX, y: box.midY))
    }
}
