import AppKit
import Carbon.HIToolbox

protocol DictationDraftVerification: Sendable {
    func keyboardSelection(_ text: String) async -> PasteVerification.KeyboardSelection
    func confirmsKeyboardReplacement(_ text: String, at start: Int) async -> Bool
}

/// One paste attempt. Keep blocking Accessibility calls and the captured field on the same actor.
actor PasteVerification: DictationDraftVerification {
    private(set) var original: (pid: pid_t, field: AXUIElement, selection: CFRange?)?
    private(set) var pasteVerified = false
    var inlineDraft: (span: InlineField, webShortcut: CaptureShortcut?)?
    private var originalCount: Int?
    private var pasted: PasteAnchor?

    func inspect(_ pid: pid_t, browser: Bool, sensitive: Bool) -> DictationPaste.Destination {
        original = nil
        inlineDraft = nil
        originalCount = nil
        pasted = nil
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
            let insertion = field.selectedTextRange()
            original = (pid, field, insertion)
            if let insertion, insertion.length == 0 {
                originalCount = value(kAXNumberOfCharactersAttribute) as? Int
            }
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

    /// Only a placeholder with exactly the draft's width can disappear
    /// without changing either the caret offset or the character count.
    func needsChangeSignal(for text: String) -> pid_t? {
        guard let (pid, _, selection) = original, let selection, let originalCount,
            selection.length == 0, selection.location == text.utf16.count, selection.location < originalCount
        else { return nil }
        return pid
    }

    func confirmed(_ text: String, valueChanged: Bool = false) async -> Bool {
        guard let (pid, field, range) = original, let selection = range else { return false }
        guard await Self.frontmost(pid), sameEditor() else { return false }
        let cursor = field.selectedTextRange()
        let matches = Self.matches(text, replacing: selection, cursor: cursor) { range in
            guard !IsSecureEventInputEnabled() else { return nil }
            return field.string(in: range)
        }
        if !matches, pasted == nil, !pasteVerified, let originalCount, let cursor,
            cursor.location == text.utf16.count, !text.isEmpty,
            let count = field.attributeValues([kAXNumberOfCharactersAttribute])?[0] as? Int,
            let anchor = PasteAnchor(
                before: selection, originalCount: originalCount, cursor: cursor, count: count, draft: text,
                valueChanged: valueChanged),
            !Task.isCancelled, sameEditor(),
            let actual = field.string(in: CFRange(location: 0, length: cursor.location)),
            Self.reflects(actual, draft: text), sameEditor(), await Self.frontmost(pid)
        {
            pasted = anchor
        }
        guard matches, sameEditor() else { return false }
        pasteVerified = await Self.frontmost(pid)
        return pasteVerified
    }

    /// A range is a candidate for selection only. The copied selection still
    /// has to match the entire draft exactly before a write or undo.
    enum KeyboardSelection: Equatable, Sendable {
        case rejected, unanchored
        case range(NSRange)
        case fromCaret(end: Int)
    }

    /// A rich editor can remove a placeholder when it sees the first character.
    /// Reuse the paste verifier's evidence and require an exact read at the new origin.
    func confirmInlineStart(_ draft: InlineField, web: Bool) async -> InlineField? {
        if await confirmed(draft.text) { return draft }
        guard web, let pasted, let (pid, field, _) = original,
            let shifted = draft.afterPlaceholder(pasted), await currentInline(shifted)
        else { return nil }
        original = (pid, field, CFRange(location: 0, length: 0))
        originalCount = pasted.trailing
        self.pasted = nil
        return await confirmed(shifted.text) ? shifted : nil
    }

    /// Rich editors may drop placeholder nodes when the first paste arrives.
    /// Remember the layout *after* that paste. A candidate still needs a fresh,
    /// exact Copy immediately before every replacement, including Undo.
    struct PasteAnchor: Sendable {
        let trailing: Int

        init?(
            before: CFRange, originalCount: Int, cursor: CFRange, count: Int, draft: String,
            valueChanged: Bool = false
        ) {
            let length = draft.utf16.count
            guard length > 0, before.length == 0, before.location > 0,
                before.location < originalCount, originalCount < NSNotFound,
                cursor.length == 0, cursor.location == length, cursor.location < count,
                count < NSNotFound, count - cursor.location == originalCount - before.location,
                count != originalCount || valueChanged
            else { return nil }
            trailing = count - cursor.location
        }

        func selection(
            for text: String, cursor: CFRange?, count: Int?, read: (CFRange) -> String?
        ) -> KeyboardSelection {
            guard !text.isEmpty, let cursor, cursor.length == 0, cursor.location == text.utf16.count,
                let count, count >= cursor.location, count < NSNotFound, count - cursor.location == trailing
            else { return .rejected }
            guard let value = read(CFRange(location: 0, length: cursor.location)) else {
                return .fromCaret(end: cursor.location)
            }
            guard PasteVerification.reflects(value, draft: text) else { return .rejected }
            return .range(NSRange(location: 0, length: cursor.location))
        }
    }

    func keyboardSelection(_ text: String) async -> KeyboardSelection {
        guard !Task.isCancelled, !text.isEmpty, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else {
            return .rejected
        }
        guard let (pid, field, selection) = original else { return .unanchored }
        guard await Self.frontmost(pid), sameEditor() else { return .rejected }
        let cursor = field.selectedTextRange()
        func count() -> Int? {
            field.attributeValues([kAXNumberOfCharactersAttribute], timeout: 0.03)?[0] as? Int
        }
        func read(_ range: CFRange) -> String? {
            guard !Task.isCancelled, !IsSecureEventInputEnabled() else { return nil }
            return field.string(in: range)
        }
        let candidate: KeyboardSelection
        if let pasted {
            candidate = pasted.selection(for: text, cursor: cursor, count: count(), read: read)
        } else {
            candidate = Self.keyboardSelection(
                text, replacing: selection, cursor: cursor, originalCount: originalCount,
                currentCount: count, read: read)
        }
        guard sameEditor(), await Self.frontmost(pid), !Task.isCancelled else { return .rejected }
        return candidate
    }

    static func keyboardSelection(
        _ text: String, replacing selection: CFRange?, cursor: CFRange?, originalCount: Int? = nil,
        currentCount: () -> Int? = { nil }, read: (CFRange) -> String?
    ) -> KeyboardSelection {
        guard !text.isEmpty else { return .rejected }
        guard let cursor, cursor.location >= 0, cursor.location != NSNotFound else { return .unanchored }
        guard cursor.length == 0 else { return .rejected }
        guard let selection, selection.location >= 0, selection.location != NSNotFound else { return .unanchored }
        let start = selection.location
        guard cursor.location > start else { return .rejected }
        let distance = cursor.location - start
        let length = text.utf16.count
        let span: NSRange
        // A rich editor may move a marker from before the caret to after the
        // pasted text. If other nodes follow the caret, the field must grow
        // by the full draft length before trying the shifted range.
        if distance == length - 1, start > 0, selection.length == 0,
            let originalCount, originalCount >= start, originalCount != NSNotFound,
            let count = currentCount(), count != NSNotFound, count > cursor.location,
            originalCount == start || count - originalCount == length
        {
            // A caret lagging one unit could select the preceding character
            // and still copy the same draft when every code unit is identical.
            guard !text.utf16.dropFirst().elementsEqual(text.utf16.dropLast()) else { return .rejected }
            span = NSRange(location: cursor.location - length, length: length)
        } else if distance != length {
            // Missing separators and CRLF have different AX widths. Use the
            // observed interval so a shorter paragraph cannot select its prefix.
            let breaks = text.filter(\.isNewline)
            let minimum = length - breaks.utf16.count
            guard (minimum...minimum + 2 * breaks.count).contains(distance) else { return .rejected }
            return .range(NSRange(location: start, length: distance))
        } else {
            span = NSRange(location: start, length: distance)
        }
        guard let actual = read(CFRange(location: span.location, length: span.length)) else {
            return span.location == start ? .range(span) : .rejected
        }
        return reflects(actual, draft: text) ? .range(span) : .rejected
    }

    /// After a verified selection was replaced, read only that same span at
    /// its new length. No second Copy or caret movement is needed if it matches.
    func confirmsKeyboardReplacement(_ text: String, at start: Int) async -> Bool {
        guard let (pid, field, _) = original, start >= 0, !text.isEmpty, !Task.isCancelled,
            start <= Int.max - text.utf16.count, await Self.frontmost(pid), sameEditor(),
            let caret = field.selectedTextRange(), caret.length == 0, caret.location == start + text.utf16.count,
            !IsSecureEventInputEnabled(),
            let actual = field.string(in: CFRange(location: start, length: text.utf16.count)),
            Self.reflects(actual, draft: text), sameEditor(), await Self.frontmost(pid), !Task.isCancelled
        else { return false }
        return true
    }

    static func reflects(_ actual: String, draft text: String) -> Bool {
        if actual.utf16.elementsEqual(text.utf16) { return true }
        // AX may report an invisible separator where Copy returns a newline.
        // Never remove or rewrite a visible character or authorize a paste here.
        guard text.contains(where: \.isNewline), actual.count == text.count else { return false }
        return zip(text, actual).allSatisfy { expected, found in
            String(expected).utf16.elementsEqual(String(found).utf16)
                || (expected.isNewline && (found.isNewline || found == "\u{200B}"))
        }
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
