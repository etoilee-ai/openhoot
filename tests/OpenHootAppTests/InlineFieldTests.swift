import AppKit
import Carbon.HIToolbox
import Testing

@testable import OpenHootDesktop

struct InlineFieldTests {
    private let start = CFRange(location: 4, length: 0)

    @Test func webDraftTypesOnlyNewWordsAndRevisesItsOwnRange() throws {
        let empty = try #require(InlineField(start: start, text: "", count: 10))
        let first = try #require(empty.webEdit(to: "明天"))
        #expect(first.selection == empty.caret)
        #expect(first.text == "明天")
        let draft = try #require(empty.replacing(with: first.text))
        let append = try #require(draft.webEdit(to: "明天见🌱"))
        #expect(append.selection == draft.caret)
        #expect(append.text == "见🌱")
        let revised = try #require(draft.webEdit(to: "周五见"))
        #expect(revised.selection == draft.range)
        #expect(revised.text == "周五见")
        let cancelled = try #require(draft.webEdit(to: ""))
        #expect(cancelled.selection == draft.range)
        #expect(cancelled.text.isEmpty)
        #expect(empty.webEdit(to: "") == nil)
    }

    @Test func webDraftNeverPressesReturnOrDeletesAtAnEmptyCaret() throws {
        let caret = NSRange(location: 5, length: 0)
        let selected = NSRange(location: 5, length: 2)
        for text in ["send\n", "send\r", "\t", "\u{2028}", "\u{1B}"] {
            #expect(WebTextInput.events(for: text, selection: selected) == nil)
        }
        #expect(WebTextInput.events(for: "", selection: caret) == nil)
        let deletion = try #require(WebTextInput.events(for: "", selection: selected))
        #expect(deletion.first?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Delete))
        let text = "周五见🌱"
        let events = try #require(WebTextInput.events(for: text, selection: caret))
        #expect(events.map(\.type) == [.keyDown, .keyUp])
        for event in events {
            #expect(event.flags.isEmpty)
            #expect(event.getIntegerValueField(.eventSourceUserData) == DictationEditor.editEventTag)
            var bytes = [UniChar](repeating: 0, count: 32)
            var length = 0
            event.keyboardGetUnicodeString(maxStringLength: 32, actualStringLength: &length, unicodeString: &bytes)
            #expect(bytes.prefix(length).elementsEqual(text.utf16))
        }
    }

    @Test func firstWebDraftCanReplaceAPlaceholderWithoutOwningTheSuffix() throws {
        let before = CFRange(location: 17, length: 0)
        let text = "周五见"
        let anchor = try #require(
            PasteVerification.PasteAnchor(
                before: before, originalCount: 22, cursor: CFRange(location: 3, length: 0), count: 8, draft: text))
        let planned = try #require(InlineField(start: before, text: text, count: 25))
        let shifted = try #require(planned.afterPlaceholder(anchor))
        #expect(shifted.range == NSRange(location: 0, length: 3))
        #expect(shifted.count == 8)
        #expect(shifted.replacing(with: "")?.count == 5)
        #expect(InlineField(start: before, text: text, count: 26)?.afterPlaceholder(anchor) == nil)
    }

    @Test func onlyTheDictationShortcutCanBeHeldDuringWebInput() {
        #expect(WebTextInput.permits([], holding: nil))
        #expect(WebTextInput.permits(.option, holding: .standard))
        #expect(!WebTextInput.permits(.option, holding: nil))
        #expect(!WebTextInput.permits([.command, .option], holding: .standard))
        #expect(!WebTextInput.permits(.control, holding: .mouseButton(4)))
        #expect(WebTextInput.permits(.control, holding: .combination(keyCode: 3, modifiers: .control)))
    }

    @Test func anUnboundFieldCannotAcceptADraft() async {
        let check = PasteVerification()
        let origin = TextInsertion.FocusedField(pid: nil, secure: true)
        #expect(await check.prepareInline(pid: -1, origin: origin) == false)
        #expect(await check.updateInline(from: "", to: "sample") == .rejected)
    }

    @Test func insertionRevisionAndCancellationKeepTheSurroundingText() throws {
        let empty = try #require(InlineField(start: start, text: "", count: 12))
        #expect(
            empty.matches(start, selected: false) { _ in
                Issue.record("An empty draft must not read adjacent text")
                return nil
            })
        let draft = try #require(empty.replacing(with: "Hi 🌱"))
        #expect(draft.range == NSRange(location: 4, length: 5))
        #expect(draft.caret == NSRange(location: 9, length: 0))
        #expect(draft.count == 17)
        let revised = try #require(draft.replacing(with: "周五"))
        #expect(revised.range == NSRange(location: 4, length: 2))
        #expect(revised.count == 14)
        let cancelled = try #require(revised.replacing(with: ""))
        #expect(cancelled.count == empty.count)
        #expect(cancelled.caret == empty.caret)
    }

    @Test func onlyTheExactCaretOrRequestedSelectionPermitsReading() throws {
        let draft = try #require(InlineField(start: start, text: "🌱", count: 10))
        let caret = CFRange(location: 6, length: 0)
        let selection = CFRange(location: 4, length: 2)
        func read(_ range: CFRange) -> String? {
            #expect(range.location == 4 && range.length == 2)
            return "🌱"
        }
        #expect(draft.matches(caret, selected: false, read: read))
        #expect(draft.matches(selection, selected: true, read: read))
        for (range, selected) in [(nil, false), (start, false), (selection, false), (caret, true)] {
            #expect(
                !draft.matches(range, selected: selected) { _ in
                    Issue.record("Never read after the caret moves")
                    return nil
                })
        }
    }

    @Test func aCanonicalEquivalentCannotAuthorizeAnEdit() throws {
        let draft = try #require(InlineField(start: start, text: "Å", count: 7))
        let caret = CFRange(location: 5, length: 0)
        #expect(!draft.matches(caret, selected: false) { _ in nil })
        #expect(!draft.matches(caret, selected: false) { _ in "X" })
        #expect(!draft.matches(caret, selected: false) { _ in "\u{212B}" })
    }

    @Test func aSelectionOrInvalidLengthCannotStartAnEdit() throws {
        for point in [nil, CFRange(location: -1, length: 0), CFRange(location: 0, length: 1), start] {
            #expect(InlineField(start: point, text: "", count: 3) == nil)
        }
        #expect(InlineField(start: start, text: "", count: nil) == nil)
        #expect(InlineField(start: start, text: "🌱", count: 5) == nil)
        let full = try #require(InlineField(start: start, text: "", count: NSNotFound - 1))
        #expect(full.replacing(with: "🌱") == nil)
    }
}
