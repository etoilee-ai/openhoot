import OpenHootInterface
import SwiftUI

/// Both practice illustrations are entirely local. The assistant plays one continuous
/// sequence. The actual shortcut remains in the instruction pane.
package struct OnboardingDemo: View {
    package enum Kind { case openHootInput, openHootTask }

    let kind: Kind
    let key: String
    var doubleTap: Bool
    var time: TimeInterval?
    @State private var start = Date()
    @State private var pausedAt: TimeInterval?
    @ReduceMotion private var reduceMotion

    package init(kind: Kind, key: String, doubleTap: Bool? = nil, time: TimeInterval? = nil) {
        self.kind = kind
        self.key = key
        self.doubleTap = doubleTap ?? (kind == .openHootTask)
        self.time = time
    }

    private static func canvas(_ kind: Kind) -> CGSize {
        kind == .openHootTask ? FlightSequence.size : CGSize(width: 544, height: 552)
    }

    static func height(_ kind: Kind, in size: CGSize) -> CGFloat {
        let canvas = canvas(kind)
        return min(size.height, size.width * canvas.height / canvas.width)
    }

    package var body: some View {
        GeometryReader { proxy in
            let size = Self.canvas(kind)
            let scale = min(proxy.size.width / size.width, proxy.size.height / size.height)
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let time {
                        scene(time)
                    } else if reduceMotion {
                        scene(kind == .openHootTask ? FlightSequence.still : 5.45)
                    } else if let pausedAt {
                        scene(pausedAt)
                    } else {
                        TimelineView(.animation(minimumInterval: 1 / 60)) { clock in
                            scene(clock.date.timeIntervalSince(start))
                        }
                    }
                }
                .frame(width: size.width, height: size.height)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(description)
                if kind == .openHootTask && !reduceMotion {
                    Button {
                        if let elapsed = pausedAt {
                            start = Date().addingTimeInterval(-elapsed)
                            pausedAt = nil
                        } else {
                            pausedAt = Date().timeIntervalSince(start)
                        }
                    } label: {
                        Image(systemName: pausedAt == nil ? "pause.fill" : "play.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 25, height: 25)
                            .background(Color.black.opacity(0.46), in: Circle())
                            .frame(width: 34, height: 34).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("onboarding.toggleDemo")
                    .accessibilityLabel(
                        pausedAt == nil ? L10n.text("暂停演示", "Pause demo") : L10n.text("继续演示", "Resume demo"))
                }
            }.frame(width: proxy.size.width, height: proxy.size.height)
        }
        .onAppear {
            start = .now
            pausedAt = nil
        }
        .onChange(of: kind) {
            start = .now
            pausedAt = nil
        }
    }

    @ViewBuilder private func scene(_ elapsed: TimeInterval) -> some View {
        if kind == .openHootTask {
            OnboardingAssistantScenes(frame: FlightSequence(elapsed))
        } else {
            DemoScreen(
                time: max(0, elapsed).truncatingRemainder(dividingBy: 9.5), key: key,
                script: DemoScript(doubleTap: doubleTap))
        }
    }

    private var description: String {
        switch kind {
        case .openHootInput:
            L10n.text(
                "语音输入演示：在输入框里\(doubleTap ? "双击" : "按一下")快捷键说话、再按一下，整理好的文字打到光标处。",
                "Dictation demo: in a text field, \(doubleTap ? "double-tap" : "tap") the shortcut, speak and tap again, and the "
                    + "tidied text is typed at the cursor.")
        case .openHootTask:
            L10n.text(
                "语音操控演示，助手核对飞行项目清单、设计飞机、连接原型、安排日程、剪辑预告片并生成玩家趋势图。",
                "Voice Assistant checks off aircraft specifications, builds a plane, connects prototype screens, schedules the launch, edits a trailer and charts player growth."
            )
        }
    }
}

private struct DemoScript {
    static let tapDuration: TimeInterval = 0.15
    let taps: [TimeInterval]
    let gloss: [(at: TimeInterval, text: String)]
    let listen: TimeInterval
    let wait = 4.26
    let done = 5.1
    let say: TimeInterval = 1
    let unsay = 4.26
    let spoken = L10n.text("“嗯…下午三点吧，那个，记得带上原型”", "“Um… three p.m., I guess, and, uh, bring the prototype”")

