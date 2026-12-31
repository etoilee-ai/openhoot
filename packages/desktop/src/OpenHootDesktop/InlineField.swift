import AppKit
import Carbon.HIToolbox

/// The only range live dictation owns. Accessibility offsets and counts are UTF-16 units.
struct InlineField {
    let text: String
    let range: NSRange
    let count: Int
    private var restoresEmptyLine = false
    var caret: NSRange { NSRange(location: range.upperBound, length: 0) }

    init?(start: CFRange?, text: String, count: Int?) {
        guard let start, start.length == 0, start.location >= 0,
            let count, count < NSNotFound, start.location <= count, text.utf16.count <= count - start.location
        else { return nil }
        self.text = text
        self.range = NSRange(location: start.location, length: text.utf16.count)
        self.count = count
    }

    func replacing(with replacement: String) -> Self? {
        if restoresEmptyLine {
            var next = Self(
                start: CFRange(location: 0, length: 0), text: replacement, count: max(1, replacement.utf16.count))
            next?.restoresEmptyLine = true
            return next
        }
        let remaining = count - range.length
        guard replacement.utf16.count < NSNotFound - remaining else { return nil }
        return Self(
            start: CFRange(location: range.location, length: 0), text: replacement,
            count: remaining + replacement.utf16.count)
    }

    /// Reuse ordinary paste's rules for a displaced end marker or a disappearing placeholder.
    /// A candidate range alone is insufficient. Its exact contents must also match.
    func afterFirstPaste(cursor: CFRange?, count actualCount: Int?, read: (CFRange) -> String?) -> Self? {
        guard let cursor, let actualCount, !text.isEmpty else { return nil }
        let start = CFRange(location: range.location, length: 0)
        let originalCount = count - range.length
        // An empty rich-text paragraph may expose one newline that disappears on input.
        // It can only account for a missing unit if the draft now occupies the entire field.
        let consumedEmptyLine = start.location == 0 && originalCount == 1 && actualCount == range.length
        let location: Int
        if cursor.location == range.upperBound {
            guard actualCount == count || consumedEmptyLine else { return nil }
            location = range.location
        } else if PasteVerification.PasteAnchor(
            before: start, originalCount: originalCount, cursor: cursor, count: actualCount, draft: text) != nil
        {
            location = 0
        } else {
            let selection = PasteVerification.keyboardSelection(
                text, replacing: start, cursor: cursor, originalCount: originalCount,
                currentCount: { actualCount }, read: read)
            guard case .range(let candidate) = selection else { return nil }
            location = candidate.location
        }
        guard var draft = Self(start: CFRange(location: location, length: 0), text: text, count: actualCount),
            draft.matches(cursor, selected: false, read: read)
        else { return nil }
        draft.restoresEmptyLine = consumedEmptyLine
        return draft
    }

    /// Most recognition packets append words. Leave the caret alone in that case.
    /// A revision or cancellation can replace only the verified draft.
    func edit(to next: String) -> (selection: NSRange, text: String)? {
        if next.utf16.starts(with: text.utf16), next.hasPrefix(text) {
            let suffix = String(next.dropFirst(text.count))
            guard !suffix.isEmpty else { return nil }
            return (caret, suffix)
        }
        guard range.length > 0 else { return nil }
        return (range, next)
    }

    func matches(_ selection: CFRange?, selected: Bool, read: (CFRange) -> String?) -> Bool {
        let expected = selected ? range : caret
        guard let selection, selection.location == expected.location, selection.length == expected.length else {
            return false
        }
        if text.isEmpty { return true }
        guard let actual = read(CFRange(location: range.location, length: range.length)) else { return false }
        return actual.utf16.elementsEqual(text.utf16)
    }
}

extension PasteVerification {
    /// Compare the original handle only. All subsequent AX calls use this actor's inspected field.
    private struct Identity: @unchecked Sendable {
        let field: AXUIElement
    }

