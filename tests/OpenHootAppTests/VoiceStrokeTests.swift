import CoreGraphics
import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceStrokeTests: XCTestCase {
    private let view = DesktopView(
        picture: WindowPicture(
            jpeg: Data([17]), width: 400, height: 250, windowID: 17,
            frame: CGRect(x: -300, y: 20, width: 200, height: 125)),
        app: RunningApp(pid: 42, name: "Canvas", bundleID: nil), title: nil, ticket: 7)

    private func gesture(_ path: String?, action: String = "drag", closed: Bool = false) throws -> DesktopGesture {
        let tool = try XCTUnwrap(ConnectorLibrary.voiceTools.first { $0.name == "gesture" })
        var raw: [String: Any] = [
            "view": view.id, "action": action, "x": 10, "y": 30, "summary": "Draw a line",
        ]
        if action == "drag" {
            raw["end_x"] = closed ? 10 : 385
            raw["end_y"] = closed ? 30 : 120
        }
        if action == "scroll" { raw["lines"] = 2 }
        raw["path"] = path
        return try DesktopGesture(tool.arguments(raw), view: view)
    }

    private func row(_ bounds: CGRect, id: CGWindowID = 17, pid: pid_t = 42) -> [String: Any] {
        [
            kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
            kCGWindowBounds as String: bounds.dictionaryRepresentation,
        ]
    }

    func testRetinaStrokeUsesEveryKnotWithoutOvershootingTheReviewedArea() throws {
        let drag = try gesture("30,244 125,200 200,0 285,10")
        let knots = try [(10, 30), (30, 244), (125, 200), (200, 0), (285, 10), (385, 120)].map {
            try view.point(x: $0.0, y: $0.1)
        }
        let points = drag.inputPath
        XCTAssertGreaterThan(points.count, knots.count)
        XCTAssertEqual(drag.endpoints, [knots[0], knots[5]])
        XCTAssertEqual(points.first, knots[0])
        XCTAssertEqual(points.last, knots[5])
        var start = 0
        for (a, b) in zip(knots, knots.dropFirst()) {
            let end = try XCTUnwrap(points.firstIndex(of: b))
            XCTAssertGreaterThan(end, start)
            for point in points[start...end] {
                XCTAssertTrue((min(a.x, b.x)...max(a.x, b.x)).contains(point.x))
                XCTAssertTrue((min(a.y, b.y)...max(a.y, b.y)).contains(point.y))
                XCTAssertTrue(view.frame.contains(point))
            }
            start = end
        }
        let loop = try gesture("20,20 120,30 130,110", closed: true).inputPath
        XCTAssertEqual(loop.first, loop.last)
        XCTAssertThrowsError(try gesture(nil, closed: true))
    }

    func testInvalidPathsCannotChangeAPlainGestureOrEscapeTheImage() throws {
        for path in [
            "", " ", "1", "8,", ",1", "10,30", "385,120", "1,2 1,2", "-1,100", "0,250", "400,2",
            "0,1,2", "2.5,3", "1,2  4,5", "1,2\n2,2", "1,2\t2,2", "1,2 ", "1,2;3,4", "+1,0",
            (0..<65).map { "\($0),0" }.joined(separator: " "),
        ] {
            XCTAssertThrowsError(try gesture(path))
        }
        XCTAssertThrowsError(try gesture("20,40", action: "click"))
        XCTAssertThrowsError(try gesture("20,40", action: "scroll"))
        XCTAssertNoThrow(try gesture((0..<64).map { "\($0),0" }.joined(separator: " ")))
    }

    func testOnlyRoundingOfTheSameVisibleWindowCanPass() throws {
        let points = try gesture("100,110 310,218").inputPath
        let frame = view.frame
        let canvas = row(frame)
        func check(_ windows: [[String: Any]]) -> DesktopGesture.Obstruction? {
            DesktopGesture.obstruction(points, in: view, windows: windows)
        }
        XCTAssertNil(check([canvas]))
        XCTAssertNil(check([row(frame.offsetBy(dx: 0.5, dy: -0.25))]))
        XCTAssertEqual(check([row(frame.offsetBy(dx: 1, dy: 0))]), .frame)
        XCTAssertEqual(check([row(frame, pid: 98)]), .identity)
        XCTAssertEqual(check([]), .missing)
        XCTAssertEqual(check([row(frame, id: 77), canvas]), .sibling)
        XCTAssertEqual(check([row(frame, id: 77, pid: 98), canvas]), .other)
        let own = row(frame, id: 33, pid: ProcessInfo.processInfo.processIdentifier)
        XCTAssertEqual(check([own, canvas]), .ownOverlay)
        XCTAssertNil(check([canvas, own]))
        let edge = try view.point(x: 0, y: 0)
        XCTAssertEqual(
            DesktopGesture.obstruction([edge], in: view, windows: [row(frame.offsetBy(dx: 0.5, dy: 0))]),
            .outside)
    }

    func testDockBackdropNeverExemptsTheBarOrAnotherWindow() throws {
        let full = CGRect(x: -800, y: 0, width: 800, height: 600)
        let work = CGRect(x: -800, y: 10, width: 800, height: 520)
        let dock = DesktopGesture.DockBackdrop(pid: 88, displays: [(full, work)])
        let point = try view.point(x: 10, y: 10)
        let canvas = row(view.frame)
        func check(_ frame: CGRect, pid: pid_t = 88, layer: Int = Int(CGWindowLevelForKey(.dockWindow)))
            -> DesktopGesture.Obstruction?
        {
            var cover = row(frame, id: 700, pid: pid)
            cover[kCGWindowLayer as String] = layer
            return DesktopGesture.obstruction([point], in: view, windows: [cover, canvas], dock: dock)
        }
        XCTAssertNil(check(full))
        XCTAssertEqual(check(full, pid: 89), .other)
        XCTAssertEqual(check(full, layer: 7), .other)
        XCTAssertEqual(check(work), .other)
        XCTAssertFalse(dock.permits([point, CGPoint(x: -120, y: 550)], rect: full))
        XCTAssertFalse(dock.permits([point], rect: view.frame))
    }

    func testThinCoverBetweenSamplesBlocksTheStrokeBeforeMouseDown() throws {
        let a = try view.point(x: 10, y: 10)
        let b = try view.point(x: 90, y: 90)
        let sheet = row(CGRect(x: a.x + 19, y: a.y + 19, width: 2, height: 2), id: 51)
        let windows = [sheet, row(view.frame)]
        XCTAssertTrue(DesktopGesture.visible(path: [a, b], in: view, windows: windows))
        XCTAssertEqual(DesktopGesture.obstruction([a, b], in: view, windows: windows), .sibling)
        let bypass = CGPoint(x: a.x, y: b.y)
        XCTAssertNil(DesktopGesture.obstruction([a, bypass, b], in: view, windows: windows))
    }

    func testOnePressAndOneReleaseAcrossTheWholeStroke() async throws {
        let path = try gesture("32,80 90,10 254,127").inputPath
        var downs = 0
        var drags: [CGPoint] = []
        var ups: [CGPoint] = []
        try await DesktopGesture.postPath(
            path, down: { downs += 1 },
            drag: { previous, next in
                XCTAssertEqual(previous, drags.last ?? path[0])
                drags.append(next)
            }, up: { ups.append($0) })
        XCTAssertEqual(downs, 1)
        XCTAssertEqual(drags, Array(path.dropFirst()))
        XCTAssertEqual(ups, [try XCTUnwrap(path.last)])
    }

    func testCancellationReleasesOnceAtLastPostedPoint() async throws {
        let path = try gesture("32,80 90,10 254,127").inputPath
        var sequence: [CGPoint] = []
        let task = Task { @MainActor in
            try await DesktopGesture.postPath(
                path, down: { sequence.append(path[0]) },
                drag: { _, point in
                    sequence.append(point)
                    withUnsafeCurrentTask { $0?.cancel() }
                }, up: { sequence.append($0) })
        }
        do {
            try await task.value
            XCTFail("Cancellation must stop input.")
        } catch let error as LocalToolOutcomeUnknown {
            XCTAssertFalse(error.userInput)
        }
        XCTAssertEqual(sequence, [path[0], path[1], path[1]])
    }

    func testBlockedDownDoesNotReleaseAndTakeoverDoesNotAdvance() async throws {
        let path = try gesture("21,12").inputPath
        var ups: [CGPoint] = []
        do {
            try await DesktopGesture.postPath(
                path, down: { throw DesktopView.stale }, drag: { _, _ in XCTFail() }, up: { ups.append($0) })
            XCTFail()
        } catch is LocalToolError {}
        XCTAssertTrue(ups.isEmpty)
        do {
            try await DesktopGesture.postPath(
                path, down: {}, drag: { _, _ in throw ActInterruption.takeover }, up: { ups.append($0) })
            XCTFail()
        } catch let error as LocalToolOutcomeUnknown {
            XCTAssertTrue(error.userInput)
        }
        XCTAssertEqual(ups, [path[0]])
    }
}
