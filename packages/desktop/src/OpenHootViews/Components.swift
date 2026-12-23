import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

/// Apple's dark-mode system colours, which Live Activities use on the black island.
package enum Palette {
    package static let text = Color.white.opacity(0.92)
    package static let muted = Color.white.opacity(0.6)
    package static let faint = Color.white.opacity(0.3)
    package static let hairline = Color.white.opacity(0.12)
    package static let running = Color(red: 1, green: 0xD6 / 255, blue: 0x0A / 255)
    package static let done = Color(red: 0x30 / 255, green: 0xD1 / 255, blue: 0x58 / 255)
    package static let failed = Color(red: 1, green: 0x69 / 255, blue: 0x61 / 255)

    package static func color(_ tone: Tone) -> Color {
        switch tone {
        case .running: running
        case .done: done
        case .failed: failed
        case .muted: muted
        }
    }

    package static func tone(_ status: TaskSnapshot.Status) -> Tone {
        switch status {
        case .running: .running
        case .done: .done
        case .failed: .failed
        case .cancelled, .waiting: .muted
        // A question waits for the person, like a task still in progress.
        case .asking, .proposed: .running
        }
    }
}

package enum Motion {
    package static let widen = Animation.spring(response: 0.36, dampingFraction: 0.78)
    package static let drop = Animation.spring(response: 0.42, dampingFraction: 0.82)
    package static let detail = Animation.spring(response: 0.38, dampingFraction: 0.88)
    package static let close = Animation.spring(response: 0.34, dampingFraction: 1)
    package static let reduced = Animation.easeOut(duration: 0.16)

    /// Openings carry a little overshoot; every collapse is critically damped.
    package static func between(
        _ old: ActivityOverlayLayout, _ new: ActivityOverlayLayout, reduceMotion: Bool
    )
        -> Animation
    {
        if reduceMotion { return reduced }
        if new.height > old.height {
            return new.height - old.height > NotchGeometry.firstLine + NotchGeometry.nextLine
                ? detail : drop
        }
        if new.height < old.height { return close }
        return new.width > old.width ? widen : close
    }
}

private struct ForceReduceMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The App composition layer supplies the normalized launch override.
    var forceReduceMotion: Bool {
        get { self[ForceReduceMotionKey.self] }
        set { self[ForceReduceMotionKey.self] = newValue }
    }
}

/// The system's Reduce Motion setting, or its development override.
@propertyWrapper
package struct ReduceMotion: DynamicProperty {
    package init() {}
    @Environment(\.accessibilityReduceMotion) private var system
    @Environment(\.forceReduceMotion) private var forced
    package var wrappedValue: Bool { system || forced }
}

// MARK: Icons (the prototype's SVG paths)

package struct StrokeIcon: View {
    package enum Glyph { case check, cross, microphone, chevronDown, chevronUp, warning }

    package let glyph: Glyph
    package var color: Color = Palette.muted

    package var body: some View {
        let (size, width) = metrics
        Path { path in draw(&path) }
            .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            .frame(width: size.width, height: size.height)
            .accessibilityHidden(true)
    }

    private var metrics: (CGSize, CGFloat) {
        switch glyph {
        case .check, .cross: (CGSize(width: 10, height: 10), 1.6)
        case .microphone: (CGSize(width: 12, height: 14), 1.3)
        case .chevronDown, .chevronUp: (CGSize(width: 12, height: 12), 1.5)
        case .warning: (CGSize(width: 13, height: 13), 1.4)
        }
    }

    private func draw(_ path: inout Path) {
        switch glyph {
        case .check:
            path.move(to: CGPoint(x: 1.8, y: 5.2))
            path.addLine(to: CGPoint(x: 3.9, y: 7.3))
            path.addLine(to: CGPoint(x: 8.2, y: 2.9))
        case .cross:
            path.move(to: CGPoint(x: 2.4, y: 2.4))
            path.addLine(to: CGPoint(x: 7.6, y: 7.6))
            path.move(to: CGPoint(x: 7.6, y: 2.4))
            path.addLine(to: CGPoint(x: 2.4, y: 7.6))
        case .microphone:
            path.addRoundedRect(
                in: CGRect(x: 3.6, y: 1, width: 4.8, height: 7.6),
                cornerSize: CGSize(width: 2.4, height: 2.4))
            path.move(to: CGPoint(x: 10.4, y: 6.6))
            path.addArc(
                center: CGPoint(x: 6, y: 6.6), radius: 4.4, startAngle: .zero,
                endAngle: .degrees(180),
                clockwise: false)
            path.move(to: CGPoint(x: 6, y: 11))
            path.addLine(to: CGPoint(x: 6, y: 13))
        case .chevronDown:
            path.move(to: CGPoint(x: 3, y: 4.5))
            path.addLine(to: CGPoint(x: 6, y: 7.5))
            path.addLine(to: CGPoint(x: 9, y: 4.5))
        case .chevronUp:
            path.move(to: CGPoint(x: 3, y: 7.5))
            path.addLine(to: CGPoint(x: 6, y: 4.5))
            path.addLine(to: CGPoint(x: 9, y: 7.5))
        case .warning:
            path.move(to: CGPoint(x: 6.5, y: 1.6))
            path.addLine(to: CGPoint(x: 12, y: 11.4))
            path.addLine(to: CGPoint(x: 1, y: 11.4))
            path.closeSubpath()
            path.move(to: CGPoint(x: 6.5, y: 5.2))
            path.addLine(to: CGPoint(x: 6.5, y: 7.8))
            path.move(to: CGPoint(x: 6.5, y: 9.7))
            path.addLine(to: CGPoint(x: 6.5, y: 9.8))
        }
    }
}

