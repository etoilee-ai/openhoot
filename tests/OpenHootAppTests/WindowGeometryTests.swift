import AppKit
import Foundation
import Testing
import XCTest

@testable import OpenHootClient
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPageRendering
@testable import OpenHootPresentation
@testable import OpenHootViews

final class GenieGeometryTests: XCTestCase {
    func testApertureUsesCameraHousingAndExternalScreenOrigin() {
        let screen = CGRect(x: -1512, y: 200, width: 1512, height: 982)
        let aperture = GenieGeometry.aperture(
            screen: screen, safeTop: 32,
            left: CGRect(x: -1512, y: 1150, width: 660, height: 32),
            right: CGRect(x: -660, y: 1150, width: 660, height: 32))
        XCTAssertEqual(aperture, CGRect(x: -852, y: 1150, width: 192, height: 2))
        let external = GenieGeometry.aperture(screen: screen, safeTop: 0, left: nil, right: nil)
        XCTAssertEqual(external.midX, screen.midX)
        XCTAssertEqual(external.maxY, screen.maxY)
    }

    /// The island follows the pointer to other displays (owner 2026-12-08); a page left on its display
    /// folds into that display's top instead of towards the island, where the overlay cannot draw.
    func testApertureFallsBackToTheWindowsDisplayOnceTheIslandMovedAway() {
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let island = CGRect(x: 771.5, y: 1085, width: 185, height: 2)
        XCTAssertEqual(
            GenieGeometry.aperture(island: island, screen: screen, safeTop: 0, left: nil, right: nil),
            island)
        let elsewhere = CGRect(x: 2908, y: 1194, width: 184, height: 2)
        XCTAssertEqual(
            GenieGeometry.aperture(
                island: elsewhere, screen: screen, safeTop: 0, left: nil, right: nil),
            GenieGeometry.aperture(screen: screen, safeTop: 0, left: nil, right: nil))
    }

    func testMeshHasExactEndpointsAndNeverFoldsDuringTravel() {
        // Include an off-center dragged window and a very short streaming first line.
        for height: CGFloat in [20, 480] {
            let window = CGRect(x: -1200, y: 220, width: 800, height: height)
            let aperture = CGRect(x: -530, y: 950, width: 180, height: 2)
            let mesh = GenieGeometry(window: window, aperture: aperture)
            for v: CGFloat in [0, 0.5, 1] {
                XCTAssertEqual(
                    mesh.point(u: 0, v: v, collapse: 0),
                    CGPoint(x: window.minX, y: window.minY + height * v))
                XCTAssertEqual(
                    mesh.point(u: 1, v: v, collapse: 1),
                    CGPoint(x: aperture.maxX, y: aperture.minY + 2 * v))
            }
            for step in 0...100 {
                var previousY = -CGFloat.infinity
                for row in 0...48 {
                    let v = CGFloat(row) / 48
                    let p = CGFloat(step) / 100
                    let left = mesh.point(u: 0, v: v, collapse: p)
                    let right = mesh.point(u: 1, v: v, collapse: p)
                    XCTAssertTrue(left.x.isFinite && right.x.isFinite && left.y.isFinite)
                    XCTAssertGreaterThan(right.x, left.x)
                    XCTAssertGreaterThan(left.y, previousY)
                    XCTAssertLessThanOrEqual(left.y, aperture.maxY)
                    previousY = left.y
                }
            }
        }
    }
}

