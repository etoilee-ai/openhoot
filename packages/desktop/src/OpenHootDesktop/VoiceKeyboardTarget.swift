import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// The transition rules are independent of how a window is identified.
/// Live input uses the actual AX object, never the compositor's row order.
struct VoiceKeyboardTarget<Window: Equatable & Sendable>: Equatable, Sendable {
    let pid: pid_t
    let window: Window
    let frame: CGRect
    let document: String?
    let title: String?
    let focus: String?
    let editable: Bool
    let value: String?
    let selection: NSRange?
    var recipient: VoiceKeyboardElement? = nil

    func matchesDestination(window: Window, focus: VoiceKeyboardElement?) -> Bool {
        self.window == window && recipient == focus
    }

    func accepts(_ result: Self, typed: String?, changed: Bool, key: KeyChord? = nil) -> Bool {
        guard pid == result.pid, window == result.window, frame == result.frame else { return false }
        if let typed {
            // A changed page alone never proves which field took a paste.
            guard editable, result.editable, let focus, result.focus == focus,
                recipient == result.recipient, document == result.document, let text = result.value, text != value
            else { return false }
            return text == typed
        }
        // An already focused address field can be unchanged after Cmd-L.
        // Require the same editable recipient and document for that no-op.
        if key?.name == "cmd+l", editable, result.editable, focus != nil, focus == result.focus,
            recipient == result.recipient, document == result.document, title == result.title, value == result.value
        {
            return true
        }
        // A bare directional input on a visual surface needs a fresh decision.
        // Cursor movement in text can instead be verified via the selection.
        if let key, key.modifiers.isEmpty, ["up", "down", "left", "right"].contains(key.key) {
            return editable && result.editable && focus == result.focus && selection != nil
                && result.selection != nil && selection != result.selection
        }
        if let selection, let current = result.selection, selection != current { return true }
        return changed || focus != result.focus || value != result.value || document != result.document
    }
}

/// The window pinned by this response's first accepted live keyboard snapshot.
/// An older working window from another call cannot select or veto its recipient.
struct VoiceKeyboardWindow: Sendable {
    let pid: pid_t
    let window: VoiceKeyboardElement

    func matches(pid: pid_t, focused: AXUIElement?) -> Bool {
        self.pid == pid && focused.map { CFEqual(window.object, $0) } == true
    }

    func resolve(pid: pid_t, focused: AXUIElement?, cached: AXUIElement?) throws -> AXUIElement {
        guard matches(pid: pid, focused: focused) else {
            VoiceDiagnostics.record("keyboard_window_changed")
            throw ActInterruption.changed("Window")
        }
        if let cached, !CFEqual(cached, window.object) {
            VoiceDiagnostics.record("keyboard_cache_bypassed")
        }
        return window.object
    }
}

/// Retain an immutable AX identity across the Accessibility queue and the
/// final main-thread dispatch. Never compare a hash or a window title as an ID.
struct VoiceKeyboardElement: @unchecked Sendable, Equatable {
    let object: AXUIElement

    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.object, rhs.object) }

    private static func missing(_ value: AnyObject) -> Bool {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        let code = value as! AXValue
        var error = AXError.success
        return AXValueGetType(code) == .axError && AXValueGetValue(code, .axError, &error)
            && (error == .noValue || error == .attributeUnsupported)
    }

    /// Some applications return a null placeholder or an AX error in just
    /// the focus slot of a multi-read. Resolve it once, independently. A
    /// timeout is never evidence that the window itself is the recipient.
    static func readFocus(_ field: AnyObject, retry: () -> (AXError, AXUIElement?)) throws -> AXUIElement? {
        if let focus = AppElements.element(field) { return focus }
        if missing(field) { return nil }
        try Task.checkCancellation()
        VoiceDiagnostics.record("keyboard_focus_retry")
        let (status, value) = retry()
        if status == .success, let value {
            VoiceDiagnostics.record("keyboard_focus_recovered")
            return value
        }
        if status == .noValue || status == .attributeUnsupported { return nil }
        VoiceDiagnostics.record("keyboard_focus_read", count: Int(status.rawValue))
        throw ActInterruption.changed("Focus")
    }

    /// Read both identities together. An app with a focused window but no
    /// element may accept an application shortcut, never typing or submit.
    static func destination(pid: pid_t) throws -> (window: Self, focus: Self?) {
        try Task.checkCancellation()
        let app = AXUIElementCreateApplication(pid)
        let names = [kAXFrontmostAttribute, kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute]
        var raw: CFArray?
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier, !IsSecureEventInputEnabled(),
            AXUIElementSetMessagingTimeout(app, 0.06) == .success,
            AXUIElementCopyMultipleAttributeValues(app, names as CFArray, [], &raw) == .success,
            let fields = raw as? [AnyObject], fields.count == names.count, fields[0] as? Bool == true,
            let window = AppElements.element(fields[1])
        else {
            VoiceDiagnostics.record("keyboard_window_read")
            throw ActInterruption.changed("Window")
        }
        let focus = try readFocus(fields[2]) {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value)
            // A second IPC may span a window switch. Never combine unrelated identities.
            var current: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &current) == .success,
                let current, CFEqual(current, window), !IsSecureEventInputEnabled()
            else { return (.cannotComplete, nil) }
            return (status, value.flatMap(AppElements.element))
        }
        return (Self(object: window), focus.map { Self(object: $0) })
    }
}

