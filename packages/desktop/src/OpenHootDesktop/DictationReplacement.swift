import AppKit
import Carbon.HIToolbox

extension DictationEditor {
    // Exclude just our own web text event from the strip's input dismissal monitor.
    nonisolated static let editEventTag: Int64 = 0x4F48_4544_4954

    package static func isReplacement(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.cgEvent?.getIntegerValueField(.eventSourceUserData) == editEventTag
    }

    static func external(_ check: PasteVerification) -> Self {
        DictationEditor(
            locate: { expected, revised in
                guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
                return await check.locate(expected, revised: revised, top: top)
            },
            replace: { expected, revised in await check.replace(expected, with: revised) },
            confirmsDraft: { expected in await check.confirmed(expected) },
            highlightBounds: { expected, ranges in
                guard let top = NSScreen.screens.first?.frame.maxY else { return [:] }
                return await check.highlightBounds(expected, ranges: ranges, top: top)
            })
    }

    /// One contiguous replacement, excluding the unchanged prefix and suffix. Keep extended
    /// grapheme clusters intact and calculate AX offsets in UTF-16, not Character counts.
    struct Edit: Sendable {
        let range: NSRange
        let replacement: String
        let originalEnd: Int
        let revisedEnd: Int
        let canPaste: Bool

        init?(start: Int, before: String, after: String) {
            guard !before.utf16.elementsEqual(after.utf16),
                let old = DictationEditor.span(start: start, text: before),
                let new = DictationEditor.span(start: start, text: after)
            else { return nil }
            var a = before[...]
            var b = after[...]
            while !a.dropFirst().isEmpty, !b.dropFirst().isEmpty, let first = a.first, let next = b.first,
                first.utf16.elementsEqual(next.utf16)
            {
                a.removeFirst()
                b.removeFirst()
            }
            while !a.dropLast().isEmpty, !b.dropLast().isEmpty, let last = a.last, let next = b.last,
                last.utf16.elementsEqual(next.utf16)
            {
                a.removeLast()
                b.removeLast()
            }
            guard !a.isEmpty, !b.isEmpty else { return nil }
            let offset = NSRange(a.startIndex..<a.endIndex, in: before)
            range = NSRange(location: start + offset.location, length: offset.length)
            replacement = String(b)
            originalEnd = old.upperBound
            revisedEnd = new.upperBound
            if let breaks = Self.lineBreaks(in: b), !breaks.isEmpty {
                canPaste = Self.lineBreaks(in: a) == breaks
            } else {
                canPaste = false
            }
        }

        /// A batch may enclose paragraph breaks, but the individual corrections
        /// must not introduce, remove or change those breaks.
        private static func lineBreaks(in text: Substring) -> [Character]? {
            var breaks: [Character] = []
            for char in text {
                if char == "\n" || char == "\r\n" {
                    breaks.append(char)
                } else if char.isNewline || char.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
                {
                    return nil
                }
            }
            return breaks
        }

        /// Keep all approved changes in one text event, including any intervening words.
        var canType: Bool { WebTextInput.canType(replacement) }
    }
}

extension PasteVerification {
    private enum Method { case native, web, webPaste }

    private func method(_ field: AXUIElement, edit: DictationEditor.Edit) -> Method? {
        guard field.isAttributeSettable(kAXSelectedTextRangeAttribute),
            let info = field.attributeValues([kAXRoleAttribute, kAXEnabledAttribute, "AXReadOnly"], timeout: 0.03),
            let role = info[0] as? String, [kAXTextFieldRole, kAXTextAreaRole].contains(role),
            info[1] as? Bool != false, info[2] as? Bool != true
        else { return nil }
        switch AppElements().ancestry(of: field) {
        case .native: return field.isAttributeSettable(kAXSelectedTextAttribute) ? .native : nil
        case .web:
            if edit.canType { return .web }
            return edit.canPaste ? .webPaste : nil
        case .unknown: return nil
        }
    }