/// The 1.6 s breathing of everything that is still running.
package struct Pulse: ViewModifier {
    package let active: Bool
    @ReduceMotion private var reduceMotion

    package func body(content: Content) -> some View {
        let animate = active && !reduceMotion
        // Always inside the timeline, so becoming done changes colour in place instead of replacing the view.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animate)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate / 1.6
            content.opacity(animate ? 0.725 + 0.275 * cos(2 * .pi * phase) : 1)
        }
    }
}

package struct StatusDot: View {
    package let tone: Tone

    package var body: some View {
        Circle()
            .fill(Palette.color(tone))
            .frame(width: 7, height: 7)
            .modifier(Pulse(active: tone == .running))
            .accessibilityHidden(true)
    }
}

package struct Chip: View {
    package let tone: Tone
    package let text: String

    package var body: some View {
        HStack(spacing: 4) {
            if tone == .done { StrokeIcon(glyph: .check, color: Palette.color(tone)) }
            if tone == .failed { StrokeIcon(glyph: .cross, color: Palette.color(tone)) }
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(Palette.color(tone))
        .padding(.horizontal, 7)
        .frame(height: 19)
        .background(Palette.color(tone).opacity(0.16), in: Capsule())
        .fixedSize()
    }
}

/// A neutral progress indicator for launch and dictation. It stops under Reduce Motion.
struct ProgressArc: View {
    var color: Color = Palette.muted
    @ReduceMotion private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let period = 0.9
            let seconds = context.date.timeIntervalSinceReferenceDate
            let turn = reduceMotion ? 0 : seconds.truncatingRemainder(dividingBy: period) / period
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(turn * 360))
        }
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
    }
}

// MARK: Task ring

