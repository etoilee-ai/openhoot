import AppKit
import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import Testing

@testable import OpenHootViews

@MainActor
struct DictationCorrectionStripTests {
    init() {
        // An offscreen NSButton still needs an application to dispatch its action.
        _ = NSApplication.shared
    }

    private func batch() throws -> DictationCorrections {
        let edits = (1...6).map {
            DictationTranscript.AstraReview.Edit(original: "词\($0)", replacement: "字\($0)")
        }
        return try #require(DictationCorrections(original: edits.map(\.original).joined(separator: "，"), edits: edits))
    }

    @Test func oneRowOffersSixRemovableChangesAndOneApproval() throws {
        let edits = try batch()
        var skipped = [Int]()
        var approvals = 0
        let strip = DictationCorrectionStrip(.review(edits, copy: false), maxWidth: 760, language: .chinese) {
            switch $0 {
            case .skip(let id): skipped.append(id)
            case .approve: approvals += 1
            case .undo: Issue.record("Unexpected undo")
            }
        }
        #expect(strip.frame.height == 32)
        #expect(strip.scroll == nil)
        #expect(strip.buttons.count == 7)
        let approval = try #require(strip.buttons.first)
        #expect(approval.title == "替换")
        for button in strip.buttons.dropFirst() { button.performClick(nil) }
        #expect(skipped == edits.changes.map(\.id))
        #expect(approvals == 0)
        approval.performClick(nil)
        #expect(approvals == 1)
    }

    @Test func onlyDirectReplacementWithTheShortcutShowsTab() throws {
        let edits = try batch()
        for language: AppLanguage in [.chinese, .english] {
            func approval(copy: Bool, tab: Bool) throws -> NSButton {
                let strip = DictationCorrectionStrip(
                    .review(edits, copy: copy), maxWidth: 252, language: language, tabEnabled: tab
                ) { _ in }
                return try #require(strip.buttons.first)
            }
            let hint = try approval(copy: false, tab: true)
            let plain = try approval(copy: false, tab: false)
            #expect(hint.title == (language == .chinese ? "替换" : "Replace"))
            #expect(hint.title == plain.title)
            #expect(hint.frame.width > plain.frame.width)
            #expect(hint.accessibilityHelp()?.contains("Tab") == true)
            #expect(plain.accessibilityHelp()?.contains("Tab") != true)
            let copy = try approval(copy: true, tab: true)
            let copyPlain = try approval(copy: true, tab: false)
            #expect(copy.frame.width == copyPlain.frame.width)
            #expect(copy.accessibilityHelp()?.contains("Tab") != true)
        }
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { descendants(type, in: $0) }
    }

    @Test func wholeDraftOffersOneActionWithoutListingOrHighlightingTheParagraphs() throws {
        let original = "Send it to five, sorry, six people."
        let polished = "Send it to six people.\n\n" + String(repeating: "一个很长的段落。", count: 50)
        let draft = try #require(DictationCorrections(original: original, polished: polished))
        #expect(draft.isPolish)
        #expect(draft.revised == polished)
        #expect(draft.wordRanges(applied: false).isEmpty)
        #expect(draft.wordRanges(applied: true).isEmpty)
        #expect(DictationCorrections(original: original, polished: original) == nil)
        #expect(DictationCorrections(original: original, polished: " \n") == nil)
        for copy in [false, true] {
            let strip = DictationCorrectionStrip(
                .review(draft, copy: copy), maxWidth: 192, language: .english, tabEnabled: true
            ) { _ in }
            let label = try #require(descendants(NSTextField.self, in: strip).first)
            let action = try #require(strip.buttons.first)
            #expect(strip.accessibilityLabel() == "Revision")
            #expect(strip.buttons.count == 1 && strip.scroll == nil)
            #expect(strip.frame.width <= 192 && strip.bounds.contains(action.frame))
            #expect(action.title == (copy ? "Copy revision" : "Replace"))
            #expect(label.frame.maxX < action.frame.minX)
            #expect(label.toolTip == polished)
            #expect(label.stringValue.hasPrefix("Send it to six people."))
            #expect(!label.stringValue.contains("\n"))
        }
    }