struct MainWindowPlacementTests {
    private let primary = CGRect(x: 0, y: 40, width: 1440, height: 860)
    private let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)

    @Test func keepsExistingScreenEvenWhenMenuWasClickedElsewhere() {
        let frame = CGRect(x: -1700, y: 120, width: 1040, height: 748)
        #expect(
            MainWindowPlacement.recovered(frame, screens: [primary, left], preferred: primary)
                == frame)
    }

    @Test func removedScreenCentersOnPreferredDisplay() {
        let frame = CGRect(x: -1700, y: 120, width: 1040, height: 748)
        let recovered = MainWindowPlacement.recovered(frame, screens: [primary], preferred: primary)
        #expect(primary.contains(recovered))
        #expect(recovered.size == frame.size)
        #expect(recovered.midX == primary.midX)
        #expect(recovered.midY == primary.midY)
    }

    @Test func partialWindowAndTitlebarAreBroughtInsideVisibleFrame() {
        let frame = CGRect(x: 900, y: 300, width: 1040, height: 748)
        let recovered = MainWindowPlacement.recovered(frame, screens: [primary], preferred: primary)
        #expect(primary.contains(recovered))
        #expect(recovered.size == frame.size)
        #expect(recovered.maxX == primary.maxX)
        #expect(recovered.maxY == primary.maxY)
    }

    @Test func oversizedWindowFitsSmallerDisplay() {
        let small = CGRect(x: 0, y: 50, width: 1000, height: 650)
        let frame = CGRect(x: 10, y: -100, width: 1400, height: 1000)
        #expect(MainWindowPlacement.recovered(frame, screens: [small], preferred: small) == small)
    }

    @Test func spanningConnectedDisplaysPreservesPlacement() {
        let frame = CGRect(x: -900, y: 100, width: 1040, height: 748)
        #expect(
            MainWindowPlacement.recovered(frame, screens: [primary, left], preferred: primary)
                == frame)
    }

    @Test func accessibleWindowMayExtendPastBottomAndRightEdges() {
        let frame = CGRect(x: 900, y: -100, width: 1040, height: 748)
        #expect(
            MainWindowPlacement.recovered(frame, screens: [primary], preferred: primary) == frame)
    }

    @Test func losingDisplayWithWindowControlsRecoversPartiallyVisibleWindow() {
        let frame = CGRect(x: -900, y: 100, width: 1040, height: 748)
        let recovered = MainWindowPlacement.recovered(frame, screens: [primary], preferred: primary)
        #expect(primary.contains(recovered))
        #expect(recovered.size == frame.size)
    }

    @Test func windowNeverGetsSmallerThanItsContentNeeds() {
        #expect(MainWindowPlacement.allowed(CGSize(width: 435, height: 278)) == CGSize(width: 880, height: 600))
        #expect(MainWindowPlacement.allowed(CGSize(width: 900, height: 300)) == CGSize(width: 900, height: 600))
        #expect(MainWindowPlacement.allowed(CGSize(width: 1040, height: 720)) == CGSize(width: 1040, height: 720))
        let saved = MainWindowPlacement.enlarged(CGRect(x: 100, y: 500, width: 435, height: 278))
        #expect(saved == CGRect(x: 100, y: 178, width: 880, height: 600))
    }

    @Test func centersFirstWindowOnVerticallyArrangedDisplay() {
        let upper = CGRect(x: 100, y: 1100, width: 1200, height: 800)
        let frame = MainWindowPlacement.centered(size: CGSize(width: 1040, height: 748), in: upper)
        #expect(upper.contains(frame))
        #expect(frame.midX == upper.midX)
        #expect(frame.midY == upper.midY)
    }
}

final class ResultWindowLayoutTests: XCTestCase {
    func testShortContentStaysNaturalAndLongContentUsesScreenLimit() {
        let screen = CGRect(x: 0, y: 25, width: 1440, height: 900)
        let layout = ResultWindowLayout(visibleFrame: screen)
        let center = CGPoint(x: screen.midX, y: screen.midY)
        XCTAssertEqual(layout.frame(contentHeight: 0, centeredAt: center).height, 0)
        XCTAssertEqual(layout.frame(contentHeight: 120, centeredAt: center).height, 120)
        XCTAssertEqual(layout.frame(contentHeight: 2000, centeredAt: center).height, 540)
        XCTAssertEqual(layout.frame(contentHeight: 2000, centeredAt: center).width, 800)
    }

    func testMovingToSmallerScreenReclampsHeightAndPosition() {
        let screen = CGRect(x: -1280, y: 40, width: 1280, height: 600)
        let frame = ResultWindowLayout(visibleFrame: screen).frame(
            contentHeight: 2000, centeredAt: CGPoint(x: -50, y: 50))
        XCTAssertEqual(frame.height, 360)
        XCTAssertGreaterThanOrEqual(frame.minX, screen.minX)
        XCTAssertGreaterThanOrEqual(frame.minY, screen.minY)
        XCTAssertLessThanOrEqual(frame.maxX, screen.maxX)
        XCTAssertLessThanOrEqual(frame.maxY, screen.maxY)
    }

    func testNarrowScreenAdaptsWidthWithoutAnAspectRatioHeightLimit() {
        let layout = ResultWindowLayout(visibleFrame: CGRect(x: 0, y: 0, width: 500, height: 1000))
        let frame = layout.frame(contentHeight: 900, centeredAt: CGPoint(x: 250, y: 500))
        XCTAssertEqual(frame.width, 460)
        XCTAssertEqual(frame.height, 600)
    }

    func testUserSizeReplacesContentFitAndMayUseTheWholeVisibleFrame() {
        let screen = CGRect(x: 0, y: 25, width: 1440, height: 900)
        let layout = ResultWindowLayout(visibleFrame: screen)
        let center = CGPoint(x: screen.midX, y: screen.midY)
        let widthOnly = layout.frame(contentHeight: 300, centeredAt: center, userWidth: 1100)
        XCTAssertEqual(widthOnly.size, CGSize(width: 1100, height: 300))
        let both = layout.frame(
            contentHeight: 300, centeredAt: center, userWidth: 1100, userHeight: 820)
        XCTAssertEqual(both.size, CGSize(width: 1100, height: 820))
        let oversized = layout.frame(
            contentHeight: 300, centeredAt: center, userWidth: 5000, userHeight: 5000)
        XCTAssertEqual(oversized, screen)
    }

