import Carbon.HIToolbox
import CoreGraphics
import Testing

@testable import OpenHootDesktop

@MainActor
struct PasteShortcutTests {
    @Test func mapsTheKeyWithCommandHeldAndFallsBackToANSI() {
        let key = PasteShortcut.pasteKey { code, modifiers in
            code == 47 && modifiers == 1 ? UInt16(UInt8(ascii: "v")) : nil
        }
        #expect(key == 47)
        let fallback = PasteShortcut.pasteKey { _, _ in nil }
        #expect(fallback == CGKeyCode(kVK_ANSI_V))
    }

    @Test func oneCompleteChordHoldsCommandAfterReleasingTheMappedKey() async {
        var events: [CGEvent] = []
        var held: Duration?
        let sent = await PasteShortcut.send(
            v: 47, shortcuts: .standard, post: { events.append($0) },
            hold: { duration in
                #expect(events.count == 3)
                held = duration
            })
        #expect(sent)
        #expect(held == .milliseconds(100))
        #expect(events.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
        let command = Int64(kVK_Command)
        #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [command, 47, 47, command])
        #expect(events.map { $0.flags.contains(.maskCommand) } == [true, true, true, false])
    }

    @Test func cancellationStillReleasesTheUnusedCommandKey() async {
        let released = await Task { @MainActor in
            var shortcuts = CaptureShortcuts.standard
            shortcuts.openHootInput = .modifierDoubleTap(keyCode: CGKeyCode(kVK_Command))
            var released = false
            let sent = await PasteShortcut.send(
                v: 47, shortcuts: shortcuts,
                post: { event in
                    if event.type == .keyUp { withUnsafeCurrentTask { $0?.cancel() } }
                    if event.type == .flagsChanged && !event.flags.contains(.maskCommand) {
                        released = event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_RightCommand)
                    }
                })
            return sent && released && Task.isCancelled
        }.value
        #expect(released)
    }

    @Test func aReservedPasteChordCannotActivateACapture() async {
        var shortcuts = CaptureShortcuts.standard
        shortcuts.openHootTask = .combinationDoubleTap(keyCode: 47, modifiers: .command)
        let sent = await PasteShortcut.send(
            v: 47, shortcuts: shortcuts, post: { _ in Issue.record("Unexpected key event") })
        #expect(!sent)
    }

    @Test func bothCommandKeysBoundToCaptureLeaveTheShortcutUnsent() async {
        var shortcuts = CaptureShortcuts.standard
        shortcuts.openHootInput = .modifierTap(keyCode: CGKeyCode(kVK_Command))
        shortcuts.openHootTask = .modifierTap(keyCode: CGKeyCode(kVK_RightCommand))
        let sent = await PasteShortcut.send(
            v: 47, shortcuts: shortcuts, post: { _ in Issue.record("Unexpected key event") })
        #expect(!sent)
    }
}
