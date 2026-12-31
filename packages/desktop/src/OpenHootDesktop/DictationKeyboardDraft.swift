import AppKit
import Carbon.HIToolbox
import OpenHootInterface

/// A window can accept paste without publishing an accessible text range.
/// The window identifies the destination. Each edit also needs fresh proof of the text.
@MainActor
final class DictationKeyboardDraft {
    struct Commands {
        let active: @MainActor () -> Bool
        let collapse: @MainActor () -> Bool
        let copy: @MainActor () -> Bool
        let paste: @MainActor () async -> Bool
        let selectDraft: @MainActor (String, PasteVerification.KeyboardSelection) async -> Bool
    }

    private let pid: pid_t
    private let board: NSPasteboard
    private let commands: Commands
    private var current: String?
    private var preferred: DictationEditor?
    private var pasteCheck: (any DictationDraftVerification)?
    private var verifiedStart: Int?
    private var allowed: @MainActor () -> Bool = { true }
    private var deferReadback = false
    private var usePreferred = false
    private var keyboardUnavailable = false
    var reportFailure: (StaticString) -> Void = { InputDiagnostics.traceReview(String(describing: $0)) }

    convenience init?(pid: pid_t) {
        guard pid != getpid(), let origin = Self.target(pid) else { return nil }
        let sameTarget: @MainActor () -> Bool = {
            guard let target = Self.target(pid),
                CFEqual(origin.window, target.window)
            else { return false }
            return origin.field == target.field
        }
        let selectDraft: @MainActor (String, PasteVerification.KeyboardSelection) async -> Bool = { text, selection in
            // A writable range avoids long key sequences even when the editor
            // cannot expose the text itself. Copy must still match before paste.
            let caret = origin.field?.selectedTextRange()
            if let caret, caret.length != 0 { return false }
            let requested: NSRange?
            switch selection {
            case .rejected: return false
            case .fromCaret(let end):
                guard caret?.location == end else { return false }
                requested = nil
            case .range(let range):
                guard caret?.location == range.upperBound else { return false }
                requested = range
            case .unanchored: requested = caret.flatMap { Self.selection(for: text, endingAt: $0) }
            }
            if let span = requested, let caret, let field = origin.field,
                field.isAttributeSettable(kAXSelectedTextRangeAttribute)
            {
                guard sameTarget() else { return false }
                let inputs = DictationSelectionKeys.editingInputCount()
                let result = field.requestSelection(span)
                if result == .success {
                    for _ in 0..<6 {
                        guard sameTarget(), let current = field.selectedTextRange() else { break }
                        if current.location == span.location, current.length == span.length { return true }
                        guard current.location == caret.location, current.length == 0 else { return false }
                        try? await Task.sleep(for: .milliseconds(8))
                    }
                    await Self.restoreSelection(
                        span, sameTarget: sameTarget, read: { field.selectedTextRange() },
                        collapse: {
                            field.select(NSRange(location: caret.location, length: 0))
                        })
                    return false
                }
                guard span.length == text.utf16.count, sameTarget(),
                    Self.canSelectWithKeys(
                        after: result, caret: caret, current: field.selectedTextRange(),
                        inputUnchanged: inputs == DictationSelectionKeys.editingInputCount())
                else { return false }
            }
            var sent = 0
            let selected = await DictationSelectionKeys.selectDraft(
                text, pid: pid, sameTarget: sameTarget, interrupted: { sent = $0 })
            if sent > 0, let field = origin.field, let caret,
                let span = Self.selection(for: String(text.suffix(sent)), endingAt: caret)
            {
                await Self.restoreSelection(
                    span, sameTarget: sameTarget, read: { field.selectedTextRange() },
                    modifierHeld: DictationSelectionKeys.modifierHeld,
                    inputCount: DictationSelectionKeys.editingInputCount,
                    collapse: {
                        DictationSelectionKeys.collapse(pid: pid)
                    })
            }
            return selected
        }
        self.init(
            pid: pid, board: .general,
            commands: Commands(
                active: sameTarget,
                collapse: { DictationSelectionKeys.collapse(pid: pid) },
                copy: { DictationSelectionKeys.copy(pid: pid) },
                paste: { await DictationSelectionKeys.paste(pid: pid) }, selectDraft: selectDraft))
    }

    init(pid: pid_t, board: NSPasteboard, commands: Commands) {
        self.pid = pid
        self.board = board
        self.commands = commands
    }

    /// Some editors advertise a writable range but reject the setter. A timeout
    /// can still deliver a late selection, so only fall back on a definite refusal.
    static func canSelectWithKeys(
        after result: AXError, caret: CFRange, current: CFRange?, inputUnchanged: Bool
    ) -> Bool {
        guard result == .attributeUnsupported || result == .notImplemented || result == .illegalArgument,
            inputUnchanged, !Task.isCancelled, let current
        else { return false }
        return caret.length == 0 && current.length == 0 && current.location == caret.location
    }

