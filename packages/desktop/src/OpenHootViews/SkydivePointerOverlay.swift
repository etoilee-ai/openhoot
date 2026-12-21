import AppKit
import OpenHootDesktop
import OpenHootInterface
import QuartzCore
import SwiftUI

/// One motion in Quartz points, clipped by a nonactivating surface on each display it crosses.
/// All animation after a tool event runs in Core Animation. No tool waits for the pointer.
@MainActor
package final class SkydivePointerOverlay {
    private var panels = [CGRect: SkydivePointerPanel]()
    private var motion = SkydivePointerMotion()
    private let input = SkydiveKeyOverlay()
    private var dismissal: Task<Void, Never>?
    private var playback = SkydivePointerPlayback()
    private var resume: Task<Void, Never>?

    package init() {}

    package func show(_ event: SkydivePointerEvent) {
        guard event.kind != .hidden else { return hide() }
        if event.kind == .key || event.kind == .typing || event.mouse != nil {
            input.show(event)
        }
        guard event.kind != .key, event.kind != .mouse else { return }
        guard playback.enqueue(event, located: motion.located) else { return }
        dismissal?.cancel()
        // Sample before the headed command can move the macOS pointer. Build panels only
        // after returning to the MCP caller so it can dispatch the action immediately.
        if resume == nil { schedule() }
    }

    private func schedule(after delay: TimeInterval = 0) {
        let mouse = NSEvent.mouseLocation
        resume = Task { [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.resume = nil
            self?.drain(mouse: mouse)
        }
    }

    /// Only the visual queue waits for a tap to land. MCP never waits for an animation.
    private func drain(mouse: CGPoint) {
        while !playback.pending.isEmpty {
            let now = CACurrentMediaTime()
            guard let event = playback.pop(at: now) else {
                schedule(after: playback.available - now)
                return
            }
            if let hold = event.kind.hold {
                let fade = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.16
                for panel in panels.values { panel.dismiss(at: now + hold, duration: fade) }
                dismissal = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(hold + fade)) } catch { return }
                    self?.hidePointer()
                }
            } else {
                render(event, at: now, mouse: mouse)
            }
        }
    }

    private func render(_ event: SkydivePointerEvent, at now: CFTimeInterval, mouse: CGPoint) {
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { return hidePointer() }
        let displays = screens.map { SkydivePointerMotion.quartz($0.frame, top: top) }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard
            let index = motion.update(
                event, at: now, displays: displays, mouse: CGPoint(x: mouse.x, y: top - mouse.y), reduced: reduced)
        else { return hidePointer() }
        guard motion.located else { return hidePointer() }
        let travel = motion.segment.insetBy(dx: -32, dy: -32)
        for (frame, panel) in panels where !displays.contains(frame) || (!travel.intersects(frame) && !panel.rippling) {
            panel.orderOut(nil)
            panels[frame] = nil
        }
        for (screen, frame) in zip(screens, displays) where travel.intersects(frame) && panels[frame] == nil {
            let panel = SkydivePointerPanel(frame: screen.frame)
            panels[frame] = panel
            panel.orderFrontRegardless()
        }
        // A cold panel can take several display frames to allocate. Start the first flight only
        // once all displays are ready, and keep an in-progress flight's original timebase.
        let start = CACurrentMediaTime()
        motion.startIfNew(at: now, ready: start)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (frame, panel) in panels {
            panel.render(
                event.kind, motion: motion, origin: frame.origin, display: displays[index], now: start, reduced: reduced
            )
        }
        CATransaction.commit()
        if event.kind == .click, !reduced { playback.didClick(at: max(start, motion.arrival)) }
    }

    package func endCommand() {
        if input.hasPendingHold { hide() }
    }

    package func hide() {
        input.hide()
        hidePointer()
    }

    private func hidePointer() {
        dismissal?.cancel()
        dismissal = nil
        resume?.cancel()
        resume = nil
        playback = SkydivePointerPlayback()
        for panel in panels.values { panel.orderOut(nil) }
        panels.removeAll()
        motion = SkydivePointerMotion()
    }
}

