import AppKit
import Carbon.HIToolbox
import Testing

@testable import OpenHootDesktop
@testable import OpenHootPresentation

/// "Use as spoken" and the clicks that belong to the capsule.
@MainActor
struct DictationRestoreTests {
    private let typed = "The first round went well."
    private let spoken = "um so the first round went well"

    private func field(_ before: String) -> NSTextView {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 60))
        view.string = before + typed
        view.setSelectedRange(NSRange(location: (before + typed).utf16.count, length: 0))
        return view
    }

    private func restore(_ view: NSTextView, after before: String) -> DictationRestore {
        DictationRestore(
            id: "one", typed: typed, spoken: spoken,
            editor: .local(view, start: before.utf16.count) { _ in true })
    }

    @Test func onlyTheTypedTextIsReplacedAndHistoryFollows() async {
        let history = OpenHootInputHistory()
        history.record(typed, id: "one", spoken: spoken, seconds: 3)
        let view = field("Notes: ")
        let restore = restore(view, after: "Notes: ")
        #expect(await restore.ready())
        #expect(await restore.replace() == .restored)
        #expect(view.string == "Notes: " + spoken)
        history.revise(id: restore.id, from: restore.typed, to: restore.spoken)
        #expect(history.items.map(\.text) == [spoken] && history.items.first?.seconds == 3)
        #expect(await restore.replace() == .failed, "Never twice")
    }

    @Test(arguments: ["typed on", "moved", "edited", "locked"])
    func aFieldThatChangedIsLeftAlone(_ change: String) async {
        let view = field("")
        let restore = restore(view, after: "")
        switch change {
        case "typed on": view.insertText(" Next", replacementRange: NSRange(location: NSNotFound, length: 0))
        case "moved": view.setSelectedRange(NSRange(location: 3, length: 0))
        case "edited": view.insertText("A", replacementRange: NSRange(location: 0, length: 3))
        default: view.isEditable = false
        }
        let now = view.string
        #expect(await !restore.ready())
        #expect(await restore.replace() == .failed)
        #expect(view.string == now)
    }

    @Test func withoutAnEditorThatCanConfirmTheTextNothingIsTried() async {
        let view = field("")
        var keyboard = DictationEditor.local(view, start: 0) { _ in true }
        keyboard.usesKeyboardVerification = true
        for editor in [nil, keyboard] {
            let restore = DictationRestore(id: "one", typed: typed, spoken: spoken, editor: editor)
            #expect(await !restore.ready())
            #expect(await restore.replace() == .failed)
        }
        let copyOnly = DictationRestore(
            id: "one", typed: typed, spoken: spoken,
            editor: .init(locate: { _, _ in .init(anchor: nil, canReplace: false) }, replace: { _, _ in .uncertain }))
        #expect(await !copyOnly.ready())
        #expect(await copyOnly.replace() == .unconfirmed)
        #expect(view.string == typed)
    }

    private func key(_ code: Int, tag: Int64 = 0) throws -> NSEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true))
        event.setIntegerValueField(.eventSourceUserData, value: tag)
        return try #require(NSEvent(cgEvent: event))
    }

    @Test func anyKeyOrClickOutsideTheCardEndsIt() throws {
        #expect(DictationRestore.touches(try key(kVK_ANSI_A), ownPanel: false))
        #expect(DictationRestore.touches(try key(kVK_ANSI_A), ownPanel: true))
        #expect(!DictationRestore.touches(try key(kVK_Escape), ownPanel: false), "Esc only closes the card")
        #expect(!DictationRestore.touches(try key(kVK_ANSI_V, tag: DictationEditor.editEventTag), ownPanel: false))
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(DictationRestore.touches(click, ownPanel: false))
        #expect(!DictationRestore.touches(click, ownPanel: true), "View and Use as spoken are on the card")
    }

    /// Holding ⌥ and clicking ✓ must finish the dictation, not drop it as an ⌥-click.
    @Test func aClickOnTheCapsuleIsNoPartOfAHeldShortcut() {
        #expect(PanelClick.joined(overPanel: true, sinceClick: 0.02, sinceKey: 60))
        #expect(!PanelClick.joined(overPanel: false, sinceClick: 0.02, sinceKey: 60), "An ⌥-click in an app")
        #expect(!PanelClick.joined(overPanel: true, sinceClick: 60, sinceKey: 0.02), "A symbol typed with ⌥")
        #expect(!PanelClick.joined(overPanel: true, sinceClick: 0.2, sinceKey: 0.02))
        #expect(!PanelClick.joined(overPanel: true, sinceClick: 60, sinceKey: 90), "Something else joined")
    }
}
