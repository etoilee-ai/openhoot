import AppKit
import Carbon.HIToolbox
import OpenHootContracts

/// Bind a simple key to one foreground process or window before dispatch.
struct SkydiveWindowKey {
    typealias Window = SkydiveLiveFrames.Window
    static let escapeTag = Int64.random(in: 1...Int64.max)
    private enum Target {
        case process(pid_t)
        case window(String)
    }
    private let target: Target
    let code: CGKeyCode
    let flags: CGEventFlags
    let combo: String

    init?(
        _ action: SkydiveAction, fields: [String: Any], foregroundPID: pid_t? = nil,
        owners: () -> [SkydiveApplications.Owner]
    ) {
        guard action.target == "desktop_press", action.continuousID == nil, action.planID == nil,
            action.focusID == nil, action.frameID == nil,
            let combo = fields["combo"] as? String, let chord = try? KeyChord(combo),
            combo.components(separatedBy: "+").count == chord.modifiers.count + 1
        else { return nil }
        flags = chord.flags
        switch chord.name {
        case "return", "enter": code = CGKeyCode(kVK_Return)
        case "tab", "space", "escape", "up", "down", "left", "right", "home", "end", "page_up", "page_down",
            "cmd+l", "cmd+f", "cmd+a", "shift+tab":
            code = chord.code
        default: return nil
        }
        if fields.count == 1, let foregroundPID, foregroundPID > 0 {
            target = .process(foregroundPID)
        } else if fields.count == 2, let id = fields["window_id"] as? String {
            target = .window(id)
        } else if fields.count == 2, let app = fields["app"] as? String,
            let owner = SkydiveApplications.Owner.resolve(app, in: owners(), foregroundPID: foregroundPID)
        {
            target = .process(owner.pid)
        } else {
            return nil
        }
        self.combo = combo
    }

    func targets(_ window: Window) -> Bool {
        switch target {
        case .process(let pid): pid == window.pid
        case .window(let id): id == "w-\(window.id)"
        }
    }

    enum Route {
        case direct, standard, changed
    }

    /// Typing can put a suggestions panel above the editor. Keep the previous
    /// destination as a candidate only. Dispatch must prove keyboard ownership.
    func candidate(front: Window?, following editor: Window?) -> Window? {
        guard let front, let editor, editor.pid == front.pid, targets(editor),
            editor != front, editor.bounds.contains(front.bounds), editor.bounds != front.bounds
        else { return front }
        return editor
    }

    /// Check the insertion before choosing a transport. A named app with a
    /// completion panel above its editor still needs the accessory resolver.
    func route(front: Window?, following previous: Window?, focused: (pid_t) -> CGRect?) -> Route {
        if let previous, previous != front || !targets(previous) { return .changed }
        guard let front, targets(front) else { return .standard }
        guard let bounds = focused(front.pid) else { return .changed }
        if bounds == front.bounds { return .direct }
        if case .process = target, previous == nil, bounds.contains(front.bounds) { return .standard }
        return .changed
    }

    /// The route is selected synchronously just before this final window check.
    static func current(_ window: Window, visible: [[String: Any]]) -> Bool {
        Window.focusedFront(pid: window.pid, windows: visible, focus: { window.bounds }) == window
            && SkydiveWindowControl.unique(window, visible: visible)
    }

    /// During a focus transition AX can briefly stop answering. With one
    /// visible window there is no second destination to disambiguate.
    static func soleDestination(_ window: Window, visible: [[String: Any]]) -> Bool {
        guard Window.front(pid: window.pid, windows: visible) == window else { return false }
        return !visible.contains { row in
            row[kCGWindowOwnerPID as String] as? pid_t == window.pid
                && row[kCGWindowLayer as String] as? Int == 0
                && (row[kCGWindowAlpha as String] as? Double ?? 1) > 0
                && row[kCGWindowNumber as String] as? CGWindowID != window.id
        }
    }

    @MainActor static func canDispatch(_ window: Window, followingInput: Bool) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return false }
        // A recent click or insertion already identified the document under
        // a non-key title bar accessory. Never promote the accessory itself.
        return followingInput ? current(window, visible: rows) : soleDestination(window, visible: rows)
    }

    @MainActor func post(in window: Window, valid: () -> Bool) -> Bool {
        guard targets(window), valid(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled(),
            let visible = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]],
            Self.current(window, visible: visible) || SkydiveLiveFrames.keyboardWindow(pid: window.pid) == window,
            let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == window.pid,
            front.isActive, !front.isTerminated
        else { return false }
        return dispatch(to: window.pid, valid: valid)
    }

    /// Construct both events first. No suspension, retry or target lookup
    /// between down and up, even when the key changes the foreground app.
    private func dispatch(to pid: pid_t, valid: () -> Bool) -> Bool {
        guard let source = CGEventSource(stateID: .privateState),
            let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false),
            !IsSecureEventInputEnabled(), valid(),
            CGEventSource.flagsState(.combinedSessionState)
                .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
        else { return false }
        down.flags = flags
        up.flags = flags
        if code == CGKeyCode(kVK_Escape) {
            down.setIntegerValueField(.eventSourceUserData, value: Self.escapeTag)
            up.setIntegerValueField(.eventSourceUserData, value: Self.escapeTag)
        }
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}

extension SkydiveLiveFrames {
    /// A completion panel can be visually in front while the editor still owns
    /// keyboard focus. This association never authorizes a pointer or capture.
    static func keyboardWindow(for app: String) -> Window? {
        guard let pid = SkydiveApplications.Owner.unique(app, in: SkydiveApplications.owners())?.pid else { return nil }
        return keyboardWindow(pid: pid)
    }

    static func keyboardWindow(pid: pid_t) -> Window? {
        guard !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
            let front = NSWorkspace.shared.frontmostApplication, front.isActive, !front.isTerminated,
            front.processIdentifier == pid, pid > 0, pid != getpid()
        else { return nil }
        let reader = SkydiveFocusContext.Reader(
            app: .init(pid: pid, app: front.localizedName ?? "", bundle: front.bundleIdentifier),
            deadline: .now + .milliseconds(70))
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
