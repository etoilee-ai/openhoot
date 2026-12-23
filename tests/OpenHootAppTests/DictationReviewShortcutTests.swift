import AppKit
import Carbon.HIToolbox
import Testing

@testable import OpenHootDesktop

@MainActor
struct DictationReviewShortcutTests {
    typealias Press = DictationReviewShortcut.Press

    @Test func onlyAPlainFreshTabCanApprove() {
        for flags: NSEvent.ModifierFlags in [
            .shift, .control, .option, .command, .function, .numericPad, .help, [.control, .option],
        ] {
            var key = Press()
            #expect(key.route(down: true, flags: flags, repeated: false, armed: true) == .pass)
            #expect(key.route(down: false, flags: [], repeated: false, armed: true) == .pass)
            #expect(!key.held)
        }
        var key = Press()
        #expect(key.route(down: true, flags: [], repeated: true, armed: true) == .pass)
        #expect(key.route(down: false, flags: [], repeated: false, armed: true) == .pass)
        #expect(key.route(down: true, flags: [], repeated: false, armed: false) == .pass)
        #expect(key.route(down: true, flags: .capsLock, repeated: false, armed: true) == .approve)
    }

    @Test func closingDuringApprovalConsumesOnlyTheRemainderOfThatPress() {
        var key = Press()
        #expect(key.route(down: true, flags: [], repeated: false, armed: true) == .approve)
        for _ in 0..<4 {
            #expect(key.route(down: true, flags: [], repeated: true, armed: false) == .consume)
        }
        #expect(key.held)
        #expect(key.route(down: false, flags: .shift, repeated: false, armed: false) == .release)
        #expect(!key.held)
        #expect(key.route(down: true, flags: [], repeated: false, armed: false) == .pass)
        #expect(key.route(down: false, flags: [], repeated: false, armed: false) == .pass)
    }

    @Test func missingTargetNeverClaimsTab() throws {
        let shortcut = DictationReviewShortcut()
        for pid: pid_t? in [nil, 0, -1] {
            let installed = shortcut.start(targetPID: pid) { Issue.record("Unexpected approval") }
            #expect(!installed)
        }
        for keyCode in [kVK_Tab, kVK_Return] {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: 0,
                    context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                    keyCode: UInt16(keyCode)))
            #expect(!shortcut.owns(event))
        }
        shortcut.stop()
        shortcut.stop()
    }
}
