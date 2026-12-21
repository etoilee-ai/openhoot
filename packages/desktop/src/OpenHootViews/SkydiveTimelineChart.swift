import OpenHootInterface
import OpenHootPresentation
import SwiftUI

extension SkydiveTimeline.Lane {
    var title: String {
        switch self {
        case .ear: L10n.text("耳 · 语音", "Ear · Speech")
        case .eye: L10n.text("眼 · 感知", "Eye · Perception")
        case .brain: L10n.text("脑 · 决策", "Brain · Decisions")
        case .hand: L10n.text("手 · 执行", "Hand · Actions")
        }
    }

    var symbol: String {
        switch self {
        case .ear: "waveform"
        case .eye: "eye"
        case .brain: "point.3.connected.trianglepath.dotted"
        case .hand: "cursorarrow.click"
        }
    }

    var tint: Color {
        switch self {
        case .ear: MainTheme.muted
        case .eye: MainTheme.speakers[4]
        case .brain: MainTheme.accent
        case .hand: MainTheme.speakers[1]
        }
    }

    var help: String {
        switch self {
        case .ear: L10n.text("语音输入和补充指令", "Speech and corrections")
        case .eye: L10n.text("画面、控件、网页节点、窗口信息与搜索。", "Images, controls, page elements, window information and search.")
        case .brain: L10n.text("模型决策、策略更新与回复。", "Model decisions, strategy updates and replies.")
        case .hand:
            L10n.text(
                "键鼠、应用操作、程序化更改与 Shell 命令。",
                "Keyboard and pointer input, app actions, programmatic changes and shell commands.")
        }
    }
}

extension SkydiveTimeline {
    static func time(_ ms: Int) -> String {
        if ms < 1000 { return "\(ms) ms" }
        return (Double(ms) / 1000).formatted(.number.precision(.fractionLength(0...2))) + " s"
    }
}

/// A scrollable time axis with fixed labels. Only paint the viewport, even
/// for an hour-long recording at maximum magnification.
struct SkydiveTimelineChart: View {
    typealias Event = SkydiveTimeline.Event
    typealias Lane = SkydiveTimeline.Lane
    let timeline: SkydiveTimeline
    let selected: UUID?
    @Binding var zoom: CGFloat
    let inspect: (Event) -> Void
    @State private var position = ScrollPosition(x: 0)
    @State private var offset: CGFloat = 0
    @State private var pinch: (zoom: CGFloat, x: CGFloat)?
    @State private var hover: Event?
    private let strideY: CGFloat = 21
    private let labelHeight: CGFloat = 18