    init(doubleTap: Bool) {
        taps = doubleTap ? [0.7, 0.87, 4.2] : [0.7, 4.2]
        let start = doubleTap ? L10n.text("双击", "Double-tap") : L10n.text("按一下", "Tap")
        gloss = [(0.7, start), (4.2, L10n.text("再按一下", "Tap again")), (6, "")]
        listen = doubleTap ? 0.88 : 0.76
    }
}

// MARK: - Time

/// A CSS timing function: a cubic Bézier from (0, 0) to (1, 1), its ends allowed to overshoot.
private struct DemoCurve: Sendable {
    let x1: Double
    let y1: Double
    let x2: Double
    let y2: Double

    static let ease = DemoCurve(x1: 0.25, y1: 0.1, x2: 0.25, y2: 1)
    static let easeOut = DemoCurve(x1: 0, y1: 0, x2: 0.58, y2: 1)
    static let easeInOut = DemoCurve(x1: 0.42, y1: 0, x2: 0.58, y2: 1)
    /// The capsule popping in.
    static let pop = DemoCurve(x1: 0.3, y1: 1.3, x2: 0.5, y2: 1)

    func callAsFunction(_ progress: Double) -> Double {
        guard progress > 0 else { return 0 }
        guard progress < 1 else { return 1 }
        // x(s) rises monotonically on [0, 1]: find the s where it meets the progress.
        var low = 0.0
        var high = 1.0
        var s = progress
        for _ in 0..<24 {
            let x = Self.sample(s, x1, x2)
            if abs(x - progress) < 1e-5 { break }
            if x < progress { low = s } else { high = s }
            s = (low + high) / 2
        }
        return Self.sample(s, y1, y2)
    }

    private static func sample(_ s: Double, _ first: Double, _ second: Double) -> Double {
        let u = 1 - s
        return 3 * u * u * s * first + 3 * u * s * s * second + s * s * s
    }
}

/// A CSS transition.
private struct DemoTiming: Sendable {
    var duration: Double
    var delay: Double = 0
    var curve: DemoCurve = .ease

    static let instant = DemoTiming(duration: 0)
}

/// One number set at given moments, each change moving from wherever the last one had got to, as
/// a CSS transition does. Changes are in time order.
private struct DemoTrack {
    var initial: Double
    var changes: [(at: TimeInterval, to: Double, timing: DemoTiming)]

    func callAsFunction(_ time: TimeInterval) -> Double {
        var from = initial
        var to = initial
        var start = -Double.infinity
        var timing = DemoTiming.instant
        for change in changes where change.at <= time && change.to != to {
            from = Self.blend(from, to, start, timing, at: change.at)
            to = change.to
            start = change.at
            timing = change.timing
        }
        return Self.blend(from, to, start, timing, at: time)
    }

    private static func blend(
        _ from: Double, _ to: Double, _ start: TimeInterval, _ timing: DemoTiming,
        at time: TimeInterval
    ) -> Double {
        let elapsed = time - start - timing.delay
        guard timing.duration > 0 else { return elapsed >= 0 ? to : from }
        return from + (to - from) * timing.curve(elapsed / timing.duration)
    }
}

/// How far through a looping animation of `period` seconds `time` is, from 0 to 1.
private func demoPhase(_ time: TimeInterval, period: TimeInterval) -> Double {
    let phase = time.truncatingRemainder(dividingBy: period) / period
    return phase < 0 ? phase + 1 : phase
}

/// A colour from the prototype's hex value.
private func demoColor(_ value: UInt32, _ opacity: Double = 1) -> Color {
    Color(
        red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
        blue: Double(value & 255) / 255
    )
    .opacity(opacity)
}

// MARK: - The screen

/// One moment of a story on the prototype's screen, in its own points.
private struct DemoScreen: View {
    let time: TimeInterval
    let key: String
    let script: DemoScript

