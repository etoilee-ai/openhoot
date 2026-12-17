import CoreGraphics
import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import XCTest

@testable import OpenHootDesktop

final class VoiceDragPathTests: XCTestCase {
    private let view = DesktopView(
        picture: WindowPicture(
            jpeg: Data([1]), width: 400, height: 250, windowID: 17,
            frame: CGRect(x: -300, y: 20, width: 200, height: 125)),
        app: RunningApp(pid: 42, name: "Canvas", bundleID: nil), title: "Study", ticket: 7)

    private func gesture(_ action: String) throws -> DesktopGesture {
        let connector = try XCTUnwrap(ConnectorRegistry.definitions.first { $0.id == .official("computer-use") })
        let tool = try XCTUnwrap(connector.tools.declarations.first { $0.name == "gesture" })
        var args: [String: Any] = [
            "view": view.id, "action": action, "x": 12, "y": 20, "summary": "Move the selection",
        ]
        if action == "drag" {
            args["end_x"] = 252
            args["end_y"] = 140
        }
        if action == "scroll" { args["lines"] = 1 }
        return try DesktopGesture(tool.arguments(args), view: view)
    }

    private func window(_ id: CGWindowID, frame: CGRect) -> [String: Any] {
        [
            kCGWindowOwnerPID as String: view.app.pid, kCGWindowNumber as String: id,
            kCGWindowBounds as String: frame.dictionaryRepresentation,
        ]
    }

    func testPathIncludesTheDownAndExactlyTwelvePostedDragPoints() throws {
        let drag = try gesture("drag")
        let expected = try (0...12).map { try view.point(x: 12 + 20 * $0, y: 20 + 10 * $0) }
        XCTAssertEqual(drag.inputPath, expected)
        XCTAssertEqual(drag.endpoints, [expected[0], expected[12]])
        for action in ["click", "scroll"] {
            XCTAssertEqual(try gesture(action).inputPath, [expected[0]])
        }
    }

    func testEachObstructedStepBlocksTheEntireDragEvenWhenBothEndsAreClear() throws {
        let drag = try gesture("drag")
        let path = drag.inputPath
        let canvas = window(view.window, frame: view.frame)
        XCTAssertTrue(DesktopGesture.visible(path: path, in: view, windows: [canvas]))
        for point in path {
            let overlay = window(21, frame: CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2))
            let windows = [overlay, canvas]
            if !drag.endpoints.contains(point) {
                XCTAssertTrue(DesktopGesture.visible(path: drag.endpoints, in: view, windows: windows))
            }
            XCTAssertFalse(DesktopGesture.visible(path: path, in: view, windows: windows))
            XCTAssertTrue(DesktopGesture.visible(path: path, in: view, windows: [canvas, overlay]))
        }
    }

    func testFreshStepCheckCanRejectAWindowAppearingAfterPreflight() throws {
        let path = try gesture("drag").inputPath
        let canvas = window(view.window, frame: view.frame)
        XCTAssertTrue(DesktopGesture.visible(path: path, in: view, windows: [canvas]))
        let point = try XCTUnwrap(path.dropFirst().first)
        let overlay = window(22, frame: view.frame)
        XCTAssertFalse(DesktopGesture.visible(path: [point], in: view, windows: [overlay, canvas]))
        XCTAssertFalse(DesktopGesture.visible(path: [point], in: view, windows: []))
        XCTAssertFalse(DesktopGesture.visible(path: [], in: view, windows: [canvas]))
    }
}