    static func selection(for text: String, endingAt caret: CFRange) -> NSRange? {
        let length = text.utf16.count
        guard length > 0, caret.length == 0, caret.location >= length, caret.location < NSNotFound else { return nil }
        return NSRange(location: caret.location - length, length: length)
    }

    /// Only cleanup can outlive cancellation. Never infer a live selection
    /// from dispatched keys alone or move a caret after losing its target.
    static func restoreSelection(
        _ span: NSRange, sameTarget: @escaping @MainActor () -> Bool,
        read: @escaping @MainActor () -> CFRange?, modifierHeld: @escaping @MainActor () -> Bool = { false },
        inputCount: @escaping @MainActor () -> UInt64 = { 0 }, collapse: @escaping @MainActor () -> Bool
    ) async {
        guard span.length > 0 else { return }
        let inputs = inputCount()
        await Task { @MainActor in
            let deadline = ContinuousClock.now + .milliseconds(250)
            var seen = false
            while inputCount() == inputs, sameTarget(), let actual = read() {
                if actual.location == span.location, actual.length == span.length {
                    seen = true
                    // A held modifier is not a failed shortcut. Keep checking the
                    // original selection until release or intervening input.
                    if modifierHeld() {
                        try? await Task.sleep(for: .milliseconds(24))
                        continue
                    }
                    guard sameTarget(), inputCount() == inputs else { return }
                    if collapse() { return }
                } else {
                    // Key delivery can lag behind the posted events. Only wait at the original caret.
                    guard !seen, actual.length == 0, actual.location == span.upperBound else { return }
                }
                // Bound delivery lag and genuinely unsupported commands only.
                guard ContinuousClock.now < deadline else { return }
                try? await Task.sleep(for: .milliseconds(12))
            }
        }.value
    }