    /// Copy-only is available for an ordinary identified field with no reliable edit path.
    /// A mismatched verified draft is stale and must disappear, even if it was once editable.
    func locate(_ expected: String, revised: String, top: CGFloat) async -> DictationEditor.Placement? {
        guard let (pid, field, range) = original, await Self.frontmost(pid), sameEditor() else { return nil }
        var canReplace = false
        var canUndo = false
        var line: CGRect?
        if pasteVerified, let range {
            guard let edit = DictationEditor.Edit(start: range.location, before: expected, after: revised),
                unchanged(
                    expected, in: field, at: range.location, selection: NSRange(location: edit.originalEnd, length: 0))
            else { return nil }
            if let method = method(field, edit: edit) {
                canReplace = true
                let inverse = DictationEditor.Edit(start: range.location, before: revised, after: expected)
                canUndo = method == .native || inverse?.canType == true || inverse?.canPaste == true
            }
            line = field.dictationBounds(edit.range)
        }
        let box = field.dictationFrame
        guard !Task.isCancelled, sameEditor(), await Self.frontmost(pid) else { return nil }
        let anchor = DictationEditor.anchor(field: box, text: line)
        return .init(
            anchor: anchor.map { CGRect(x: $0.minX, y: top - $0.maxY, width: $0.width, height: $0.height) },
            canReplace: canReplace, targetPID: pid, canUndo: canUndo)
    }

    /// Read the smallest verified ranges on the same actor as replacement. Do not move
    /// the editor's selection or read neighboring text to discover a word's location.
    func highlightBounds(_ text: String, ranges: [Int: NSRange], top: CGFloat) async -> [Int: CGRect] {
        guard !Task.isCancelled, !ranges.isEmpty, pasteVerified,
            let (pid, field, originalRange) = original, let start = originalRange?.location,
            let span = DictationEditor.span(start: start, text: text), await Self.frontmost(pid)
        else { return [:] }
        let caret = NSRange(location: span.upperBound, length: 0)
        guard unchanged(text, in: field, at: start, selection: caret), let frame = field.dictationFrame else {
            return [:]
        }
        let words = field.dictationHighlights(text, start: start, ranges: ranges, frame: frame)
        guard !words.isEmpty, !Task.isCancelled,
            field.dictationFrame == frame, unchanged(text, in: field, at: start, selection: caret),
            await Self.frontmost(pid), sameEditor(), !Task.isCancelled
        else { return [:] }
        return words.mapValues { CGRect(x: $0.minX, y: top - $0.maxY, width: $0.width, height: $0.height) }
    }

    private func unchanged(_ text: String, in field: AXUIElement, at start: Int, selection: NSRange?) -> Bool {
        guard !Task.isCancelled, sameEditor(), let range = DictationEditor.span(start: start, text: text)
        else { return false }
        if let selection, !field.hasSelection(selection) { return false }
        guard !IsSecureEventInputEnabled(),
            let read = field.string(in: CFRange(location: start, length: range.length))
        else { return false }
        return read.utf16.elementsEqual(text.utf16)
    }

    func replace(_ before: String, with after: String) async -> DictationEditor.Result {
        guard pasteVerified, let (pid, field, originalRange) = original, let start = originalRange?.location,
            let edit = DictationEditor.Edit(start: start, before: before, after: after),
            await Self.frontmost(pid), sameEditor()
        else { return .stale }
        guard let method = method(field, edit: edit) else { return .unsupported }
        let caret = NSRange(location: edit.originalEnd, length: 0)
        guard unchanged(before, in: field, at: start, selection: caret), await Self.frontmost(pid),
            !Task.isCancelled, sameEditor(), field.hasSelection(caret), field.select(edit.range)
        else { return .stale }

        // Chromium can acknowledge AXSelectedTextRange before the renderer publishes it.
        // Wait only while the old caret is present. Never repeat a select or a write.
        if method != .native { await waitForSelectionChange(field, from: caret) }
        // If the selection failed or the user moved on, never send a global shortcut or retry.
        guard unchanged(before, in: field, at: start, selection: edit.range),
            await Self.frontmost(pid), sameEditor(), !Task.isCancelled, field.hasSelection(edit.range),
            !IsSecureEventInputEnabled()
        else {
            restoreSelection(field, if: edit.range, to: caret)
            return .stale
        }
        switch method {
        case .native:
            guard
                AXUIElementSetAttributeValue(
                    field, kAXSelectedTextAttribute as CFString, edit.replacement as CFString) == .success
            else {
                restoreSelection(field, if: edit.range, to: caret)
                return .uncertain
            }
        case .web:
            // A direct AXSelectedText assignment in a browser can bypass the page's input handler.
            guard WebTextInput.send(edit.replacement, to: pid, selection: edit.range) else {
                restoreSelection(field, if: edit.range, to: caret)
                return .unsupported
            }
            try? await Task.sleep(for: .milliseconds(90))
        case .webPaste:
            let outcome = await DictationPaste.replace(
                edit.replacement,
                verified: { await self.selected(before, in: pid, at: start, range: edit.range) },
                post: { await PasteShortcut.sendReplacement(to: pid, tag: DictationEditor.editEventTag) })
            guard outcome == .sent else {
                restoreSelection(field, if: edit.range, to: caret)
                return outcome == .stale ? .stale : .unsupported
            }
            await waitForSelectionChange(field, from: edit.range)
        }
        let newCaret = NSRange(location: edit.range.location + edit.replacement.utf16.count, length: 0)
        guard await Self.frontmost(pid), unchanged(after, in: field, at: start, selection: newCaret),
            sameEditor()
        else {
            restoreSelection(field, if: edit.range, to: caret)
            return .uncertain
        }
        let end = NSRange(location: edit.revisedEnd, length: 0)
        if newCaret != end {
            let requested = field.hasSelection(newCaret) && field.select(end)
            if requested, method != .native { await waitForSelectionChange(field, from: newCaret) }
            // A failed caret move does not undo the text edit. Verify the draft
            // independently before reporting it to History, even on failure.
            guard await Self.frontmost(pid), unchanged(after, in: field, at: start, selection: nil), sameEditor()
            else { return .uncertain }
            guard field.hasSelection(end) else { return .changedWithoutEndCaret }
        }
        return .changed
    }