/// One segment per task, including its selected result post-processing, in dispatch
/// order from 12 o'clock. A running arc carries a moving highlight so yellow reads as "in progress", and a
/// finished one answers with a pulse or a shake. The middle stays empty.
package struct TaskRing: View {
    package struct Segment: Equatable {
        var id: String
        var status: TaskSnapshot.Status
        /// Older tasks can carry a dispatch phase, drawn as a dashed segment.
        var remote: RemotePhase? = nil
    }

    package enum Reaction: Equatable { case arrived, done, failed }

    /// The ring beside the notch shows this many of the latest tasks; older ones leave it.
    package nonisolated static let capacity = 3
    /// One running arc, turning like a spinner.
    package static let spinner = [Segment(id: "spinner", status: .running)]

    package let segments: [Segment]
    package var size: CGFloat = 18
    package var lineWidth: CGFloat = 2.6

    @ReduceMotion private var reduceMotion
    @State private var pop: CGFloat = 1
    @State private var shake: CGFloat = 0
    @State private var flash: RingDrawing.Flash?

    private static let flashDuration = RingDrawing.flashDuration

    // Plain values, so not tied to the main actor that a View's members default to.
    /// The arcs for tasks in dispatch order: the last `capacity` of them.
    package nonisolated static func latest(
        _ tasks: [TaskSnapshot], presentations: [String: ResultPage.Status] = [:]
    ) -> [Segment] {
        let segments = tasks.map { task -> Segment in
            let status: TaskSnapshot.Status
            if let phase = presentations[task.id] {
                status = presentationStatus(phase)
            } else if task.resultMode == .pending {
                status = .running
            } else if task.resultMode == .failed {
                status = .failed
            } else {
                status = task.status
            }
            return Segment(id: task.id, status: status, remote: RemotePhase(task))
        }
        return Array(segments.suffix(capacity))
    }

    private nonisolated static func presentationStatus(_ phase: ResultPage.Status)
        -> TaskSnapshot.Status
    {
        switch phase {
        case .running: .running
        // The task succeeded; a page that failed is not shown as a failure.
        case .done, .failed: .done
        case .cancelled: .cancelled
        }
    }

    /// Arcs are matched by task, not by position: once more tasks than `capacity` exist, a new one
    /// shifts every arc, which must pop rather than read as the task in that place finishing.
    package nonisolated static func reaction(from old: [Segment], to new: [Segment]) -> Reaction? {
        guard !old.isEmpty, !new.isEmpty else { return nil }
        // The first ring arrives with its wing; a task joining or leaving the ring later pops.
        if old.map(\.id) != new.map(\.id) { return .arrived }
        switch zip(old, new).first(where: { $0.status == .running && $1.status != .running })?.1
            .status
        {
        case .done: return .done
        case .failed: return .failed
        default: return nil
        }
    }

    package var body: some View {
        let statuses = segments.map(\.status)
        let animated =
            !reduceMotion
            && (segments.contains { $0.status == .running && $0.remote == nil } || flash != nil)
        TimelineView(.animation(paused: !animated)) { context in
            let drawing = RingDrawing(
                statuses: statuses, remotes: segments.map(\.remote), size: size, lineWidth: lineWidth,
                animated: !reduceMotion,
                flash: flash, date: context.date)
            Canvas { graphics, canvas in
                drawing.draw(
                    in: &graphics, center: CGPoint(x: canvas.width / 2, y: canvas.height / 2))
            }
        }
        .frame(width: size + 2 * RingDrawing.halo, height: size + 2 * RingDrawing.halo)
        .padding(-RingDrawing.halo)
        .scaleEffect(pop)
        .offset(x: shake)
        .onChange(of: segments) { old, new in react(from: old, to: new) }
        .accessibilityElement()
        .accessibilityLabel(accessibilityText(statuses, remotes: segments.map(\.remote)))
    }

    private func react(from old: [Segment], to new: [Segment]) {
        guard !reduceMotion, let reaction = Self.reaction(from: old, to: new) else { return }
        switch reaction {
        case .arrived:
            bounce(from: 0.6)
        case .done:
            flash = RingDrawing.Flash(tone: .done, at: Date())
            bounce(from: 1.16)
            Task {
                try? await Task.sleep(for: .seconds(Self.flashDuration))
                flash = nil
            }
        case .failed:
            shake = 3
            withAnimation(.spring(response: 0.22, dampingFraction: 0.22)) { shake = 0 }
        }
    }

    private func bounce(from scale: CGFloat) {
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { pop = scale }
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.7)) { pop = 1 }
        }
    }

    private func accessibilityText(_ statuses: [TaskSnapshot.Status], remotes: [RemotePhase?]) -> String {
        let running = statuses.count { $0 == .running }
        let failed = statuses.count { $0 == .failed }
        let asking = statuses.count { $0 == .asking }
        let waiting = statuses.count { $0 == .waiting }
        let unknown = remotes.count { $0 == .unknown }
        return L10n.text(
            "最近 \(statuses.count) 个任务，\(running) 个进行中",
            "Recent tasks: \(statuses.count), running: \(running)")
            + (asking > 0 ? L10n.text("，\(asking) 个等你回复", ", needs your reply: \(asking)") : "")
            + (waiting > 0 ? L10n.text("，\(waiting) 个稍后继续", ", continues later: \(waiting)") : "")
            + (failed > 0 ? L10n.text("，\(failed) 个失败", ", failed: \(failed)") : "")
            + (unknown > 0 ? L10n.text("，\(unknown) 个状态未知", ", status unknown: \(unknown)") : "")
    }
}

