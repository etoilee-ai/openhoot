import CoreGraphics
import XCTest

@testable import OpenHootDesktop

final class WindowMotionTests: XCTestCase {
    private func entry(_ id: CGWindowID, _ frame: CGRect, pid: pid_t = 17) -> [String: Any] {
        [
            kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: 0,
            kCGWindowBounds as String: frame.dictionaryRepresentation,
        ]
    }

    func testAddressSuggestionsUseLiveFocusRegardlessOfToolbarOrder() {
        let frame = CGRect(x: 0, y: 121, width: 1728, height: 996)
        let content = entry(8, frame)
        let suggestions = entry(9, CGRect(x: 99, y: 59, width: 1566, height: 218))
        let toolbar = entry(10, CGRect(x: 0, y: 33, width: 1728, height: 88))
        func front(_ list: [[String: Any]], focused: Bool) -> CGWindowID? {
            WindowPictures.frontWindow(
                in: list, pid: 17, focusedFrame: frame,
                confirmsFocus: { pid, bounds in focused && pid == 17 && bounds == frame })
        }
        XCTAssertEqual(front([suggestions, toolbar, content], focused: true), 8)
        XCTAssertNil(front([suggestions, toolbar, content], focused: false))
        XCTAssertEqual(front([suggestions, content], focused: true), 8)
        XCTAssertNil(front([suggestions, toolbar, content, entry(11, frame)], focused: true))
    }

    func testCaptureAccessoryCannotOverrideFocusedWindowOrHideAReplacement() {
        let target = CGRect(x: 100, y: 20, width: 1220, height: 850)
        func front(_ list: [[String: Any]], frame: CGRect? = nil) -> CGWindowID? {
            WindowPictures.frontWindow(in: list, pid: 17, focusedFrame: frame)
        }
        let overlay = entry(9, CGRect(x: 110, y: 33, width: 66, height: 20))
        let main = entry(8, target)
        let other = entry(7, target)
        XCTAssertEqual(front([overlay, main, other]), 9)
        XCTAssertEqual(front([overlay, main, other], frame: target), 8)
        XCTAssertEqual(front([overlay, other, main], frame: target), 7)
        XCTAssertNil(front([overlay], frame: target))
        XCTAssertNil(front([entry(12, target.offsetBy(dx: 100, dy: 0)), main], frame: target))
        XCTAssertNil(front([entry(12, target.offsetBy(dx: 0, dy: -1200)), main], frame: target))
        XCTAssertNil(front([entry(12, CGRect(x: 100, y: 20, width: 1220, height: 150)), main], frame: target))
        XCTAssertEqual(front([entry(1, target, pid: 32), main], frame: target), 8)
    }

    func testFullScreenChromeBindsContentButStillChecksObstructionsAtThePointer() {
        let content = CGRect(x: 0, y: 114, width: 1728, height: 1003)
        let bar = entry(9, CGRect(x: 0, y: 33, width: 1728, height: 81))
        let overlay = entry(10, CGRect(x: 0, y: 33, width: 1728, height: 149))
        let other = entry(11, CGRect(x: 220, y: -1050, width: 1728, height: 994))
        let rows = [bar, overlay, entry(8, content), other]
        XCTAssertEqual(WindowPictures.frontWindow(in: rows, pid: 17, focusedFrame: nil), 9)
        XCTAssertEqual(WindowPictures.frontWindow(in: rows, pid: 17, focusedFrame: content) { _, _ in true }, 8)
        XCTAssertNil(WindowPictures.frontWindow(in: rows, pid: 17, focusedFrame: content) { _, _ in false })

        let view = DesktopView(
            picture: WindowPicture(jpeg: Data([1]), width: 1024, height: 594, windowID: 8, frame: content),
            app: RunningApp(pid: 17, name: "Chrome", bundleID: "com.google.Chrome"), title: "Page", ticket: 1)
        XCTAssertFalse(DesktopGesture.visible(CGPoint(x: 350, y: 140), in: view, windows: rows))
        XCTAssertTrue(DesktopGesture.visible(CGPoint(x: 350, y: 230), in: view, windows: rows))
    }

    func testSplitToolbarStillAndMotionCropShareTheInputOrigin() {
        let display = CGRect(x: 160, y: -1080, width: 1920, height: 1080)
        let content = CGRect(x: 160, y: -992, width: 1920, height: 992)
        XCTAssertEqual(
            WindowPictures.Capture.sourceRect(window: content, on: display),
            CGRect(x: 0, y: 88, width: 1920, height: 992))
        let window = CGRect(x: 200, y: -1010, width: 900, height: 800)
        XCTAssertEqual(
            WindowPictures.Capture.sourceRect(window: window, on: display),
            CGRect(x: 40, y: 70, width: 900, height: 800))
    }