    @Test func polishedWordsShowBeforeAndAfterWithOneFixedUndoEvenWithoutPasteReceipt() throws {
        let batch = try #require(
            DictationCorrections(
                original: "嗯，发给 Ray Cast 和 OpenHud 的团队。", polished: "发给 Raycast 和 OpenHoot 的团队。")
        ).forConfirmation()
        for confirmed in [true, false] {
            let strip = DictationCorrectionStrip(
                .applied(batch, confirmed: confirmed), maxWidth: 192, language: .chinese
            ) { _ in }
            let labels = descendants(NSTextField.self, in: strip)
            #expect(labels.map(\.stringValue) == ["Ray Cast → Raycast", "OpenHud → OpenHoot"])
            for label in labels {
                let text = label.attributedStringValue
                #expect(text.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) != nil)
                #expect(text.attribute(.strikethroughStyle, at: text.length - 1, effectiveRange: nil) == nil)
            }
            #expect(strip.accessibilityLabel() == (confirmed ? "已替换" : "撤销修改"))
            let viewport = try #require(strip.scroll)
            #expect(strip.buttons.map(\.title) == ["撤销"])
            let undo = try #require(strip.buttons.first)
            #expect(viewport.frame.maxX <= undo.frame.minX && strip.bounds.contains(undo.frame))
        }
    }

    @Test func previewAndConfirmationShowOnlyIncludedPairsAndOneUndo() throws {
        var edits = try batch()
        edits.exclude(1)
        let pairs = edits.changes.map { "\($0.original) → \($0.replacement)" }
        for language: AppLanguage in [.chinese, .english] {
            let preview = DictationCorrectionStrip(.preview(edits), maxWidth: 760, language: language, tabEnabled: true)
            {
                _ in Issue.record("The preview is passive")
            }
            #expect(preview.buttons.isEmpty)
            #expect(descendants(NSButton.self, in: preview).isEmpty)
            #expect(preview.accessibilityLabel() == (language == .chinese ? "即将替换" : "Upcoming replacements"))
            preview.markUnlocatedWords(except: [0])
            #expect(preview.originalMarks[0]?.isHidden == true)
            #expect(preview.originalMarks[1] == nil)
            #expect(preview.originalMarks[2]?.isHidden == false)
            var undos = 0
            let applied = DictationCorrectionStrip(.applied(edits), maxWidth: 760, language: language, tabEnabled: true)
            {
                if case .undo = $0 { undos += 1 } else { Issue.record("Only undo is available") }
            }
            #expect(applied.accessibilityLabel() == (language == .chinese ? "已替换" : "Replaced"))
            #expect(applied.frame.size == preview.frame.size)
            #expect(applied.frame.height == 32)
            #expect(applied.scroll == nil && preview.scroll == nil)
            let before = descendants(NSTextField.self, in: preview)
            let after = descendants(NSTextField.self, in: applied)
            #expect(before.map(\.stringValue) == pairs)
            #expect(after.map(\.stringValue) == pairs)
            #expect(before.map(\.frame) == after.map(\.frame))
            for label in before {
                #expect(label.attributedStringValue.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) == nil)
            }
            for label in after {
                let text = label.attributedStringValue
                let strike = text.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) as? Int
                #expect(strike == NSUnderlineStyle.single.rawValue)
                #expect(text.attribute(.strikethroughStyle, at: text.length - 1, effectiveRange: nil) == nil)
            }
            #expect(descendants(NSButton.self, in: applied).count == 1)
            let undo = try #require(applied.buttons.first)
            #expect(undo.title == (language == .chinese ? "撤销" : "Undo"))
            #expect(undo.accessibilityLabel() == undo.title)
            #expect(undo.accessibilityHelp()?.contains("Tab") != true)
            undo.performClick(nil)
            #expect(undos == 1)
        }
    }

    @Test func narrowPreviewPreservesScrollPositionAndFixedUndoWithoutPagingButtons() throws {
        let edits = try batch()
        let preview = DictationCorrectionStrip(.preview(edits), maxWidth: 192, language: .english) { _ in }
        let viewport = try #require(preview.scroll)
        let row = try #require(viewport.documentView)
        #expect(descendants(NSButton.self, in: preview).isEmpty)
        for vertical in [true, false] {
            row.scroll(NSPoint(x: 48, y: 0))
            let wheel = try #require(
                CGEvent(
                    scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                    wheel1: vertical ? 20 : 0, wheel2: vertical ? 0 : 20, wheel3: 0))
            let event = try #require(NSEvent(cgEvent: wheel))
            let previous = viewport.documentVisibleRect.minX
            viewport.scrollWheel(with: event)
            #expect(viewport.documentVisibleRect.minX != previous)
        }
        row.scroll(NSPoint(x: row.frame.width - viewport.frame.width, y: 0))
        let offset = viewport.documentVisibleRect.minX
        #expect(offset > 0)
        let applied = DictationCorrectionStrip(
            .applied(edits), maxWidth: 192, language: .english, scrollOffset: offset
        ) { _ in }
        let confirmed = try #require(applied.scroll)
        let undo = try #require(applied.buttons.first)
        #expect(applied.frame.width <= 192 && applied.frame.height == 32)
        #expect(applied.frame == preview.frame)
        #expect(viewport.frame == confirmed.frame)
        #expect(confirmed.documentVisibleRect.minX == offset)
        #expect(descendants(NSButton.self, in: applied).count == 1)
        #expect(applied.bounds.contains(undo.frame))
        #expect(confirmed.frame.maxX <= undo.frame.minX)
        let last = try #require(descendants(NSTextField.self, in: applied).last)
        #expect(confirmed.documentVisibleRect.contains(last.frame))
    }

    @Test func hoveringThePairOrItsKeepButtonTracksTheOriginalIdAcrossScrollAndRemoval() throws {
        var edits = try batch()
        edits.exclude(1)
        var highlighted = [Int?]()
        let strip = DictationCorrectionStrip(
            .review(edits, copy: false), maxWidth: 252, language: .chinese, tabEnabled: true,
            hovered: { highlighted.append($0) }, clicked: { _ in })
        let viewport = try #require(strip.scroll)
        let words = try #require(viewport.documentView)
        let window = NSWindow(contentRect: strip.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = strip
        func move(_ x: CGFloat) throws {
            let location = strip.convert(CGPoint(x: x, y: strip.bounds.midY), to: nil)
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .mouseMoved, location: location, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            strip.mouseMoved(with: event)
        }
        let x = viewport.frame.minX + 12
        try move(x)
        try move(x + 1)
        #expect(highlighted == [0])
        let second = strip.buttons[2]
        words.scroll(NSPoint(x: second.frame.minX, y: 0))
        #expect(highlighted == [0, 2])
        try move(strip.buttons[0].frame.midX)
        #expect(highlighted == [0, 2, nil])
        try move(x)
        second.performClick(nil)
        #expect(highlighted == [0, 2, nil, 2, nil])
    }

    @Test func overflowPagesReachEveryKeepButtonAndPreserveOffsetAfterExclusion() throws {
        var edits = try batch()
        let strip = DictationCorrectionStrip(.review(edits, copy: true), maxWidth: 252, language: .english) { _ in }
        let viewport = try #require(strip.scroll)
        let approve = try #require(strip.buttons.first)
        let fixed = approve.frame
        #expect(approve.title == "Copy revision")
        let forward = try #require(strip.subviews.compactMap { $0 as? NSButton }.first { $0.title == "›" })
        var seen = Set<Int>()
        for _ in 0..<24 {
            let rect = viewport.documentVisibleRect
            for (index, button) in strip.buttons.dropFirst().enumerated() where rect.contains(button.frame) {
                seen.insert(index)
            }
            forward.performClick(nil)
            if viewport.documentVisibleRect.minX == rect.minX { break }
        }
        #expect(seen == Set(0..<6))
        #expect(strip.bounds.contains(fixed))
        #expect(approve.frame == fixed)
        edits.exclude(5)
        let remaining = DictationCorrectionStrip(
            .review(edits, copy: true), maxWidth: 252, language: .english,
            scrollOffset: viewport.documentVisibleRect.minX
        ) { _ in }
        let last = try #require(remaining.buttons.last)
        let visible = try #require(remaining.scroll?.documentVisibleRect)
        #expect(visible.minX > 0)
        #expect(visible.contains(last.frame))
    }

    @Test func longChangePansWithoutClippingTheActionOnANarrowDisplay() throws {
        let term = String(repeating: "Word", count: 20)
        let edits = try #require(
            DictationCorrections(original: term, edits: [.init(original: term, replacement: "Word")]))
        let strip = DictationCorrectionStrip(.review(edits, copy: true), maxWidth: 192, language: .english) { _ in }
        let viewport = try #require(strip.scroll)
        let approval = try #require(strip.buttons.first)
        let keep = try #require(strip.buttons.last)
        #expect(strip.frame.width <= 192)
        #expect(strip.bounds.contains(approval.frame))
        #expect(viewport.frame.maxX < approval.frame.minX)
        let next = try #require(strip.subviews.compactMap { $0 as? NSButton }.first { $0.title == "›" })
        for _ in 0..<64 {
            if viewport.documentVisibleRect.contains(keep.frame) { break }
            next.performClick(nil)
        }
        #expect(viewport.documentVisibleRect.contains(keep.frame))
    }
}