/// Repeated move samples may change course in flight. A committed tap must first land and
/// release. Bound the visual backlog so a burst cannot leave the pointer far behind real input.
struct SkydivePointerPlayback {
    private(set) var available: CFTimeInterval = 0
    private(set) var pending: [SkydivePointerEvent] = []
    static let tapDuration: TimeInterval = 0.12

    mutating func enqueue(_ event: SkydivePointerEvent, located: Bool) -> Bool {
        if event.kind == .hidden { return false }
        if event.point == nil {
            // Pending reference lookup: wait for the actual target, never click the old position.
            guard located || pending.contains(where: { $0.point != nil }), event.kind != .click, event.kind != .move
            else { return false }
        }
        if pending.last?.kind.hold != nil { pending.removeLast() }
        if pending.last?.kind == .move && event.point != nil { pending.removeLast() }
        for _ in 0..<event.clickCount {
            if pending.count >= 3, event.kind.hold == nil { pending.removeFirst() }
            pending.append(event)
        }
        return true
    }

    mutating func pop(at now: CFTimeInterval) -> SkydivePointerEvent? {
        guard now >= available, !pending.isEmpty else { return nil }
        return pending.removeFirst()
    }

    mutating func didClick(at arrival: CFTimeInterval) {
        available = arrival + Self.tapDuration
    }
}

extension SkydivePointerEvent.Kind {
    fileprivate var hold: TimeInterval? {
        switch self {
        case .success: 0.52
        case .failure: 0.95
        case .working: 8
        default: nil
        }
    }
}

struct SkydivePointerMotion {
    private(set) var from = CGPoint.zero
    private(set) var to = CGPoint.zero
    private(set) var located = false
    private(set) var duration: TimeInterval = 0
    private(set) var start: TimeInterval = 0
    private(set) var retargeting = false
    var arrival: TimeInterval { start + duration }

    mutating func startIfNew(at scheduled: TimeInterval, ready: TimeInterval) {
        if start == scheduled { start = ready }
    }

    static func quartz(_ frame: CGRect, top: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
    }

    var segment: CGRect {
        CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
    }

    /// Match the compositor even before a presentation layer exists. A fresh flight eases in
    /// and out. A redirected flight starts in motion so fast move samples cannot stall it.
    func position(at time: TimeInterval) -> CGPoint {
        guard duration > 0 else { return to }
        let remaining = min(1, max(0, 1 - (time - start) / duration))
        let weight = remaining * remaining * (retargeting ? 1 : 3 - 2 * remaining)
        return CGPoint(x: to.x + (from.x - to.x) * weight, y: to.y + (from.y - to.y) * weight)
    }

    mutating func update(
        _ event: SkydivePointerEvent, at now: TimeInterval, displays: [CGRect], mouse: CGPoint, reduced: Bool
    ) -> Int? {
        let canReuse = ![.click, .move].contains(event.kind)
        let candidate = event.point ?? (canReuse && located ? to : nil)
        let display = candidate.flatMap { point in
            point.x.isFinite && point.y.isFinite ? displays.firstIndex { $0.contains(point) } : nil
        }
        guard let index = display ?? displays.firstIndex(where: { $0.contains(mouse) }) else { return nil }
        let target = display == nil ? mouse : (candidate ?? mouse)
        let previous = located ? position(at: now) : mouse
        let canFly = display != nil && !reduced && displays.contains(where: { $0.contains(previous) })
        if located && canFly && target == to && now < arrival { return index }
        retargeting = located && canFly && now < arrival
        let distance = hypot(previous.x - target.x, previous.y - target.y)
        duration = canFly && distance > 1 ? min(0.145, 0.072 + distance / 14_000) : 0
        start = now
        from = duration > 0 ? previous : target
        to = target
        located = display != nil
        return index
    }

    /// Face into the display so both the arrow and its identity fit beside the hotspot.
    static let labelFrame = CGRect(x: 17, y: 21, width: 66, height: 19)

    func orientation(in display: CGRect) -> CGAffineTransform {
        CGAffineTransform(
            scaleX: to.x + Self.labelFrame.maxX + 3 > display.maxX ? -1 : 1,
            y: to.y + Self.labelFrame.maxY + 3 > display.maxY ? -1 : 1)
    }
}

