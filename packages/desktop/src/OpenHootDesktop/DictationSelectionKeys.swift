import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Process-directed keys for a draft that cannot be selected through Accessibility.
/// Each event carries its own flags so an interruption cannot leave a modifier held.
@MainActor
enum DictationSelectionKeys {
    /// One macOS selection command regardless of length. Any preceding draft
    /// also gets selected, so the comparison must reject a longer selection.
    static func selectToStart(pid: pid_t) -> Bool {
        guard available(pid) else { return false }
        return press(.extend, shortcuts: .saved(in: .standard), post: { $0.postToPid(pid) })
    }

    /// Extend only over this insertion. Editors differ at grapheme and paragraph boundaries,
    /// so the caller must compare the copied selection with the draft before replacing it.
    /// On interruption, report dispatched arrows only. The caller must verify the target and actual
    /// selection before restoring a caret. An arrow count alone cannot authorize another keystroke.
    static func selectDraft(
        _ text: String, pid: pid_t, sameTarget: () -> Bool, interrupted: @MainActor (_ dispatched: Int) -> Void
    ) async -> Bool {
        await selectDraft(
            text, shortcuts: .saved(in: .standard),
            active: {
                available(pid) && !CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Escape))
            },
            post: { $0.postToPid(pid) }, sameTarget: sameTarget, interrupted: interrupted)
    }

    static func selectDraft(
        _ text: String, shortcuts: CaptureShortcuts, active: () -> Bool, post: (CGEvent) -> Void,
        pause: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(1)) },
        sameTarget: () -> Bool = { true }, interrupted: @MainActor (_ dispatched: Int) -> Void = { _ in }
    ) async -> Bool {
        guard !text.isEmpty else { return false }
        // Iterate Characters, not UTF-16 offsets. Let the input monitor cancel between small batches
        // and before the caller can post Copy, even when the final batch is short.
        let batchSize = 8
        var dispatched = 0
        var completed = false
        defer {
            if !completed && dispatched > 0 { interrupted(dispatched) }
        }
        for _ in text {
            // Check physical modifiers after the potentially slow AX target lookup.
            guard !Task.isCancelled, !dispatched.isMultiple(of: batchSize) || sameTarget(),
                active(), press(.extendLeft, shortcuts: shortcuts, post: post)
            else { return false }
            // press always releases a posted down event, even when key-down caused cancellation.
            dispatched += 1
            if dispatched.isMultiple(of: batchSize) { await pause() }
        }
        if !dispatched.isMultiple(of: batchSize) { await pause() }
        completed = !Task.isCancelled && sameTarget() && active()
        return completed
    }

    static func collapse(pid: pid_t) -> Bool {
        guard available(pid) else { return false }
        return press(.collapse, shortcuts: .saved(in: .standard), post: { $0.postToPid(pid) })
    }

    static func copy(pid: pid_t) -> Bool {
        let key = PasteShortcut.currentKey(.copy)
        guard available(pid) else { return false }
        return press(.copy(key), shortcuts: .saved(in: .standard), post: { $0.postToPid(pid) })
    }

    static func paste(pid: pid_t) async -> Bool {
        guard available(pid) else { return false }
        return await PasteShortcut.sendReplacement(to: pid, tag: DictationEditor.editEventTag)
    }

    private static func available(_ pid: pid_t) -> Bool {
        pid > 0 && !Task.isCancelled && !IsSecureEventInputEnabled() && PasteVerification.frontmost(pid)
            && !modifierHeld()
    }

    static func modifierHeld() -> Bool {
        !CGEventSource.flagsState(.hidSystemState).intersection([
            .maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn,
        ]).isEmpty
    }

    /// Ignore modifier changes. Other input invalidates a pending caret restoration
    /// even if it recreates an identical range between two Accessibility reads.
    static func editingInputCount() -> UInt64 {
        let events: [CGEventType] = [
            .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        ]
        return events.reduce(0) {
            $0 + UInt64(CGEventSource.counterForEventType(.hidSystemState, eventType: $1))
        }
    }

    enum Key {
        case extend, extendLeft, collapse
        case copy(CGKeyCode)
    }

    static func press(_ key: Key, shortcuts: CaptureShortcuts, post: (CGEvent) -> Void) -> Bool {
        let code: CGKeyCode
        let flags: CGEventFlags
        let modifiers: ShortcutModifiers
        switch key {
        case .extend:
            (code, flags, modifiers) = (CGKeyCode(kVK_UpArrow), [.maskShift, .maskCommand], [.shift, .command])
        case .extendLeft: (code, flags, modifiers) = (CGKeyCode(kVK_LeftArrow), .maskShift, .shift)
        case .collapse: (code, flags, modifiers) = (CGKeyCode(kVK_RightArrow), [], [])
        case .copy(let mapped): (code, flags, modifiers) = (mapped, .maskCommand, .command)
        }
        let chord = CaptureShortcut.combination(keyCode: code, modifiers: modifiers)
        guard !Task.isCancelled, code != kVK_Return, code != kVK_ANSI_KeypadEnter,
            shortcuts.openHootInput.physical != chord, shortcuts.openHootTask.physical != chord,
            let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: DictationEditor.editEventTag)
            post(event)
        }
        return true
    }
}
