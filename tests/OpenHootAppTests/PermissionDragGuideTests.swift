import AppKit
import CoreGraphics
import OpenHootInterface
import SwiftUI
import Testing

@testable import OpenHootDesktop
@testable import OpenHootViews

/// The nonactivating guide beside System Settings.
@MainActor
struct PermissionDragGuideTests {
    private let size = CGSize(width: 564, height: 138)
    private let screen = CGRect(x: 0, y: 0, width: 1728, height: 1080)

    @Test func onlyPendingAccessibilityAndScreenRecordingShowTheCard() {
        for kind in PermissionKind.allCases {
            let expected = kind == .accessibility || kind == .screenRecording
            #expect(PermissionDragGuide.needsGuide(for: kind, status: .waiting, awaitingReopen: []) == expected)
            for status in [PermissionStatus.notAsked, .asking, .granted, .denied] {
                #expect(!PermissionDragGuide.needsGuide(for: kind, status: status, awaitingReopen: []))
            }
        }
    }

    @Test func accessibilityDragDoesNotFollowALaterUnrelatedSettingsVisit() {
        let ended = PermissionDragGuide.visitEnded
        #expect(!ended(.accessibility, false, 0.5, false))
        #expect(ended(.accessibility, false, 6, true))
        #expect(ended(.accessibility, true, 0, true))
        #expect(!ended(.screenRecording, true, 0, true))
        #expect(ended(.screenRecording, true, 6, false))
    }

    @Test func aScreenRecordingGrantStopsOnlyItsOwnGuide() {
        let pending: Set<PermissionKind> = [.screenRecording]
        #expect(!PermissionDragGuide.needsGuide(for: .screenRecording, status: .waiting, awaitingReopen: pending))
        #expect(PermissionDragGuide.needsGuide(for: .accessibility, status: .waiting, awaitingReopen: pending))
    }

    @Test func theDragSuppliesTheRunningBundleEvenWithMultipleCopiesInstalled() {
        let item = AppBundleDragView.bundleItem()
        #expect(item.data(forType: .fileURL) == Bundle.main.bundleURL.dataRepresentation)
    }

    @Test func onlyOneDragStartsPerPressAndAnUnfinishedDropBlocksRetries() throws {
        let view = AppBundleDragView()
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let down = try mouse(.leftMouseDown)
        let moved = NSPoint(x: 4, y: 0)
        view.mouseDown(with: down)
        #expect(!view.takeDrag(at: NSPoint(x: 1, y: 1), sessionInProgress: false))
        view.mouseUp(with: try mouse(.leftMouseUp))
        #expect(!view.takeDrag(at: moved, sessionInProgress: false))

        view.mouseDown(with: down)
        #expect(view.takeDrag(at: moved, sessionInProgress: false))
        #expect(!view.takeDrag(at: moved, sessionInProgress: false))
        view.mouseDown(with: down)
        #expect(!view.takeDrag(at: moved, sessionInProgress: true))
        #expect(!view.takeDrag(at: moved, sessionInProgress: false))
        view.mouseDown(with: down)
        #expect(view.takeDrag(at: moved, sessionInProgress: false))
    }

    @Test func mouseUpWhileSettingsIsConfirmingRechecksOnceBeforeTheLateDropCallback() {
        let card = DragGuideCard(kind: .screenRecording, name: "OpenHoot", icon: NSImage())
        let permissions = SystemPermissions(openURL: { _ in true }, screenRecordingInNewLaunch: { nil })
        permissions.openSettings(.screenRecording)
        let visit = permissions.settingsVisit
        card.onRelease = permissions.refreshAfterDrag
        card.shownAt = .now
        card.beganDrag()
        card.updateDrag(sessionInProgress: true, buttonDown: true)
        #expect(card.dragging && permissions.settingsVisit == visit)
        card.updateDrag(sessionInProgress: true, buttonDown: false)
        #expect(!card.dragging && !card.dropped)
        #expect(card.caption.english.contains("+") && card.caption.chinese.contains("+"))
        #expect(card.animationStart(reduceMotion: false) == nil)
        card.updateDrag(sessionInProgress: true, buttonDown: false)
        card.endedDrag(accepted: true)
        #expect(card.dropped && permissions.settingsVisit == visit + 1)
        #expect(permissions.status(.screenRecording) == .waiting && permissions.awaitingReopen.isEmpty)
        permissions.applyScreenRecordingProbe(true)
        #expect(permissions.awaitingReopen == [.screenRecording])
    }

