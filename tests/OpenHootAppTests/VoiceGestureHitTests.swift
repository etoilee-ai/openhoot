import CoreGraphics
import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceGestureHitTests: XCTestCase {
    private let view = DesktopView(
        picture: WindowPicture(
            jpeg: Data([1]), width: 800, height: 400, windowID: 17,
            frame: CGRect(x: -900, y: -300, width: 800, height: 400)),
        app: RunningApp(pid: 42, name: "Canvas", bundleID: nil), title: nil, ticket: 1)

    private func row(_ id: CGWindowID, pid: pid_t, layer: Int = 0, bounds: CGRect? = nil) -> [String: Any] {
        [
            kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: layer, kCGWindowBounds as String: (bounds ?? view.frame).dictionaryRepresentation,
        ]
    }

    func testElevatedSurfaceRequiresActualHitOnOriginalWindowAtEveryPoint() throws {
        let path = try [100, 200, 300].map { try view.point(x: $0, y: 100) }
        let canvas = row(view.window, pid: view.app.pid)
        let overlay = row(31, pid: 89, layer: 10)
        let windows = [overlay, canvas]
        XCTAssertEqual(DesktopGesture.obstruction(path, in: view, windows: windows), .other)
        var hits: [CGPoint] = []
        let result = DesktopGesture.obstruction(path, in: view, windows: windows) { point in
            hits.append(point)
            return self.view.window
        }
        XCTAssertNil(result)
        XCTAssertEqual(hits, path)
        for hit: CGWindowID? in [nil, 0, 31, 32] {
            let blocked = DesktopGesture.obstruction(path, in: view, windows: windows) { point in
                point == path[1] ? hit : self.view.window
            }
            XCTAssertEqual(blocked, .hitMismatch)
        }
        XCTAssertEqual(DesktopGesture.obstruction([path[0]], in: view, windows: [canvas]) { _ in 32 }, .hitMismatch)
        XCTAssertEqual(DesktopGesture.obstruction(path, in: view, windows: [overlay]) { _ in 17 }, .missing)
    }

    func testMouseHitCannotClearSiblingPanelsOrCrossAnOverlayEdge() throws {
        let path = try [100, 300].map { try view.point(x: $0, y: 100) }
        let canvas = row(view.window, pid: view.app.pid)
        func check(_ cover: [String: Any]) -> DesktopGesture.Obstruction? {
            DesktopGesture.obstruction(path, in: view, windows: [cover, canvas]) { _ in 17 }
        }
        XCTAssertEqual(check(row(31, pid: view.app.pid, layer: 10)), .sibling)
        XCTAssertEqual(check(row(31, pid: ProcessInfo.processInfo.processIdentifier, layer: 10)), .ownOverlay)
        XCTAssertEqual(check(row(31, pid: 89)), .other)
        let strip = CGRect(x: -750, y: -300, width: 1, height: 400)
        XCTAssertEqual(check(row(31, pid: 89, layer: 10, bounds: strip)), .other)
    }

    func testOnlyOurIdentifiedPointerCanFollowADragAcrossACheckedTarget() throws {
        let path = try [100, 300].map { try view.point(x: $0, y: 100) }
        let overlay = row(31, pid: ProcessInfo.processInfo.processIdentifier, layer: 10)
        let windows = [overlay, row(view.window, pid: view.app.pid)]
        XCTAssertNil(DesktopGesture.obstruction(path, in: view, windows: windows, pointerWindow: 31) { _ in 17 })
        XCTAssertEqual(DesktopGesture.obstruction(path, in: view, windows: windows, pointerWindow: 31), .ownOverlay)
        XCTAssertEqual(
            DesktopGesture.obstruction(path, in: view, windows: windows, pointerWindow: 32) { _ in 17 }, .ownOverlay)
        XCTAssertEqual(
            DesktopGesture.obstruction(path, in: view, windows: windows, pointerWindow: 31) { _ in 32 }, .hitMismatch)
    }

    func testDenseKnotsArePreservedAndLongStraightDragsAreResampled() throws {
        let tool = try XCTUnwrap(ConnectorLibrary.voiceTools.first { $0.name == "gesture" })
        var raw: [String: Any] = [
            "view": view.id, "action": "drag", "x": 100, "y": 100, "end_x": 700, "end_y": 100, "summary": "Draw",
        ]
        let long = try DesktopGesture(tool.arguments(raw), view: view).inputPath
        XCTAssertGreaterThan(long.count, 13)
        XCTAssertTrue(zip(long, long.dropFirst()).allSatisfy { $1.x - $0.x <= 12.001 })
        raw["path"] = "101,100 102,100 103,100"
        raw["end_x"] = 104
        let dense = try DesktopGesture(tool.arguments(raw), view: view).inputPath
        XCTAssertEqual(dense, try (100...104).map { try view.point(x: $0, y: 100) })
    }

    func testMouseContactAndReleaseTimestampsAreOrderedWithoutPosting() throws {
        let up = try XCTUnwrap(
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: .zero, mouseButton: .left))
        let move = try XCTUnwrap(
            CGEvent(
                mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: .zero, mouseButton: .left))
        up.timestamp = 0
        DesktopGesture.prepareMouseEvent(move, number: 11, from: CGPoint(x: -3.25, y: 2.8))
        XCTAssertEqual(move.getIntegerValueField(.mouseEventDeltaX), 3)
        XCTAssertEqual(move.getIntegerValueField(.mouseEventDeltaY), -3)
        DesktopGesture.prepareMouseEvent(up, number: 11)
        XCTAssertGreaterThanOrEqual(up.timestamp, move.timestamp)
        XCTAssertEqual(move.getDoubleValueField(.mouseEventPressure), 1)
        XCTAssertEqual(up.getDoubleValueField(.mouseEventPressure), 0)
        XCTAssertEqual(up.getIntegerValueField(.mouseEventNumber), 11)
        XCTAssertEqual(move.getIntegerValueField(.mouseEventClickState), 1)
    }

    func testCancellationDuringLastMoveStillReleasesAtThatPoint() async throws {
        let path = try [100, 150].map { try view.point(x: $0, y: 100) }
        var releases: [CGPoint] = []
        let task = Task { @MainActor in
            try await DesktopGesture.postPath(
                path, down: {}, drag: { _, _ in withUnsafeCurrentTask { $0?.cancel() } },
                up: { releases.append($0) })
        }
        do {
            try await task.value
            XCTFail("A cancelled stroke needs a fresh inspection.")
        } catch is LocalToolOutcomeUnknown {}
        XCTAssertEqual(releases, [path[1]])
    }
}
