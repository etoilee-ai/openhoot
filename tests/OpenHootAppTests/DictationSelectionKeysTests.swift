import AppKit
import Carbon.HIToolbox
import Testing

@testable import OpenHootDesktop

@MainActor
struct DictationSelectionKeysTests {
    @Test func selectingToTheStartUsesOneTaggedShortcutRegardlessOfLength() throws {
        var events: [CGEvent] = []
        #expect(DictationSelectionKeys.press(.extend, shortcuts: .standard, post: { events.append($0) }))
        #expect(events.count == 2)
        #expect(events.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_UpArrow) })
        #expect(events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == DictationEditor.editEventTag })
        #expect(events.allSatisfy { $0.flags == [.maskCommand, .maskShift] })
        #expect(events.map(\.type) == [.keyDown, .keyUp])
        let first = try #require(events.first)
        let key = try #require(NSEvent(cgEvent: first))
        #expect(DictationEditor.isReplacement(key))
        let real = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_LeftArrow), keyDown: true))
        let untagged = try #require(NSEvent(cgEvent: real))
        #expect(!DictationEditor.isReplacement(untagged))
    }

    @Test func cancellationDoesNotLeaveAKeyHeld() async {
        let cancelled = await Task { @MainActor in
            var types: [CGEventType] = []
            let success = DictationSelectionKeys.press(
                .extend, shortcuts: .standard,
                post: { event in
                    types.append(event.type)
                    if event.type == .keyDown { withUnsafeCurrentTask { $0?.cancel() } }
                })
            let additional = DictationSelectionKeys.press(
                .collapse, shortcuts: .standard, post: { types.append($0.type) })
            return success && !additional && types == [.keyDown, .keyUp]
        }.value
        #expect(cancelled)
    }

    @Test func copyMapsCommandCAndCollapseUsesUnmodifiedRight() {
        let mapped = PasteShortcut.pasteKey(.copy) { code, modifiers in
            code == 47 && modifiers == 1 ? UInt16(UInt8(ascii: "c")) : nil
        }
        #expect(mapped == 47)
        #expect(PasteShortcut.pasteKey(.copy) { _, _ in nil } == CGKeyCode(kVK_ANSI_C))
        var events: [CGEvent] = []
        #expect(DictationSelectionKeys.press(.copy(mapped), shortcuts: .standard, post: { events.append($0) }))
        #expect(DictationSelectionKeys.press(.collapse, shortcuts: .standard, post: { events.append($0) }))
        let right = Int64(kVK_RightArrow)
        #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [47, 47, right, right])
        #expect(events.map(\.flags) == [.maskCommand, .maskCommand, [], []])
        #expect(events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == DictationEditor.editEventTag })
    }

    @Test func invalidOrConflictingKeysNeverPost() {
        var shortcuts = CaptureShortcuts.standard
        shortcuts.openHootTask = .combinationDoubleTap(keyCode: CGKeyCode(kVK_UpArrow), modifiers: [.command, .shift])
        shortcuts.openHootInput = .combination(keyCode: CGKeyCode(kVK_ANSI_C), modifiers: .command)
        var sent = false
        for key in [kVK_Return, kVK_ANSI_KeypadEnter, kVK_ANSI_C] {
            #expect(
                !DictationSelectionKeys.press(.copy(CGKeyCode(key)), shortcuts: shortcuts, post: { _ in sent = true }))
        }
        #expect(!DictationSelectionKeys.press(.extend, shortcuts: shortcuts, post: { _ in sent = true }))
        #expect(!sent)
    }
}