/// One frame of the ring, as plain values the canvas can draw off the main actor.
private struct RingDrawing {
    package struct Flash {
        var tone: Tone
        var at: Date
    }
    package static let flashDuration = 0.6
    package static let halo: CGFloat = 6

    package var statuses: [TaskSnapshot.Status]
    package var remotes: [RemotePhase?]
    package var size: CGFloat
    package var lineWidth: CGFloat
    package var animated: Bool
    package var flash: Flash?
    package var date: Date

    package func draw(in graphics: inout GraphicsContext, center: CGPoint) {
        let radius = size / 2 - lineWidth / 2 - 0.5
        let count = statuses.count
        guard count > 0 else { return }
        let span = 360 / Double(count)
        // Round caps reach past each end, so the gap includes them plus a visible space. With many tasks
        // that gap would swallow the arcs, so they turn into butt-capped slices.
        let roundGap = Double((lineWidth + lineWidth * 0.6 + 0.6) / radius) * 180 / .pi
        let round = count > 1 && span - roundGap >= 6
        let gap = count == 1 ? 0 : round ? roundGap : min(8, span * 0.35)
        let cap: CGLineCap = round ? .round : .butt
        let time = date.timeIntervalSinceReferenceDate

        func arc(_ from: Double, _ to: Double, _ color: Color, cap: CGLineCap, dash: [CGFloat] = []) {
            var path = Path()
            // SwiftUI's y axis points down, so "not clockwise" in its terms is clockwise on screen.
            path.addArc(
                center: center, radius: radius, startAngle: .degrees(from), endAngle: .degrees(to),
                clockwise: false)
            graphics.stroke(
                path, with: .color(color),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: dash.isEmpty ? cap : .butt, dash: dash))
        }

        for (index, status) in statuses.enumerated() {
            let start = -90 + Double(index) * span + gap / 2
            let sweep = span - gap
            let color = Palette.color(Palette.tone(status))
            if index < remotes.count, let remote = remotes[index] {
                let dashed: Color =
                    switch remote {
                    case .sending: Palette.color(.running).opacity(0.4)
                    case .unknown: Palette.muted
                    case .cancelling: Palette.faint
                    }
                arc(start, start + sweep, dashed, cap: cap, dash: [lineWidth * 0.9, lineWidth * 0.9])
                continue
            }
            guard status == .running, animated else {
                arc(start, start + sweep, status == .cancelled ? Palette.faint : color, cap: cap)
                continue
            }
            arc(start, start + sweep, color.opacity(0.3), cap: cap)
            // One task turns like a spinner; with several, the highlight runs along its own arc.
            let length = count == 1 ? 110 : sweep * 0.55
            let head: Double
            if count == 1 {
                head = start + (time / 1.1).truncatingRemainder(dividingBy: 1) * 360
            } else {
                let phase = (time / 1.5).truncatingRemainder(dividingBy: 1)
                head = start + phase * phase * (3 - 2 * phase) * (sweep + length)
            }
            let slices = 5
            for slice in 0..<slices {
                let from = head - length + length * Double(slice) / Double(slices)
                let to = from + length / Double(slices) + 0.5
                let low = count == 1 ? from : max(start, from)
                let high = count == 1 ? to : min(start + sweep, to)
                if high > low {
                    arc(
                        low, high, color.opacity(Double(slice + 1) / Double(slices)),
                        cap: slice == slices - 1 ? cap : .butt)
                }
            }
        }

        if let flash, animated {
            let progress = min(1, max(0, date.timeIntervalSince(flash.at) / Self.flashDuration))
            let eased = 1 - pow(1 - progress, 3)
            let halo = radius + lineWidth / 2 + CGFloat(eased) * (Self.halo - 1.5)
            let circle = Path(
                ellipseIn: CGRect(
                    x: center.x - halo, y: center.y - halo, width: halo * 2, height: halo * 2)
            )
            graphics.stroke(
                circle, with: .color(Palette.color(flash.tone).opacity(0.7 * (1 - progress))),
                lineWidth: 1.5)
        }
    }
}

/// `m:ss` since dispatch, without an hours part.
package struct Elapsed: View {
    package let startedAt: Double

    package var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince1970 - startedAt / 1000))
            Text("\(seconds / 60):\(String(format: "%02d", seconds % 60))").monospacedDigit()
        }
    }
}
