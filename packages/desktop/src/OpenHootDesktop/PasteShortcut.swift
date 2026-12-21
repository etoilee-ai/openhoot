import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Ordinary dictation sends one complete paste chord to the current focus.
@MainActor
enum PasteShortcut {
    static func send() async -> Bool {
        await send(
            v: currentPasteKey(), shortcuts: .saved(in: .standard),
            post: { $0.post(tap: .cghidEventTap) })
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

    private static func currentPasteKey() -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return CGKeyCode(kVK_ANSI_V) }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return CGKeyCode(kVK_ANSI_V) }
        let keyboardType = UInt32(LMGetKbdType())
        return withExtendedLifetime((source, data)) {
            UnsafeRawPointer(bytes).withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
                pasteKey { code, modifiers in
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
    static func pasteKey(translate: (CGKeyCode, UInt32) -> UniChar?) -> CGKeyCode {
        let command = UInt32(cmdKey >> 8)
        return (0..<128).first { translate($0, command) == UniChar(UInt8(ascii: "v")) } ?? CGKeyCode(kVK_ANSI_V)
    }
}
