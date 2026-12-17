import AppKit
import OpenHootDesktop
import SwiftUI

/// The OpenHoot pointer (owner 2026-12-03): a blue-to-purple arrow labelled "OpenHoot" that flies from the
/// island to what Computer Use is about to change, with a short tail that fades behind it, and
/// ripples where it clicks. Nothing is outlined. It is drawn on a click-through panel above
/// everything and is not the system pointer, which stays where the person left it; the window
/// pictures the agent takes leave it out.
@MainActor
package final class ComputerUsePointer: ComputerUsePointing {
    private let scene = PointerScene()
    private var panel: NSPanel?
    private var screenFrame: CGRect?
    private var leaveTimer: Task<Void, Never>?

    package init() {}

    package func approach(_ target: CGRect) async {
        let duration = move(to: target)
        // The pointer is already there on a repeated target. The ripple and tail draw
        // asynchronously, without delaying the next action.
        if duration > 0 { try? await Task.sleep(for: .seconds(duration)) }
    }

    private func move(to target: CGRect) -> TimeInterval {
        guard let screen = Self.screen(containing: target) else { return 0 }
        leaveTimer?.cancel()
        show(on: screen)
        return scene.fly(
            to: local(target), reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    package func track(_ target: CGRect) {
        _ = move(to: target)
    }

    package var clickThroughWindow: CGWindowID? {
        guard let panel, panel.ignoresMouseEvents, panel.windowNumber > 0 else { return nil }
        return CGWindowID(exactly: panel.windowNumber)
    }

    package func follow(_ point: CGPoint) {
        guard let panel, scene.shown else { return }
        if !panel.isVisible { panel.orderFrontRegardless() }
        _ = scene.fly(to: CGRect(origin: local(point), size: .zero), reduceMotion: scene.reduceMotion, immediate: true)
    }

    package func click(at point: CGPoint) {
        guard screenFrame != nil else { return }
        scene.ripple(at: local(point))
    }

    package func draw(_ path: [CGPoint]) {
        scene.ink = path.map { local($0) }
    }

    package func pause(_ paused: Bool) { scene.paused = paused }

    package func leave() {
        guard scene.shown, scene.leavingAt == nil else { return }
        scene.leavingAt = .now
        leaveTimer?.cancel()
        leaveTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(PointerScene.fade))
            guard !Task.isCancelled, let self else { return }
            self.panel?.orderOut(nil)
            self.scene.reset()
        }
    }

    package func stepAside(_ aside: Bool) {
        guard let panel, scene.shown else { return }
        if aside { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
    }

    // MARK: Screen

    /// Accessibility frames have their origin at the top left of the main display, y downwards.
    private static var mainHeight: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    private static func screen(containing rect: CGRect) -> NSScreen? {
        let point = CGPoint(x: rect.midX, y: mainHeight - rect.midY)
        return NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
    }

    /// A rectangle in Accessibility coordinates, in the panel's own, top left origin.
    private func local(_ rect: CGRect) -> CGRect {
        let origin = local(rect.origin)
        return CGRect(origin: origin, size: rect.size)
    }

    private func local(_ point: CGPoint) -> CGPoint {
        guard let screenFrame else { return point }
        return CGPoint(
            x: point.x - screenFrame.minX, y: point.y - (Self.mainHeight - screenFrame.maxY))
    }

    private func show(on screen: NSScreen) {
        let frame = screen.frame
        if frame != screenFrame {
            // On another display the pointer flies in again from that display's island.
            scene.reset()
            screenFrame = frame
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        scene.size = frame.size
        scene.leavingAt = nil
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
        ]
        panel.setAccessibilityElement(false)
        let host = NSHostingView(rootView: PointerCanvas(scene: scene))
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }
}

/// The arrow of the OpenHoot pointer and of the island's wing while Computer Use acts: the shape of the
/// system arrow, tip at the top left, its left edge upright and its tail pointing down and right.
package struct OpenHootPointerArrow: Shape {
    /// Width over height.
    package static let aspect: CGFloat = 10.8 / 17.8

    package init() {}

    package func path(in rect: CGRect) -> Path {
        let points: [(CGFloat, CGFloat)] = [
            (0, 0), (0, 15.5), (3.6, 12.2), (6, 17.8), (8.3, 16.8), (5.9, 11.3), (10.8, 11.3),
        ]
        let scale = rect.height / 17.8
        var path = Path()
        path.addLines(
            points.map { CGPoint(x: rect.minX + $0.0 * scale, y: rect.minY + $0.1 * scale) })
        path.closeSubpath()
        return path
    }
}

/// OpenHoot's blue and purple while it listens and while it acts.
package enum OpenHootTint {
    package static let start = Color(red: 0x0A / 255, green: 0x84 / 255, blue: 1)
    package static let end = Color(red: 0xBF / 255, green: 0x5A / 255, blue: 0xF2 / 255)

    package static func mix(_ amount: Double) -> Color {
        let amount = min(1, max(0, amount))
        return Color(
            red: (0x0A + (0xBF - 0x0A) * amount) / 255,
            green: (0x84 + (0x5A - 0x84) * amount) / 255,
            blue: (0xFF + (0xF2 - 0xFF) * amount) / 255)
    }
}

/// Where the pointer has been and is going, drawn from the clock so the flight and its tail are one
/// curve.
@MainActor
@Observable
final class PointerScene {
    struct Flight {
        var from: CGPoint
        var control: CGPoint
        var to: CGPoint
        var start: Date
        var duration: TimeInterval

        func point(at date: Date) -> CGPoint {
            let progress =
                duration <= 0 ? 1 : min(1, max(0, date.timeIntervalSince(start) / duration))
            // Ease in and out.
            let u =
                progress < 0.5
                ? 4 * progress * progress * progress : 1 - pow(-2 * progress + 2, 3) / 2
            let a = (1 - u) * (1 - u)
            let b = 2 * (1 - u) * u
            let c = u * u
            return CGPoint(
                x: a * from.x + b * control.x + c * to.x, y: a * from.y + b * control.y + c * to.y)
        }

        var end: Date { start.addingTimeInterval(duration) }
    }

    struct Ripple {
        var center: CGPoint
        var start: Date
    }

    /// The tail shows only the last moment of the path, and never more than a short stretch of it
    /// (owner 2026-12-03): enough to see where the pointer came from, not a line across the screen.
    static let tailAge: TimeInterval = 0.2
    static let tailLength: CGFloat = 36
    static let fade: TimeInterval = 0.3
    static let rippleLength: TimeInterval = 0.55

    var size = CGSize.zero
    private(set) var flights: [Flight] = []
    private(set) var ripples: [Ripple] = []
    var ink: [CGPoint] = []
    var paused = false
    var leavingAt: Date?
    private(set) var reduceMotion = false
    var shown: Bool { !flights.isEmpty }

    static func travelTime(distance: CGFloat, first: Bool, reduceMotion: Bool) -> TimeInterval {
        if reduceMotion || (!first && distance < 2) { return 0 }
        return first ? 0.20 : min(0.16, 0.06 + distance / 8_000)
    }

    /// Flies to the target, from the island when the pointer is not on screen yet, and returns how
    /// long the flight takes.
    func fly(to target: CGRect, reduceMotion: Bool, immediate: Bool = false) -> TimeInterval {
        let now = Date()
        self.reduceMotion = reduceMotion
        let to = Self.anchor(of: target)
        let from = position(at: now) ?? CGPoint(x: size.width / 2, y: 14)
        let distance = hypot(to.x - from.x, to.y - from.y)
        let duration =
            immediate ? 0 : Self.travelTime(distance: distance, first: flights.isEmpty, reduceMotion: reduceMotion)
        // A gentle arc, bowed to one side, rather than a straight line.
        let control = CGPoint(
            x: (from.x + to.x) / 2 + (to.y - from.y) * 0.3,
            y: (from.y + to.y) / 2 - (to.x - from.x) * 0.3)
        flights = flights.filter { now.timeIntervalSince($0.end) < Self.tailAge }
        flights.append(
            Flight(from: from, control: control, to: to, start: now, duration: duration))
        return duration
    }

    func ripple(at point: CGPoint) {
        let now = Date()
        ripples = ripples.filter { now.timeIntervalSince($0.start) < Self.rippleLength }
        ripples.append(Ripple(center: point, start: now))
    }

    func reset() {
        flights = []
        ink = []
        ripples = []
        paused = false
        leavingAt = nil
    }

    /// Where the tip points in a target: the middle of a small one, a little inside the top left
    /// corner of a large one, such as a whole document.
    static func anchor(of target: CGRect) -> CGPoint {
        if target.width <= 240, target.height <= 80 {
            return CGPoint(x: target.midX, y: target.midY)
        }
        return CGPoint(
            x: target.minX + min(24, target.width / 2), y: target.minY + min(18, target.height / 2))
    }

    func position(at date: Date) -> CGPoint? {
        guard let first = flights.first else { return nil }
        guard let flight = flights.last(where: { $0.start <= date }) else { return first.from }
        return flight.point(at: date)
    }

    /// Everything to draw at one moment.
    func frame(at date: Date) -> PointerFrame {
        guard let tip = position(at: date) else { return PointerFrame() }
        var frame = PointerFrame()
        frame.tip = tip
        frame.ink = ink
        frame.opacity = leavingAt.map { max(0, 1 - date.timeIntervalSince($0) / Self.fade) } ?? 1
        frame.paused = paused
        if !reduceMotion {
            frame.tail = tail(from: tip, at: date)
            frame.halo =
                paused
                ? 0
                : 1 + 0.35 * (0.5 - 0.5 * cos(2 * .pi * date.timeIntervalSinceReferenceDate / 1.6))
        } else {
            frame.halo = paused ? 0 : 1
        }
        frame.ripples = ripples.compactMap { ripple in
            let progress = date.timeIntervalSince(ripple.start) / Self.rippleLength
            return progress < 1 ? (ripple.center, progress) : nil
        }
        return frame
    }

    /// The path just behind the tip, newest first, each point as faint as it is far back.
    private func tail(from tip: CGPoint, at date: Date) -> [PointerFrame.TailPoint] {
        var points = [PointerFrame.TailPoint(point: tip, life: 1)]
        var length: CGFloat = 0
        let steps = 20
        for step in 1...steps {
            let age = Self.tailAge * Double(step) / Double(steps)
            guard let point = position(at: date.addingTimeInterval(-age)) else { break }
            let last = points[points.count - 1].point
            length += hypot(point.x - last.x, point.y - last.y)
            guard length < Self.tailLength else { break }
            let life = min(1 - length / Self.tailLength, 1 - age / Self.tailAge)
            points.append(PointerFrame.TailPoint(point: point, life: life))
        }
        return points
    }
}

struct PointerFrame {
    struct TailPoint {
        var point: CGPoint
        var life: Double
    }

    var tip: CGPoint?
    var ink: [CGPoint] = []
    /// Newest first.
    var tail: [TailPoint] = []
    var ripples: [(center: CGPoint, progress: Double)] = []
    var paused = false
    var halo: Double = 0
    var opacity: Double = 1
}

private struct PointerCanvas: View {
    let scene: PointerScene

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !scene.shown)) { timeline in
            let frame = scene.frame(at: timeline.date)
            Canvas { context, _ in PointerCanvas.draw(frame, in: &context) }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static let gradient = Gradient(colors: [OpenHootTint.start, OpenHootTint.end])
    /// The pointer can cross any background. Give its small white label a deeper shade of the same gradient.
    private static let labelGradient = Gradient(
        colors: [OpenHootTint.start, OpenHootTint.end].map { $0.mix(with: .black, by: 0.2) })
    private static let arrowHeight: CGFloat = 21

    /// The tail as an outline: as wide as a few points at the tip, narrowing to nothing.
    private static func tailRibbon(_ tail: [PointerFrame.TailPoint]) -> Path? {
        guard tail.count > 1 else { return nil }
        var left: [CGPoint] = []
        var right: [CGPoint] = []
        var length: CGFloat = 0
        for (index, point) in tail.enumerated() {
            let before = tail[max(0, index - 1)].point
            let after = tail[min(tail.count - 1, index + 1)].point
            let dx = after.x - before.x
            let dy = after.y - before.y
            let span = hypot(dx, dy)
            if index > 0 { length += hypot(point.point.x - before.x, point.point.y - before.y) }
            guard span > 0.01 else { continue }
            let half = 0.4 + 1.2 * point.life
            let normal = CGPoint(x: -dy / span * half, y: dx / span * half)
            left.append(CGPoint(x: point.point.x + normal.x, y: point.point.y + normal.y))
            right.append(CGPoint(x: point.point.x - normal.x, y: point.point.y - normal.y))
        }
        guard length > 2, left.count > 1 else { return nil }
        var path = Path()
        path.addLines(left + right.reversed())
        path.closeSubpath()
        return path
    }

    private static func draw(_ frame: PointerFrame, in context: inout GraphicsContext) {
        guard let tip = frame.tip else { return }
        context.opacity = frame.opacity
        if let start = frame.ink.first, frame.ink.count > 1, !frame.paused {
            var path = Path()
            path.move(to: start)
            for point in frame.ink.dropFirst() { path.addLine(to: point) }
            context.stroke(
                path, with: .color(.black.opacity(0.32)),
                style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            context.stroke(
                path, with: .color(.cyan),
                style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }

        // A short tail that thins and turns transparent towards its end: one tapered ribbon, so
        // its pieces never overlap into beads.
        if let ribbon = tailRibbon(frame.tail), let head = frame.tail.first,
            let end = frame.tail.last
        {
            context.fill(
                ribbon,
                with: .linearGradient(
                    Gradient(colors: [OpenHootTint.end.opacity(0.45), OpenHootTint.start.opacity(0)]),
                    startPoint: head.point, endPoint: end.point))
        }

        for ripple in frame.ripples {
            let radius = 5 + 20 * ripple.progress
            let circle = Path(
                ellipseIn: CGRect(
                    x: ripple.center.x - radius, y: ripple.center.y - radius, width: 2 * radius,
                    height: 2 * radius))
            context.stroke(
                circle, with: .color(OpenHootTint.end.opacity(0.75 * (1 - ripple.progress))),
                style: StrokeStyle(lineWidth: 2))
        }

        if frame.halo > 0 {
            let radius = 13 * frame.halo
            let glow = Path(
                ellipseIn: CGRect(
                    x: tip.x - radius, y: tip.y - radius, width: 2 * radius, height: 2 * radius))
            context.fill(
                glow,
                with: .radialGradient(
                    Gradient(colors: [OpenHootTint.end.opacity(0.4 / frame.halo), .clear]),
                    center: tip, startRadius: 0, endRadius: radius))
        }

        var pointer = context
        pointer.opacity = frame.opacity * (frame.paused ? 0.45 : 1)
        pointer.addFilter(.shadow(color: .black.opacity(0.35), radius: 2.5, x: 0, y: 1))
        let width = arrowHeight * OpenHootPointerArrow.aspect
        let arrow = OpenHootPointerArrow().path(
            in: CGRect(x: tip.x, y: tip.y, width: width, height: arrowHeight))
        pointer.fill(
            arrow,
            with: .linearGradient(
                gradient, startPoint: tip,
                endPoint: CGPoint(x: tip.x + width, y: tip.y + arrowHeight)))
        pointer.stroke(
            arrow, with: .color(.white), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))

        let label = pointer.resolve(
            Text("OpenHoot").font(.system(size: 10, weight: .semibold)).foregroundColor(.white))
        let measured = label.measure(in: CGSize(width: 100, height: 20))
        let tag = CGRect(
            x: tip.x + width + 2, y: tip.y + arrowHeight - 4, width: measured.width + 12,
            height: measured.height + 5)
        pointer.fill(
            Path(roundedRect: tag, cornerRadius: tag.height / 2),
            with: .linearGradient(
                labelGradient, startPoint: CGPoint(x: tag.minX, y: tag.midY),
                endPoint: CGPoint(x: tag.maxX, y: tag.midY)))
        pointer.draw(label, at: CGPoint(x: tag.midX, y: tag.midY), anchor: .center)
    }
}
