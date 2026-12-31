import AppKit
import Carbon.HIToolbox
import Testing

@testable import OpenHootDesktop

struct InlineFieldTests {
    private let start = CFRange(location: 4, length: 0)

    @Test func pasteAppendsOnlyNewWordsAndRevisesItsOwnRange() throws {
        let empty = try #require(InlineField(start: start, text: "", count: 10))
        let first = try #require(empty.edit(to: "明天"))
        #expect(first.selection == empty.caret)
        #expect(first.text == "明天")
        let draft = try #require(empty.replacing(with: first.text))
        let append = try #require(draft.edit(to: "明天见🌱"))
        #expect(append.selection == draft.caret)
        #expect(append.text == "见🌱")
        let revised = try #require(draft.edit(to: "周五见"))
        #expect(revised.selection == draft.range)
        #expect(revised.text == "周五见")
        let cancelled = try #require(draft.edit(to: ""))
        #expect(cancelled.selection == draft.range)
        #expect(cancelled.text.isEmpty)
        #expect(empty.edit(to: "") == nil)
    }

    @Test func paragraphBreaksTravelInThePaste() throws {
        let draft = try #require(InlineField(start: start, text: "明天", count: 10))
        let edit = try #require(draft.edit(to: "明天\n\n周五"))
        #expect(edit.selection == draft.caret)
        #expect(edit.text == "\n\n周五")
        let replacement = try #require(draft.edit(to: "这周\r\n周五"))
        #expect(replacement.selection == draft.range)
        #expect(replacement.text == "这周\r\n周五")
    }

    @Test func firstPasteCanConsumeTheOnlyEmptyLineAndRestoreItOnClear() throws {
        // An empty contenteditable paragraph reports one newline at caret zero.
        let start = CFRange(location: 0, length: 0)
        let empty = try #require(InlineField(start: start, text: "", count: 1))
        let first = try #require(empty.replacing(with: "周五见。"))
        let caret = CFRange(location: 4, length: 0)
        let draft = try #require(
            first.afterFirstPaste(cursor: caret, count: 4) { range in
                #expect(range.location == 0 && range.length == 4)
                return "周五见。"
            })
        #expect(draft.count == 4)
        #expect(draft.edit(to: "周五见。今天下午")?.text == "今天下午")
        let grown = try #require(draft.replacing(with: "周五见。今天下午"))
        #expect(grown.count == 8)
        #expect(grown.edit(to: "今天下午三点。")?.selection == NSRange(location: 0, length: 8))
        let final = try #require(grown.replacing(with: "今天下午三点。"))
        #expect(final.count == 7)
        let cleared = try #require(final.replacing(with: ""))
        #expect(cleared.count == 1)
        #expect(cleared.caret == empty.caret)
        #expect(cleared.replacing(with: "再来")?.count == 2)
    }

    @Test func anEmptyLineCannotExcuseAChangedDraftOrAnUnrelatedMissingCharacter() throws {
        let start = CFRange(location: 0, length: 0)
        let caret = CFRange(location: 4, length: 0)
        let first = try #require(InlineField(start: start, text: "周五见。", count: 5))
        #expect(first.afterFirstPaste(cursor: caret, count: 4) { _ in "周四见。" } == nil)
        #expect(first.afterFirstPaste(cursor: caret, count: 4) { _ in nil } == nil)
        let selected = CFRange(location: 0, length: 4)
        #expect(first.afterFirstPaste(cursor: selected, count: 4) { _ in "周五见。" } == nil)
        let suffix = try #require(first.afterFirstPaste(cursor: caret, count: 5) { _ in "周五见。" })
        #expect(suffix.replacing(with: "再来")?.count == 3)
        let other = try #require(InlineField(start: start, text: "周五见。", count: 6))
        #expect(other.afterFirstPaste(cursor: caret, count: 5) { _ in "周五见。" } == nil)
    }

    @Test func firstPasteReanchorsAfterPlaceholderOrMarkerMoves() throws {
        let before = CFRange(location: 17, length: 0)
        let planned = try #require(InlineField(start: before, text: "周五见", count: 25))
        for (location, count) in [(0, 8), (16, 25), (17, 25)] {
            let caret = CFRange(location: location + 3, length: 0)
            let draft = try #require(
                planned.afterFirstPaste(cursor: caret, count: count) { range in
                    #expect(range.location == location && range.length == 3)
                    return "周五见"
                })
            #expect(draft.range == NSRange(location: location, length: 3))
            #expect(draft.count == count)
            #expect(draft.replacing(with: "")?.count == count - 3)
            #expect(draft.edit(to: "周五见面")?.selection == draft.caret)
            #expect(draft.edit(to: "周四见面")?.selection == draft.range)
            #expect(planned.afterFirstPaste(cursor: caret, count: count) { _ in "周三见" } == nil)
            #expect(planned.afterFirstPaste(cursor: caret, count: count) { _ in nil } == nil)
        }
        let expected = CFRange(location: 20, length: 0)
        #expect(planned.afterFirstPaste(cursor: expected, count: 22) { _ in "周五见" } == nil)
        let moved = CFRange(location: 19, length: 0)
        #expect(planned.afterFirstPaste(cursor: moved, count: 24) { _ in "周五见" } == nil)
        let repeated = try #require(InlineField(start: before, text: "哈哈哈", count: 25))
        #expect(repeated.afterFirstPaste(cursor: moved, count: 25) { _ in "哈哈哈" } == nil)
    }

    @MainActor @Test func onlyTheDictationShortcutCanBeHeldDuringLivePaste() {
        #expect(PasteShortcut.permits([], holding: nil))
        #expect(PasteShortcut.permits(.option, holding: .standard))
        #expect(!PasteShortcut.permits(.option, holding: nil))
        #expect(!PasteShortcut.permits(.shift, holding: .standard))
        #expect(!PasteShortcut.permits([.command, .option], holding: .standard))
        #expect(!PasteShortcut.permits(.control, holding: .mouseButton(4)))
        #expect(PasteShortcut.permits(.control, holding: .combination(keyCode: 3, modifiers: .control)))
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