    func prepareInline(pid: pid_t, origin: TextInsertion.FocusedField) async -> Bool {
        guard pid > 0, pid != getpid(), origin.pid == pid, !Task.isCancelled, AXIsProcessTrusted(),
            await Self.frontmost(pid), await origin.privacy == .standard,
            let initial = await origin.readScreen({ Identity(field: $0) }),
            inspect(pid, browser: true, sensitive: false) == .editor,
            let (_, field, start) = original, CFEqual(initial.field, field),
            let span = InlineField(start: start, text: "", count: field.inlineCount),
            let role = TextInsertion.readFocus(field, kAXRoleAttribute, 0.03) as? String,
            role == kAXTextFieldRole || role == kAXTextAreaRole,
            field.isAttributeSettable(kAXSelectedTextRangeAttribute)
        else { return false }
        var names: CFArray?
        guard AXUIElementCopyParameterizedAttributeNames(field, &names) == .success,
            (names as? [String])?.contains(kAXStringForRangeParameterizedAttribute) == true
        else { return false }
        guard await currentInline(span), !Task.isCancelled else { return false }
        inlineDraft = span
        return true
    }

    /// The writer serializes packets. Recheck a late paste on the next packet, never post it twice.
    func updateInline(from before: String, to after: String, holding shortcut: CaptureShortcut? = nil) async
        -> InlineDictation.Update
    {
        guard !Task.isCancelled, let (pid, field, _) = original, let pending = inlineDraft,
            pending.text.utf16.elementsEqual(before.utf16), await Self.frontmost(pid)
        else { return .rejected }
        guard await waitForInline(pending), let old = inlineDraft else {
            return sameEditor() ? .deferred : .rejected
        }
        if before.utf16.elementsEqual(after.utf16) { return .verified }
        guard let next = old.replacing(with: after), let edit = old.edit(to: after) else { return .rejected }
        // Check before selecting or borrowing the clipboard. A blocked shortcut must not
        // change the pasteboard generation and suppress a private copy on finish.
        guard await PasteShortcut.available(pid, holding: shortcut) else { return .deferred }
        let selected = edit.selection.length > 0
        let inputs = await DictationSelectionKeys.editingInputCount()
        if selected {
            guard !Task.isCancelled, await currentInline(old), field.select(edit.selection) else { return .deferred }
            guard await waitForInline(old, selected: true) else {
                await restoreInlineCaret(old)
                return .deferred
            }
        }
        let sent: Bool
        if edit.text.isEmpty {
            sent = await PasteShortcut.deleteSelection(edit.selection, in: pid, holding: shortcut, inputs: inputs)
        } else {
            let result = await DictationPaste.replace(
                edit.text,
                verified: {
                    await self.currentInline(old, selected: selected)
                        && inputs == DictationSelectionKeys.editingInputCount()
                },
                post: {
                    await PasteShortcut.sendReplacement(to: pid, tag: DictationEditor.editEventTag, holding: shortcut)
                })
            sent = result == .sent
        }
        guard sent else {
            if selected { await restoreInlineCaret(old) }
            return .deferred
        }
        inlineDraft = next
        return await waitForInline(next) ? .verified : .posted
    }

    /// The selection, text and character count may be published in different run-loop turns.
    private func waitForInline(_ draft: InlineField, selected: Bool = false) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(220)
        repeat {
            guard !Task.isCancelled, let pid = original?.pid, await Self.frontmost(pid) else { return false }
            if !pasteVerified && !draft.text.isEmpty {
                if await confirmInlineStart(draft) { return true }
            } else if await currentInline(draft, selected: selected) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        return false
    }

    func currentInline(_ draft: InlineField, selected: Bool = false) async -> Bool {
        guard let (pid, field, _) = original, await Self.frontmost(pid), sameEditor(),
            field.inlineCount == draft.count, !IsSecureEventInputEnabled(),
            draft.matches(field.selectedTextRange(), selected: selected, read: field.string(in:)),
            await Self.frontmost(pid), sameEditor(), let latest = field.selectedTextRange()
        else { return false }
        let expected = selected ? draft.range : draft.caret
        return latest.location == expected.location && latest.length == expected.length && !IsSecureEventInputEnabled()
    }

    private func restoreInlineCaret(_ old: InlineField) async {
        if await currentInline(old, selected: true) { _ = original?.field.select(old.caret) }
    }
}

extension AXUIElement {
    var inlineCount: Int? {
        TextInsertion.readFocus(self, kAXNumberOfCharactersAttribute, 0.03) as? Int
    }
}