    var body: some View {
        let size = CGSize(width: 544, height: 552)
        ZStack(alignment: .topLeading) {
            DemoBackdrop(size: size)
            DemoField(time: time, top: size.height * 0.3)
            DemoCaption(script: script, time: time)
                .frame(width: size.width, height: size.height - 62, alignment: .bottom)
            DemoCapsule(script: script, time: time)
                .frame(width: size.width, height: size.height - 18, alignment: .bottom)
            UnevenRoundedRectangle(bottomLeadingRadius: 11, bottomTrailingRadius: 11)
                .fill(.black).frame(width: 150, height: 24).frame(width: size.width)
            DemoKeyChip(key: key, script: script, time: time)
                .offset(x: 18, y: size.height - 22 - 28)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(MainTheme.strongLine.opacity(0.7)))
        .shadow(color: .black.opacity(0.1), radius: 16, y: 10)
        .environment(\.colorScheme, .light)
    }
}

/// The dictation demo uses a light desktop.
private struct DemoBackdrop: View {
    let size: CGSize

    var body: some View {
        LinearGradient(
            colors: [MainTheme.accentSoft, MainTheme.side],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .frame(width: size.width, height: size.height)
    }
}

// MARK: Shortcut, voice and capsule

/// The shortcut in the screen's corner, lit at each press, with what the press means beside it.
private struct DemoKeyChip: View {
    let key: String
    let script: DemoScript
    let time: TimeInterval

    /// Each press lights the key for 150 ms (CSS: the class on, a timer off, `.12s` either way).
    private var lit: Double {
        let fade = DemoTiming(duration: 0.12)
        var changes: [(at: TimeInterval, to: Double, timing: DemoTiming)] = []
        for tap in script.taps {
            changes.append((tap, 1, fade))
            changes.append((tap + DemoScript.tapDuration, 0, fade))
        }
        changes.sort { $0.at < $1.at }
        return DemoTrack(initial: 0, changes: changes)(time)
    }

    var body: some View {
        let lit = lit
        let gloss = script.gloss.last { $0.at <= time }?.text ?? ""
        let shape = RoundedRectangle(cornerRadius: 8)
        HStack(spacing: 8) {
            Text(key)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(MainTheme.text)
                .padding(.horizontal, 10).frame(height: 28)
                .background {
                    shape.fill(MainTheme.panel)
                    shape.fill(MainTheme.accentSoft).opacity(lit)
                }
                .overlay {
                    shape.strokeBorder(MainTheme.strongLine)
                    shape.strokeBorder(MainTheme.accent).opacity(lit)
                }
            Text(gloss).font(.system(size: 12)).foregroundStyle(MainTheme.muted)
                .frame(minWidth: 60, alignment: .leading)
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// What the person says, above the capsule while they say it.
private struct DemoCaption: View {
    let script: DemoScript
    let time: TimeInterval

    var body: some View {
        let fade = DemoTiming(duration: 0.25)
        let shown = DemoTrack(
            initial: 0, changes: [(script.say, 1, fade), (script.unsay, 0, fade)])(time)
        let lift = DemoTrack(
            initial: 4, changes: [(script.say, 0, fade), (script.unsay, 4, fade)])(time)
        HStack(spacing: 6) {
            Circle().fill(demoColor(0xff453a)).frame(width: 6, height: 6)
            Text(script.spoken).font(.system(size: 12.5))
        }
        .foregroundStyle(demoColor(0x1d1d1f))
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.white.opacity(0.95), in: RoundedRectangle(cornerRadius: 10))
        .lineLimit(1)
        .fixedSize()
        .offset(y: lift)
        .opacity(shown)
    }
}

/// Dictation uses a white waveform followed by a spinner in the bottom capsule.
private struct DemoCapsule: View {
    let script: DemoScript
    let time: TimeInterval

    private static let bars: [(height: CGFloat, delay: TimeInterval)] = [
        (6, -0.2), (11, -0.5), (16, -0.1), (9, -0.7), (14, -0.3), (8, -0.6), (5, -0.4),
    ]

    var body: some View {
        let fade = DemoTiming(duration: 0.25)
        let pop = DemoTiming(duration: 0.3, curve: .pop)
        let shown = DemoTrack(
            initial: 0, changes: [(script.listen, 1, fade), (script.done, 0, fade)])(time)
        let scale = DemoTrack(
            initial: 0.6, changes: [(script.listen, 1, pop), (script.done, 0.6, pop)])(time)
        ZStack {
            // It keeps its spinner as it fades out.
            if time >= script.wait { spinner } else { bars }
        }
        .padding(.horizontal, 14)
        .frame(minWidth: 100, minHeight: 30, maxHeight: 30)
        .background {
            Capsule().fill(demoColor(0x0c0c0f, 0.94))
                .shadow(color: .black.opacity(0.4), radius: 10, y: 8)
        }
        .overlay(Capsule().inset(by: -0.5).stroke(.white.opacity(0.16), lineWidth: 1))
        .fixedSize()
        .scaleEffect(scale)
        .opacity(shown)
    }

    private var bars: some View {
        HStack(spacing: 3) {
            ForEach(Self.bars.indices, id: \.self) { index in
                let bar = Self.bars[index]
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.white)
                    .frame(width: 3, height: bar.height)
                    .scaleEffect(x: 1, y: Self.stretch(time - bar.delay))
            }
        }
    }

    /// CSS `bar .9s ease-in-out infinite alternate`: from full height to 45% and back.
    private static func stretch(_ time: TimeInterval) -> CGFloat {
        let run = time / 0.9
        let cycle = run.rounded(.down)
        let along = run - cycle
        let swing = DemoCurve.easeInOut(Int(cycle) % 2 == 0 ? along : 1 - along)
        return 1 - 0.55 * swing
    }

    private var spinner: some View {
        DemoSpinner(
            track: .white.opacity(0.2), arc: .white,
            lineWidth: 2, turn: demoPhase(time, period: 0.8)
        )
        .frame(width: 14, height: 14)
    }
}

/// A ring with a quarter of it lit, turning: CSS's spinner made of a border and its top edge.
private struct DemoSpinner: View {
    let track: Color
    let arc: Color
    let lineWidth: CGFloat
    /// From 0 to 1 per turn.
    let turn: Double

