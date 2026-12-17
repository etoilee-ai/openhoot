import Foundation
import XCTest

@testable import OpenHootDesktop

final class VoiceGestureRefreshTests: XCTestCase {
    private let app = RunningApp(pid: 42, name: "Chrome", bundleID: "com.google.Chrome")
    private let frame = CGRect(x: 10, y: 20, width: 1280, height: 800)
    private let target = SteeringTarget(window: "w", focus: "f", document: "d", address: "https://example.org/")

    private func picture(_ byte: UInt8, width: Int = 1024) -> WindowPicture {
        WindowPicture(jpeg: Data([byte]), width: width, height: width * 5 / 8, windowID: 17, frame: frame)
    }

    private func view(width: Int = 1024) -> DesktopView {
        DesktopView(picture: picture(1, width: width), app: app, title: "Page", ticket: 7, liveSample: true)
    }

    func testMotionToStillRequiresFreshDecisionEvenAtSameResolution() throws {
        var motion = view(width: 896)
        motion.steering = target
        for fresh in [picture(1), picture(2, width: 896)] {
            XCTAssertFalse(motion.matches(fresh))
            XCTAssertEqual(
                try motion.gestureFrame(fresh, direct: true, browser: nil, steering: target), .refresh)
            XCTAssertThrowsError(try motion.gestureFrame(fresh, direct: false, browser: nil, steering: target))
        }
        XCTAssertEqual(
            try motion.gestureFrame(picture(1, width: 896), direct: true, browser: nil, steering: target), .exact)
    }

    func testChangedFocusOrDocumentInvalidatesTheGestureAndItsRefresh() {
        var motion = view()
        motion.steering = target
        let changed: [SteeringTarget?] = [
            nil,
            .init(window: "w", focus: "other", document: "d", address: target.address),
            .init(window: "w", focus: "f", document: "other", address: target.address),
            .init(window: "w", focus: "f", document: "d", address: target.address + "other"),
        ]
        for current in changed {
            for next in [picture(1), picture(2)] {
                XCTAssertThrowsError(try motion.gestureFrame(next, direct: true, browser: nil, steering: current))
            }
        }
    }

    func testUnknownDocumentAndDifferentWindowsCannotRefresh() throws {
        let still = view()
        XCTAssertThrowsError(try still.gestureFrame(picture(2), direct: true, browser: nil, steering: nil))
        var motion = still
        motion.steering = target
        var different = picture(2)
        different.windowID += 1
        XCTAssertThrowsError(try motion.gestureFrame(different, direct: true, browser: nil, steering: target))
        different = picture(2)
        different.frame.origin.x += 1
        XCTAssertThrowsError(try motion.gestureFrame(different, direct: true, browser: nil, steering: target))
    }

    func testStillRefreshRequiresTheOriginalChromeDocumentAndProfile() throws {
        var still = view()
        func browser(_ address: String, profile: String = "Work") throws -> WindowPictures.ChromeWindow {
            try XCTUnwrap(
                .init(app: app, id: 17, title: "Page - Google Chrome - " + profile, frame: frame, document: address))
        }
        let original = try browser(target.address)
        still.browser = original
        XCTAssertEqual(try still.gestureFrame(picture(2), direct: true, browser: original, steering: nil), .refresh)
        XCTAssertThrowsError(try still.gestureFrame(picture(2), direct: false, browser: original, steering: nil))
        for other in [try browser(target.address + "other"), try browser(target.address, profile: "Other")] {
            XCTAssertThrowsError(try still.gestureFrame(picture(2), direct: true, browser: other, steering: nil))
            XCTAssertThrowsError(try still.gestureFrame(picture(1), direct: true, browser: other, steering: nil))
        }
    }
}
