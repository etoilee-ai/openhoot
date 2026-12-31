import AppKit
import XCTest

@testable import OpenHootViews

@MainActor
final class CaretDraftTests: XCTestCase {
    private let caret = CGRect(x: 200, y: 150, width: 1, height: 17)
    private let area = CGRect(x: 0, y: 0, width: 700, height: 400)

    func testFloatingDraftPreservesTheBoundaryAndDisplaysOnlyOneLine() throws {
        XCTAssertNil(CaretDraft(confirmed: "  ", provisional: "\n"))
        let words = try XCTUnwrap(CaretDraft(confirmed: "move\nto", provisional: " Friday"))
        XCTAssertEqual(words.confirmed, "move to")
        XCTAssertEqual(words.provisional, " Friday")
    }

    func testOnlyNewlyAgreedWordsDarkenWhileTheSentenceIsStillProvisional() throws {
        var progress = CaretDraftProgress()
        let first = try XCTUnwrap(progress.update(confirmed: "", provisional: "把会议"))
        XCTAssertEqual(first.confirmed, "")
        XCTAssertEqual(first.provisional, "把会议")
        XCTAssertEqual(progress.update(confirmed: "", provisional: "把会议"), first)

        let next = try XCTUnwrap(progress.update(confirmed: "", provisional: "把会议改到周四"))
        XCTAssertEqual(next.confirmed, "把会议")
        XCTAssertEqual(next.darkening, 3)
        XCTAssertEqual(next.provisional, "改到周四")

        let revised = try XCTUnwrap(progress.update(confirmed: "", provisional: "把会议改到周五下午"))
        XCTAssertEqual(revised.confirmed, "把会议改到周")
        XCTAssertEqual(revised.darkening, 3)
        XCTAssertEqual(revised.provisional, "五下午")

        let changed = try XCTUnwrap(progress.update(confirmed: "", provisional: "把会面改到明天"))
        XCTAssertEqual(changed.confirmed, "把会")
        XCTAssertEqual(changed.darkening, 0)
        XCTAssertEqual(changed.provisional, "面改到明天")
    }

    func testNativeConfirmationTakesPrecedenceAndLongDraftsKeepTheirBoundary() throws {
        var progress = CaretDraftProgress()
        _ = progress.update(confirmed: "", provisional: "See Ray")
        let corrected = try XCTUnwrap(progress.update(confirmed: "See May", provisional: " today"))
        XCTAssertEqual(corrected.confirmed, "See May")
        XCTAssertEqual(corrected.provisional, " today")
        let final = try XCTUnwrap(progress.update(confirmed: "See May today", provisional: ""))
        XCTAssertEqual(final.confirmed, "See May today")
        XCTAssertEqual(final.provisional, "")

        let long = String(repeating: "abc", count: 55) + "👩🏽‍💻"
        _ = progress.update(confirmed: "", provisional: long)
        let more = try XCTUnwrap(progress.update(confirmed: "", provisional: long + " next"))
        XCTAssertEqual(more.confirmed, String(long.suffix(120)))
        XCTAssertEqual(more.provisional, " next")
        XCTAssertEqual(more.darkening, 120)
    }

    func testPanelFitsTheLatestTextWithoutTakingFocus() throws {
        let panel = CaretDraftPanel()
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        let first = try XCTUnwrap(CaretDraft(confirmed: "move", provisional: ""))
        panel.place(first, at: caret, in: area)
        let short = panel.frame
        XCTAssertGreaterThan(short.width, 35)
        XCTAssertEqual(short.minX + CaretDraftBubble.inset + CaretDraftBubble.margin, caret.minX)
        XCTAssertEqual(short.maxY - CaretDraftBubble.margin, caret.minY - 4)

        let words = try XCTUnwrap(CaretDraft(confirmed: "move the meeting to", provisional: " Friday"))
        panel.place(words, at: caret, in: area)
        let medium = panel.frame
        XCTAssertGreaterThan(medium.width, short.width)
        XCTAssertEqual(medium.height, short.height)
        let content = try XCTUnwrap(panel.contentView)
        content.layoutSubtreeIfNeeded()
        try renderPreview("caret-draft", in: content)

        let long = try XCTUnwrap(CaretDraft(confirmed: String(repeating: "周五下午见", count: 80), provisional: " Friday"))
        panel.place(long, at: caret, in: area)
        XCTAssertEqual(panel.frame.width, 440)
        XCTAssertEqual(panel.frame.height, short.height, accuracy: 4)
        content.layoutSubtreeIfNeeded()
        try renderPreview("caret-long", in: content)
        panel.place(first, at: caret, in: area)
        XCTAssertEqual(panel.frame, short)
        XCTAssertFalse(panel.isVisible)
    }

    func testPlacementClampsToTheCursorDisplayAndFlipsAboveTheDock() {
        let area = CGRect(x: -900, y: -240, width: 900, height: 700)
        let caret = CGRect(x: -18, y: -230, width: 1, height: 18)
        let frame = CaretDraftPanel.placement(size: CGSize(width: 240, height: 38), at: caret, in: area)
        XCTAssertTrue(area.contains(frame))
        XCTAssertEqual(frame.maxX, area.maxX)
        XCTAssertGreaterThan(frame.minY + CaretDraftBubble.margin, caret.maxY)
    }

    func testFocusLossAndFinishingBetweenRecognitionUpdates() async throws {
        let probe = NSView()
        var position: CGRect? = caret
        var displayed: CaretDraft?
        var anchor: CGRect?
        var enabled = true
        let controller = CaretDraftController(
            enabled: { enabled },
            render: { draft, rect in
                displayed = draft
                anchor = rect
            })
        defer { controller.end() }
        controller.update(confirmed: "no session", provisional: "")
        XCTAssertNil(displayed)
        controller.begin { position }
        controller.update(confirmed: "周五", provisional: "下午")
        try await waitForLayout(in: probe) { displayed?.provisional == "下午" && anchor == self.caret }
        position = nil
        try await waitForLayout(in: probe) { displayed == nil && anchor == nil }
        position = caret.offsetBy(dx: 65, dy: 12)
        controller.finishing()
        try await waitForLayout(in: probe) { displayed?.confirmed == "周五下午" && anchor == position }
        XCTAssertEqual(displayed?.provisional, "")
        enabled = false
        controller.update(confirmed: "hidden", provisional: "")
        XCTAssertNil(displayed)
        enabled = true
        controller.update(confirmed: "still hidden", provisional: "")
        XCTAssertNil(displayed)
    }

    func testLateLocationCannotReopenADismissedDraft() async throws {
        let probe = NSView()
        var continuation: CheckedContinuation<CGRect?, Never>?
        var returned = false
        var shown = [String]()
        let controller = CaretDraftController(
            enabled: { true },
            render: { draft, _ in
                if let draft { shown.append(draft.confirmed) }
            })
        controller.begin {
            let result = await withCheckedContinuation { continuation = $0 }
            returned = true
            return result
        }
        controller.update(confirmed: "cancelled", provisional: "")
        try await waitForLayout(in: probe) { continuation != nil }
        controller.end()
        continuation?.resume(returning: caret)
        try await waitForLayout(in: probe) { returned }
        XCTAssertTrue(shown.isEmpty)
    }
}
