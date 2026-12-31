import AppKit
import Testing

@testable import OpenHootDesktop

@MainActor
struct DictationCaretTests {
    private let screens = [
        CGRect(x: 0, y: 0, width: 1440, height: 900),
        CGRect(x: -1200, y: 900, width: 1200, height: 760),
        CGRect(x: 0, y: -800, width: 1280, height: 800),
    ]

    @Test func accessibilityUsesOneOriginAcrossDisplays() {
        let above = CGRect(x: -250, y: -200, width: 0, height: 18)
        let below = CGRect(x: 110, y: 1000, width: 2, height: 22)
        #expect(
            DictationCaret.visibleRect(above, accessibility: true, screens: screens)
                == CGRect(x: -250, y: 1082, width: 1, height: 18))
        #expect(
            DictationCaret.visibleRect(below, accessibility: true, screens: screens)
                == CGRect(x: 110, y: -122, width: 2, height: 22))
        let local = CGRect(x: -250, y: 1082, width: 1, height: 18)
        #expect(DictationCaret.visibleRect(local, accessibility: false, screens: screens) == local)
    }

    @Test func invalidOrOffscreenBoundsDoNotAnchorThePreview() {
        for box in [
            CGRect.zero, .null, .infinite,
            CGRect(x: CGFloat.nan, y: 100, width: 1, height: 16),
            CGRect(x: 30, y: 100, width: 1, height: -16),
            CGRect(x: 30, y: 100, width: 400, height: 30),
            CGRect(x: -30, y: 100, width: 1, height: 16),
        ] {
            #expect(DictationCaret.visibleRect(box, accessibility: true, screens: screens) == nil)
        }
    }

    @Test func ordinaryCaretAsksOnlyForTheCollapsedRange() {
        let box = CGRect(x: 45, y: 85, width: 0, height: 16)
        let result = DictationCaret.insertionBounds(CFRange(location: 7, length: 0), ranges: nil, count: 7) {
            #expect($0 == NSRange(location: 7, length: 0))
            return box
        }
        #expect(result == box)
    }

    @Test func markerBoundsRequireASingleCaretAndMissingDirectBounds() {
        let caret = CFRange(location: 3, length: 0)
        let box = CGRect(x: 24, y: 32, width: 0, height: 18)
        var reads = 0
        func marker() -> CGRect? {
            reads += 1
            return box
        }
        let direct = DictationCaret.insertionBounds(caret, ranges: 1, count: 4, marker: marker) { _ in box }
        let multiple = DictationCaret.insertionBounds(caret, ranges: 2, count: 4, marker: marker) { _ in nil }
        #expect(direct == box && multiple == nil && reads == 0)
        let fallback = DictationCaret.insertionBounds(caret, ranges: 1, count: 4, marker: marker) { _ in .zero }
        #expect(fallback == box && reads == 1)
    }

    @Test func emptyRichParagraphCanExposeOnlyTheNewlineBounds() {
        let selection = CFRange(location: 0, length: 0)
        let box = CGRect(x: 80, y: 20, width: 1, height: 14)
        let result = DictationCaret.insertionBounds(selection, ranges: 1, count: 1) { range in
            range == NSRange(location: 0, length: 1) ? box : .zero
        }
        #expect(result == box)
        let glyph = DictationCaret.insertionBounds(selection, ranges: 1, count: 1) { range in
            range.length == 1 ? CGRect(x: 80, y: 20, width: 10, height: 14) : nil
        }
        #expect(glyph == nil)
    }

    @Test func emptyEditorUsesItsSingleParagraphWhenMarkerCoversTheField() {
        let editor = CGRect(x: 300, y: 500, width: 640, height: 40)
        let firstLine = CGRect(x: 308, y: 504, width: 624, height: 20)
        let origin = CFRange(location: 0, length: 0)
        func locate(_ count: Int?, _ line: CGRect, _ caret: CFRange) -> CGRect? {
            DictationCaret.insertionBounds(
                caret, ranges: 1, count: count, marker: { editor },
                emptyLine: { (editor, line) }, bounds: { _ in .zero })
        }
        let expected = CGRect(x: 308, y: 504, width: 1, height: 20)
        #expect(locate(1, firstLine, origin) == expected)
        #expect(locate(0, firstLine, origin) == expected)
        #expect(locate(nil, firstLine, origin) == nil)
        #expect(locate(2, firstLine, origin) == nil)
        #expect(locate(1, firstLine, CFRange(location: 1, length: 0)) == nil)
        #expect(locate(1, firstLine, CFRange(location: 0, length: 1)) == nil)
        #expect(locate(1, firstLine.offsetBy(dx: 40, dy: 0), origin) == nil)
        #expect(locate(1, .zero, origin) == nil)
    }

    @Test func selectionsAndOutOfRangeOffsetsNeverRequestBounds() {
        for (location, length, ranges) in [(0, 2, 1), (1, 0, 2), (0, 0, 0), (4, 0, 1), (-1, 0, 1), (NSNotFound, 0, 1)] {
            let selection = CFRange(location: location, length: length)
            let result = DictationCaret.insertionBounds(selection, ranges: ranges, count: 3) { _ in
                Issue.record("Only a single valid insertion point has bounds.")
                return nil
            }
            #expect(result == nil)
        }
    }

    @Test func absentCaptureCannotFollowANewFocus() async {
        let origin = CaptureOrigin(pid: nil, field: Task { TextInsertion.FocusedField(pid: nil, secure: false) })
        let caret = DictationCaret(origin: origin)
        #expect(await caret.rect() == nil)
    }
}