private final class PointerSurface: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
class SkydiveFeedbackPanel: NSPanel, SkydivePointerFeedbackPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        ignoresMouseEvents = true
        hasShadow = false
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setAccessibilityElement(false)
    }
}

@MainActor
final class SkydivePointerPanel: SkydiveFeedbackPanel {
    private let canvas = CALayer()
    private let cursor = CALayer()
    private let arrow = CALayer()
    private var rings = [CAShapeLayer]()
    var rippling: Bool { rings.contains { $0.animation(forKey: "ripple") != nil } }

    private let label = CAGradientLayer()
    private let trail = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let view = PointerSurface(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        contentView = view
        view.layer?.addSublayer(canvas)
        canvas.frame = view.bounds
        trail.name = "trail"
        trail.strokeColor = NSColor(OpenHootTint.mix(0.4)).withAlphaComponent(0.42).cgColor
        trail.lineWidth = 3
        trail.lineCap = .round
        trail.strokeStart = 1
        canvas.addSublayer(trail)
        canvas.addSublayer(cursor)
        cursor.addSublayer(arrow)
        canvas.name = "overlay"
        cursor.name = "position"
        arrow.name = "arrow"
        buildArrow()
        buildLabel()
    }

    private func buildLabel() {
        label.name = "identity"
        label.frame = SkydivePointerMotion.labelFrame
        label.colors = [OpenHootTint.start, OpenHootTint.end].map { NSColor($0.mix(with: .black, by: 0.25)).cgColor }
        label.startPoint = CGPoint(x: 0, y: 0.5)
        label.endPoint = CGPoint(x: 1, y: 0.5)
        label.cornerRadius = label.bounds.height / 2
        label.shadowColor = NSColor.black.cgColor
        label.shadowOpacity = 0.2
        label.shadowRadius = 2
        label.shadowOffset = CGSize(width: 0, height: 1)
        let text = CATextLayer()
        text.string = "OpenHoot"
        text.foregroundColor = NSColor.white.cgColor
        text.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        text.fontSize = 10.5
        text.contentsScale = max(2, backingScaleFactor)
        text.alignmentMode = .center
        text.frame = label.bounds.insetBy(dx: 0, dy: 2.5)
        label.addSublayer(text)
        cursor.addSublayer(label)
    }

    private func availableRing() -> CAShapeLayer {
        if let free = rings.first(where: { $0.animation(forKey: "ripple") == nil }) { return free }
        let ring = CAShapeLayer()
        ring.name = "ripple"
        ring.bounds = CGRect(x: 0, y: 0, width: 42, height: 42)
        ring.path = CGPath(ellipseIn: ring.bounds, transform: nil)
        ring.strokeColor = NSColor(OpenHootTint.start).cgColor
        ring.lineWidth = 2
        ring.fillColor = NSColor(OpenHootTint.end).withAlphaComponent(0.13).cgColor
        ring.opacity = 0
        canvas.insertSublayer(ring, below: cursor)
        rings.append(ring)
        return ring
    }

    private func buildArrow() {
        let shape = OpenHootPointerArrow().path(
            in: CGRect(
                x: 0, y: 0, width: 25 * OpenHootPointerArrow.aspect, height: 25)
        ).cgPath
        let outline = CAShapeLayer()
        outline.path = shape
        outline.fillColor = NSColor.white.cgColor
        outline.strokeColor = NSColor.white.cgColor
        outline.lineWidth = 3.4
        outline.lineJoin = .round
        arrow.addSublayer(outline)
        let tint = CAGradientLayer()
        tint.frame = shape.boundingBox
        tint.colors = [NSColor(OpenHootTint.start).cgColor, NSColor(OpenHootTint.end).cgColor]
        tint.startPoint = CGPoint(x: 0, y: 0)
        tint.endPoint = CGPoint(x: 1, y: 0.92)
        let mask = CAShapeLayer()
        mask.frame = tint.bounds
        mask.path = shape
        tint.mask = mask
        arrow.addSublayer(tint)
        arrow.shadowPath = shape
        arrow.shadowOpacity = 0.48
        arrow.shadowRadius = 3
        arrow.shadowOffset = CGSize(width: 0, height: 1.5)
    }

