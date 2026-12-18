import AppKit
import Carbon.HIToolbox

/// A second transport is eligible only when the first one certifies that it
/// never started delivery. It cannot broaden the target or reinterpret a chord.
struct SkydiveWindowKey {
    typealias Window = SkydiveLiveFrames.Window
    let window: Window
    let code: CGKeyCode

    init?(
        after error: any Error, fields: [String: Any], destination: Window?, original: Window?,
        insertedIn window: Window
    ) {
        guard error as? MCPRefusal == .processFocus, destination == window, original == window,
            fields.count == 2,
            fields["window_id"] as? String == "w-\(window.id)" || (fields["app"] as? String)?.isEmpty == false,
            let combo = fields["combo"] as? String, !combo.contains("+"),
            let chord = try? KeyChord(combo), chord.modifiers.isEmpty, chord.key.count > 1
        else { return nil }
        self.window = window
        // agent-desktop maps both aliases to the main keyboard's Return.
        code = chord.isReturn ? CGKeyCode(kVK_Return) : chord.code
    }

    /// Recheck both the process and the exact keyboard window. No fallible
    /// work or suspension may separate key-down and key-up.
    @MainActor func post(in editor: SkydiveWindowTyping, valid: () -> Bool) -> Bool {
        guard editor.window == window, valid(), CGPreflightPostEventAccess(),
            let source = CGEventSource(stateID: .privateState),
            let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false),
            SkydiveWindowControl.unique(
                window, visible: CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]),
            editor.current("w-\(window.id)"), valid(),
            CGEventSource.flagsState(.combinedSessionState)
                .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
        else { return false }
        down.flags = []
        up.flags = []
        down.postToPid(window.pid)
        up.postToPid(window.pid)
        return true
    }
}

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
