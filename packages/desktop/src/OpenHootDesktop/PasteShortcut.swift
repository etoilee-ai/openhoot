import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Ordinary dictation sends one complete paste chord to the current focus.
@MainActor
enum PasteShortcut {
    static func send() async -> Bool {
        await send(
            v: currentKey(.paste), shortcuts: .saved(in: .standard),
            post: { $0.post(tap: .cghidEventTap) })
    }

    /// Send one paste chord to the verified process. Keep the borrowed text
    /// available for the renderer even if review is cancelled after key-down.
    static func sendReplacement(to pid: pid_t, tag: Int64, holding shortcut: CaptureShortcut? = nil) async -> Bool {
        guard available(pid, holding: shortcut) else { return false }
        let key = currentKey(.paste)
        guard key != kVK_Return, key != kVK_ANSI_KeypadEnter else { return false }
        return await send(
            v: key, shortcuts: .saved(in: .standard),
            post: {
                $0.setIntegerValueField(.eventSourceUserData, value: tag)
                $0.postToPid(pid)
            },
            hold: { duration in
                await Task { try? await Task.sleep(for: duration) }.value
            })
    }

    private static func available(_ pid: pid_t, holding shortcut: CaptureShortcut?) -> Bool {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        return !Task.isCancelled && PasteVerification.frontmost(pid)
            && permits(.init(rawValue: UInt(flags.rawValue)), holding: shortcut)
    }

    /// Push-to-talk can keep its own shortcut held throughout a live paste.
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

    /// Empty pasteboard strings do not reliably remove a selection.
    static func deleteSelection(
        _ selection: NSRange, in pid: pid_t, holding shortcut: CaptureShortcut?, inputs: UInt64
    ) -> Bool {
        guard selection.length > 0, available(pid, holding: shortcut),
            inputs == DictationSelectionKeys.editingInputCount(),
            let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Delete), keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Delete), keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: DictationEditor.editEventTag)
            event.postToPid(pid)
        }
        return true
    }

    static func send(
        v: CGKeyCode, shortcuts: CaptureShortcuts, post: (CGEvent) -> Void,
        hold: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async -> Bool {
        // A global shortcut can intercept our own events. Prefer the unused Command key.
        let bindings = [shortcuts.openHootInput.physical, shortcuts.openHootTask.physical]
        let commands = [CGKeyCode(kVK_Command), CGKeyCode(kVK_RightCommand)]
        guard !Task.isCancelled, !bindings.contains(.combination(keyCode: v, modifiers: .command)),
            let command = commands.first(where: { !bindings.contains(.modifierTap(keyCode: $0)) })
        else { return false }

        // Prepare both releases before pressing anything.
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let press = CGEvent(keyboardEventSource: source, virtualKey: command, keyDown: true),
            let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false),
            let release = CGEvent(keyboardEventSource: source, virtualKey: command, keyDown: false)
        else { return false }
        for event in [press, down, up] {
            event.flags = .maskCommand
            post(event)
        }
        // Some editors poll the modifier state when handling V. Cancellation may shorten
        // this wait but must always release Command.
        await hold(.milliseconds(100))
        release.flags = []
        post(release)
        return true
    }

    enum Command {
        case copy, paste

        var fallback: CGKeyCode { CGKeyCode(self == .copy ? kVK_ANSI_C : kVK_ANSI_V) }
        var character: UniChar { UniChar(UInt8(ascii: self == .copy ? "c" : "v")) }
    }

    static func currentKey(_ command: Command) -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return command.fallback }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return command.fallback }
        let keyboardType = UInt32(LMGetKbdType())
        return withExtendedLifetime((source, data)) {
            UnsafeRawPointer(bytes).withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
                pasteKey(command) { code, modifiers in
                    var state: UInt32 = 0
                    var length = 0
                    var character: UniChar = 0
                    let status = UCKeyTranslate(
                        layout, code, UInt16(kUCKeyActionDisplay), modifiers, keyboardType,
                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &state, 1, &length, &character)
                    return status == noErr && length == 1 ? character : nil
                }
            }
        }
    }

    /// Layouts such as Dvorak and Dvorak-QWERTY ⌘ can differ only while Command is down.
    static func pasteKey(_ command: Command = .paste, translate: (CGKeyCode, UInt32) -> UniChar?) -> CGKeyCode {
        let flags = UInt32(cmdKey >> 8)
        return (0..<128).first { translate($0, flags) == command.character } ?? command.fallback
    }
}
