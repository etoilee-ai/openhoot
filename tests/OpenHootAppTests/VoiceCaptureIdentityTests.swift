import CoreGraphics
import XCTest

@testable import OpenHootDesktop

final class VoiceCaptureIdentityTests: XCTestCase {
    private typealias Source = (id: CGWindowID, pid: pid_t?, frame: CGRect, visible: Bool)
    private let frame = CGRect(x: 219, y: -1050, width: 1728, height: 994)

    private func choose(_ candidates: [Source], front: CGWindowID = 31) throws -> Int {
        try WindowPictures.captureIndex(candidates, pid: 17, frame: frame, front: front)
    }

    func testForegroundIDWinsRegardlessOfScreenCaptureOrderOrWindowTitles() throws {
        // AX and SC titles may be absent, unrelated or changing. Neither is needed.
        let document: Source = (31, 17, frame, true)
        let stacked: Source = (42, 17, frame, true)
        let panel: Source = (19, 17, CGRect(x: 219, y: -1050, width: 1728, height: 86), true)
        XCTAssertEqual(try choose([document]), 0)
        XCTAssertEqual(try choose([stacked, document, panel]), 1)
        XCTAssertEqual(try choose([panel, document, stacked], front: 42), 2)
    }

    func testMissingSourceNeverFallsBackToAnIdenticallySizedSibling() {
        XCTAssertThrowsError(try choose([(42, 17, frame, true)])) { error in
            let failure = error as? WindowPictureFailure
            XCTAssertEqual(failure?.mayRetrySelection, true)
            XCTAssertEqual(failure?.selectionWindow, 31)
        }
    }

    func testRejectsDuplicateHiddenForeignOrUnidentifiedSources() {
        let source: Source = (31, 17, frame, true)
        XCTAssertThrowsError(try choose([source, source]))
        XCTAssertThrowsError(try choose([(31, 17, frame, false)]))
        XCTAssertThrowsError(try choose([(31, 18, frame, true)]))
        XCTAssertThrowsError(try choose([(31, nil, frame, true)]))
        XCTAssertThrowsError(try choose([(0, 17, frame, true)], front: 0))
        XCTAssertThrowsError(try choose([(31, 17, frame.offsetBy(dx: 1, dy: 0), true)]))
    }

    func testSwitchOrLostFocusAfterSelectionInvalidatesTheOriginalCapture() throws {
        let sources: [Source] = [(42, 17, frame, true), (31, 17, frame, true)]
        let original = sources[try choose(sources)]
        func recheck(_ front: CGWindowID, focused: Bool) throws {
            try WindowPictures.verifyCapture(
                window: front, frame: frame, focusedFrame: frame, focused: focused, expected: original.id)
        }
        try recheck(31, focused: true)
        XCTAssertThrowsError(try recheck(31, focused: false))
        XCTAssertThrowsError(try recheck(42, focused: true)) { error in
            XCTAssertEqual((error as? WindowPictureFailure)?.mayRetrySelection, false)
        }
    }
}
