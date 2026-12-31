import AppKit
import Testing

@testable import OpenHootDesktop

struct InlineFieldTests {
    private let start = CFRange(location: 4, length: 0)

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
