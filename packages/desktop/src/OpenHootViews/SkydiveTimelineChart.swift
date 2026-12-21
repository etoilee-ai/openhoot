import OpenHootInterface
import OpenHootPresentation
import SwiftUI

extension SkydiveTimeline.Lane {
    var title: String {
        switch self {
        case .speech: L10n.text("语音", "Speech")
        case .decision: L10n.text("决策", "Decision")
        case .observation: L10n.text("观察", "Observe")
        case .tool: L10n.text("工具", "Tools")
        case .parallel: L10n.text("并行", "Parallel")
        case .reply: L10n.text("回复", "Reply")
        }
    }

    var symbol: String {
        switch self {
        case .speech: "waveform"
        case .decision: "point.3.connected.trianglepath.dotted"
        case .observation: "eye"
        case .tool: "cursorarrow.click"
        case .parallel: "arrow.triangle.branch"
        case .reply: "bubble.left"
        }
    }

    var tint: Color {
        switch self {
        case .speech: MainTheme.muted
        case .decision: MainTheme.accent
        case .observation: MainTheme.speakers[4]
        case .tool: MainTheme.speakers[1]
        case .parallel: Color(red: 0.47, green: 0.32, blue: 0.74)
        case .reply: MainTheme.speakers[3]
        }
    }
}

extension SkydiveTimeline {
    static func time(_ ms: Int) -> String {
        if ms < 1000 { return "\(ms) ms" }
        return (Double(ms) / 1000).formatted(.number.precision(.fractionLength(0...2))) + " s"
    }
}

/// Every track uses the same scale. Paint densely overlapping calls in a single
/// layer. Each individual event is also available in the keyboard-accessible list.
struct SkydiveTimelineChart: View {
    typealias Event = SkydiveTimeline.Event
    let timeline: SkydiveTimeline
    let inspect: (Event) -> Void

    var body: some View {
        if let origin = timeline.origin, let span = timeline.span, span > 0 {
            Grid(horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Color.clear.frame(width: 0, height: 0)
                    HStack(spacing: 0) {
                        Text("0 s")
                        Spacer()
                        Text(verbatim: SkydiveTimeline.time(span))
                    }
                    .overlay { Text(verbatim: SkydiveTimeline.time(span / 2)) }
                    .font(.caption2.monospacedDigit()).foregroundStyle(MainTheme.muted)
                }
                ForEach(SkydiveTimeline.Lane.allCases, id: \.self) { lane in
                    if let events = timeline.tracks[lane] {
                        GridRow {
                            HStack(spacing: 6) {
                                Image(systemName: lane.symbol).foregroundStyle(lane.tint).frame(width: 14)
                                Text(verbatim: lane.title)
                            }
                            .fixedSize().gridColumnAlignment(.leading)
                            Track(events: events, origin: origin, span: span, inspect: inspect)
                        }
                    }
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .accessibilityIdentifier("skydive.history.timeline")
        } else {
            Text(
                L10n.text("没有足够的时间戳，以下按记录顺序显示。", "Not enough timing data to draw a timeline. Events are listed below.")
            )
            .font(.callout).foregroundStyle(MainTheme.muted)
        }
    }

    private struct Track: View {
        let events: [Event]
        let origin: Int
        let span: Int
        let inspect: (Event) -> Void
        @State private var hover: Event?

        private func rect(_ event: Event, width: CGFloat) -> CGRect {
            let scale = width / CGFloat(span)
            let x = CGFloat((event.start ?? origin) - origin) * scale
            let length = max(3, CGFloat(event.duration ?? 0) * scale)
            return CGRect(x: min(x, width - length), y: 4, width: length, height: 10)
        }

        var body: some View {
            GeometryReader { geo in
                let width = geo.size.width
                Canvas { context, size in
                    for tick in 1...3 {
                        let x = width * CGFloat(tick) / 4
                        context.fill(
                            Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(MainTheme.line))
                    }
                    for event in events {
                        let frame = rect(event, width: width)
                        let path = Path(roundedRect: frame, cornerRadius: 3)
                        context.fill(path, with: .color(event.lane.tint.opacity(hover?.id == event.id ? 1 : 0.78)))
                    }
                }
                .background(MainTheme.side, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): hover = hit(point.x, width: width)
                    case .ended: hover = nil
                    }
                }
                .onTapGesture { point in
                    if let event = hit(point.x, width: width) { inspect(event) }
                }
                .help(hover.map { $0.row.text + "  " + ($0.duration.map(SkydiveTimeline.time) ?? "") } ?? "")
            }
            .frame(height: 18)
        }

        private func hit(_ x: CGFloat, width: CGFloat) -> Event? {
            events.last { rect($0, width: width).insetBy(dx: -1, dy: 0).contains(CGPoint(x: x, y: 9)) }
        }
    }
}