    @Test func aLostEndCallbackOrACancelledDragDoesNotLeaveTheGuideDimmed() {
        let card = DragGuideCard(kind: .screenRecording, name: "OpenHoot", icon: NSImage())
        let original = card.caption
        var releases = 0
        card.onRelease = { releases += 1 }
        card.beganDrag()
        card.updateDrag(sessionInProgress: true, buttonDown: false)
        card.updateDrag(sessionInProgress: false, buttonDown: false)
        #expect(!card.dragging && card.caption == original && releases == 1)
        card.beganDrag()
        card.endedDrag(accepted: false)
        #expect(!card.dragging && card.caption == original && releases == 2)
        card.beganDrag()
        card.endedDrag(accepted: true)
        #expect(card.dropped && releases == 3)
    }

    @Test func theCardSitsUnderTheListWhenThereIsRoom() {
        let settings = CGRect(x: 400, y: 300, width: 800, height: 600)
        let (origin, edge) = DragGuidePlacement.place(size, beside: settings, within: screen)
        #expect(edge == .below)
        // The row, excluding Back, lines up under the pane to the right of the sidebar.
        let sidebar = min(260, settings.width * 0.32)
        #expect(
            origin.x + (size.width + DragGuidePlacement.backColumn) / 2
                == settings.minX + sidebar + (settings.width - sidebar) / 2)
        #expect(
            origin.y + size.height - DragGuidePlacement.inset == settings.minY
                - DragGuidePlacement.gap)
    }

    @Test func withoutRoomBelowItGoesBesideTheWindowOrOverItsBottom() {
        let low = CGRect(x: 300, y: 20, width: 800, height: 900)
        #expect(DragGuidePlacement.place(size, beside: low, within: screen).edge == .right)
        let lowRight = CGRect(x: 900, y: 20, width: 800, height: 900)
        #expect(DragGuidePlacement.place(size, beside: lowRight, within: screen).edge == .left)
        let full = CGRect(x: 0, y: 0, width: 1728, height: 1080)
        let (origin, edge) = DragGuidePlacement.place(size, beside: full, within: screen)
        #expect(edge == .inside)
        #expect(screen.contains(CGRect(origin: origin, size: size)))
        let nearBottom = full.offsetBy(dx: 0, dy: 100)
        let fallback = DragGuidePlacement.place(size, beside: nearBottom, within: screen)
        #expect(fallback.edge == .inside)
        #expect(fallback.origin.y == origin.y)
    }

    @Test func theCardStaysOnTheVisibleScreen() {
        let offLeft = CGRect(x: -500, y: 400, width: 800, height: 600)
        let (origin, _) = DragGuidePlacement.place(size, beside: offLeft, within: screen)
        #expect(origin.x >= screen.minX)
    }

    @Test func theWindowListGivesTheLargestOrdinaryWindowInAppKitCoordinates() {
        let windows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: pid_t(7), kCGWindowLayer as String: 0,
                kCGWindowBounds as String: ["X": 100, "Y": 50, "Width": 900, "Height": 700]
                    as [String: CGFloat],
            ],
            // A sheet, a menu-bar item and another app's window are not System Settings' main one.
            [
                kCGWindowOwnerPID as String: pid_t(7), kCGWindowLayer as String: 0,
                kCGWindowBounds as String: ["X": 300, "Y": 80, "Width": 300, "Height": 200]
                    as [String: CGFloat],
            ],
            [
                kCGWindowOwnerPID as String: pid_t(7), kCGWindowLayer as String: 25,
                kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1728, "Height": 33]
                    as [String: CGFloat],
            ],
            [
                kCGWindowOwnerPID as String: pid_t(9), kCGWindowLayer as String: 0,
                kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1600, "Height": 1000]
                    as [String: CGFloat],
            ],
        ]
        let frame = SystemSettingsWindow.mainWindow(of: 7, in: windows)
        #expect(frame == CGRect(x: 100, y: 50, width: 900, height: 700))
        #expect(
            SystemSettingsWindow.appKitFrame(frame!, primaryHeight: 1080)
                == CGRect(x: 100, y: 330, width: 900, height: 700))
    }

    @Test func captionAndArrowAgreeInBothLanguages() {
        let card = DragGuideCard(kind: .screenRecording, name: "OpenHoot Dev", icon: NSImage())
        #expect(card.caption.english.contains("OpenHoot Dev to the list above"))
        #expect(card.caption.chinese.contains("上方列表，开启录屏权限"))
        #expect(card.edge.rotation == .zero)
        let above = card.caption
        card.edge = .inside
        #expect(card.caption == above)
        card.edge = .right
        #expect(card.edge.rotation == .degrees(-90))
        #expect(card.caption.english.contains("on the left"))
        #expect(card.caption.chinese.contains("左侧列表"))
        card.edge = .left
        #expect(card.edge.rotation == .degrees(90))
        #expect(card.caption.english.contains("on the right"))
        #expect(card.caption.chinese.contains("右侧列表"))
        let accessibility = DragGuideCard(kind: .accessibility, name: "OpenHoot", icon: NSImage())
        #expect(accessibility.caption.english.contains("Accessibility"))
        #expect(accessibility.caption.chinese.contains("辅助功能"))
    }

    @Test func arrowMovesOnlyWhileInvitingADrag() {
        let card = DragGuideCard(kind: .accessibility, name: "OpenHoot", icon: NSImage())
        #expect(card.animationStart(reduceMotion: false) == nil)
        card.shownAt = .now
        #expect(card.animationStart(reduceMotion: true) == nil)
        #expect(card.animationStart(reduceMotion: false) == card.shownAt)
        #expect(DragGuideCard.arrowLift(at: 0) == 0)
        #expect(DragGuideCard.arrowLift(at: 0.4) == 6)
        #expect(DragGuideCard.arrowLift(at: 1.2) == 0)
        #expect(DragGuideCard.arrowLift(at: 2) > 5.9)
        card.beganDrag()
        #expect(card.animationStart(reduceMotion: false) == nil)
        card.endedDrag(accepted: false)
        #expect(card.animationStart(reduceMotion: false) != nil)
        card.beganDrag()
        card.endedDrag(accepted: true)
        #expect(card.animationStart(reduceMotion: false) == nil)
    }

    @Test func theEntireRowDragsButBackReturnsToTheApp() throws {
        let iconURL = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "assets/brand/AppIcon-Preview.icns")
        let icon = try #require(NSImage(contentsOf: iconURL))
        for language in AppLanguage.allCases {
            let card = DragGuideCard(kind: .screenRecording, name: "OpenHoot Dev", icon: icon)
            var actions: [String] = []
            let view = DragGuideCardView(
                card: card, language: language, dismiss: { actions.append("dismiss") }, back: { actions.append("back") }
            )
            .environment(\.accessibilityEnabled, true)
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: .aqua)
            #expect(host.fittingSize == size)
            let panel = NSPanel(
                contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            panel.contentView = host
            defer { panel.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try renderPreview("permission-guide-\(language.rawValue)", in: host)
            let rowY = DragGuidePlacement.inset + 16 + 21
            let rowStart = DragGuidePlacement.inset + 10 + DragGuidePlacement.backColumn
            let drag = try #require(host.hitTest(CGPoint(x: rowStart + 20, y: rowY)) as? AppBundleDragView)
            #expect(host.hitTest(CGPoint(x: size.width - 40, y: rowY)) === drag)
            #expect(host.hitTest(CGPoint(x: rowStart + 20, y: size.height - rowY)) !== drag)
            #expect(host.hitTest(CGPoint(x: 48, y: rowY)) !== drag)
            let original = card.caption
            drag.began()
            #expect(card.dragging)
            drag.ended(false)
            #expect(!card.dragging && card.caption == original)
            drag.began()
            card.updateDrag(sessionInProgress: true, buttonDown: false)
            host.layoutSubtreeIfNeeded()
            try renderPreview("permission-finishing-\(language.rawValue)", in: host)
            drag.ended(true)
            #expect(!card.dragging && card.caption.english.contains("confirm if prompted"))
            #expect(actions.isEmpty)
            host.appearance = NSAppearance(named: .darkAqua)
            host.layoutSubtreeIfNeeded()
            try renderPreview("permission-dropped-\(language.rawValue)", in: host)
            let back = try #require(accessibilityNode("permissions.guide.back", in: host))
            #expect(back.accessibilityPerformPress?() == true)
            #expect(actions == ["dismiss", "back"])
        }
    }
}

