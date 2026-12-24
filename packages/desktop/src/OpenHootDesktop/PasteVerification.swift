import AppKit
import Carbon.HIToolbox

/// One paste attempt. Keep blocking Accessibility calls and the captured field on the same actor.
actor PasteVerification {
    private(set) var original: (pid: pid_t, field: AXUIElement, selection: CFRange?)?
    private(set) var pasteVerified = false

    func inspect(_ pid: pid_t, browser: Bool, sensitive: Bool) -> DictationPaste.Destination {
        original = nil
        pasteVerified = false
        // Query focus by itself. Some apps return an error for the same attribute
        // in a batch, even while a text area is focused.
        guard
            let field = TextInsertion.focusedElement(owner: AXUIElementCreateApplication(pid), pid: pid, timeout: 0.03)
        else { return browser ? .manualCopy : .privatePaste }
        func value(_ name: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(field, name as CFString, &result) == .success else { return nil }
            return result
        }
        func isEditable() -> Bool {
            if value("AXReadOnly") as? Bool == true { return false }
            if let editable = value("AXEditable") as? Bool { return editable }
            return value("AXEditableAncestor") != nil || field.isAttributeSettable(kAXSelectedTextAttribute)
        }
        let result = DictationPaste.destination(
            browser: browser, role: value(kAXRoleAttribute) as? String,
            enabled: value(kAXEnabledAttribute) as? Bool, privacy: TextInsertion.inspect(field).privacy,
            editable: isEditable())
        if !sensitive, result == .editor, !IsSecureEventInputEnabled() {
            original = (pid, field, field.selectedTextRange())
        }
        return result
    }

    func sameEditor() -> Bool {
        guard let (pid, field, _) = original, !IsSecureEventInputEnabled() else { return false }
        guard
            let focused = TextInsertion.focusedElement(
                owner: AXUIElementCreateApplication(pid), pid: pid, timeout: 0.03)
        else { return false }
        return CFEqual(field, focused) && TextInsertion.inspect(focused).privacy == .standard
    }

    func confirmed(_ text: String) async -> Bool {
        guard let (pid, field, range) = original, let selection = range else { return false }
        guard await Self.frontmost(pid), sameEditor(),
            Self.matches(
                text, replacing: selection, cursor: field.selectedTextRange(),
                read: { range in
                    guard !IsSecureEventInputEnabled() else { return nil }
                    return field.string(in: range)
                }), sameEditor()
        else { return false }
        pasteVerified = await Self.frontmost(pid)
        return pasteVerified
    }

    /// A failed AX read is inconclusive. A paste that left a known caret in place
    /// must never allow a matching suffix of an older draft to be overwritten.
    /// The keyboard path still checks its original window and the copied selection.
    func permitsKeyboardEdit(_ text: String) async -> Bool {
        guard !Task.isCancelled, !text.isEmpty, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return false }
        // No range is captured for unidentified fields, including AXWebArea.
        guard let (pid, field, selection) = original else { return true }
        guard await Self.frontmost(pid), sameEditor(),
            Self.permitsKeyboardEdit(
                text, replacing: selection, cursor: field.selectedTextRange(),
                read: { range in
                    guard !Task.isCancelled, !IsSecureEventInputEnabled() else { return nil }
                    return field.string(in: range)
                }), sameEditor(), await Self.frontmost(pid)
        else { return false }
        return !Task.isCancelled
    }

    static func permitsKeyboardEdit(
        _ text: String, replacing selection: CFRange?, cursor: CFRange?, read: (CFRange) -> String?
    ) -> Bool {
        guard let cursor, cursor.location >= 0, cursor.location != NSNotFound else { return true }
        guard cursor.length == 0 else { return false }
        guard let start = selection?.location, start >= 0, start != NSNotFound else { return true }
        guard cursor.location > start else { return false }
        let distance = cursor.location - start
        if distance != text.utf16.count {
            // Paragraph separators may be omitted or exposed as CRLF. Never
            // expand the read to guess where this insertion ends.
            let breaks = text.filter(\.isNewline)
            let minimum = text.utf16.count - breaks.utf16.count
            return (minimum...minimum + 2 * breaks.count).contains(distance)
        }
        guard let actual = read(CFRange(location: start, length: distance)) else { return true }
        return actual == text || actual.filter { !$0.isNewline } == text.filter { !$0.isNewline }
    }

    @MainActor
    static func frontmost(_ pid: pid_t) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !IsSecureEventInputEnabled()
    }

    static func matches(
        _ text: String, replacing selection: CFRange, cursor: CFRange?, read: (CFRange) -> String?
    ) -> Bool {
        let length = text.utf16.count
        guard length > 0, selection.location >= 0, selection.length >= 0,
            selection.location <= Int.max - max(selection.length, length),
            let cursor, cursor.length == 0, cursor.location == selection.location + length
        else { return false }
        return read(CFRange(location: selection.location, length: length)) == text
    }
}
