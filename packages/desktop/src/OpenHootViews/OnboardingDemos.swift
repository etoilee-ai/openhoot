import AppKit
import OpenHootInterface
import SwiftUI

/// Scripted examples for the two practice steps. A generic screen with the island at its
/// top, the shortcut in a corner and the capsule at the bottom, playing one short story in a loop.
/// Voice input types tidy text into a field; voice tasks take turns at translating while speaking,
/// translating a selection and editing a spreadsheet, with a switcher under the screen.
///
/// The screen is drawn at the prototype's size and scaled to the frame it gets. Everything on it
/// is a pure function of the time into its story, so a still, for a snapshot or for Reduce Motion,
/// is only a time.
package struct OnboardingDemo: View {
    package enum Kind: Equatable { case openHootInput, openHootTask }
    package enum Segment: CaseIterable, Hashable, Sendable { case say, pick, sheet }

    private let doubleTap: Bool
    private let confirmationDelay: TimeInterval
    private let kind: Kind
    private let key: String
    private let time: TimeInterval?
    private let first: Segment
    /// The voice task demo the carousel last started from, and when.
    @State private var segment: Segment
    @State private var start = Date()
    @ReduceMotion private var reduceMotion

    /// `key` is the short key label in the chip (e.g. "右 ⌥"). `time` freezes the demo at that many
    /// seconds into `segment` (default: the kind's first demo) for snapshots; nil plays live,
    /// looping.
    package init(
        kind: Kind, key: String, doubleTap: Bool? = nil, confirmationDelay: TimeInterval = 0,
        time: TimeInterval? = nil, segment: Segment? = nil
    ) {
        self.kind = kind
        self.confirmationDelay = confirmationDelay
        self.doubleTap = doubleTap ?? (kind == .openHootTask)
        self.key = key
        self.time = time
        first = segment ?? .say
        _segment = State(initialValue: segment ?? .say)
    }

    /// Between the screen and the switcher under it, and the switcher's own height.
    private static let switcherGap: CGFloat = 14
    private static let switcherHeight: CGFloat = 32

    package var body: some View {
        GeometryReader { proxy in
            if let time {
                page(DemoStory.locate(time, from: opening, in: stories), in: proxy.size)
            } else if reduceMotion {
                // Nothing moves: the moment the story pays off, until another demo is chosen.
                page((opening, opening.still), in: proxy.size)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 60)) { context in
                    let elapsed = context.date.timeIntervalSince(start)
                    page(DemoStory.locate(elapsed, from: opening, in: stories), in: proxy.size)
                }
            }
        }
        .onAppear { start = .now }
        .onChange(of: kind) {
            segment = first
            start = .now
        }
        // The screen is a picture; only the switcher is for VoiceOver to use.
        .accessibilityElement(children: kind == .openHootTask ? .contain : .ignore)
        .accessibilityLabel(description)
    }

    /// Voice input shows a tap to start and one to end; holding the key also works, which Home's
    /// shortcut card says (owner 2026-12-07).
    private var stories: [DemoStory] {
        kind == .openHootInput ? [.input] : [.say, .pick, .sheet]
    }
    private var opening: DemoStory { kind == .openHootInput ? .input : DemoStory(segment) }

    private var description: String {
        switch kind {
        case .openHootInput:
            L10n.text(
                "语音输入演示：在输入框里\(doubleTap ? "双击" : "按一下")快捷键说话、再按一下，整理好的文字打到光标处。",
                "Dictation demo: in a text field, \(doubleTap ? "double-tap" : "tap") the shortcut, speak and tap again, and the "
                    + "tidied text is typed at the cursor.")
        case .openHootTask:
            L10n.text(
                "语音助手演示：\(doubleTap ? "双击" : "按一下")快捷键说一件要做的事，再按一下，OpenHoot 看着你的屏幕替你做完。"
                    + "轮流演示边说边翻译、选中翻译和复杂任务（在表格里排序并标色）。",
                "Voice Assistant demo: \(doubleTap ? "double-tap" : "tap") the shortcut, say what to do and tap again, and OpenHoot "
                    + "does it while looking at your screen. Shows translating as you speak, "
                    + "translating a selection and a complex task, sorting and marking a "
                    + "spreadsheet, in turn.")
        }
    }

    /// How tall a demo draws in a frame this size, from the frame's top: its screen scaled to fit,
    /// and the switcher under a voice task's. The practice step's words are this tall.
    static func height(_ kind: Kind, in size: CGSize) -> CGFloat {
        let canvas = (kind == .openHootInput ? DemoStory.input : DemoStory.say).canvas
        let below = kind == .openHootTask ? switcherGap + switcherHeight : 0
        let scale = max(
            0.01, min(size.width / canvas.width, (size.height - below) / canvas.height))
        return canvas.height * scale + below
    }

    /// The screen scaled to fit, with the switcher under it for voice tasks.
    private func page(_ now: (story: DemoStory, time: TimeInterval), in size: CGSize) -> some View {
        let canvas = now.story.canvas
        let switcher = kind == .openHootTask
        let below = switcher ? Self.switcherGap + Self.switcherHeight : 0
        let scale = max(
            0.01, min(size.width / canvas.width, (size.height - below) / canvas.height))
        return VStack(spacing: Self.switcherGap) {
            DemoScreen(
                story: now.story, time: now.time, key: key,
                script: now.story.script(doubleTap: doubleTap, confirmationDelay: confirmationDelay)
            )
            .scaleEffect(scale, anchor: .topLeading)
            .frame(
                width: canvas.width * scale, height: canvas.height * scale,
                alignment: .topLeading
            )
            .accessibilityHidden(true)
            if switcher, let current = now.story.segment {
                MainSegmentedControl(
                    options: Segment.allCases.map { (value: $0, title: $0.title) },
                    selection: current
                ) { choose($0) }
                .frame(height: Self.switcherHeight)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    /// A demo chosen in the switcher plays from its start, and the carousel goes on from there.
    private func choose(_ next: Segment) {
        segment = next
        start = .now
    }
}

extension OnboardingDemo.Segment {
    fileprivate var title: String {
        switch self {
        case .say: L10n.text("边说边翻译", "Speak & translate")
        case .pick: L10n.text("选中翻译", "Translate selection")
        // The spreadsheet stands for any task done in several steps (owner 2026-12-07).
        case .sheet: L10n.text("复杂任务", "Complex tasks")
        }
    }
}

// MARK: - Stories

/// One looping story; voice tasks play theirs one after another.
private enum DemoStory: Equatable {
    /// Voice input by a tap to start and one to end.
    case input
    case say, pick, sheet

    init(_ segment: OnboardingDemo.Segment) {
        switch segment {
        case .say: self = .say
        case .pick: self = .pick
        case .sheet: self = .sheet
        }
    }

    var segment: OnboardingDemo.Segment? {
        switch self {
        case .input: nil
        case .say: .say
        case .pick: .pick
        case .sheet: .sheet
        }
    }

    /// The prototype's timelines, in seconds.
    var length: TimeInterval {
        switch self {
        case .input: 9.5
        case .say: 8.5
        case .pick: 9
        case .sheet: 17
        }
    }

    /// Reduce Motion's still: the result just landed, faintly lit, with the caret showing and the
    /// key's last word still beside it; for the spreadsheet, the island's answer.
    var still: TimeInterval {
        switch self {
        case .input: 5.45
        case .say: 5.3
        case .pick: 5.65
        case .sheet: 12.5
        }
    }

    /// The prototype's screen; a voice task's leaves room for the switcher under it.
    var canvas: CGSize { CGSize(width: 544, height: segment == nil ? 552 : 506) }

    /// Where `elapsed` seconds of playing from `first` land, the stories taking turns in a loop.
    static func locate(_ elapsed: TimeInterval, from first: Self, in stories: [Self]) -> (
        story: Self, time: TimeInterval
    ) {
        let cycle = stories.reduce(0) { $0 + $1.length }
        guard cycle > 0, var index = stories.firstIndex(of: first) else { return (first, 0) }
        var rest = max(0, elapsed).truncatingRemainder(dividingBy: cycle)
        while rest >= stories[index].length {
            rest -= stories[index].length
            index = (index + 1) % stories.count
        }
        return (stories[index], rest)
    }
}

/// What the shortcut, the voice, the capsule and the island do in a story.
private struct DemoScript {
    static let tapDuration: TimeInterval = 0.15
    /// A voice task: the capsule's bars turn blue to purple.
    var task: Bool
    /// Each press of the key.
    var taps: [TimeInterval]
    /// The word beside the key, from each moment on.
    var gloss: [(at: TimeInterval, text: String)]
    /// The capsule appears listening, waits with a spinner, and goes.
    var listen: TimeInterval
    var wait: TimeInterval
    var done: TimeInterval
    /// What the person says, shown above the capsule while they say it.
    var spoken: String
    var say: TimeInterval
    var unsay: TimeInterval
    var island: [(at: TimeInterval, state: DemoIsland)] = []
}

/// The island at one moment: tall with a line under the notch, an icon in either wing.
private struct DemoIsland {
    enum Left { case eyes, act }
    enum Right { case running, done }

    var tall = false
    var left: Left?
    var right: Right?
    var line: DemoLine?
}

/// The island's line; an app's name in it is a shade dimmer.
private struct DemoLine {
    var text: String
    var app = ""
}

/// The text field of the three stories that type into one.
private struct DemoFieldScript {
    var placeholder: String
    /// The field takes focus and shows its caret.
    var focus: TimeInterval
    /// Text selected before the task, highlighted from `grow` on.
    var selection: String?
    var grow: TimeInterval = 0
    /// The result replaces what was there, with a brief highlight.
    var land: TimeInterval
    var result: String
}

extension DemoStory {
    func script(doubleTap: Bool, confirmationDelay: TimeInterval) -> DemoScript {
        // A shared single-tap task starts after the key comes up and its second-tap window expires.
        let listenDelay = confirmationDelay > 0 ? DemoScript.tapDuration + confirmationDelay : 0.18
        let tap = L10n.text("按一下", "Tap")
        let again = L10n.text("再按一下", "Tap again")
        let start = doubleTap ? L10n.text("双击", "Double-tap") : tap
        func taps(_ at: TimeInterval, _ end: TimeInterval) -> [TimeInterval] {
            doubleTap ? [at, at + 0.17, end] : [at, end]
        }
        // A voice task that read the screen shows the eyes alone (owner 2026-12-07).
        let looking = DemoIsland(left: .eyes)
        switch self {
        case .input:
            return DemoScript(
                task: false, taps: taps(0.7, 4.2), gloss: [(0.7, start), (4.2, again), (6, "")],
                listen: doubleTap ? 0.88 : 0.76, wait: 4.26, done: 5.1,
                spoken: L10n.text(
                    "“嗯…下午三点吧，那个，记得带上原型”",
                    "“Um… three p.m., I guess, and, uh, bring the prototype”"),
                say: 1, unsay: 4.26)
        case .say:
            let listen = 0.7 + listenDelay
            return DemoScript(
                task: true, taps: taps(0.7, 3.7),
                gloss: [(0.7, start), (3.7, again), (5.5, "")],
                listen: listen, wait: 3.76, done: 4.7,
                spoken: L10n.text(
                    "“用英文回：没问题，三点前发你”",
                    "“Reply in Spanish: no problem, I’ll send it by three”"),
                say: listen + 0.32, unsay: 3.76,
                island: [(listen, looking), (4.7, DemoIsland())])
        case .pick:
            let listen = 2.3 + listenDelay
            return DemoScript(
                task: true, taps: taps(2.3, 4.3), gloss: [(2.3, start), (4.3, again), (6, "")],
                listen: listen, wait: 4.36, done: 5.2,
                spoken: L10n.text("“翻译成英文”", "“Translate to English”"),
                say: listen + 0.32, unsay: 4.36,
                island: [(listen, looking), (5.2, DemoIsland())])
        case .sheet:
            let listen = 0.5 + listenDelay
            // The task's title, what OpenHoot looks at and works in, then its answer.
            let app = L10n.text("「表格」", "Sheets")
            let title = DemoLine(
                text: L10n.text("按销售额排序并标出前三", "Sort by sales, mark the top three"))
            let reading = DemoLine(text: L10n.text("正在看", "Looking at "), app: app)
            let working = DemoLine(text: L10n.text("正在操作", "Working in "), app: app)
            let answer = DemoLine(
                text: L10n.text(
                    "已按销售额从高到低排好，前三名标黄", "Sorted by sales, top three in yellow"))
            return DemoScript(
                task: true, taps: taps(0.5, 3.5),
                gloss: [(0.5, start), (3.5, again), (4.4, "")],
                listen: listen, wait: 3.56, done: 4.4,
                spoken: L10n.text(
                    "“按销售额从高到低排，前三名标黄”",
                    "“Sort by sales, high to low, top three in yellow”"),
                say: listen + 0.32, unsay: 3.56,
                island: [
                    (listen, looking),
                    (4.4, DemoIsland(tall: true, right: .running, line: title)),
                    (5.1, DemoIsland(tall: true, left: .eyes, right: .running, line: reading)),
                    (6, DemoIsland(tall: true, left: .act, right: .running, line: working)),
                    (11.7, DemoIsland(tall: true, right: .done, line: answer)),
                    (15.3, DemoIsland(right: .done)),
                ])
        }
    }

    var field: DemoFieldScript? {
        let placeholder = L10n.text("输入消息", "Message")
        switch self {
        case .input:
            return DemoFieldScript(
                placeholder: placeholder, focus: 0, land: 5.1,
                result: L10n.text("下午三点，记得带上原型。", "3 p.m., and bring the prototype."))
        case .say:
            return DemoFieldScript(
                placeholder: placeholder, focus: 0, land: 4.7,
                result: L10n.text(
                    "No problem, I’ll send them over by 3 p.m.",
                    "Sin problema, te lo envío antes de las tres."))
        case .pick:
            return DemoFieldScript(
                placeholder: placeholder, focus: 5.2,
                selection: L10n.text(
                    "这个版本周五上线，大家辛苦了！", "Esta versión sale el viernes. ¡Gracias a todos!"),
                grow: 1.1, land: 5.2, result: "This version ships on Friday. Thanks, everyone!")
        case .sheet:
            return nil
        }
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
    static let linear = DemoCurve(x1: 0, y1: 0, x2: 1, y2: 1)
    /// Material's standard curve: pointers and rows.
    static let standard = DemoCurve(x1: 0.4, y1: 0, x2: 0.2, y2: 1)
    /// The island growing and shrinking, with a little overshoot.
    static let spring = DemoCurve(x1: 0.3, y1: 1.25, x2: 0.5, y2: 1)
    /// The capsule popping in.
    static let pop = DemoCurve(x1: 0.3, y1: 1.3, x2: 0.5, y2: 1)
    /// The OpenHoot pointer's vertical motion, settling early.
    static let settle = DemoCurve(x1: 0.15, y1: 0.65, x2: 0.3, y2: 1)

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

/// The width of a line of system text, to aim the pointers at text and buttons.
@MainActor
private enum DemoText {
    static func width(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return NSAttributedString(string: text, attributes: [.font: font]).size().width
    }
}

// MARK: - The screen

/// One moment of a story on the prototype's screen, in its own points.
private struct DemoScreen: View {
    let story: DemoStory
    let time: TimeInterval
    let key: String
    let script: DemoScript

    var body: some View {
        let size = story.canvas
        ZStack(alignment: .topLeading) {
            DemoBackdrop(size: size)
            if let field = story.field {
                DemoField(script: field, time: time, top: size.height * 0.3)
            } else {
                DemoSheet(time: time, layout: DemoSheetLayout())
            }
            DemoKeyChip(key: key, script: script, time: time)
                .offset(x: 18, y: size.height - 22 - 28)
            DemoCaption(script: script, time: time)
                .frame(width: size.width, height: size.height - 62, alignment: .bottom)
            DemoCapsule(script: script, time: time)
                .frame(width: size.width, height: size.height - 18, alignment: .bottom)
            DemoIslandView(script: script, time: time).frame(width: size.width)
            DemoPointers(story: story, time: time)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.08)))
        .environment(\.colorScheme, .light)
    }
}

/// The screen's dark blue wallpaper: CSS `linear-gradient(165deg, …)` over this box.
private struct DemoBackdrop: View {
    let size: CGSize

    var body: some View {
        let angle = 165 * Double.pi / 180
        let dx = sin(angle)
        let dy = -cos(angle)
        let length = abs(size.width * dx) + abs(size.height * dy)
        let reach = UnitPoint(x: dx * length / (2 * size.width), y: dy * length / (2 * size.height))
        LinearGradient(
            stops: [
                .init(color: demoColor(0x1b2033), location: 0),
                .init(color: demoColor(0x121524), location: 0.55),
                .init(color: demoColor(0x0e1019), location: 1),
            ],
            startPoint: UnitPoint(x: 0.5 - reach.x, y: 0.5 - reach.y),
            endPoint: UnitPoint(x: 0.5 + reach.x, y: 0.5 + reach.y)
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
                .foregroundStyle(demoColor(0xe8e8ee))
                .padding(.horizontal, 10).frame(height: 28)
                .background {
                    shape.fill(.white.opacity(0.08))
                    shape.fill(MainTheme.accentSoft).opacity(lit)
                }
                .overlay {
                    shape.strokeBorder(.white.opacity(0.18))
                    shape.strokeBorder(MainTheme.accent).opacity(lit)
                }
            Text(gloss).font(.system(size: 12)).foregroundStyle(demoColor(0xc8c8d0))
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

/// The capsule at the bottom of the screen: bars while it listens, white for voice input and blue
/// to purple for a voice task, then a spinner while OpenHoot works on it.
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
                    .fill(
                        script.task
                            ? AnyShapeStyle(
                                LinearGradient(
                                    colors: [demoColor(0x6f9bff), demoColor(0xb48bff)],
                                    startPoint: .top, endPoint: .bottom))
                            : AnyShapeStyle(Color.white)
                    )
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
            track: .white.opacity(0.2), arc: script.task ? demoColor(0xb48bff) : .white,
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

// MARK: Island

/// The island hung from the top edge: the notch's size at rest, tall with a line under the camera
/// while OpenHoot looks or works, its eyes or pointer in the left wing and the task's ring in the
/// right one.
private struct DemoIslandView: View {
    let script: DemoScript
    let time: TimeInterval

    var body: some View {
        let changes = script.island
        let grow = DemoTiming(duration: 0.45, curve: .spring)
        let width = DemoTrack(
            initial: 150,
            changes: changes.map { (at: $0.at, to: $0.state.tall ? 262 : 150, timing: grow) }
        )(time)
        let height = DemoTrack(
            initial: 24,
            changes: changes.map { (at: $0.at, to: $0.state.tall ? 48 : 24, timing: grow) }
        )(time)
        let lineOpacity = DemoTrack(
            initial: 0,
            changes: changes.map {
                (
                    at: $0.at, to: $0.state.tall ? 1 : 0,
                    timing: $0.state.tall
                        ? DemoTiming(duration: 0.22, delay: 0.12) : DemoTiming(duration: 0.2)
                )
            }
        )(time)
        let state = changes.last { $0.at <= time }?.state ?? DemoIsland()
        // A line changes at once; it fades in after the island has made room, and leaves with
        // the moment that has none, before the island shrinks over it.
        let line = state.line
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: 11, bottomTrailingRadius: 11)
        ZStack(alignment: .top) {
            shape.fill(.black)
            Circle().fill(demoColor(0x08080c))
                .overlay(Circle().strokeBorder(demoColor(0x1d1d26), lineWidth: 1))
                .frame(width: 6, height: 6)
                .offset(y: 9)
            HStack(spacing: 0) {
                left(state.left).frame(minWidth: 16, alignment: .leading)
                Spacer(minLength: 0)
                right(state.right).frame(minWidth: 16, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .frame(width: width, height: 24)
            if let line {
                Text(Self.attributed(line)).font(.system(size: 11)).lineLimit(1).fixedSize()
                    .frame(width: width, height: 18)
                    .offset(y: 24)
                    .opacity(lineOpacity)
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .clipShape(shape)
    }

    private static func attributed(_ line: DemoLine) -> AttributedString {
        var text = AttributedString(line.text)
        text.foregroundColor = demoColor(0xeeeef0)
        var app = AttributedString(line.app)
        app.foregroundColor = demoColor(0xa7a8b0)
        return text + app
    }

    @ViewBuilder private func left(_ wing: DemoIsland.Left?) -> some View {
        switch wing {
        case .eyes?: DemoEyes(time: time)
        case .act?:
            OpenHootPointerArrow()
                .fill(
                    LinearGradient(
                        colors: [OpenHootTint.start, OpenHootTint.end], startPoint: .topLeading,
                        endPoint: .bottomTrailing)
                )
                .frame(width: 13 * OpenHootPointerArrow.aspect, height: 13)
                .padding(.leading, 1)
                .frame(width: 10, height: 14, alignment: .leading)
        case nil: EmptyView()
        }
    }

    @ViewBuilder private func right(_ ring: DemoIsland.Right?) -> some View {
        switch ring {
        case .running?:
            DemoSpinner(
                track: Palette.running.opacity(0.25), arc: Palette.running, lineWidth: 2,
                turn: demoPhase(time, period: 1)
            )
            .frame(width: 13, height: 13)
        case .done?:
            ZStack {
                Circle().strokeBorder(Palette.done, lineWidth: 2)
                Path { path in
                    path.move(to: CGPoint(x: 4.1, y: 6.7))
                    path.addLine(to: CGPoint(x: 5.8, y: 8.4))
                    path.addLine(to: CGPoint(x: 9, y: 5))
                }
                .stroke(
                    Palette.done,
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            .frame(width: 13, height: 13)
        case nil: EmptyView()
        }
    }
}

/// OpenHoot's two eyes, blinking now and then (CSS `blink 4.2s`: shut at 92%).
private struct DemoEyes: View {
    let time: TimeInterval

    var body: some View {
        let phase = demoPhase(time, period: 4.2)
        let open: Double =
            phase < 0.88
            ? 1
            : phase < 0.92
                ? 1 - 0.9 * DemoCurve.easeInOut((phase - 0.88) / 0.04)
                : 0.1 + 0.9 * DemoCurve.easeInOut((phase - 0.92) / 0.08)
        HStack(spacing: 1.96) {
            ForEach(0..<2, id: \.self) { _ in
                Ellipse()
                    .fill(
                        LinearGradient(
                            colors: [OpenHootTint.start, OpenHootTint.end], startPoint: .topLeading,
                            endPoint: .bottomTrailing)
                    )
                    .frame(width: 5.24, height: 8.51)
            }
        }
        .scaleEffect(x: 1, y: open)
        .frame(width: 18, height: 13)
    }
}

// MARK: Text field

/// A plain text field taking the person's words: a placeholder and caret, a selection being
/// dragged, or the result landing with a brief highlight.
private struct DemoField: View {
    let script: DemoFieldScript
    let time: TimeInterval
    let top: CGFloat

    static let frame = CGSize(width: 444, height: 132)
    static let left: CGFloat = 50
    static let inset = EdgeInsets(top: 18, leading: 20, bottom: 18, trailing: 20)
    /// CSS `line-height: 1.6` at 17 points.
    static let lineHeight: CGFloat = 27.2

    var body: some View {
        let focus = DemoTrack(
            initial: 0, changes: [(script.focus, 1, DemoTiming(duration: 0.2))])(time)
        line
            .padding(Self.inset)
            .frame(width: Self.frame.width, height: Self.frame.height, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: 14).fill(.white)
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 14)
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
            if time >= script.land {
                Text(script.result)
                    .background(RoundedRectangle(cornerRadius: 3).fill(flash))
                caret
            } else if let selection = script.selection {
                Text(selection)
                    .background(alignment: .leading) {
                        Rectangle().fill(demoColor(0x4080ff, 0.3))
                            .scaleEffect(
                                x: DemoCurve.linear((time - script.grow) / 0.7), y: 1,
                                anchor: .leading)
                    }
            } else {
                caret
                Text(script.placeholder).foregroundStyle(demoColor(0xa0a0a7))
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
        let progress = (time - script.land) / 1.2
        guard progress < 1 else { return .clear }
        return demoColor(0x5082ff, 0.22 * (1 - DemoCurve.easeOut(progress)))
    }

    /// Blinking once a second from the moment the field takes focus.
    @ViewBuilder private var caret: some View {
        if time >= script.focus {
            Rectangle().fill(demoColor(0x2f6bff)).frame(width: 1.5, height: 20)
                .opacity(demoPhase(time - script.focus, period: 1) < 0.5 ? 1 : 0)
        }
    }
}

// MARK: Spreadsheet

/// The spreadsheet window's geometry, in the screen's points.
@MainActor
private struct DemoSheetLayout {
    static let window = CGRect(x: 26, y: 50, width: 492, height: 352)
    static let titleBar: CGFloat = 28
    static let toolbar: CGFloat = 36
    static let columnHeader: CGFloat = 22
    static let row: CGFloat = 30
    /// CSS `grid-template-columns: 30px 1.1fr 1fr 1.1fr .5fr`.
    static let columns: [CGFloat] = {
        let fraction = (window.width - 30) / 3.7
        return [30, 1.1 * fraction, fraction, 1.1 * fraction, 0.5 * fraction]
    }()
    /// The first data row's top.
    static let rows = window.minY + titleBar + toolbar + columnHeader + row

    let title = L10n.text("销售表", "Sales")
    let sort = L10n.text("排序 ↓", "Sort ↓")
    let filter = L10n.text("筛选", "Filter")
    let fill = L10n.text("填充", "Fill")
    /// Widths of the sort, filter, fill and bold buttons.
    let buttons: [CGFloat]

    init() {
        buttons = [
            DemoText.width(sort, size: 12) + 20, DemoText.width(filter, size: 12) + 20,
            DemoText.width(fill, size: 12) + 35, DemoText.width("B", size: 12, weight: .bold) + 20,
        ]
    }

    /// Where the OpenHoot pointer aims: CSS's 50% across and 55% down a target.
    private static func aim(_ rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + rect.width * 0.5, y: rect.minY + rect.height * 0.55)
    }

    private var buttonTop: CGFloat { Self.window.minY + Self.titleBar + 6 }
    private var buttonsLeft: CGFloat { Self.window.minX + 12 }

    var sortButton: CGPoint {
        Self.aim(CGRect(x: buttonsLeft, y: buttonTop, width: buttons[0], height: 24))
    }

    var fillButton: CGPoint {
        // Sort, filter, the separator with its margins, each 6 points apart.
        let left = buttonsLeft + buttons[0] + 6 + buttons[1] + 6 + 4 + 1 + 4 + 6
        return Self.aim(CGRect(x: left, y: buttonTop, width: buttons[2], height: 24))
    }

    var columnC: CGPoint {
        let left = Self.window.minX + Self.columns[0] + Self.columns[1] + Self.columns[2]
        return Self.aim(
            CGRect(
                x: left, y: Self.window.minY + Self.titleBar + Self.toolbar,
                width: Self.columns[3], height: Self.columnHeader))
    }

    /// A row's number, at its place in the table.
    func rowNumber(_ slot: Int) -> CGPoint {
        Self.aim(
            CGRect(
                x: Self.window.minX, y: Self.rows + CGFloat(slot) * Self.row,
                width: Self.columns[0], height: Self.row))
    }

    /// The island's bottom edge, where the OpenHoot pointer comes out.
    static let exit = CGPoint(x: 272, y: 48 - 6)
}

/// The spreadsheet's moments: OpenHoot selects column C, sorts by it, marks the top three rows and
/// fills them yellow.
private enum DemoSheetTimes {
    /// The pointer comes out of the island, and flies to column C a moment later.
    static let pointerOut: TimeInterval = 6
    static let toColumn: TimeInterval = 6.06
    static let columnClick: TimeInterval = 6.7
    static let toSort: TimeInterval = 7.1
    static let sortClick: TimeInterval = 7.7
    static let sorted: TimeInterval = 8
    static let toFirst: TimeInterval = 8.7
    static let firstPick: TimeInterval = 9.1
    static let toThird: TimeInterval = 9.3
    static let topThree: TimeInterval = 9.7
    static let toFill: TimeInterval = 10.1
    static let fillClick: TimeInterval = 10.7
    static let fillRelease: TimeInterval = 11
    static let pointerGone: TimeInterval = 13.7
}

/// A salesperson's row.
private struct DemoSale {
    let name: String
    let region: String
    let sales: String
    let amount: Int

    static var all: [DemoSale] {
        [
            DemoSale(
                name: L10n.text("周敏", "Olivia"), region: L10n.text("华东", "East"),
                sales: "86,400", amount: 86_400),
            DemoSale(
                name: L10n.text("李想", "Liam"), region: L10n.text("华南", "South"),
                sales: "132,800", amount: 132_800),
            DemoSale(
                name: L10n.text("王磊", "Noah"), region: L10n.text("华北", "North"),
                sales: "54,200", amount: 54_200),
            DemoSale(
                name: L10n.text("陈晨", "Emma"), region: L10n.text("西南", "Southwest"),
                sales: "158,600", amount: 158_600),
            DemoSale(
                name: L10n.text("赵琳", "Ava"), region: L10n.text("华中", "Central"),
                sales: "121,500", amount: 121_500),
            DemoSale(
                name: L10n.text("孙悦", "Lucas"), region: L10n.text("西北", "Northwest"),
                sales: "97,300", amount: 97_300),
        ]
    }

    /// Each row's place once sorted by sales, highest first.
    static func ranks(_ sales: [DemoSale]) -> [Int] {
        let order = sales.indices.sorted { sales[$0].amount > sales[$1].amount }
        var ranks = Array(repeating: 0, count: sales.count)
        for (rank, index) in order.enumerated() { ranks[index] = rank }
        return ranks
    }
}

/// A window with a small sales table, which OpenHoot sorts and colours.
private struct DemoSheet: View {
    let time: TimeInterval
    let layout: DemoSheetLayout

    private typealias Times = DemoSheetTimes
    private static let tint = DemoTiming(duration: 0.2)
    private static let press = DemoTiming(duration: 0.15)

    var body: some View {
        let window = DemoSheetLayout.window
        let shape = RoundedRectangle(cornerRadius: 10)
        VStack(spacing: 0) {
            titleBar
            toolbar
            columnHeader
            table
            Spacer(minLength: 0)
        }
        .frame(width: window.width, height: window.height, alignment: .top)
        .background(.white)
        .clipShape(shape)
        .background { shape.fill(.white).shadow(color: .black.opacity(0.45), radius: 18, y: 14) }
        .overlay { shape.inset(by: -0.25).stroke(.black.opacity(0.4), lineWidth: 0.5) }
        .foregroundStyle(demoColor(0x1d1d1f))
        .offset(x: window.minX, y: window.minY)
    }

    private var titleBar: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { _ in
                Circle().fill(demoColor(0xd9d9de)).frame(width: 9, height: 9)
            }
            Text(layout.title).font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(demoColor(0x6b6b72))
                .frame(maxWidth: .infinity).padding(.trailing, 40)
        }
        .padding(.horizontal, 10)
        .frame(height: DemoSheetLayout.titleBar)
        .background(demoColor(0xf3f3f5))
        .overlay(alignment: .bottom) { demoColor(0xe2e2e6).frame(height: 1) }
    }

    private var toolbar: some View {
        let sortHit = DemoTrack(
            initial: 0,
            changes: [(Times.sortClick, 1, Self.press), (Times.sorted, 0, Self.press)])(time)
        let fillHit = DemoTrack(
            initial: 0,
            changes: [(Times.fillClick, 1, Self.press), (Times.fillRelease, 0, Self.press)])(time)
        return HStack(spacing: 6) {
            button(width: layout.buttons[0], hit: sortHit) { Text(layout.sort) }
            button(width: layout.buttons[1], hit: 0) { Text(layout.filter) }
            demoColor(0xe2e2e6).frame(width: 1, height: 18).padding(.horizontal, 4)
            button(width: layout.buttons[2], hit: fillHit) {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(demoColor(0xffe066))
                        .overlay(
                            RoundedRectangle(cornerRadius: 2).strokeBorder(.black.opacity(0.15))
                        )
                        .frame(width: 10, height: 10)
                    Text(layout.fill)
                }
            }
            button(width: layout.buttons[3], hit: 0) { Text(verbatim: "B").bold() }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: DemoSheetLayout.toolbar)
        .overlay(alignment: .bottom) { demoColor(0xececf0).frame(height: 1) }
    }

    private func button<Label: View>(
        width: CGFloat, hit: Double, @ViewBuilder label: () -> Label
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        return label()
            .font(.system(size: 12)).foregroundStyle(demoColor(0x3a3a40))
            .lineLimit(1).fixedSize()
            .frame(width: width, height: 24)
            .background {
                shape.fill(demoColor(0xf2f2f5))
                shape.fill(demoColor(0xdbe6ff)).opacity(hit)
            }
    }

    /// Column C while OpenHoot has it selected.
    private var columnSelected: Double {
        DemoTrack(
            initial: 0,
            changes: [(Times.columnClick, 1, Self.tint), (Times.sorted, 0, Self.tint)])(time)
    }

    private var columnHeader: some View {
        let selected = columnSelected
        let lit = time >= Times.columnClick && time < Times.sorted
        return HStack(spacing: 0) {
            ForEach(Array(["", "A", "B", "C", "D"].enumerated()), id: \.offset) { column, letter in
                let picked = column == 3
                Text(verbatim: letter)
                    .font(.system(size: 11, weight: picked && lit ? .bold : .regular))
                    .foregroundStyle(picked && lit ? demoColor(0x2f5bd8) : demoColor(0x85858c))
                    .frame(
                        width: DemoSheetLayout.columns[column], height: DemoSheetLayout.columnHeader
                    )
                    .background(demoColor(0xdbe6ff).opacity(picked ? selected : 0))
                    .overlay(alignment: .trailing) { demoColor(0xefeff2).frame(width: 1) }
            }
        }
        .background(demoColor(0xf6f6f8))
        .overlay(alignment: .bottom) { demoColor(0xe6e6ea).frame(height: 1) }
    }

    private var table: some View {
        let sales = DemoSale.all
        let ranks = DemoSale.ranks(sales)
        let column = columnSelected
        let sorted = time >= Times.sorted
        let header = [
            "1", L10n.text("姓名", "Name"), L10n.text("地区", "Region"),
            L10n.text("销售额", "Sales"), "",
        ]
        return VStack(spacing: 0) {
            DemoSheetRow(cells: header, header: true, column: column, pick: 0, yellow: 0)
            ZStack(alignment: .topLeading) {
                ForEach(sales.indices, id: \.self) { index in
                    let rank = ranks[index]
                    let sale = sales[index]
                    let slot = DemoTrack(
                        initial: Double(index),
                        changes: [
                            (
                                Times.sorted, Double(rank),
                                DemoTiming(duration: 0.55, curve: .standard)
                            )
                        ])(time)
                    DemoSheetRow(
                        cells: [
                            "\((sorted ? rank : index) + 2)", sale.name, sale.region, sale.sales,
                            "",
                        ],
                        header: false, column: column, pick: pick(rank), yellow: yellow(rank)
                    )
                    .offset(y: CGFloat(slot) * DemoSheetLayout.row)
                }
            }
            .frame(
                width: DemoSheetLayout.window.width,
                height: DemoSheetLayout.row * CGFloat(sales.count), alignment: .topLeading)
        }
    }

    /// OpenHoot clicks the first of the top three rows, then the third with the others between.
    private func pick(_ rank: Int) -> Double {
        guard rank < 3 else { return 0 }
        let on = rank == 0 ? Times.firstPick : Times.topThree
        return DemoTrack(
            initial: 0, changes: [(on, 1, Self.tint), (Times.fillClick, 0, Self.tint)])(time)
    }

    private func yellow(_ rank: Int) -> Double {
        guard rank < 3 else { return 0 }
        return DemoTrack(initial: 0, changes: [(Times.fillClick, 1, Self.tint)])(time)
    }
}

/// A row of the table: its number, then name, region and sales, and an empty column.
private struct DemoSheetRow: View {
    let cells: [String]
    let header: Bool
    /// How lit column C is, the row picked and the row filled yellow, from 0 to 1.
    let column: Double
    let pick: Double
    let yellow: Double

    var body: some View {
        HStack(spacing: 0) {
            ForEach(cells.indices, id: \.self) { index in cell(index) }
        }
        .frame(height: DemoSheetLayout.row)
        .background(.white)
        .overlay(alignment: .bottom) { demoColor(0xefeff2).frame(height: 1) }
    }

    private func cell(_ index: Int) -> some View {
        let number = index == 0
        let alignment: Alignment = number ? .center : index == 3 ? .trailing : .leading
        return Text(cells[index])
            .font(
                number
                    ? .system(size: 11)
                    : .system(size: 13.5, weight: header ? .semibold : .regular)
            )
            .monospacedDigit()
            .foregroundStyle(number ? demoColor(0x85858c) : demoColor(0x1d1d1f))
            .lineLimit(1)
            .padding(.horizontal, number ? 0 : 9)
            .frame(
                width: DemoSheetLayout.columns[index], height: DemoSheetLayout.row,
                alignment: alignment
            )
            .background {
                if number {
                    demoColor(0xf6f6f8)
                } else {
                    ZStack {
                        demoColor(0x4080ff, 0.09).opacity(index == 3 ? column : 0)
                        demoColor(0x4080ff, 0.12).opacity(pick)
                        demoColor(0xfff3a8).opacity(yellow)
                    }
                }
            }
            .overlay(alignment: .trailing) { demoColor(0xefeff2).frame(width: 1) }
    }
}

// MARK: Pointers

/// The person's own pointer, and the OpenHoot pointer that flies out of the island to work.
private struct DemoPointers: View {
    let story: DemoStory
    let time: TimeInterval

    var body: some View {
        switch story {
        case .pick:
            if let field = story.field, let selection = field.selection {
                pickCursor(field: field, selection: selection)
            }
        case .sheet:
            sheetPointers(DemoSheetLayout())
        case .input, .say:
            EmptyView()
        }
    }

    /// The person drags across the sentence, then moves the pointer out of the way.
    private func pickCursor(field: DemoFieldScript, selection: String) -> some View {
        let top = Double(story.canvas.height * 0.3)
        let start = Double(DemoField.left + DemoField.inset.leading)
        let end = start + Double(DemoText.width(selection, size: 17))
        // 55% down the selected words, which stand 20 points tall in the middle of the line.
        let y = top + Double(DemoField.inset.top + DemoField.lineHeight / 2 + 1)
        let awayX = Double(DemoField.left + DemoField.frame.width * 0.8)
        let awayY = top + Double(DemoField.frame.height * 1.35)
        let move = DemoTiming(duration: 0.7, curve: .standard)
        let x = DemoTrack(
            initial: start, changes: [(field.grow, end, move), (2, awayX, move)])(time)
        let dy = DemoTrack(initial: y, changes: [(2, awayY, move)])(time)
        let shown = DemoTrack(initial: 0, changes: [(0.3, 1, DemoTiming(duration: 0.25))])(time)
        return DemoUserArrow().offset(x: x, y: dy).opacity(shown)
    }

    @ViewBuilder private func sheetPointers(_ layout: DemoSheetLayout) -> some View {
        let times = DemoSheetTimes.self
        let exit = DemoSheetLayout.exit
        let column = layout.columnC
        let sort = layout.sortButton
        let first = layout.rowNumber(0)
        let third = layout.rowNumber(2)
        let fill = layout.fillButton
        let across = DemoTiming(duration: 0.5, curve: .standard)
        let down = DemoTiming(duration: 0.5, curve: .settle)
        let stops: [(at: TimeInterval, point: CGPoint)] = [
            (times.toColumn, column), (times.toSort, sort), (times.toFirst, first),
            (times.toThird, third), (times.toFill, fill),
        ]
        let x = DemoTrack(
            initial: Double(exit.x),
            changes: stops.map { (at: $0.at, to: Double($0.point.x), timing: across) }
        )(time)
        let y = DemoTrack(
            initial: Double(exit.y),
            changes: stops.map { (at: $0.at, to: Double($0.point.y), timing: down) }
        )(time)
        let shown = DemoTrack(
            initial: 0,
            changes: [
                (times.pointerOut, 1, .instant),
                (times.pointerGone, 0, DemoTiming(duration: 0.3)),
            ])(time)
        let clicks: [(at: TimeInterval, point: CGPoint)] = [
            (times.columnClick, column), (times.sortClick, sort), (times.firstPick, first),
            (times.fillClick, fill),
        ]
        ForEach(clicks.indices, id: \.self) { index in
            let progress = (time - clicks[index].at) / 0.6
            if progress >= 0, progress < 1 {
                DemoRipple(progress: progress).offset(
                    x: clicks[index].point.x, y: clicks[index].point.y)
            }
        }
        if shown > 0 {
            DemoOpenHootPointer(halo: demoPhase(time - times.pointerOut, period: 1.6))
                .offset(x: x, y: y)
                .opacity(shown)
        }
        // The person's pointer rests where they left it.
        DemoUserArrow().offset(x: story.canvas.width * 0.84, y: story.canvas.height * 0.74)
    }
}

/// The system arrow, its tip just inside the frame's top leading corner.
private struct DemoUserArrow: View {
    var body: some View {
        DemoArrowShape().fill(.white)
            .overlay(DemoArrowShape().stroke(.black, lineWidth: 14 / 12))
            .frame(width: 14, height: 19)
    }
}

/// The prototype's arrow on a 12 by 16 grid: `M1 1 L1 13 L4 10 L6.5 15 L8.5 14 L6 9 L10.5 9 Z`.
private struct DemoArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = rect.width / 12
        let points: [(CGFloat, CGFloat)] = [
            (1, 1), (1, 13), (4, 10), (6.5, 15), (8.5, 14), (6, 9), (10.5, 9),
        ]
        var path = Path()
        path.addLines(
            points.map { CGPoint(x: rect.minX + $0.0 * scale, y: rect.minY + $0.1 * scale) })
        path.closeSubpath()
        return path
    }
}

/// The OpenHoot pointer as it ships: a blue-to-purple arrow with a glow, labelled "OpenHoot".
private struct DemoOpenHootPointer: View {
    /// Through the glow's breath, from 0 to 1.
    let halo: Double

    private static let arrowHeight: CGFloat = 19.25

    var body: some View {
        // CSS `halo 1.6s ease-in-out`: half a breath out, half back.
        let breath = DemoCurve.easeInOut(halo < 0.5 ? halo * 2 : (1 - halo) * 2)
        let gradient = LinearGradient(
            colors: [OpenHootTint.start, OpenHootTint.end], startPoint: .topLeading,
            endPoint: .bottomTrailing)
        ZStack(alignment: .topLeading) {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [demoColor(0x9676ff, 0.55), demoColor(0x9676ff, 0)],
                        center: .center, startRadius: 0, endRadius: 13.86)
                )
                .frame(width: 28, height: 28)
                .scaleEffect(1 + 0.45 * breath)
                .opacity(1 - 0.5 * breath)
                .offset(x: -13, y: -13)
            OpenHootPointerArrow().fill(gradient)
                .overlay(
                    OpenHootPointerArrow().stroke(
                        .white, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                )
                .frame(width: Self.arrowHeight * OpenHootPointerArrow.aspect, height: Self.arrowHeight)
                .shadow(color: .black.opacity(0.45), radius: 3, y: 2)
            Text(verbatim: "OpenHoot")
                .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(
                    Capsule().fill(
                        LinearGradient(
                            colors: [OpenHootTint.start, OpenHootTint.end], startPoint: .leading,
                            endPoint: .trailing))
                )
                .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
                .fixedSize()
                .offset(x: 14, y: 17)
        }
    }
}

/// Where the OpenHoot pointer clicks: a violet ring that opens and fades (CSS `ring .6s ease-out`).
private struct DemoRipple: View {
    let progress: Double

    var body: some View {
        let eased = DemoCurve.easeOut(progress)
        Circle().strokeBorder(demoColor(0xb9a4ff), lineWidth: 2)
            .frame(width: 36, height: 36)
            .scaleEffect(0.25 + 1.05 * eased)
            .opacity(0.9 * (1 - eased))
            .offset(x: -18, y: -18)
    }
}