    var body: some View {
        if let origin = timeline.origin, let span = timeline.span, span > 0 {
            let lanes = Lane.allCases.filter { timeline.tracks[$0] != nil }
            let height = labelHeight + strideY * CGFloat(lanes.count)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lanes, id: \.self) { lane in
                        HStack(spacing: 5) {
                            Image(systemName: lane.symbol).foregroundStyle(lane.tint).frame(width: 14)
                            Text(verbatim: lane.title)
                        }.frame(height: strideY).help(lane.help)
                    }
                }.fixedSize().padding(.top, labelHeight)
                GeometryReader { geo in
                    let width = geo.size.width
                    let scale = zoom * 0.085
                    let total = max(width, CGFloat(span) * scale + 32)
                    ScrollView(.horizontal) {
                        Color.clear.frame(width: total, height: height)
                            .overlay(alignment: .leading) {
                                plot(lanes, origin: origin, scale: scale)
                                    .frame(width: width, height: height)
                                    .offset(x: offset)
                            }
                    }
                    .scrollPosition($position)
                    .onScrollGeometryChange(for: CGFloat.self) {
                        $0.contentOffset.x
                    } action: { _, x in
                        offset = x
                    }
                    .onChange(of: zoom) { old, new in
                        let anchor = pinch?.x ?? width / 2
                        let x = (offset + anchor) * new / old - anchor
                        position.scrollTo(x: min(max(0, x), max(0, CGFloat(span) * new * 0.085 + 32 - width)))
                    }
                    .simultaneousGesture(
                        MagnifyGesture().onChanged { value in
                            if pinch == nil { pinch = (zoom, value.startAnchor.x * width) }
                            zoom = min(16, max(0.0625, (pinch?.zoom ?? zoom) * value.magnification))
                        }.onEnded { _ in pinch = nil }
                    )
                }.frame(height: height + 10)
            }
            .font(.system(size: 11.5, weight: .medium))
            .accessibilityIdentifier("skydive.history.timeline")
        } else {
            Text(L10n.text("没有足够的时间戳，以下按记录顺序显示。", "Not enough timing data. Events are listed below."))
                .font(.callout).foregroundStyle(MainTheme.muted)
        }
    }

    private func plot(_ lanes: [Lane], origin: Int, scale: CGFloat) -> some View {
        let drawing = Canvas { context, size in
            drawTicks(in: &context, size: size, scale: scale)
            drawBars(in: &context, width: size.width, lanes: lanes, origin: origin, scale: scale)
        }
        return
            drawing
            .clipped().contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hover = hit(point, lanes: lanes, origin: origin, scale: scale)
                case .ended: hover = nil
                }
            }
            .onTapGesture { point in
                if let event = hit(point, lanes: lanes, origin: origin, scale: scale) { inspect(event) }
            }
            .help(hoverLabel)
    }

    private var hoverLabel: String {
        guard let event = hover else { return "" }
        let name = "\(event.label) · \(event.row.text)"
        guard let duration = event.duration else { return name }
        return "\(name)  \(SkydiveTimeline.time(duration))"
    }

    private func rect(_ event: Event, lane: Int, origin: Int, scale: CGFloat) -> CGRect {
        let x = CGFloat((event.start ?? origin) - origin) * scale - offset + 3
        let duration = CGFloat(event.duration ?? 0) * scale
        return CGRect(x: x, y: labelHeight + CGFloat(lane) * strideY + 5, width: max(4, duration), height: 11)
    }

    private func hit(_ point: CGPoint, lanes: [Lane], origin: Int, scale: CGFloat) -> Event? {
        guard point.y >= labelHeight else { return nil }
        let index = Int((point.y - labelHeight) / strideY)
        guard lanes.indices.contains(index) else { return nil }
        return timeline.tracks[lanes[index]]?.last {
            rect($0, lane: index, origin: origin, scale: scale).insetBy(dx: -2, dy: -5).contains(point)
        }
    }

    private func drawTicks(in context: inout GraphicsContext, size: CGSize, scale: CGFloat) {
        let intervals: [Int] = [50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000]
        let interval = intervals.first { CGFloat($0) * scale >= 65 } ?? 20000
        let spacing = CGFloat(interval) * scale
        let first = max(0, Int(floor(offset / spacing)))
        let last = first + Int(ceil(size.width / spacing)) + 1
        for tick in first...last {
            let x = CGFloat(tick) * spacing - offset + 3
            let title = tick == 0 ? "0 s" : SkydiveTimeline.time(tick * interval)
            let label = Text(verbatim: title).font(.caption2.monospacedDigit()).foregroundColor(MainTheme.muted)
            context.draw(label, at: CGPoint(x: x, y: 0), anchor: .topLeading)
            context.fill(
                Path(CGRect(x: x, y: labelHeight, width: 1, height: size.height)), with: .color(MainTheme.line))
        }
    }

    private func drawBars(in context: inout GraphicsContext, width: CGFloat, lanes: [Lane], origin: Int, scale: CGFloat)
    {
        for (index, lane) in lanes.enumerated() {
            let track = CGRect(x: 0, y: labelHeight + CGFloat(index) * strideY + 2, width: width, height: strideY - 4)
            context.fill(Path(roundedRect: track, cornerRadius: 4), with: .color(MainTheme.side.opacity(0.65)))
            for event in timeline.tracks[lane] ?? [] {
                let bar = rect(event, lane: index, origin: origin, scale: scale)
                guard bar.intersects(track) else { continue }
                let path = Path(roundedRect: bar, cornerRadius: 3)
                let active = hover?.id == event.id || selected == event.id
                let color = event.needsAttention ? MainTheme.danger : lane.tint
                context.fill(path, with: .color(color.opacity(active ? 1 : 0.76)))
                if active { context.stroke(path, with: .color(MainTheme.text), lineWidth: 1) }
            }
        }
    }
}