    private func selected(_ text: String, in pid: pid_t, at start: Int, range: NSRange) -> Bool {
        guard pasteVerified, let original, original.pid == pid, original.selection?.location == start else {
            return false
        }
        return unchanged(text, in: original.field, at: start, selection: range) && original.field.hasSelection(range)
    }

    func waitForSelectionChange(_ field: AXUIElement, from previous: NSRange) async {
        for _ in 0..<8 {
            guard !Task.isCancelled, sameEditor(), field.hasSelection(previous) else { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func restoreSelection(_ field: AXUIElement, if selection: NSRange, to caret: NSRange) {
        if sameEditor(), field.hasSelection(selection) { _ = field.select(caret) }
    }
}

/// Web editors need a text event so that the renderer updates its own document model.
enum WebTextInput {
    static func preview(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    static func canType(_ text: String) -> Bool {
        !text.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        }
    }

    static func permits(_ flags: NSEvent.ModifierFlags, holding shortcut: CaptureShortcut?) -> Bool {
        let modifiers = ShortcutModifiers(flags)
        if modifiers.isEmpty { return true }
        switch shortcut?.physical {
        case .modifierTap(let code):
            return modifiers == ModifierKey.modifier(of: code)
                && ModifierKey.isDown(code, flags: flags, previouslyDown: false)
        case .combination(_, let expected): return modifiers == expected
        default: return false
        }
    }

    static func send(
        _ text: String, to pid: pid_t, selection: NSRange, holding shortcut: CaptureShortcut? = nil
    ) -> Bool {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        guard permits(.init(rawValue: UInt(flags.rawValue)), holding: shortcut),
            let events = events(for: text, selection: selection), !IsSecureEventInputEnabled(), !Task.isCancelled
        else { return false }
        for event in events { event.postToPid(pid) }
        return true
    }

    static func events(for text: String, selection: NSRange) -> [CGEvent]? {
        let key = text.isEmpty ? CGKeyCode(kVK_Delete) : 0
        guard !text.isEmpty || selection.length > 0, canType(text),
            let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false)
        else { return nil }
        let characters = Array(text.utf16)
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: DictationEditor.editEventTag)
            if !characters.isEmpty {
                event.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
            }
        }
        return [down, up]
    }
}

extension AXUIElement {
    func select(_ range: NSRange) -> Bool {
        requestSelection(range) == .success
    }

    func requestSelection(_ range: NSRange) -> AXError {
        var selection = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &selection) else { return .failure }
        return AXUIElementSetAttributeValue(self, kAXSelectedTextRangeAttribute as CFString, value)
    }

    fileprivate func hasSelection(_ expected: NSRange) -> Bool {
        guard let found = selectedTextRange() else { return false }
        return expected.location == found.location && expected.length == found.length
    }

    fileprivate var dictationFrame: CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let values = attributeValues([kAXPositionAttribute, kAXSizeAttribute], timeout: 0.03),
            CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID(),
            AXValueGetValue(values[0] as! AXValue, .cgPoint, &point),
            AXValueGetValue(values[1] as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }
}
