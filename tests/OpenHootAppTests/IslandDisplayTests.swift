import CoreGraphics
import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation

/// On several displays the island hangs from the one under the pointer (owner 2026-12-08).
@Suite
struct IslandDisplayTests {
    /// A notched built-in display with an external one to its right and a third one above it.
    private let builtIn = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    private let right = CGRect(x: 1728, y: -200, width: 2560, height: 1440)
    private let above = CGRect(x: 0, y: 1117, width: 1920, height: 1080)
    private var displays: [CGRect] { [builtIn, right, above] }

    private var externalPill: NotchGeometry {
        NotchGeometry(
            hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
            centerX: right.midX, topY: right.maxY, screenWidth: right.width)
    }

    private var pillCenter: CGPoint {
        CGPoint(x: right.midX, y: right.maxY - 22)
    }

    private var topEdge: CGPoint {
        CGPoint(x: right.midX, y: right.maxY - 1)
    }

    private var notch: NotchGeometry {
        NotchGeometry(
            hasNotch: true, notchWidth: 185, rowHeight: 32, topInset: 0,
            centerX: builtIn.midX, topY: builtIn.maxY, screenWidth: builtIn.width)
    }

    @Test @MainActor func idleIslandStopsDrawingAndTakingClicksWhenItMovesOffTheNotch() {
        let model = ActivityOverlayModel(geometry: notch)
        #expect(model.showsIsland)
        model.pointer(inside: true)

        model.geometry = externalPill
        #expect(!model.showsIsland)
        #expect(!model.contains(pillCenter))
        #expect(!model.canRevealAtTopEdge(topEdge))

        model.geometry = notch
        #expect(model.showsIsland)
        #expect(model.contains(CGPoint(x: builtIn.midX, y: builtIn.maxY - 16)))
    }

    @Test @MainActor func hintTemporarilyRestoresTheExternalPillWithoutATask() {
        let model = ActivityOverlayModel(geometry: externalPill)
        model.show(hint: AppText(verbatim: "请下载语音模型"))
        #expect(model.showsIsland)
        #expect(model.layout.height <= NotchGeometry.firstLine)
        #expect(model.contains(pillCenter))
        model.pointer(inside: true)
        model.show(hint: nil)
        #expect(!model.showsIsland)
        #expect(!model.contains(pillCenter))
    }

    @Test @MainActor func taskAppearsOnExternalDisplayAndLeavesAfterItsRingExpires() {
        let model = ActivityOverlayModel(geometry: externalPill)
        let now = Date().timeIntervalSince1970 * 1000
        var task = TaskSnapshot(
            id: "t1", seq: 1, origin: .user, kind: .research, title: "任务", dispatchText: "请求",
            status: .running, startedAt: now - 60_000)
        model.apply(.task(task))
        #expect(model.showsIsland && model.showsGlance)
        #expect(model.contains(pillCenter))
        #expect(model.layout.height == model.rowHeight)
        #expect(!model.contains(CGPoint(x: right.midX, y: right.maxY - 48)))
        model.menuOpen = true
        #expect(model.taskLineFrame?.contains(pillCenter) == true)
        model.menuOpen = false
        model.geometry = notch
        #expect(model.layout.height == model.rowHeight + NotchGeometry.glanceLine)
        model.geometry = externalPill

        task.status = .done
        task.finishedAt = now
        task.resultMode = .text
        model.apply(.task(task))
        #expect(model.showsIsland)

        task.finishedAt = now - (ActivityOverlayModel.ringRetention + 1) * 1000
        model.apply(.task(task))
        #expect(!model.showsIsland)
        #expect(!model.contains(pillCenter))
        #expect(model.islandTasks.map(\.id) == ["t1"])
        #expect(!model.contains(topEdge))
        #expect(!model.canRevealAtTopEdge(pillCenter))
        #expect(model.canRevealAtTopEdge(topEdge))
        model.pointer(inside: model.canRevealAtTopEdge(topEdge))
        #expect(model.showsIsland && model.showsDetail)
    }

    @Test @MainActor func externalConfirmationUsesItsContentHeightAndCanBeReopenedFromTheEdge() {
        let model = ActivityOverlayModel(geometry: externalPill)
        model.connectorReviewHeight = NotchGeometry.confirmation
        #expect(model.showsIsland)
        #expect(model.layout.height == NotchGeometry.confirmation)
        model.connectorReviewHeight = nil
        model.connectorReviewFolded = true
        #expect(model.canRevealAtTopEdge(topEdge))
        var reopened = false
        model.onUnfoldConnectorReview = { reopened = true }
        model.pointer(inside: model.canRevealAtTopEdge(topEdge))
        #expect(reopened)
    }

    @Test func followsThePointerToAnotherDisplay() {
        let point = CGPoint(x: 2400, y: 600)
        #expect(NotchGeometry.display(under: point, among: displays, current: builtIn) == right)
        #expect(
            NotchGeometry.display(under: CGPoint(x: 800, y: 400), among: displays, current: right)
                == builtIn)
    }

    /// Pushed to the top of the built-in display to reach the notch, the pointer reads as its top edge,
    /// which the display above shares as its bottom edge.
    @Test func topEdgeBelongsToTheDisplayBelowIt() {
        let notch = CGPoint(x: 864, y: 1117)
        #expect(NotchGeometry.display(under: notch, among: displays, current: above) == builtIn)
        #expect(
            NotchGeometry.display(
                under: CGPoint(x: 864, y: 1117.5), among: displays, current: builtIn)
                == above)
    }

    @Test func leftEdgeBelongsToTheDisplayOnTheRight() {
        let edge = CGPoint(x: 1728, y: 500)
        #expect(NotchGeometry.display(under: edge, among: displays, current: builtIn) == right)
    }

    @Test func staysWhereItIsOffEveryDisplay() {
        let gap = CGPoint(x: 2000, y: 1300)
        #expect(NotchGeometry.display(under: gap, among: displays, current: right) == right)
        // The display it hung from was unplugged: the first one, with the menu bar, takes it.
        let unplugged = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        #expect(NotchGeometry.display(under: gap, among: displays, current: unplugged) == builtIn)
        #expect(NotchGeometry.display(under: gap, among: [], current: right) == nil)
    }
}
