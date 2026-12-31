import AppKit
import Carbon.HIToolbox

/// The only range live dictation owns. Accessibility offsets and counts are UTF-16 units.
struct InlineField {
    let text: String
    let range: NSRange
    let count: Int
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
        let remaining = count - range.length
        guard replacement.utf16.count < NSNotFound - remaining else { return nil }
        return Self(
            start: CFRange(location: range.location, length: 0), text: replacement,
            count: remaining + replacement.utf16.count)
    }

    func afterPlaceholder(_ anchor: PasteVerification.PasteAnchor) -> Self? {
        guard range.location > 0, count - range.upperBound == anchor.trailing else { return nil }
        return Self(
            start: CFRange(location: 0, length: 0), text: text, count: count - range.location)
    }

    /// Most recognition packets append words. Leave the caret alone in that case.
    /// A revision or cancellation can replace only the verified draft.
    func webEdit(to next: String) -> (selection: NSRange, text: String)? {
        if next.utf16.starts(with: text.utf16), next.hasPrefix(text) {
            let suffix = String(next.dropFirst(text.count))
            guard !suffix.isEmpty, WebTextInput.canType(suffix) else { return nil }
            return (caret, suffix)
        }
        guard range.length > 0, WebTextInput.canType(next) else { return nil }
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
        let shortcut: CaptureShortcut?
        switch AppElements().ancestry(of: field) {
        case .native:
            guard field.isAttributeSettable(kAXSelectedTextAttribute) else { return false }
            shortcut = nil
        case .web:
            shortcut = CaptureShortcuts.saved().openHootInput
        case .unknown: return false
        }
        var names: CFArray?
        guard AXUIElementCopyParameterizedAttributeNames(field, &names) == .success,
            (names as? [String])?.contains(kAXStringForRangeParameterizedAttribute) == true
        else { return false }
        guard await currentInline(span), !Task.isCancelled else { return false }
        inlineDraft = (span, shortcut)
        return true
    }

    /// Serialized by the recording. A failed write is ambiguous and must never be retried.
    func updateInline(from before: String, to after: String) async -> InlineDictation.Update {
        guard !Task.isCancelled, let (pid, field, _) = original, before.isEmpty || pasteVerified,
            let (old, shortcut) = inlineDraft, old.text.utf16.elementsEqual(before.utf16),
            let next = old.replacing(with: after), await currentInline(old), !Task.isCancelled
        else { return .rejected }
        if before.utf16.elementsEqual(after.utf16) { return .verified }
        let finalParagraphs = shortcut != nil && !before.isEmpty && after.contains(where: \.isNewline)
        let edit = shortcut == nil || finalParagraphs ? (selection: old.range, text: after) : old.webEdit(to: after)
        guard let edit else { return .rejected }
        if edit.selection.length > 0 {
            guard field.select(old.range) else { return .rejected }
            if shortcut != nil { await waitForSelectionChange(field, from: old.caret) }
            guard await currentInline(old, selected: true), !Task.isCancelled else {
                await restoreInlineCaret(old)
                return .rejected
            }
        }
        guard !IsSecureEventInputEnabled() else { return .rejected }
        if finalParagraphs {
            // Only the final transcript retains paragraph breaks. Borrow the clipboard once,
            // recheck the selected draft after staging the paste and never post a Return key.
            let result = await DictationPaste.replace(
                after, verified: { await self.currentInline(old, selected: true) },
                post: { await PasteShortcut.sendReplacement(to: pid, tag: DictationEditor.editEventTag) })
            guard result == .sent else {
                await restoreInlineCaret(old)
                return .rejected
            }
            await waitForSelectionChange(field, from: old.range)
        } else if let shortcut {
            guard WebTextInput.send(edit.text, to: pid, selection: edit.selection, holding: shortcut) else {
                if edit.selection.length > 0 { await restoreInlineCaret(old) }
                return .rejected
            }
            // A posted key event completes asynchronously. Never resend if readback is late.
            await waitForSelectionChange(field, from: edit.selection)
        } else if AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, after as CFString)
            != .success
        {
            if !before.isEmpty { await restoreInlineCaret(old) }
            return .uncertain
        }
        let written = pasteVerified ? next : await confirmInlineStart(next, web: shortcut != nil)
        guard let written, await currentInline(written) else { return .uncertain }
        inlineDraft = (written, shortcut)
        return .verified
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
    fileprivate var inlineCount: Int? {
        TextInsertion.readFocus(self, kAXNumberOfCharactersAttribute, 0.03) as? Int
    }
}
