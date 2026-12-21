import AppKit
import QuartzCore
import SwiftUI
import Testing

@testable import OpenHootDesktop
@testable import OpenHootViews

/// Synthetic screens and transparent, unordered panels. No mouse input or display capture.
@MainActor
struct SkydivePointerOverlayTests {
    private let displays = [
        CGRect(x: 0, y: 0, width: 1440, height: 900),
        CGRect(x: -1200, y: -200, width: 1200, height: 920),
        CGRect(x: 180, y: -800, width: 1280, height: 800),
    ]

    @Test func quartzOriginAndContinuousRetargetAcrossMonitors() throws {
        let left = CGRect(x: -1200, y: 180, width: 1200, height: 920)
        #expect(SkydivePointerMotion.quartz(left, top: 900) == displays[1])
        let above = CGRect(x: 180, y: 900, width: 1280, height: 800)
        #expect(SkydivePointerMotion.quartz(above, top: 900) == displays[2])
        var motion = SkydivePointerMotion()
        let first = CGPoint(x: 680, y: 450)
        let second = CGPoint(x: -300, y: 250)
        let third = CGPoint(x: 260, y: -420)
        func move(_ point: CGPoint, at time: TimeInterval) -> Int? {
            motion.update(.init(.move, at: point), at: time, displays: displays, mouse: .zero, reduced: false)
        }
        #expect(move(first, at: 0) == 0)
        #expect(motion.from == .zero && motion.duration > 0)
        #expect(move(second, at: 1) == 1)
        #expect(motion.from == first && motion.to == second && motion.duration <= 0.17)
        let during = 1 + motion.duration * 0.5
        let halfway = motion.position(at: during)
        #expect(halfway.x < first.x && halfway.x > second.x)
        #expect(move(third, at: during) == 2)
        #expect(motion.from == halfway && motion.duration > 0)
        let landing = during + motion.duration
        let time = during + 0.01
        let before = motion.position(at: time)
        #expect(motion.update(.init(.success), at: time, displays: displays, mouse: .zero, reduced: false) == 2)
        #expect(motion.position(at: time) == before && motion.to == third && motion.arrival == landing)
        #expect(motion.position(at: landing + 0.001) == third)
    }

