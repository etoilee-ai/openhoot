import AppKit
import Testing

@testable import OpenHootDesktop

@MainActor
struct DictationHighlightBoundsTests {
    private let field = CGRect(x: 10, y: 20, width: 420, height: 100)

    @Test func mapsOnlyWholeWordsInsideVerifiedTextRuns() throws {
        let prefix = "🦉 用 ".utf16.count
        let layout = try #require(
            DictationTextRuns(
                length: prefix + 9,
                runs: [
                    ("lead", NSRange(location: 0, length: prefix)),
                    ("word", NSRange(location: prefix, length: 7)),
                    ("end", NSRange(location: prefix + 7, length: 2)),
                ]))
        let (leaf, span) = try #require(layout.locate(NSRange(location: prefix, length: 7)))
        #expect(leaf == "word" && span == NSRange(location: 0, length: 7))
        #expect(layout.locate(NSRange(location: prefix + 6, length: 1))?.1.location == 6)
        for range in [
            NSRange(location: prefix - 1, length: 2), NSRange(location: prefix + 6, length: 2),
            NSRange(location: prefix + 9, length: 1), NSRange(location: 0, length: 0),
            NSRange(location: NSNotFound, length: 1), NSRange(location: -1, length: 1),
            NSRange(location: prefix, length: Int.max),
        ] {
            #expect(layout.locate(range) == nil)
        }
    }

    @Test func rejectsIncompleteOrAmbiguousTextRuns() {
        for (position, length) in [(2, 4), (3, 2), (4, 2), (3, 0), (3, -1), (3, Int.max)] {
            let layout = DictationTextRuns(
                length: 6,
                runs: [
                    (0, NSRange(location: 0, length: 3)), (1, NSRange(location: position, length: length)),
                ])
            #expect(layout == nil)
        }
        #expect(DictationTextRuns<Int>(length: 0, runs: []) == nil)
    }

    @Test func clipsSubpointRoundingAndKeepsCompletedWordsWhenLaterQueriesFail() {
        let ranges = [2: NSRange(location: 2, length: 1), 4: NSRange(location: 0, length: 1)]
        let box = CGRect(x: field.minX - 0.5, y: field.minY, width: 16, height: 16)
        var calls = 0
        let found = DictationEditor.highlightRectangles("文 字", start: 0, ranges: ranges, field: field) { _ in
            calls += 1
            return calls == 1 ? box : nil
        }
        #expect(found == [4: box.intersection(field)])
        let outside = DictationEditor.highlightRectangles("文 字", start: 0, ranges: ranges, field: field) { _ in
            box.offsetBy(dx: -2, dy: 0)
        }
        #expect(outside.isEmpty)
    }

    @Test func mapsTheDraftAndRevisionIndependentlyWithoutMovingTheCaret() async throws {
        let window = NSWindow(contentRect: field, styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }
        let view = NSTextView(frame: CGRect(origin: .zero, size: field.size))
        window.contentView?.addSubview(view)
        let prefix = "👩‍💻 "
        let original = "用 Runecast 打开文件。"
        let revised = "用 Raycast 打开文件。"
        view.font = .systemFont(ofSize: 15)
        view.string = prefix + original
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        let editor = DictationEditor.local(view, start: prefix.utf16.count) { _ in true }
        let placement = try #require(await editor.locate(original, revised))
        #expect(placement.targetPID == ProcessInfo.processInfo.processIdentifier)
        for (text, word) in [(original, "Runecast"), (revised, "Raycast")] {
            if text == revised {
                let result = await editor.replace(original, revised)
                #expect(result == .changed)
            }
            let ranges = [4: (text as NSString).range(of: word), 9: (text as NSString).range(of: "文件")]
            let caret = view.selectedRange()
            let words = await editor.highlightBounds(text, ranges)
            #expect(words.count == 2)
            for (id, offset) in ranges {
                let span = NSRange(location: prefix.utf16.count + offset.location, length: offset.length)
                let exact = view.firstRect(forCharacterRange: span, actualRange: nil)
                #expect(words[id] == exact)
            }
            #expect(view.selectedRange() == caret)
            #expect(view.string == prefix + text)
        }
        let ranges = [4: (revised as NSString).range(of: "Raycast")]
        let inactive = DictationEditor.local(view, start: prefix.utf16.count) { _ in false }
        #expect(await inactive.highlightBounds(revised, ranges).isEmpty)
        #expect(await editor.highlightBounds("用 Maycast 打开文件。", ranges).isEmpty)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(await editor.highlightBounds(revised, ranges).isEmpty)
    }

    @Test func rejectsMalformedOffsetsAndPartialCharactersBeforeAskingForGeometry() {
        let text = "👩‍💻x\ny"
        let ranges = [
            0: NSRange(location: 0, length: 0), 1: NSRange(location: NSNotFound, length: 1),
            2: NSRange(location: 0, length: 2), 3: NSRange(location: 2, length: 3),
            4: NSRange(location: 6, length: Int.max), 5: NSRange(location: 0, length: text.utf16.count),
        ]
        for start in [0, -1, Int.max] {
            let result = DictationEditor.highlightRectangles(text, start: start, ranges: ranges, field: field) { _ in
                Issue.record("Invalid ranges must never be queried")
                return nil
            }
            #expect(result.isEmpty)
        }
    }

    @Test func rejectsUnreliableGeometryWithoutDroppingUnrelatedWords() {
        let word = CGRect(x: 40, y: 60, width: 32, height: 16)
        let first = CGRect(x: 40, y: 60, width: 8, height: 16)
        let last = CGRect(x: 64, y: 60, width: 8, height: 16)
        let other = CGRect(x: 80, y: 60, width: 16, height: 16)
        func boxes(_ whole: CGRect?, _ left: CGRect?, _ right: CGRect?, _ single: CGRect) -> [Int: CGRect] {
            DictationEditor.highlightRectangles(
                "Word 词", start: 10, ranges: [3: NSRange(location: 0, length: 4), 8: NSRange(location: 5, length: 1)],
                field: field
            ) { range in
                switch (range.location, range.length) {
                case (10, 4): whole
                case (10, 1): left
                case (13, 1): right
                case (15, 1): single
                default: nil
                }
            }
        }
        #expect(boxes(word, first, last, other) == [3: word, 8: other])
        #expect(boxes(word, first, last, first).isEmpty)
        #expect(boxes(word, first, last, field) == [3: word])
        let caret = CGRect(x: 80, y: 60, width: 1, height: 16)
        #expect(boxes(word, first, last, caret) == [3: word])
        #expect(boxes(word, word, word, other) == [8: other])
        #expect(boxes(word, first, last.offsetBy(dx: 0, dy: -16), other) == [8: other])
        #expect(boxes(word, first, nil, other) == [8: other])
        for bad in [field, .zero, .infinite, .null, word.offsetBy(dx: 0, dy: -56), word.offsetBy(dx: 8, dy: 0)] {
            #expect(boxes(bad, first, last, other) == [8: other])
        }
    }
}
