import AppKit
import OpenHootInterface
import SwiftUI
import Testing

@testable import OpenHootViews

@Suite @MainActor
struct DictationCursorTests {
    private let screen = CGRect(x: 0, y: 70, width: 1_440, height: 800)

    private func box(_ mouse: CGPoint, in area: CGRect, avoiding bar: CGRect = .null) -> CGRect {
        let margin = DictationCursorText.margin
        let size = CGSize(width: 190 + 2 * margin, height: 30 + 2 * margin)
        return DictationCursorWindow.frame(for: size, by: mouse, in: area, avoiding: bar)
            .insetBy(dx: margin, dy: margin)
    }

    @Test func movesWithThePointerAndFlipsAtTheEdges() {
        let first = box(CGPoint(x: 200, y: 500), in: screen)
        #expect(first.minX == 218 && first.maxY == 492)
        #expect(box(CGPoint(x: 230, y: 540), in: screen) == first.offsetBy(dx: 30, dy: 40))
        let right = box(CGPoint(x: 1400, y: 500), in: screen)
        #expect(right.maxX < 1400 && right.maxY == first.maxY)
        let low = box(CGPoint(x: 200, y: 75), in: screen)
        #expect(low.minY > 75)
    }

    @Test func staysOnThePointersDisplayIncludingTheDockAndMenuBar() {
        for area in [screen, screen.offsetBy(dx: -1440, dy: -600)] {
            for x in [area.minX - 70, area.minX, area.midX, area.maxX, area.maxX + 70] {
                for y in [area.minY - 70, area.minY, area.midY, area.maxY + 24] {
                    let mouse = CGPoint(x: x, y: y)
                    let draft = box(mouse, in: area)
                    #expect(area.contains(draft))
                    #expect(!draft.contains(mouse))
                }
            }
        }
    }

    @Test func clearsTheWaveformEvenAtTheVeryBottom() {
        let bar = CGRect(x: 554, y: 74, width: 332, height: 64)
        for y in [70, 100, 150, 170] {
            let draft = box(CGPoint(x: 720, y: CGFloat(y)), in: screen, avoiding: bar)
            #expect(draft.minY > bar.maxY)
            #expect(screen.contains(draft))
        }
        let lowerDisplay = screen.offsetBy(dx: 0, dy: -900)
        let mouse = CGPoint(x: 720, y: lowerDisplay.minY + 4)
        #expect(box(mouse, in: lowerDisplay, avoiding: bar) == box(mouse, in: lowerDisplay))
    }

    @Test func theWindowFitsShortWordsAndBoundsLongDraftsToOneLine() throws {
        let host = NSHostingView(rootView: DictationCursorText(caption: "Hello"))
        let short = host.fittingSize
        #expect(short.width < 120)
        #expect(short.height == 30 + 2 * DictationCursorText.margin)
        let panel = DictationBarController.overlay(size: short)
        #expect(panel.ignoresMouseEvents && panel.styleMask.contains(.nonactivatingPanel))
        panel.contentView = host
        defer { panel.contentView = nil }
        host.layoutSubtreeIfNeeded()
        host.rootView = DictationCursorText(caption: String(repeating: "Long draft 长句。\n", count: 80))
        let long = host.fittingSize
        #expect(long.width == 420 + 2 * DictationCursorText.margin)
        #expect(long.height == short.height)
        panel.setFrame(CGRect(origin: .zero, size: long), display: false)
        host.layoutSubtreeIfNeeded()
        try renderPreview("pointer-draft", in: host)
        host.rootView = DictationCursorText(caption: "Hello")
        #expect(host.fittingSize == short)
    }

    @Test func choicesOverrideThePreviousAllFieldsSwitch() {
        typealias Display = AppPreferences.SpeakingDisplay
        #expect(Display(choice: nil, liveText: false) == .voice)
        #expect(Display(choice: nil, liveText: true) == .bottom)
        #expect(Display(choice: "unknown", liveText: false) == .voice)
        for choice in Display.allCases {
            for previous in [true, false] {
                #expect(Display(choice: choice.rawValue, liveText: previous) == choice)
            }
        }
    }

    @Test func theExampleFinishesWithTheSameSentence() {
        #expect(SpeakingExample.first.next == .more)
        #expect(SpeakingExample.more.next == .heard)
        #expect(SpeakingExample.heard.next == .written)
        let draft = SpeakingExample.heard.words
        #expect(draft.firm + draft.loose == SpeakingExample.written.words.firm)
        #expect(SpeakingExample.written.next == nil)
        #expect(SpeakingExample.written.lasts == nil)
    }
}
