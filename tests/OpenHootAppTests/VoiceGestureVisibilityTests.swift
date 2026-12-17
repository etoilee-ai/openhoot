import CoreGraphics
import Foundation
import XCTest

@testable import OpenHootDesktop

final class VoiceGestureVisibilityTests: XCTestCase {
    private let owner = ProcessInfo.processInfo.processIdentifier
    private let panel = CGRect(x: -800, y: -900, width: 588, height: 444)
    private let point = CGPoint(x: -500, y: -730)
    private let view = DesktopView(
        picture: WindowPicture(
            jpeg: Data([9]), width: 1000, height: 760, windowID: 12,
            frame: CGRect(x: -1000, y: -870, width: 1000, height: 760)),
        app: RunningApp(pid: 42, name: "Canvas", bundleID: nil), title: nil, ticket: 1)

    private func row(_ number: CGWindowID, _ pid: pid_t, _ bounds: CGRect) -> [String: Any] {
        [
            kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid,
            kCGWindowBounds as String: bounds.dictionaryRepresentation,
        ]
    }

    private func island(
        number: Int = 7, ignores: Bool = true, height: CGFloat? = 64
    ) -> DesktopGesture.Island? {
        DesktopGesture.Island(number: number, frame: panel, ignoresMouseEvents: ignores, occupiedHeight: height)
    }

    func testOnlyTheKnownTransparentRegionPassesForClicksAndStrokes() throws {
        let proof = try XCTUnwrap(island())
        let windows = [row(7, owner, panel), row(view.window, view.app.pid, view.frame)]
        func check(_ points: [CGPoint]) -> DesktopGesture.Obstruction? {
            DesktopGesture.obstruction(points, in: view, windows: windows, island: proof)
        }
        XCTAssertNil(check([point]))
        XCTAssertNil(check([CGPoint(x: -900, y: -700), point, CGPoint(x: -100, y: -650)]))
        XCTAssertEqual(check([CGPoint(x: -500, y: -836)]), .ownOverlay)
        XCTAssertEqual(check([point, CGPoint(x: -460, y: -850)]), .ownOverlay)
        XCTAssertEqual(check([CGPoint(x: -900, y: -850), CGPoint(x: -100, y: -850)]), .ownOverlay)
        XCTAssertEqual(DesktopGesture.obstruction([point], in: view, windows: windows), .ownOverlay)
    }

    func testNoExemptionForInteractiveOrUnverifiedIsland() {
        XCTAssertNil(island(ignores: false))
        XCTAssertNil(island(number: -1))
        XCTAssertNil(island(number: 0))
        XCTAssertNil(island(number: Int.max))
        XCTAssertNil(island(height: nil))
        XCTAssertNil(island(height: 0))
        XCTAssertNil(island(height: .nan))
        XCTAssertNil(island(height: panel.height))
    }

    func testOtherWindowsStillBlockEvenBehindTheTransparentIsland() throws {
        let proof = try XCTUnwrap(island())
        let cover = row(7, owner, panel)
        func check(_ windows: [[String: Any]]) -> DesktopGesture.Obstruction? {
            DesktopGesture.obstruction(
                [point], in: view, windows: windows + [row(view.window, view.app.pid, view.frame)], island: proof)
        }
        XCTAssertEqual(check([row(6, owner, panel)]), .ownOverlay)
        XCTAssertEqual(check([row(7, owner, panel.offsetBy(dx: 1, dy: 0))]), .ownOverlay)
        XCTAssertEqual(check([row(7, 102, panel)]), .other)
        XCTAssertEqual(check([row(7, view.app.pid, panel)]), .sibling)
        XCTAssertEqual(check([cover, row(8, 102, panel)]), .other)
        XCTAssertEqual(check([cover, row(8, view.app.pid, panel)]), .sibling)
        XCTAssertEqual(check([cover, row(8, owner, panel)]), .ownOverlay)
    }

    func testDiagnosticKeepsGestureKindAndObstructionWithoutCoordinates() {
        let blocked = DesktopGesture.Obstruction.ownOverlay
        XCTAssertEqual(blocked.event(for: .click).description, "click_own_overlay")
        XCTAssertEqual(blocked.event(for: .scroll(3)).description, "scroll_own_overlay")
        XCTAssertEqual(blocked.event(for: .drag(point)).description, "drag_own_overlay")
    }
}
