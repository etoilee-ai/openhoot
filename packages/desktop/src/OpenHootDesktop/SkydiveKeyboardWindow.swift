import AppKit
import Carbon.HIToolbox

extension SkydiveLiveFrames {
    /// A completion panel can be visually in front while the editor still owns
    /// keyboard focus. This association never authorizes a pointer or capture.
    static func keyboardWindow(for app: String) -> Window? {
        guard !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
            let front = NSWorkspace.shared.frontmostApplication, front.isActive, !front.isTerminated,
            let pid = SkydiveApplications.Owner.unique(app, in: SkydiveApplications.owners())?.pid,
            front.processIdentifier == pid, pid > 0, pid != getpid()
        else { return nil }
        let reader = SkydiveFocusContext.Reader(
            app: .init(pid: pid, app: app, bundle: nil), deadline: .now + .milliseconds(70))
        let application = AXUIElementCreateApplication(pid)
        let keys = [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute]
        guard let start = reader.attributes(application, keys + [kAXWindowsAttribute]),
            let focused = reader.element(start[0]),
            let field = SkydiveFocusContext.focusedElement(in: application, batched: start[1]),
            let windows = start[2] as? [AnyObject],
            let role = reader.role(field), !role.secure, !role.hidden,
            ["textfield", "searchfield", "textarea", "combobox"].contains(role.nativeName),
            let owner = reader.attributes(field, [kAXWindowAttribute]), CFEqual(owner[0], focused),
            let metadata = reader.attributes(focused, [kAXRoleAttribute, kAXSubroleAttribute, kAXModalAttribute]),
            metadata[0] as? String == kAXWindowRole, metadata[1] as? String == kAXStandardWindowSubrole,
            metadata[2] as? Bool == false, let bounds = reader.frameBounds(focused),
            let editor = reader.frameBounds(field)
        else { return nil }
        // A non-key accessory may appear alongside documents in AXWindows.
        // Unidentified peers and real windows still block the association.
        var peers = [CGRect]()
        for value in windows where !CFEqual(value, focused) {
            guard let node = reader.element(value), let box = reader.frameBounds(node) else { return nil }
            if let flags = reader.attributes(
                node,
                [
                    kAXRoleAttribute, kAXSubroleAttribute, kAXModalAttribute, kAXFocusedAttribute, kAXMainAttribute,
                ]), Window.inactiveAccessory(flags)
            {
                continue
            }
            peers.append(box)
        }
        guard
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]],
            let target = Window.keyboard(pid: pid, bounds: bounds, editor: editor, peers: peers, windows: rows),
            let end = reader.attributes(application, keys), CFEqual(end[0], focused),
            let latest = SkydiveFocusContext.focusedElement(in: application, batched: end[1]), CFEqual(latest, field),
            !Task.isCancelled, !IsSecureEventInputEnabled(), front.isActive, !front.isTerminated,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        else { return nil }
        return target
    }
}

extension SkydiveLiveFrames.Window {
    // Report a focus mismatch as evidence. Never use a panel's geometry
    // to infer keyboard ownership or to expose the document behind it.
    func obstruction(focused bounds: CGRect?) -> String? {
        guard let bounds, !bounds.isEmpty, bounds != self.bounds, bounds.intersects(self.bounds) else { return nil }
        let relation = bounds.contains(self.bounds) ? "A smaller window covers part of" : "A separate window overlaps"
        return "\(relation) the keyboard-focused window. Both belong to the active app. "
            + "The covered area is unavailable until the obstruction clears."
    }

    static func inactiveAccessory(_ attributes: [AnyObject]) -> Bool {
        guard attributes.count == 5, let role = attributes[0] as? String,
            attributes.dropFirst(2).allSatisfy({ $0 as? Bool == false })
        else { return false }
        return role == "AXHelpTag" || (role == kAXWindowRole && attributes[1] as? String == kAXUnknownSubrole)
    }

    static func keyboard(
        pid: pid_t, bounds: CGRect, editor: CGRect, peers: [CGRect], windows: [[String: Any]]
    ) -> Self? {
        guard !editor.isEmpty, bounds.contains(editor), !peers.contains(bounds) else { return nil }
        var completion = false
        var decoration = false
        for row in windows {
            guard row[kCGWindowLayer as String] as? Int == 0,
                (row[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { continue }
            guard let window = front(pid: pid, windows: [row]),
                row[kCGWindowIsOnscreen as String] as? Bool == true
            else { return nil }
            let box = window.bounds
            if box == bounds { return SkydiveWindowControl.unique(window, visible: windows) ? window : nil }
            // Allow the border or shadow to extend slightly beyond the host.
            guard !peers.contains(box), bounds.insetBy(dx: -2, dy: -2).contains(box) else { return nil }
            if !decoration, box.height <= 44, box.width < bounds.width / 2,
                min(abs(box.minY - bounds.minY), abs(box.maxY - bounds.maxY)) <= 2
            {
                decoration = true
            } else if !completion, box.height < bounds.height * 0.6, box.width < bounds.width,
                box.minX <= editor.midX, box.maxX >= editor.midX,
                abs(box.minY - editor.minY) <= max(44, editor.height), box.maxY > editor.maxY
            {
                completion = true
            } else {
                return nil
            }
        }
        return nil
    }
}
