import AppKit
import Carbon.HIToolbox

/// One paste attempt. Keep blocking Accessibility calls and the captured field on the same actor.
actor PasteVerification {
    private var original: (pid: pid_t, field: AXUIElement, selection: CFRange)?

    func inspect(_ pid: pid_t, browser: Bool, sensitive: Bool) -> DictationPaste.Destination {
        original = nil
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
        if !sensitive, result == .editor, !IsSecureEventInputEnabled(), let range = field.selectedTextRange() {
            original = (pid, field, range)
        }
        return result
    }

    func confirmed(_ text: String) async -> Bool {
        guard let (pid, field, selection) = original else { return false }
        func sameEditor() -> Bool {
            guard
                let focused = TextInsertion.focusedElement(
                    owner: AXUIElementCreateApplication(pid), pid: pid, timeout: 0.03)
            else { return false }
            return CFEqual(field, focused) && TextInsertion.inspect(focused).privacy == .standard
        }
        guard await Self.frontmost(pid), sameEditor(),
            Self.matches(
                text, replacing: selection, cursor: field.selectedTextRange(),
                read: { range in
                    guard !IsSecureEventInputEnabled() else { return nil }
                    return field.string(in: range)
                }), sameEditor()
        else { return false }
        return await Self.frontmost(pid)
    }

    @MainActor
    private static func frontmost(_ pid: pid_t) -> Bool {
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
