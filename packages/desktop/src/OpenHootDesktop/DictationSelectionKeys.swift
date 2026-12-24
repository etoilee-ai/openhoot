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
            && CGEventSource.flagsState(.hidSystemState).intersection([
                .maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn,
            ]).isEmpty
    }

    enum Key {
        case extend, collapse
        case copy(CGKeyCode)
    }

    static func press(_ key: Key, shortcuts: CaptureShortcuts, post: (CGEvent) -> Void) -> Bool {
        let code: CGKeyCode
        let flags: CGEventFlags
        let modifiers: ShortcutModifiers
        switch key {
        case .extend:
            (code, flags, modifiers) = (CGKeyCode(kVK_UpArrow), [.maskShift, .maskCommand], [.shift, .command])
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