/// A new launch of OpenHoot answers whether it has screen recording (owner 2026-12-04): macOS gives
/// the grant only to processes that start after it.
struct PermissionProbeTests {
    @MainActor
    @Test func changingScreenRecordingOutsideTheAppOffersReopenWithoutASecondRequest() {
        let permissions = SystemPermissions()
        permissions.applyScreenRecordingProbe(false)
        #expect(permissions.status(.screenRecording) == .notAsked)
        permissions.applyScreenRecordingProbe(true)
        #expect(permissions.status(.screenRecording) == .waiting)
        #expect(permissions.awaitingReopen == [.screenRecording])
        permissions.applyScreenRecordingProbe(nil)
        #expect(permissions.awaitingReopen == [.screenRecording])
        permissions.applyScreenRecordingProbe(false)
        #expect(permissions.awaitingReopen.isEmpty)
    }

    @MainActor
    @Test func aLaterProbeClearsOnlyTheFailureItResolves() {
        let permissions = SystemPermissions()
        permissions.applyScreenRecordingRepairFailure(.unavailable)
        permissions.applyScreenRecordingProbe(nil)
        #expect(permissions.screenRecordingRepairFailure == .unavailable)
        permissions.applyScreenRecordingProbe(false)
        #expect(permissions.screenRecordingRepairFailure == nil)
        #expect(permissions.status(.screenRecording) == .waiting)
        permissions.applyScreenRecordingRepairFailure(.resetFailed)
        permissions.applyScreenRecordingProbe(false)
        #expect(permissions.screenRecordingRepairFailure == .resetFailed)
        permissions.applyScreenRecordingProbe(true)
        #expect(permissions.screenRecordingRepairFailure == nil)
        #expect(permissions.awaitingReopen.contains(.screenRecording))
    }