    func testDetachedSurfaceOnExternalDisplayDoesNotOwnTheKeyboardOrDrawingArea() {
        let frame = CGRect(x: 219, y: -1050, width: 1728, height: 994)
        let document = entry(8, frame)
        let floating = entry(9, CGRect(x: 200, y: -1000, width: 1320, height: 250))
        let secondDisplay = entry(10, CGRect(x: 0, y: 33, width: 1728, height: 1084))
        let toolbar = entry(11, CGRect(x: 219, y: -1060, width: 1728, height: 86))
        func front(_ rows: [[String: Any]], active: Bool = true) -> CGWindowID? {
            WindowPictures.frontWindow(in: rows, pid: 17, focusedFrame: frame) { pid, bounds in
                active && pid == 17 && bounds == frame
            }
        }
        for overlay in [floating, secondDisplay, toolbar] {
            XCTAssertEqual(front([overlay, document]), 8)
            XCTAssertNil(front([overlay, document], active: false))
            XCTAssertNil(front([overlay]))
            XCTAssertNil(front([overlay, entry(6, frame), document]))
        }
        let view = DesktopView(
            picture: WindowPicture(jpeg: Data([1]), width: 1024, height: 590, windowID: 8, frame: frame),
            app: RunningApp(pid: 17, name: "Chrome", bundleID: "com.google.Chrome"), title: "Page", ticket: 1)
        XCTAssertFalse(DesktopGesture.visible(CGPoint(x: 500, y: -900), in: view, windows: [floating, document]))
        XCTAssertTrue(DesktopGesture.visible(CGPoint(x: 500, y: -450), in: view, windows: [floating, document]))
    }

    func testDisjointWindowsRequireCurrentAccessibilityFocus() {
        let left = CGRect(x: 0, y: 70, width: 700, height: 800)
        let right = CGRect(x: 900, y: 70, width: 700, height: 800)
        let rows = [entry(10, right), entry(8, left)]
        XCTAssertEqual(WindowPictures.frontWindow(in: rows, pid: 17, focusedFrame: left) { _, _ in true }, 8)
        XCTAssertNil(WindowPictures.frontWindow(in: rows, pid: 17, focusedFrame: left) { _, _ in false })
    }