    func testEachDragMovesOnlyItsEdgesAndKeepsTheOppositeOnesFixed() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let layout = ResultWindowLayout(visibleFrame: screen)
        let start = CGRect(x: 320, y: 200, width: 800, height: 400)
        let delta = CGVector(dx: 50, dy: 30)
        XCTAssertEqual(
            layout.resized(start, edges: .right, by: delta),
            CGRect(x: 320, y: 200, width: 850, height: 400))
        XCTAssertEqual(
            layout.resized(start, edges: .left, by: delta),
            CGRect(x: 370, y: 200, width: 750, height: 400))
        XCTAssertEqual(
            layout.resized(start, edges: .top, by: delta),
            CGRect(x: 320, y: 200, width: 800, height: 430))
        XCTAssertEqual(
            layout.resized(start, edges: .bottom, by: delta),
            CGRect(x: 320, y: 230, width: 800, height: 370))
        XCTAssertEqual(
            layout.resized(start, edges: [.top, .left], by: CGVector(dx: -20, dy: 40)),
            CGRect(x: 300, y: 200, width: 820, height: 440))
        XCTAssertEqual(
            layout.resized(start, edges: [.bottom, .right], by: CGVector(dx: 20, dy: -40)),
            CGRect(x: 320, y: 160, width: 820, height: 440))
    }

    func testDragsStopAtTheMinimumSizeAndTheVisibleFrame() {
        let screen = CGRect(x: 0, y: 25, width: 1440, height: 900)
        let layout = ResultWindowLayout(visibleFrame: screen)
        let start = CGRect(x: 320, y: 200, width: 800, height: 400)
        let shrunk = layout.resized(
            start, edges: [.top, .left], by: CGVector(dx: 5000, dy: -5000))
        XCTAssertEqual(shrunk.size, ResultWindowLayout.minimumResize)
        XCTAssertEqual(shrunk.maxX, start.maxX)
        XCTAssertEqual(shrunk.minY, start.minY)
        let grown = layout.resized(
            start, edges: [.bottom, .right], by: CGVector(dx: 5000, dy: -5000))
        XCTAssertEqual(grown.maxX, screen.maxX)
        XCTAssertEqual(grown.minY, screen.minY)
        XCTAssertEqual(grown.minX, start.minX)
        XCTAssertEqual(grown.maxY, start.maxY)
        // Short content keeps its height when only the width is dragged, and a drag never enlarges it.
        let short = CGRect(x: 320, y: 400, width: 800, height: 90)
        XCTAssertEqual(
            layout.resized(short, edges: .right, by: CGVector(dx: -100, dy: 0)).height, 90)
        XCTAssertEqual(layout.resized(short, edges: .top, by: CGVector(dx: 0, dy: -50)).height, 90)
    }

    func testCornersResizeBothDimensionsAndEdgesOnlyOne() {
        XCTAssertTrue(ResultResizeEdges.left.changesWidth)
        XCTAssertFalse(ResultResizeEdges.left.changesHeight)
        XCTAssertTrue(ResultResizeEdges.top.changesHeight)
        XCTAssertFalse(ResultResizeEdges.top.changesWidth)
        let corner: ResultResizeEdges = [.bottom, .right]
        XCTAssertTrue(corner.changesWidth && corner.changesHeight)
    }
}

@MainActor
struct ResultPanelContentViewTests {
    @Test func resizeStripsFrameEveryEdgeAboveThePageAndFollowTheWindowSize() {
        let view = ResultPanelContentView(frame: CGRect(x: 0, y: 0, width: 800, height: 400))
        let page = NSView()
        view.setContent(page)
        view.setFrameSize(NSSize(width: 600, height: 300))
        #expect(view.subviews.first === page)
        #expect(page.frame == view.bounds)
        let strips = view.subviews.dropFirst().map(\.frame)
        #expect(strips.count == 8)
        #expect(strips.allSatisfy { view.bounds.contains($0) })
        let border = [
            CGPoint(x: 1, y: 150), CGPoint(x: 599, y: 150), CGPoint(x: 300, y: 1),
            CGPoint(x: 300, y: 299), CGPoint(x: 1, y: 1), CGPoint(x: 599, y: 299),
            CGPoint(x: 1, y: 299), CGPoint(x: 599, y: 1),
        ]
        for point in border { #expect(strips.filter { $0.contains(point) }.count == 1) }
        #expect(!strips.contains { $0.contains(CGPoint(x: 300, y: 150)) })
        let replacement = NSView()
        view.setContent(replacement)
        #expect(page.superview == nil)
        #expect(view.subviews.first === replacement)
    }
}