    @Test func absentOrInvalidTargetNeverCreatesAPointer() {
        var motion = SkydivePointerMotion()
        let mouse = CGPoint(x: 300, y: 40)
        for target: CGPoint? in [nil, .init(x: 9000, y: 10), .init(x: CGFloat.nan, y: 0)] {
            #expect(
                motion.update(.init(.click, at: target), at: 0, displays: displays, mouse: mouse, reduced: false) == 0)
            #expect(!motion.located && motion.to == mouse && motion.duration == 0)
        }
        let left = CGPoint(x: -200, y: 20)
        #expect(motion.update(.init(.typing, at: left), at: 1, displays: displays, mouse: mouse, reduced: false) == 1)
        #expect(motion.located && motion.from == mouse && motion.to == left && motion.duration > 0)
        #expect(motion.update(.init(.click), at: 2, displays: [displays[0]], mouse: mouse, reduced: false) == 0)
        #expect(!motion.located && motion.to == mouse)
        #expect(motion.update(.init(.working), at: 3, displays: [], mouse: mouse, reduced: false) == nil)
    }

    @Test func arrowFacesIntoTheDisplayNearAllFourCorners() {
        var motion = SkydivePointerMotion()
        for screen in displays {
            for x in [screen.minX, screen.midX, screen.maxX - 1] {
                for y in [screen.minY, screen.midY, screen.maxY - 1] {
                    let point = CGPoint(x: x, y: y)
                    _ = motion.update(.init(.move, at: point), at: 0, displays: [screen], mouse: .zero, reduced: true)
                    let inset = CGPoint(x: 20, y: 25).applying(motion.orientation(in: screen))
                    #expect(screen.contains(CGPoint(x: x + inset.x, y: y + inset.y)))
                    let label = SkydivePointerMotion.labelFrame.applying(motion.orientation(in: screen))
                    #expect(screen.contains(label.offsetBy(dx: x, dy: y)))
                    #expect(motion.duration == 0 && motion.to == point)
                }
            }
        }
    }

    @Test func aColdPanelAndFastCompletedCallsPreserveTheWholeClick() throws {
        var playback = SkydivePointerPlayback()
        var motion = SkydivePointerMotion()
        let first = CGPoint(x: 1200, y: 720)
        let second = CGPoint(x: 340, y: 240)
        #expect(playback.enqueue(.init(.click, at: first), located: false) == true)
        #expect(playback.enqueue(.init(.success), located: false) == true)
        let initial = playback.pop(at: 10)
        let click = try #require(initial)
        _ = motion.update(click, at: 10, displays: displays, mouse: .zero, reduced: false)
        motion.startIfNew(at: 10, ready: 10.2)
        #expect(motion.position(at: 10.2) == .zero)
        #expect(motion.position(at: motion.arrival) == first)
        playback.didClick(at: motion.arrival)
        #expect(playback.pop(at: motion.arrival) == nil)
        #expect(playback.enqueue(.init(.click), located: true) == false)
        #expect(playback.enqueue(.init(.move, at: .zero), located: true) == true)
        #expect(playback.enqueue(.init(.click, at: second), located: true) == true)
        #expect(playback.enqueue(.init(.working), located: true) == true)
        #expect(playback.enqueue(.init(.success), located: true) == true)
        #expect(playback.pending.map(\.kind) == [.click, .success])
        let release = motion.arrival + SkydivePointerPlayback.tapDuration
        #expect(playback.pop(at: release - 0.001) == nil)
        let remaining = playback.pop(at: release)
        let next = try #require(remaining)
        _ = motion.update(next, at: release, displays: displays, mouse: .zero, reduced: false)
        #expect(motion.from == first && motion.to == second && motion.duration > 0)
        playback.didClick(at: motion.arrival)
        #expect(playback.pop(at: release) == nil)
        #expect(playback.pop(at: playback.available)?.kind == .success)
    }

    @Test func repeatedMovesRetargetSmoothlyAndBurstsKeepTheNewestClicks() {
        var motion = SkydivePointerMotion()
        var playback = SkydivePointerPlayback()
        for i in 1...30 {
            let target = CGPoint(x: 500 + 5 * i, y: 120)
            let now = Double(i) / 80
            let previous = motion.position(at: now)
            _ = motion.update(.init(.move, at: target), at: now, displays: displays, mouse: .zero, reduced: false)
            #expect(motion.from == previous)
            #expect(motion.position(at: now + 0.012).x > previous.x)
            #expect(playback.enqueue(.init(.click, at: target), located: true) == true)
        }
        #expect(motion.from.x > 500 && motion.to.x == 650)
        #expect(playback.pending.count == 3 && playback.pending.last?.point == motion.to)
        #expect(playback.enqueue(.init(.click, at: .zero, clickCount: 3), located: true) == true)
        #expect(playback.pending.count == 3 && playback.pending.allSatisfy { $0.point == .zero })
    }

    @Test func arrowAndIdentityPaintAtTheDestination() throws {
        let size = CGSize(width: 180, height: 96)
        let screen = CGRect(origin: .zero, size: size)
        let panel = SkydivePointerPanel(frame: screen.offsetBy(dx: -8000, dy: -8000))
        let point = CGPoint(x: 32, y: 36)
        var motion = SkydivePointerMotion()
        _ = motion.update(.init(.move, at: point), at: 0, displays: [screen], mouse: .zero, reduced: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        panel.render(.move, motion: motion, origin: .zero, display: screen, now: 0, reduced: true)
        let canvas = try #require(panel.contentView?.layer?.sublayers?.first)
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext)
        context.clear(screen)
        canvas.render(in: context)
        var arrow = 0
        var label = 0
        var outside = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.8 else { continue }
                if !(30...116).contains(x) { outside += 1 }
                if color.blueComponent > color.redComponent + 0.12 {
                    if x < 49 { arrow += 1 } else { label += 1 }
                }
            }
        }
        #expect(arrow > 30 && label > 150 && outside == 0)
        #expect(!panel.isVisible)
    }

    @Test func keyFeedbackKeepsTheCurrentChordDuringTapsAndFadesOnRelease() {
        var state = SkydiveKeyFeedback()
        state.update(.init(.key, keys: ["up", "left"], held: true))
        #expect(state.held == ["↑", "←"] && state.tap == nil)
        state.update(.init(.key, keys: ["escape"]))
        #expect(state.held == ["↑", "←"] && state.tap == ["Esc"])
        #expect(state.readableDuration == 1.5)
        #expect(state.expire(revision: state.revision) == true)
        #expect(state.held == ["↑", "←"] && state.tap == nil)
        state.update(.init(.key, keys: ["left"], held: true))
        #expect(state.held == ["←"])
        state.update(.init(.key, held: true))
        #expect(state.held.isEmpty && state.tap == ["←"] && state.readableDuration == 1.5)
        let released = state.revision
        state.update(.init(.key, keys: ["left"]))
        #expect(state.expire(revision: released) == false)
        #expect(state.tap == ["←"])
        #expect(state.expire(revision: state.revision) == true)
        #expect(state.tap == nil && state.held.isEmpty)
    }

    @Test func rapidTapsStayGroupedUntilExpiryWithoutCollectingTypedText() {
        var state = SkydiveKeyFeedback()
        for key in ["1", "2", "3", "4", "shift+z"] { state.update(.init(.key, keys: [key])) }
        #expect(state.recent == [["2"], ["3"], ["4"]])
        #expect(state.tap == ["⇧", "Z"])
        state.update(.init(.key, keys: ["ctrl+option+cmd+t"]))
        #expect(state.recent == [["⇧", "Z"]])
        state.update(.init(.typing))
        #expect(state.recent.isEmpty && state.tap == [])
        state.update(.init(.key, keys: ["tab"]))
        state.update(.init(.key, keys: ["return"]))
        #expect(state.recent == [["⇥"]])
        #expect(state.expire(revision: state.revision) == true)
        #expect(state.recent.isEmpty && state.tap == nil)
    }

    @Test func typingIsPrivateAndKeycapsCanBeCancelledBeforeRendering() {
        let keyboard = SkydiveKeyOverlay()
        keyboard.show(.init(.typing, keys: ["secret"]))
        #expect(keyboard.feedback.tap == [] && keyboard.feedback.readableDuration < 1)
        keyboard.show(.init(.key, keys: ["a"]))
        #expect(keyboard.feedback.tap == ["A"] && keyboard.feedback.readableDuration == 1.5)
        keyboard.show(.init(.key, keys: ["right"], held: true))
        #expect(keyboard.feedback.held == ["→"])
        keyboard.hide()
        #expect(keyboard.feedback.held.isEmpty && keyboard.feedback.tap == nil)
    }

    @Test func mouseDownIsReadableBeforeQuickReleaseAndRealHoldsSurviveOtherInput() throws {
        var mouse = SkydiveMouseFeedback()
        mouse.update(.down(.left), at: 0)
        mouse.update(.up(.left), at: 0.012)
        #expect(mouse.badges.first?.phase == .down)
        let reveal = try #require(mouse.deadline)
        #expect(reveal >= 0.25)
        mouse.advance(to: reveal)
        #expect(mouse.badges.first?.phase == .up)
        mouse.update(.down(.right), at: 1)
        mouse.update(.wheel(dx: 0, dy: -1), at: 1.4)
        #expect(mouse.badges.map(\.phase) == [.up, .held, .wheel("↑")])
        mouse.advance(to: 10)
        #expect(mouse.badges.map(\.id) == [.right])
        #expect(mouse.deadline == nil)
        mouse.update(.up(.right), at: 11)
        #expect(mouse.badges.first?.phase == .up)
        mouse.advance(to: 13)
        #expect(mouse.badges.isEmpty)
    }

    @Test func aNativeDragStaysHeldUntilReleaseWithoutShowingASecondPress() {
        var mouse = SkydiveMouseFeedback()
        mouse.update(.down(.left), at: 0)
        mouse.update(.dragging(.left), at: 0.15)
        mouse.advance(to: 2)
        #expect(mouse.badges.first?.phase == .held && mouse.badges.first?.drag == true)
        mouse.update(.up(.left), at: 3)
        #expect(mouse.badges.first?.phase == .up && mouse.badges.first?.drag == true)
        mouse.advance(to: 5)
        #expect(mouse.badges.isEmpty)
    }

    @Test func completedGesturesKeepTheButtonAndCountAndScrollPreservesDirection() {
        var mouse = SkydiveMouseFeedback()
        mouse.update(.click(.middle, 2), at: 0)
        mouse.update(.drag(.left), at: 0.01)
        #expect(mouse.badges.map(\.phase) == [.down, .down])
        mouse.advance(to: 0.5)
        #expect(mouse.badges.map(\.phase) == [.up, .up])
        #expect(mouse.badges.map(\.id) == [.middle, .left])
        #expect(mouse.badges.first?.count == 2 && mouse.badges.last?.drag == true)
        mouse.advance(to: 2.1)
        for (dx, dy, symbol) in [(1, 0, "→"), (-2, 1, "↙"), (0, 3, "↓"), (Int.min, 0, "←"), (0, 0, "")] {
            var mouse = SkydiveMouseFeedback()
            mouse.update(.wheel(dx: dx, dy: dy), at: 3)
            #expect(mouse.badges.map(\.phase) == [.wheel(symbol)])
        }
    }

    @Test func mouseAndKeyboardCoexistAndCancelBeforeRendering() {
        let overlay = SkydiveKeyOverlay()
        overlay.show(.init(.key, keys: ["up"], held: true))
        overlay.show(.init(.mouse, mouse: .down(.right)))
        overlay.show(.init(.key, keys: ["escape"]))
        let revision = overlay.feedback.revision
        overlay.show(.init(.scroll, mouse: .wheel(dx: 1, dy: 1)))
        #expect(overlay.feedback.revision == revision)
        #expect(overlay.feedback.held == ["↑"] && overlay.feedback.tap == ["Esc"])
        #expect(overlay.mouse.badges.map(\.id) == [.right, nil])
        overlay.hide()
        #expect(!overlay.feedback.visible && overlay.mouse.badges.isEmpty)
    }

    @Test func rapidBatchInputsKeepCountsAndRecentWheelChanges() {
        var mouse = SkydiveMouseFeedback()
        mouse.update(.click(.left, 1), at: 0)
        mouse.update(.click(.left, 1), at: 0.01)
        mouse.update(.wheel(dx: 0, dy: -1), at: 0.01)
        mouse.update(.wheel(dx: 0, dy: 3), at: 0.02)
        #expect(mouse.badges.first?.count == 2)
        #expect(mouse.badges.last?.phase == .wheel("↑↓"))
        mouse.update(.down(.left), at: 0.03)
        mouse.update(.up(.left), at: 0.05)
        mouse.update(.click(.left, 1), at: 0.05)
        #expect(mouse.badges.first?.count == 1)
    }

    @Test func interruptionClearsOnlyUnfinishedHolds() {
        let overlay = SkydiveKeyOverlay()
        defer { overlay.hide() }
        overlay.show(.init(.mouse, mouse: .down(.left)))
        #expect(overlay.hasPendingHold)
        overlay.show(.init(.mouse, mouse: .up(.left)))
        #expect(!overlay.hasPendingHold)
        overlay.show(.init(.mouse, mouse: .click(.right, 2)))
        #expect(!overlay.hasPendingHold)
        overlay.show(.init(.key, keys: ["right"], held: true))
        #expect(overlay.hasPendingHold)
    }

    @Test func renderCombinedInputFeedbackOffscreen() throws {
        var keys = SkydiveKeyFeedback()
        keys.update(.init(.key, keys: ["right"], held: true))
        var mouse = SkydiveMouseFeedback()
        mouse.update(.click(.left, 2), at: 0)
        let down = mouse
        mouse.advance(to: 0.5)
        let up = mouse
        mouse.update(.down(.right), at: 3)
        mouse.update(.wheel(dx: 0, dy: 1), at: 3.5)
        let held = mouse
        keys.update(.init(.key, keys: ["shift+cmd+t"]))
        mouse.update(.click(.middle, 1), at: 3.6)
        let view = VStack(spacing: 6) {
            SkydiveKeyStrip(state: .init(), mouse: down)
            SkydiveKeyStrip(state: .init(), mouse: up)
            SkydiveKeyStrip(state: keys, mouse: held)
            SkydiveKeyStrip(state: keys, mouse: mouse).frame(width: 410)
        }.frame(width: 560).padding(12).background(Color(white: 0.91))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 584, height: 416),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try renderPreview("skydive-input-feedback", in: host)
        #expect(!window.isVisible)
    }

    @Test func panelIsClickThroughAndOnlyAnimatesKnownClicks() throws {
        let frame = CGRect(x: -8000, y: -8000, width: 480, height: 320)
        let panel = SkydivePointerPanel(frame: frame)
        #expect(!panel.isVisible && !panel.canBecomeKey && !panel.canBecomeMain && panel.ignoresMouseEvents)
        #expect(SkydiveWindowOverlay.isPointerFeedback(panel))
        panel.ignoresMouseEvents = false
        #expect(!SkydiveWindowOverlay.isPointerFeedback(panel))
        panel.ignoresMouseEvents = true
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.collectionBehavior.contains([.fullScreenAuxiliary, .canJoinAllSpaces, .ignoresCycle]))
        let screen = CGRect(origin: .zero, size: frame.size)
        var motion = SkydivePointerMotion()
        let time = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        func render(_ kind: SkydivePointerEvent.Kind, _ point: CGPoint? = nil, reduced: Bool = false) {
            _ = motion.update(.init(kind, at: point), at: time, displays: [screen], mouse: .zero, reduced: reduced)
            panel.render(kind, motion: motion, origin: .zero, display: screen, now: time, reduced: reduced)
        }
        let root = try #require(panel.contentView?.layer)
        func layer(_ name: String, in parent: CALayer) throws -> CALayer {
            try #require(parent.sublayers?.first { $0.name == name })
        }
        let overlay = try layer("overlay", in: root)
        let cursor = try layer("position", in: overlay)
        let arrow = try layer("arrow", in: cursor)
        let identity = try layer("identity", in: cursor)
        let trail = try layer("trail", in: overlay)
        let name = try #require(identity.sublayers?.first as? CATextLayer)
        #expect(name.string as? String == "OpenHoot")
        render(.click)
        #expect(arrow.isHidden && identity.isHidden && !panel.rippling)
        render(.move, CGPoint(x: 100, y: 80))
        let target = CGPoint(x: 450, y: 230)
        render(.click, target)
        #expect(!arrow.isHidden && arrow.animation(forKey: "tap") != nil)
        let move = try #require(cursor.animation(forKey: "move"))
        let leading = try #require(trail.animation(forKey: "strokeEnd"))
        let trailing = try #require(trail.animation(forKey: "strokeStart"))
        #expect(leading.beginTime == move.beginTime && trailing.beginTime > leading.beginTime)
        #expect(!identity.isHidden && cursor.affineTransform().a == -1)
        #expect(cursor.affineTransform().concatenating(identity.affineTransform()).isIdentity)
        let ring = try layer("ripple", in: overlay)
        let ripple = try #require(ring.animation(forKey: "ripple"))
        let tap = try #require(arrow.animation(forKey: "tap") as? CAKeyframeAnimation)
        #expect(tap.beginTime == move.beginTime + move.duration && ripple.beginTime == tap.beginTime)
        #expect(tap.values?.compactMap { ($0 as? NSNumber)?.doubleValue } == [1, 0.76, 1.08, 1])
        #expect(tap.duration == SkydivePointerPlayback.tapDuration && ripple.duration > tap.duration)
        #expect(ring.position == target && panel.rippling)
        panel.dismiss(at: time + 0.52, duration: 0.16)
        let fade = try #require(overlay.animation(forKey: "leave"))
        #expect(fade.beginTime >= ripple.beginTime + ripple.duration)
        #expect(cursor.animation(forKey: "move")?.beginTime == move.beginTime)
        #expect(arrow.animation(forKey: "tap")?.beginTime == tap.beginTime)
        render(.click, CGPoint(x: 160, y: 90))
        #expect(overlay.sublayers?.filter { $0.name == "ripple" }.count == 2)
        #expect(ring.position == target && ring.animation(forKey: "ripple") != nil)
        render(.typing)
        #expect(overlay.animation(forKey: "leave") == nil && arrow.animation(forKey: "typing") != nil)
        render(.click, .init(x: 20, y: 30), reduced: true)
        #expect(arrow.animationKeys() == nil && ring.animationKeys() == nil && cursor.animationKeys() == nil)
        #expect(trail.animationKeys() == nil)
        render(.typing, reduced: true)
        #expect(arrow.animation(forKey: "typing") == nil)
        #expect(!panel.rippling)
        panel.dismiss(at: time + 0.95, duration: 0.16)
        #expect(overlay.animation(forKey: "leave") != nil)
        #expect(!panel.isVisible && !panel.isKeyWindow && !panel.isMainWindow)
        let controller = SkydivePointerOverlay()
        controller.show(.init(.hidden))
        controller.hide()
    }
}
