import CoreGraphics
import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import XCTest

@testable import OpenHootDesktop

final class GestureRegionTests: XCTestCase {
    // Retina-scaled window on a screen above and to the left of the main display.
    private let frame = CGRect(x: -750, y: -500, width: 640, height: 400)
    private let app = RunningApp(pid: 42, name: "Chrome", bundleID: "com.google.Chrome")

    private func picture(_ change: CGRect? = nil) throws -> WindowPicture {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 1280,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.translateBy(x: 0, y: 200)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
        if let change {
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(change)
        }
        var image = try WindowPictures.encode(XCTUnwrap(context.makeImage()))
        image.frame = frame
        image.windowID = 17
        return image
    }

    private func view() throws -> DesktopView {
        var view = DesktopView(picture: try picture(), app: app, title: "Feed", ticket: 4)
        view.browser = try XCTUnwrap(
            WindowPictures.ChromeWindow(
                app: app, id: 17, title: "Feed", frame: frame, document: "https://example.org/"))
        return view
    }

    private func gesture(_ action: String, view: DesktopView, x: Int = 80, y: Int = 48) throws -> DesktopGesture {
        let tool = try XCTUnwrap(ConnectorLibrary.voiceTools.first { $0.name == "gesture" })
        var args: [String: Any] = ["action": action, "view": view.id, "x": x, "y": y, "summary": "Test"]
        if action == "drag" {
            args["end_x"] = 240
            args["end_y"] = 48
            args["path"] = "80,152 240,152"
        } else if action == "scroll" {
            args["lines"] = -5
        }
        return try DesktopGesture(tool.arguments(args), view: view)
    }

    func testAnimatedSidebarDoesNotBlockDirectGesturesOrChangeReviewedMutation() throws {
        let original = try view()
        let next = try picture(CGRect(x: 270, y: 0, width: 50, height: 200))
        for action in ["click", "drag", "scroll"] {
            let target = try gesture(action, view: original)
            XCTAssertEqual(
                try original.gestureFrame(
                    next, direct: true, browser: original.browser, steering: nil, gesture: target),
                .local)
            XCTAssertThrowsError(
                try original.gestureFrame(
                    next, direct: false, browser: original.browser, steering: nil, gesture: target))
        }
    }

    func testClickUsesTopLeftImageCoordinatesAndClipsAtEdges() throws {
        let original = try view()
        for (x, y) in [(80, 48), (0, 0), (319, 199)] {
            let target = try gesture("click", view: original, x: x, y: y)
            for (row, expected) in [(y, DesktopView.GestureFrame.refresh), (199 - y, .local)] {
                let next = try picture(CGRect(x: x - 3, y: row - 3, width: 7, height: 7))
                XCTAssertEqual(
                    try original.gestureFrame(
                        next, direct: true, browser: original.browser, steering: nil, gesture: target), expected)
            }
        }
    }

    func testDragChecksIntermediateStrokeAndIgnoresSpaceBetweenItsArms() throws {
        let original = try view()
        let target = try gesture("drag", view: original)
        for (x, y) in [(80, 48), (240, 48), (80, 96), (160, 152), (240, 115)] {
            let next = try picture(CGRect(x: x - 3, y: y - 3, width: 7, height: 7))
            XCTAssertEqual(
                try original.gestureFrame(
                    next, direct: true, browser: original.browser, steering: nil, gesture: target),
                .refresh)
        }
        let next = try picture(CGRect(x: 135, y: 75, width: 50, height: 35))
        XCTAssertEqual(
            try original.gestureFrame(next, direct: true, browser: original.browser, steering: nil, gesture: target),
            .local)
    }

    func testScrollToleratesLocalBadgeButNotReplacementPane() throws {
        let original = try view()
        let target = try gesture("scroll", view: original)
        let badge = try picture(CGRect(x: 91, y: 51, width: 10, height: 10))
        let pane = try picture(CGRect(x: 20, y: 0, width: 120, height: 140))
        XCTAssertEqual(
            try original.gestureFrame(badge, direct: true, browser: original.browser, steering: nil, gesture: target),
            .local)
        XCTAssertEqual(
            try original.gestureFrame(pane, direct: true, browser: original.browser, steering: nil, gesture: target),
            .refresh)
    }

    func testNoLocalMatchAcrossDifferentWindowsDocumentsOrInvalidImages() throws {
        let original = try view()
        let target = try gesture("click", view: original)
        var next = try picture(CGRect(x: 270, y: 0, width: 50, height: 200))
        let changed = WindowPictures.ChromeWindow(
            app: app, id: 17, title: "Feed", frame: frame, document: "https://example.org/other")
        XCTAssertThrowsError(
            try original.gestureFrame(next, direct: true, browser: changed, steering: nil, gesture: target))
        next.windowID += 1
        XCTAssertThrowsError(
            try original.gestureFrame(next, direct: true, browser: original.browser, steering: nil, gesture: target))
        next.windowID -= 1
        next.jpeg = Data([1, 2])
        XCTAssertEqual(
            try original.gestureFrame(next, direct: true, browser: original.browser, steering: nil, gesture: target),
            .refresh)
    }
}