    func render(
        _ kind: SkydivePointerEvent.Kind, motion: SkydivePointerMotion, origin: CGPoint, display: CGRect,
        now: TimeInterval, reduced: Bool
    ) {
        func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - origin.x, y: point.y - origin.y) }
        canvas.removeAnimation(forKey: "leave")
        canvas.opacity = 1
        cursor.position = local(motion.to)
        if motion.duration > 0 {
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = local(motion.from)
            move.toValue = local(motion.to)
            move.duration = motion.duration
            move.beginTime = motion.start
            move.fillMode = .backwards
            move.timingFunction = CAMediaTimingFunction(controlPoints: 1 / 3, motion.retargeting ? 2 / 3 : 0, 2 / 3, 1)
            cursor.add(move, forKey: "move")
            drawTrail(from: local(motion.from), to: local(motion.to), matching: move)
        } else {
            cursor.removeAnimation(forKey: "move")
            trail.removeAllAnimations()
        }
        arrow.isHidden = !motion.located
        label.isHidden = !motion.located
        let facing = motion.orientation(in: display)
        cursor.setAffineTransform(facing)
        // Counter the parent's reflection around the label's center to keep the text upright.
        label.setAffineTransform(facing)
        if reduced || !motion.located {
            for ring in rings { ring.removeAllAnimations() }
            arrow.removeAllAnimations()
        } else if kind == .click {
            arrow.removeAnimation(forKey: "typing")
            click(at: local(motion.to), arrival: max(now, motion.arrival))
        } else if kind == .typing {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.55
            pulse.duration = 0.15
            pulse.autoreverses = true
            pulse.repeatCount = 2
            pulse.beginTime = max(now, motion.arrival)
            arrow.add(pulse, forKey: "typing")
        }
    }

    /// The stroke follows the compositor's exact flight and retracts behind it without a display timer.
    private func drawTrail(from start: CGPoint, to end: CGPoint, matching move: CABasicAnimation) {
        let path = CGMutablePath()
        path.move(to: start)
        path.addLine(to: end)
        trail.path = path
        let distance = hypot(end.x - start.x, end.y - start.y)
        let lag = min(0.035, move.duration * 62 / max(1, distance))
        for key in ["strokeStart", "strokeEnd"] {
            let progress = CABasicAnimation(keyPath: key)
            progress.fromValue = 0
            progress.toValue = 1
            progress.fillMode = .backwards
            progress.duration = move.duration
            progress.beginTime = move.beginTime + (key == "strokeStart" ? lag : 0)
            progress.timingFunction = move.timingFunction
            trail.add(progress, forKey: key)
        }
    }

    func dismiss(at start: CFTimeInterval, duration: TimeInterval) {
        guard duration > 0 else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = duration
        fade.beginTime = start
        fade.isRemovedOnCompletion = false
        fade.fillMode = .forwards
        canvas.add(fade, forKey: "leave")
    }

    private func click(at point: CGPoint, arrival: CFTimeInterval) {
        let ring = availableRing()
        ring.position = point
        let spread = CABasicAnimation(keyPath: "transform.scale")
        spread.fromValue = 0.15
        spread.toValue = 1
        spread.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = [0, 0.9, 0]
        opacity.keyTimes = [0, 0.14, 1]
        let ripple = CAAnimationGroup()
        ripple.animations = [spread, opacity]
        ripple.duration = 0.34
        spread.duration = ripple.duration
        opacity.duration = ripple.duration
        ripple.beginTime = arrival
        ring.add(ripple, forKey: "ripple")
        let tap = CAKeyframeAnimation(keyPath: "transform.scale")
        tap.values = [1, 0.76, 1.08, 1]
        tap.keyTimes = [0, 0.28, 0.7, 1]
        tap.beginTime = arrival
        tap.duration = SkydivePointerPlayback.tapDuration
        tap.calculationMode = .cubic
        arrow.add(tap, forKey: "tap")
    }
}