    var body: some View {
        ZStack {
            Circle().strokeBorder(track, lineWidth: lineWidth)
            Circle().inset(by: lineWidth / 2).trim(from: 0, to: 0.25)
                .stroke(arc, lineWidth: lineWidth)
                .rotationEffect(.degrees(-135 + 360 * turn))
        }
    }
}

private struct DemoField: View {
    let placeholder = L10n.text("输入消息", "Message")
    let result = L10n.text("下午三点，记得带上原型。", "3 p.m., and bring the prototype.")
    let land = 5.1
    let time: TimeInterval
    let top: CGFloat

    static let frame = CGSize(width: 444, height: 132)
    static let left: CGFloat = 50
    static let inset = EdgeInsets(top: 18, leading: 20, bottom: 18, trailing: 20)
    /// CSS `line-height: 1.6` at 17 points.
    static let lineHeight: CGFloat = 27.2

    var body: some View {
        let focus = DemoTrack(
            initial: 0, changes: [(0, 1, DemoTiming(duration: 0.2))])(time)
        line
            .padding(Self.inset)
            .frame(width: Self.frame.width, height: Self.frame.height, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: 14).fill(.white)
                    .shadow(color: .black.opacity(0.13), radius: 14, y: 8)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 15.5)
                    .stroke(demoColor(0x5a8cff, 0.45), lineWidth: 3)
                    .padding(-1.5)
                    .opacity(focus)
            }
            .offset(x: Self.left, y: top)
    }

    private var line: some View {
        HStack(spacing: 0) {
            if time >= land {
                Text(result)
                    .background(RoundedRectangle(cornerRadius: 3).fill(flash))
                caret
            } else {
                caret
                Text(placeholder).foregroundStyle(demoColor(0xa0a0a7))
            }
        }
        .font(.system(size: 17))
        .foregroundStyle(demoColor(0x1d1d1f))
        .lineLimit(1)
        .frame(height: Self.lineHeight)
        .fixedSize()
    }

    /// CSS `flash 1.2s ease-out`: the new words lit up, fading.
    private var flash: Color {
        let progress = (time - land) / 1.2
        guard progress < 1 else { return .clear }
        return demoColor(0x5082ff, 0.22 * (1 - DemoCurve.easeOut(progress)))
    }

    /// Blinking once a second from the moment the field takes focus.
    @ViewBuilder private var caret: some View {
        if time >= 0 {
            Rectangle().fill(demoColor(0x2f6bff)).frame(width: 1.5, height: 20)
                .opacity(demoPhase(time - 0, period: 1) < 0.5 ? 1 : 0)
        }
    }
}
