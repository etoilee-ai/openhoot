import AppKit
import Carbon.HIToolbox

/// A window can accept paste without publishing an accessible text range.
/// The window identifies the destination. Each edit also needs fresh proof of the text.
@MainActor
package final class DictationKeyboardDraft {
    struct Commands {
        var permitsPaste: @MainActor () async -> Bool = { true }
        let active: @MainActor () -> Bool
        let select: @MainActor () -> Bool
        let collapse: @MainActor () -> Bool
        let copy: @MainActor () -> Bool
        let paste: @MainActor () async -> Bool
    }

    private let pid: pid_t
    private let board: NSPasteboard
    private let commands: Commands
    private var current: String?
    private var initialPaste: (generation: Int, previous: Clipboard.Items)?
    private var confirmed = false

    package convenience init?(pid: pid_t?) {
        guard let pid, let window = Self.target(pid) else { return nil }
        self.init(
            pid: pid, board: .general,
            commands: Commands(
                permitsPaste: { await DictationPaste.destination(PasteVerification(), sensitive: true) != .manualCopy },
                active: {
                    guard let target = Self.target(pid) else { return false }
                    return CFEqual(window, target)
                },
                select: { DictationSelectionKeys.selectToStart(pid: pid) },
                collapse: { DictationSelectionKeys.collapse(pid: pid) },
                copy: { DictationSelectionKeys.copy(pid: pid) },
                paste: { await DictationSelectionKeys.paste(pid: pid) }))
    }

    init(pid: pid_t, board: NSPasteboard, commands: Commands) {
        self.pid = pid
        self.board = board
        self.commands = commands
    }

    private static func target(_ pid: pid_t) -> AXUIElement? {
        guard pid > 0, !Task.isCancelled, !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
            PasteVerification.frontmost(pid)
        else { return nil }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.06)
        var element: CFTypeRef?
        let focus = AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &element)
        if focus == .success {
            guard let element, CFGetTypeID(element) == AXUIElementGetTypeID(),
                TextInsertion.inspect((element as! AXUIElement)).privacy == .standard
            else { return nil }
        } else if focus != .noValue && focus != .attributeUnsupported {
            return nil
        }
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &element) == .success,
            let element, CFGetTypeID(element) == AXUIElementGetTypeID()
        else { return nil }
        let window = element as! AXUIElement
        guard let attributes = window.attributeValues([kAXSubroleAttribute, kAXMinimizedAttribute], timeout: 0.06),
            attributes[0] as? String == kAXStandardWindowSubrole, attributes[1] as? Bool == false
        else { return nil }
        return window
    }

    private var active: Bool { !Task.isCancelled && commands.active() }

    /// A dispatched shortcut can be ignored. Keep the draft available for a
    /// private manual paste until the controller can verify delivery.
    package func insert(_ text: String) async -> TextInsertion.Outcome {
        guard current == nil, !text.isEmpty, !Task.isCancelled else { return .copyFailed(concealed: true) }
        let before = board.changeCount
        let permitted = active ? await commands.permitsPaste() : false
        guard !Task.isCancelled, board.changeCount == before else { return .copyFailed(concealed: true) }
        let saved = Clipboard.snapshot(from: board)
        guard board.changeCount == before, let item = TextPasteboard.concealedItem(text) else {
            return .copyFailed(concealed: true)
        }
        let cleared = board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else {
            Clipboard.restore(saved.items, to: board, ifUnchangedSince: cleared, clearIfEmpty: true, localOnly: true)
            return .copyFailed(concealed: true)
        }
        let ours = board.changeCount
        guard permitted, saved.complete, active else { return .copiedPrivately }
        guard board.changeCount == ours else { return .copyFailed(concealed: true) }
        guard await commands.paste() else {
            return board.changeCount == ours ? .copiedPrivately : .copyFailed(concealed: true)
        }
        guard active, board.changeCount == ours else { return .unconfirmedPaste(concealed: true) }
        initialPaste = (ours, saved.items)
        current = text
        return .pasteSent(concealed: true)
    }

    package var editor: DictationEditor {
        DictationEditor(
            locate: { [self] before, _ in
                guard confirmed, matches(before), active else { return nil }
                return .init(anchor: nil, canReplace: true, targetPID: pid, canUndo: true)
            },
            replace: { [self] before, after in
                guard confirmed, matches(before), !after.isEmpty, !matches(after) else { return .stale }
                confirmed = false
                guard await verify(before, leaveSelected: true) else { return .stale }
                guard await paste(after) == .sent else {
                    if active { _ = commands.collapse() }
                    return .stale
                }
                // Never retry a dispatched paste, even if the editor cannot confirm it.
                current = after
                confirmed = await verifyInsertion(after)
                return confirmed ? .changed : .uncertain
            },
            confirmsDraft: { [self] expected in
                guard matches(expected) else { return false }
                defer { initialPaste = nil }
                confirmed = await verifyInsertion(expected)
                return confirmed
            }, usesKeyboardVerification: true)
    }

    private func paste(_ text: String) async -> DictationPaste.Replacement {
        await DictationPaste.replace(text, board: board, verified: { self.active }, post: commands.paste)
    }

    private func matches(_ text: String) -> Bool {
        guard let current, !text.isEmpty else { return false }
        return current.utf16.elementsEqual(text.utf16)
    }

    private func verifyInsertion(_ expected: String) async -> Bool {
        // Give the first paste the same time to settle as a replacement or undo.
        // The controller has already armed input cancellation during this wait.
        try? await Task.sleep(for: .milliseconds(60))
        return await verify(expected, leaveSelected: false)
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

    /// The strip keeps its input and activation monitors armed throughout the check.
    /// Input cancels this task. Never collapse a selection in another window.
    private func verify(_ expected: String, leaveSelected: Bool) async -> Bool {
        guard active, !expected.isEmpty else { return false }
        let before = board.changeCount
        if let initialPaste, before != initialPaste.generation { return false }
        let saved = Clipboard.snapshot(from: board)
        guard saved.complete, board.changeCount == before, active, commands.select() else {
            InputDiagnostics.traceReview("selectionUnavailable")
            return false
        }
        var selected = true
        defer {
            if selected, active { _ = commands.collapse() }
        }
        guard board.changeCount == before, active, commands.copy() else {
            InputDiagnostics.traceReview("copyUnavailable")
            return false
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
            InputDiagnostics.traceReview(board.changeCount == before ? "noCopy" : "copyIncomplete")
            return false
        }
        let matches = copied.text.utf16.elementsEqual(expected.utf16)
        guard matches || active else { return false }
        // A prefix can prove that the paste landed, but never authorizes
        // proofreading or editing the longer selection.
        let delivered = matches || copied.text.utf16.suffix(expected.utf16.count).elementsEqual(expected.utf16)
        let restore = delivered ? initialPaste?.previous ?? saved.items : saved.items
        // Pin the generation before changing the selection. A newer clipboard
        // write must survive even if it arrives during the collapse.
        defer {
            Clipboard.restore(
                restore, to: board, ifUnchangedSince: copied.generation, clearIfEmpty: true, localOnly: true)
        }
        guard matches else {
            InputDiagnostics.traceReview("draftMismatch")
            return false
        }
        guard collapseIfNeeded(), active, board.changeCount == copied.generation else {
            InputDiagnostics.traceReview("targetOrClipboardChanged")
            return false
        }
        selected = false
        return true
    }
}