    func testTransparentChromeRowsCannotSupplyTheCapturedWindow() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let target = entry(8, display)
        let strip = CGRect(x: 0, y: 0, width: 1728, height: 70)
        var overlay = entry(10, strip)
        overlay[kCGWindowAlpha as String] = 0.0
        func front(_ rows: [[String: Any]], live: Bool = true) -> CGWindowID? {
            WindowPictures.frontWindow(
                in: rows, pid: 17, focusedFrame: display,
                confirmsFocus: { _, _ in live })
        }
        XCTAssertEqual(front([overlay, entry(11, .zero), target]), 8)
        XCTAssertEqual(front([overlay, target], live: false), 8)
        XCTAssertEqual(WindowPictures.frontWindow(in: [overlay, target], pid: 17, focusedFrame: nil), 10)
        XCTAssertNil(front([overlay]))
        var hidden = target
        hidden[kCGWindowIsOnscreen as String] = false
        XCTAssertNil(front([hidden]))
        overlay[kCGWindowAlpha as String] = 0.01
        XCTAssertEqual(front([overlay, target]), 8)
        overlay.removeValue(forKey: kCGWindowBounds as String)
        XCTAssertNil(front([overlay, target]))
    }

    func testCaptureMayRetryAnUnsettledFrameButNeverSubstituteAWindow() throws {
        let frame = CGRect(x: 40, y: 50, width: 1100, height: 820)
        func verify(_ front: CGWindowID?, dx: CGFloat = 0) throws {
            try WindowPictures.verifyCapture(
                window: 8, frame: frame.offsetBy(dx: dx, dy: 0), focusedFrame: frame, focused: front != nil,
                expected: front)
        }
        try verify(8)
        XCTAssertThrowsError(try verify(nil)) { error in
            XCTAssertEqual((error as? WindowPictureFailure)?.mayRetrySelection, true)
            XCTAssertEqual((error as? WindowPictureFailure)?.selectionWindow, 8)
            XCTAssertFalse(error.localizedDescription.contains("8"))
        }
        XCTAssertThrowsError(try verify(8, dx: 1)) { error in
            XCTAssertEqual((error as? WindowPictureFailure)?.mayRetrySelection, true)
            XCTAssertNil((error as? WindowPictureFailure)?.selectionWindow)
        }
        XCTAssertThrowsError(try verify(7)) { error in
            XCTAssertEqual((error as? WindowPictureFailure)?.mayRetrySelection, false)
            XCTAssertNil((error as? WindowPictureFailure)?.selectionWindow)
        }
    }

    func testSceneComparisonToleratesResizingAndSmallChangesButDetectsMotion() throws {
        func sample(_ scale: Int, patch: Int) throws -> WindowSignal {
            let width = WindowSignal.width * scale
            let height = WindowSignal.height * scale
            let drawing = try XCTUnwrap(
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            drawing.setFillColor(gray: 1, alpha: 1)
            drawing.fill(CGRect(x: 0, y: 0, width: width, height: height))
            drawing.setFillColor(gray: 0, alpha: 1)
            drawing.fill(CGRect(x: 0, y: 0, width: patch * scale, height: patch * scale))
            return try XCTUnwrap(WindowSignal(try XCTUnwrap(drawing.makeImage())))
        }

        let blank = try sample(1, patch: 0)
        XCTAssertFalse(blank.hasInteriorContent)
        XCTAssertTrue(try sample(1, patch: 25).hasInteriorContent)
        XCTAssertFalse(try sample(2, patch: 0).differs(from: blank))
        XCTAssertFalse(try sample(1, patch: 1).differs(from: blank))
        XCTAssertTrue(try sample(2, patch: 6).differs(from: blank))
    }

    func testForegroundRegionIgnoresPeripheralAnimationAndRejectsGlobalTransitions() throws {
        func sample(_ patch: CGRect) throws -> WindowSignal {
            let drawing = try XCTUnwrap(
                CGContext(
                    data: nil, width: 128, height: 72, bitsPerComponent: 8, bytesPerRow: 512,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            drawing.setFillColor(gray: 1, alpha: 1)
            drawing.fill(CGRect(x: 0, y: 0, width: 128, height: 72))
            drawing.setFillColor(gray: 0, alpha: 1)
            drawing.fill(patch)
            return try XCTUnwrap(WindowSignal(try XCTUnwrap(drawing.makeImage())))
        }
        let current = try sample(.zero)
        let area = try SteeringRegion("300, 100, 700, 400")
        let sidebar = try sample(CGRect(x: 0, y: 0, width: 32, height: 72))
        XCTAssertTrue(sidebar.invalidates(current, in: nil))
        XCTAssertFalse(sidebar.invalidates(current, in: area))
        XCTAssertFalse(sidebar.differs(from: current, in: area))
        let upper = try sample(CGRect(x: 50, y: 52, width: 10, height: 10))
        XCTAssertTrue(upper.invalidates(current, in: area))
        XCTAssertTrue(upper.differs(from: current, in: area))
        let lower = try sample(CGRect(x: 50, y: 10, width: 10, height: 10))
        XCTAssertFalse(lower.invalidates(current, in: area))
        let window = CGRect(x: -1280, y: 40, width: 1280, height: 720)
        let button = try XCTUnwrap(SteeringRegion(control: CGRect(x: -800, y: 40, width: 140, height: 300), in: window))
        XCTAssertFalse(lower.differs(from: current, in: button))
        XCTAssertTrue(upper.differs(from: current, in: button))
        XCTAssertNil(SteeringRegion(control: CGRect(x: 10, y: 60, width: 50, height: 40), in: window))
        let transition = try sample(CGRect(x: 0, y: 0, width: 128, height: 32))
        XCTAssertFalse(transition.differs(from: current, in: area))
        XCTAssertTrue(transition.invalidates(current, in: area))
    }

    func testVisualAreaMustBeBoundedAndNontrivial() throws {
        let full = try SteeringRegion("0,0,1000,1000")
        XCTAssertEqual(full.columns, 0..<WindowSignal.width)
        XCTAssertEqual(full.rows, 0..<WindowSignal.height)
        for raw in ["1,2,3", "-1,0,500,500", "0,0,1001,1000", "0,0,79,500", "0,,0,800,800", "0,0,100,200L"] {
            XCTAssertThrowsError(try SteeringRegion(raw))
        }
    }

    func testFrameDisplayedBeforePostingCannotServeAsALateReceipt() {
        let post = WindowMotion.Post(ticks: 100)
        let late = post.at + .milliseconds(100)
        XCTAssertFalse(post.accepts(displayed: 99, received: late))
        XCTAssertFalse(post.accepts(displayed: 100, received: late))
        XCTAssertFalse(post.accepts(displayed: nil, received: late))
        XCTAssertFalse(post.accepts(displayed: 101, received: post.at))
        XCTAssertTrue(post.accepts(displayed: 101, received: late))
    }

    func testAnimationResetsTheQuietPeriodAndLongMotionIsBounded() {
        var animation = FrameStability()
        XCTAssertFalse(animation.observe(at: .milliseconds(45), changed: true))
        XCTAssertFalse(animation.observe(at: .milliseconds(98), changed: false))
        XCTAssertFalse(animation.observe(at: .milliseconds(101), changed: true))
        XCTAssertFalse(animation.observe(at: .milliseconds(146), changed: false))
        XCTAssertTrue(animation.observe(at: .milliseconds(170), changed: false))

        var moving = FrameStability()
        XCTAssertFalse(moving.observe(at: .milliseconds(410), changed: true))
        XCTAssertTrue(moving.observe(at: .milliseconds(420), changed: true))
        var still = FrameStability()
        XCTAssertFalse(still.observe(at: .milliseconds(180), changed: false))
        XCTAssertTrue(still.observe(at: .milliseconds(225), changed: false))
        XCTAssertTrue(still.requiresStill(lastSample: .milliseconds(12)))
        XCTAssertFalse(still.requiresStill(lastSample: .milliseconds(210)))
        XCTAssertFalse(animation.requiresStill(lastSample: .milliseconds(85)))
    }
}