    private static func target(_ pid: pid_t) -> (window: AXUIElement, field: AXUIElement?)? {
        guard pid > 0, !Task.isCancelled, !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
            PasteVerification.frontmost(pid)
        else { return nil }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.06)
        var element: CFTypeRef?
        var field: AXUIElement?
        let focus = AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &element)
        if focus == .success {
            guard let element, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
            field = (element as! AXUIElement)
            let privacy = TextInsertion.inspect(field).privacy
            guard privacy != .sensitive else { return nil }
        } else if focus != .noValue && focus != .attributeUnsupported {
            return nil
        }
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &element) == .success,
            let element, CFGetTypeID(element) == AXUIElementGetTypeID()
        else { return nil }
        let window = element as! AXUIElement
        return (window, field)
    }

    private var active: Bool { !Task.isCancelled && allowed() && commands.active() }

    /// Adopt one ordinary paste without selecting, copying or presuming it succeeded.
    /// A verified editor keeps its inline highlights and native replacement method.
    func afterPaste(
        _ text: String, preferred: DictationEditor?, check: (any DictationDraftVerification)? = nil,
        deferReadback: Bool = false, allowed: @escaping @MainActor () -> Bool = { AppPreferences.proofreadingEnabled() }
    ) -> DictationEditor? {
        guard current == nil, !text.isEmpty, allowed(), active else { return nil }
        current = text
        self.preferred = preferred
        self.pasteCheck = check
        self.deferReadback = deferReadback && preferred == nil
        self.allowed = allowed
        var result = editor
        result.reviewOwnDraft = { [self] in active }
        if let preferred {
            result.highlightBounds = preferred.highlightBounds
            // Never select or copy a delivered draft just to learn a spelling.
            result.confirmsDraft = { [self] expected in
                guard active, matches(expected) else { return false }
                return await preferred.confirmsDraft(expected) && active
            }
        }
        return result
    }

    private var editor: DictationEditor {
        DictationEditor(
            locate: { [self] before, after in
                guard matches(before), active else { return nil }
                var anchor: CGRect?
                if let preferred {
                    // A stale verified range must not be retried with keyboard commands.
                    guard let placement = await preferred.locate(before, after), active else { return nil }
                    if keyboardUnavailable {
                        return .init(anchor: placement.anchor, canReplace: false, targetPID: pid)
                    }
                    usePreferred = placement.canReplace && placement.canUndo
                    if usePreferred { return placement }
                    anchor = placement.anchor
                }
                return .init(anchor: anchor, canReplace: true, targetPID: pid, canUndo: true)
            },
            replace: { [self] before, after in
                if usePreferred, let preferred {
                    guard active else { return .stale }
                    let result = await preferred.replace(before, after)
                    if result == .stale { reportFailure("editorRejected") }
                    return result
                }
                guard matches(before), !after.isEmpty, !matches(after) else {
                    return .stale
                }
                guard !keyboardUnavailable else { return .stale }
                switch await verify(before, leaveSelected: true) {
                case .matched: break
                case .unavailable: return await copyFallback(before, after)
                case .stale: return .stale
                }
                let result = await paste(after)
                guard result == .sent else {
                    reportFailure("pasteNotSent")
                    if active { _ = commands.collapse() }
                    return result == .unsupported ? await copyFallback(before, after) : .stale
                }
                // Never retry a dispatched paste, even if the editor cannot confirm it.
                current = after
                // In a concealed field there is no history or learning to update. Avoid
                // selecting the entire text again just to display Undo. Undo itself goes
                // through verify(_:leaveSelected:) with the revised draft above.
                if deferReadback && verifiedStart == nil {
                    guard active else { return .uncertain }
                    return .pasteSent
                }
                return await verifyInsertion(after) ? .changed : .uncertain
            }, usesKeyboardVerification: true)
    }

    private func paste(_ text: String) async -> DictationPaste.Replacement {
        await DictationPaste.replace(text, board: board, verified: { self.active }, post: commands.paste)
    }

    /// Only an ordinary editor can independently prove the original draft
    /// is still there. A dispatched edit must never reach this fallback.
    private func copyFallback(_ before: String, _ after: String) async -> DictationEditor.Result {
        let generation = board.changeCount
        guard active, let preferred, await preferred.locate(before, after) != nil,
            active, board.changeCount == generation
        else { return .stale }
        keyboardUnavailable = true
        return .unsupported
    }

    private func matches(_ text: String) -> Bool {
        guard let current, !text.isEmpty else { return false }
        return current.utf16.elementsEqual(text.utf16)
    }

    private func verifyInsertion(_ expected: String) async -> Bool {
        // Let the replacement or undo reach the editor before verifying it.
        // The controller has already armed input cancellation during this wait.
        try? await Task.sleep(for: .milliseconds(60))
        if let verifiedStart, let pasteCheck, active,
            await pasteCheck.confirmsKeyboardReplacement(expected, at: verifiedStart), active
        {
            return true
        }
        return await verify(expected, leaveSelected: false) == .matched
    }

    /// A new pasteboard generation can mean only that the editor cleared it.
    /// Wait for the first nonempty text from this copy. Never wait past a
    /// mismatch in the hope that some later, unrelated copy will match.
    private func copiedText(since before: Int, beforeWaiting: () -> Bool) async -> (generation: Int, text: String)? {
        let deadline = ContinuousClock.now + .milliseconds(300)
        var waiting = false
        repeat {
            let generation = board.changeCount
            if generation != before, let text = board.string(forType: .string), !text.isEmpty {
                guard board.changeCount == generation else { return nil }
                return (generation, text)
            }
            guard !Task.isCancelled else { return nil }
            if !waiting {
                guard beforeWaiting() else { return nil }
                waiting = true
            }
            try? await Task.sleep(for: .milliseconds(4))
        } while ContinuousClock.now < deadline
        return nil
    }

    private enum Verification { case matched, unavailable, stale }

    /// Input cancels this task. Never collapse a selection in another window.
    private func verify(_ expected: String, leaveSelected: Bool) async -> Verification {
        guard active, !expected.isEmpty else { return .stale }
        let selection = await pasteCheck?.keyboardSelection(expected) ?? .unanchored
        if selection == .rejected {
            reportFailure("rangeRejected")
            return .stale
        }
        let before = board.changeCount
        let saved = Clipboard.snapshot(from: board)
        guard board.changeCount == before, active else { return .stale }
        guard saved.complete else {
            reportFailure("clipboardUnavailable")
            return .unavailable
        }
        guard await commands.selectDraft(expected, selection) else {
            reportFailure("selectionUnavailable")
            return active && board.changeCount == before ? .unavailable : .stale
        }
        var selected = true
        defer {
            if selected, active { _ = commands.collapse() }
        }
        guard board.changeCount == before, active, commands.copy() else {
            reportFailure("copyUnavailable")
            return active && board.changeCount == before ? .unavailable : .stale
        }
        // Queue the caret move behind Copy before yielding to other input.
        // Only the check immediately preceding a paste needs a live selection.
        func collapseIfNeeded() -> Bool {
            guard selected, !leaveSelected else { return true }
            guard active else { return false }
            selected = false
            return commands.collapse()
        }
        guard let copied = await copiedText(since: before, beforeWaiting: collapseIfNeeded) else {
            reportFailure(board.changeCount == before ? "noCopy" : "copyIncomplete")
            return active && board.changeCount == before ? .unavailable : .stale
        }
        let matches = copied.text.utf16.elementsEqual(expected.utf16)
        guard matches || active else { return .stale }
        // Pin the generation before changing the selection. A newer clipboard
        // write must survive even if it arrives during the collapse.
        defer {
            Clipboard.restore(
                saved.items, to: board, ifUnchangedSince: copied.generation, clearIfEmpty: true, localOnly: true)
        }
        guard matches else {
            reportFailure("draftMismatch")
            return .stale
        }
        guard collapseIfNeeded(), active, board.changeCount == copied.generation else {
            reportFailure("targetOrClipboardChanged")
            return .stale
        }
        if leaveSelected {
            switch selection {
            case .range(let range): verifiedStart = range.location
            case .fromCaret(let end): verifiedStart = end - expected.utf16.count
            case .unanchored, .rejected: verifiedStart = nil
            }
        }
        selected = false
        return .matched
    }
}