extension AppElements {
    /// Chrome's full-screen address bar has its own AXWindow. Follow its
    /// native toolbar parent chain back to the focused document window.
    private func isKeyboardRecipient(_ field: AXUIElement, of window: AXUIElement, pid: pid_t) -> Bool {
        if CFEqual(field, window) { return true }
        guard let attributes = values(field, [kAXWindowAttribute], timeout: 0.06),
            let ownerWindow = Self.element(attributes[0]), owner(of: ownerWindow) == pid
        else { return false }
        if CFEqual(ownerWindow, window) { return true }
        guard values(window, ["AXFullScreen"], timeout: 0.06)?.first as? Bool == true else { return false }
        var current = field
        var toolbar = false
        for _ in 0..<16 {
            guard !Task.isCancelled,
                let fields = values(current, [kAXRoleAttribute, kAXParentAttribute], timeout: 0.06),
                let role = fields[0] as? String, role != "AXWebArea", role != kAXWindowRole,
                let parent = Self.element(fields[1]), owner(of: parent) == pid
            else { return false }
            if role == kAXToolbarRole { toolbar = true }
            if CFEqual(parent, window) { return toolbar }
            current = parent
        }
        return false
    }

    func voiceKeyboardTarget(pid: pid_t) throws -> VoiceKeyboardTarget<VoiceKeyboardElement> {
        let destination = try VoiceKeyboardElement.destination(pid: pid)
        let window = destination.window.object
        // The first read is anchored to the actual foreground AX window twice.
        // Later reads must stay in that exact window until this response ends.
        if let bound = VoiceInputFence.current?.keyboardWindow, !bound.matches(pid: pid, focused: window) {
            VoiceDiagnostics.record("keyboard_window_changed")
            throw ActInterruption.changed("Window")
        }
        guard owner(of: window) == pid,
            let fields = values(
                window,
                [
                    kAXPositionAttribute, kAXSizeAttribute, kAXTitleAttribute, kAXDocumentAttribute, kAXRoleAttribute,
                ], timeout: 0.08),
            fields[4] as? String == kAXWindowRole, let frame = Self.frame(position: fields[0], size: fields[1]),
            !frame.isEmpty, !frame.isInfinite
        else {
            VoiceDiagnostics.record("keyboard_window_geometry")
            throw ActInterruption.changed("Window")
        }
        var ref: String?
        var editable = false
        var value: String?
        var selection: NSRange?
        if let field = destination.focus?.object {
            guard owner(of: field) == pid, isKeyboardRecipient(field, of: window, pid: pid)
            else {
                VoiceDiagnostics.record("keyboard_recipient")
                throw ActInterruption.changed("Focus")
            }
            let inspection = TextInsertion.inspect(field)
            guard inspection.privacy == .standard || inspection.isWebArea else {
                VoiceDiagnostics.record("keyboard_focus_private")
                throw ActInterruption.changed("Focus")
            }
            let focused = focus(of: field)
            guard !focused.secure, let item = focused.element else {
                VoiceDiagnostics.record("keyboard_focus_unavailable")
                throw ActInterruption.changed("Focus")
            }
            ref = item.ref
            editable = focused.editable
            if editable {
                (value, selection) = try inputState(pid: pid, expected: item.ref)
            }
        }
        let current = try VoiceKeyboardElement.destination(pid: pid)
        guard destination.window == current.window, destination.focus == current.focus else {
            VoiceDiagnostics.record("keyboard_focus_moved")
            throw ActInterruption.changed("Focus")
        }
        return VoiceKeyboardTarget(
            pid: pid, window: destination.window, frame: frame,
            document: fields[3] as? String ?? (fields[3] as? URL)?.absoluteString,
            title: fields[2] as? String, focus: ref, editable: editable, value: value, selection: selection,
            recipient: destination.focus)
    }
}