    @Test func recordingRepairIsAlwaysScopedToTheCurrentOpenHootApp() throws {
        for id in ["ai.adastralab.openhoot.dev", "ai.adastralab.openhoot.preview", "ai.adastralab.openhoot"] {
            #expect(try ScreenRecordingRepair.arguments(for: id) == ["reset", "ScreenCapture", id])
        }
        for id in [nil, "", "ai.adastralab.openhoot.other"] {
            #expect(throws: ScreenRecordingRepair.Failure.self) { try ScreenRecordingRepair.arguments(for: id) }
        }
    }

    @Test func recordingRepairKeepsWorkingGrantsAndDoesNotResetAfterAProbeFailure() throws {
        var resets = 0
        func prepare(_ current: Bool, _ newLaunch: Bool?) throws -> ScreenRecordingRepair.Result {
            try ScreenRecordingRepair.prepare(current: { current }, newLaunch: { newLaunch }, reset: { resets += 1 })
        }
        #expect(try prepare(true, false) == .granted)
        #expect(try prepare(false, true) == .reopen)
        #expect(throws: ScreenRecordingRepair.Failure.unavailable) { try prepare(false, nil) }
        var granted = false
        let changed = try ScreenRecordingRepair.prepare(
            current: { granted },
            newLaunch: {
                granted = true
                return false
            }, reset: { resets += 1 })
        #expect(changed == .granted)
        #expect(resets == 0)
        #expect(try prepare(false, false) == .request)
        #expect(resets == 1)
        #expect(throws: ScreenRecordingRepair.Failure.resetFailed) {
            try ScreenRecordingRepair.prepare(
                current: { false }, newLaunch: { false }, reset: { throw ScreenRecordingRepair.Failure.resetFailed })
        }
    }

    @Test func theExitStatusSaysWhetherANewLaunchHasScreenRecording() {
        #expect(PermissionProbe.answer(exitStatus: PermissionProbe.granted) == true)
        #expect(PermissionProbe.answer(exitStatus: PermissionProbe.notGranted) == false)
        // A crash or an App that never reached the probe is no answer.
        #expect(PermissionProbe.answer(exitStatus: 0) == nil)
        #expect(PermissionProbe.answer(exitStatus: 1) == nil)
    }

    @Test func anythingButTheProbeArgumentGoesOnToStartTheApp() {
        // These return; with the argument after the executable the process would exit instead.
        PermissionProbe.answerIfAsked(["OpenHoot"])
        PermissionProbe.answerIfAsked(["OpenHoot", "--render-cues", "/tmp/cues"])
        // The executable's own path is never the argument.
        PermissionProbe.answerIfAsked([PermissionProbe.argument])
    }

    @Test func outsideAnAppBundleThereIsNoNewLaunchToAsk() {
        #expect(PermissionProbe.screenRecordingInNewLaunch() == nil)
    }
}
