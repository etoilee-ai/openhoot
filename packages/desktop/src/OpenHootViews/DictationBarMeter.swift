import OpenHootDesktop
import OpenHootInterface
import SwiftUI

/// The eleven bars that follow a voice. It starts in the middle and runs outwards, and every bar
/// falls more slowly than it rises.
@MainActor
final class DictationBarMeter {
    enum Motion: Equatable {
        /// Follows the microphone.
        case voice
        /// Nothing heard: a row of dots.
        case still
        /// The words are on their way: a soft bump runs from end to end and back.
        case sweep
    }

    struct Bar: Equatable {
        var height = DictationBarMeter.rest
        var opacity = 0.65
    }

    nonisolated static let count = 11
    nonisolated static let rest = 2.0
    nonisolated static let highest = 20.0
    nonisolated static let width: CGFloat = 2
    nonisolated static let pitch: CGFloat = 5
    nonisolated static let size = CGSize(width: 52, height: 20)
    /// How far each bar moves, and how many steps after the middle one it answers.
    static let weights = [0.28, 0.42, 0.58, 0.76, 0.92, 1, 0.92, 0.76, 0.58, 0.42, 0.28]
    static let delays = [5, 4, 3, 2, 1, 0, 1, 2, 3, 4, 5]
    /// One loudness is taken every 25 ms: 400 samples at the wire rate.
    static let step = 0.025
    static let partSize = 400
    private static let partsHeld = 4
    private static let turnaround = 1.10

    private(set) var bars = [Bar](repeating: Bar(), count: count)
    private var motion = Motion.still
    private var clock: Date?
    private var sweepTime = 0.0
    private var sinceStep = 0.0
    private var window: [Float] = []
    private var pending: [Float] = []
    /// Loudness still to be shown, oldest first. The microphone delivers about four at once.
    private var waiting: [Double] = []
    /// What the bars show now, newest first.
    private var voices = [Double](repeating: 0, count: 6)

    @discardableResult
    func advance(to date: Date, window: [Float], motion: Motion, reduceMotion: Bool = false) -> [Bar] {
        // A new recording never starts from the end of the one before.
        if let clock, date.timeIntervalSince(clock) > 0.5 { reset() }
        let elapsed = min(0.1, max(0, clock.map { date.timeIntervalSince($0) } ?? 0))
        clock = date
        if motion != self.motion { turn(to: motion, reduceMotion: reduceMotion) }
        if motion == .voice { listen(to: window) }
        var left = elapsed
        while left > 0 {
            let time = min(left, 1.0 / 120)
            advance(by: time, reduceMotion: reduceMotion)
            left -= time
        }
        return bars
    }

    private func reset() {
        bars = [Bar](repeating: Bar(), count: Self.count)
        motion = .still
        forget()
    }

    private func forget() {
        window = []
        pending = []
        waiting = []
        voices = [Double](repeating: 0, count: 6)
        sinceStep = 0
    }

    private func turn(to next: Motion, reduceMotion: Bool) {
        motion = next
        forget()
        guard next == .sweep else { return }
        // Part of the way at once, so the press is felt in the frame it happens in.
        sweepTime = 0
        for bar in bars.indices {
            let target = Self.swept(bar, at: 0, reduceMotion: reduceMotion)
            bars[bar].height += (target.height - bars[bar].height) * 0.35
            bars[bar].opacity += (target.opacity - bars[bar].opacity) * 0.5
        }
    }

    private func advance(by time: Double, reduceMotion: Bool) {
        switch motion {
        case .voice:
            sinceStep += time
            while sinceStep >= Self.step {
                sinceStep -= Self.step
                guard !waiting.isEmpty else { continue }
                voices.insert(waiting.removeFirst(), at: 0)
                voices.removeLast()
            }
            for bar in bars.indices {
                follow(bar, height: Self.height(bar, voice: voices[Self.delays[bar]]), over: time)
            }
        case .still:
            for bar in bars.indices { follow(bar, height: Self.rest, over: time) }
        case .sweep:
            sweepTime += time
            for bar in bars.indices {
                let target = Self.swept(bar, at: sweepTime, reduceMotion: reduceMotion)
                bars[bar].height += (target.height - bars[bar].height) * (1 - exp(-time / 0.040))
                bars[bar].opacity += (target.opacity - bars[bar].opacity) * (1 - exp(-time / 0.030))
            }
        }
    }

    private func follow(_ bar: Int, height target: Double, over time: Double) {
        let height = bars[bar].height
        bars[bar].height += (target - height) * (1 - exp(-time / (target > height ? 0.012 : 0.170)))
        let grown = (bars[bar].height - Self.rest) / (Self.highest - Self.rest)
        bars[bar].opacity = 0.65 + 0.30 * min(1, grown * 3)
    }

    static func height(_ bar: Int, voice: Double) -> Double { rest + (highest - rest) * weights[bar] * voice }

    static func swept(_ bar: Int, at time: Double, reduceMotion: Bool = false) -> Bar {
        let middle = Double(count - 1) / 2
        let center = reduceMotion ? middle : middle - middle * cos(2 * .pi * time / turnaround)
        let strength = exp(-pow(Double(bar) - center, 2) / (2 * 1.4 * 1.4))
        return Bar(height: rest + 6 * strength, opacity: 0.30 + 0.70 * strength)
    }

    // MARK: Loudness

    /// The microphone hands over about 100 ms at once. Shown as they come, the bars would move ten
    /// times a second, so each delivery is cut into short parts that are shown one after another.
    private func listen(to next: [Float]) {
        let fresh = Self.fresh(in: next, after: window)
        guard !fresh.isEmpty else { return }
        window = next
        pending.append(contentsOf: fresh.suffix(Self.partSize * Self.partsHeld))
        while pending.count >= Self.partSize {
            waiting.append(Self.voice(pending.prefix(Self.partSize)))
            pending.removeFirst(Self.partSize)
        }
        if waiting.count > Self.partsHeld { waiting.removeFirst(waiting.count - Self.partsHeld) }
    }

    /// The samples that arrived since the last look. The meter keeps no count of them, so the end of
    /// the last window is looked for in the new one.
    static func fresh(in window: [Float], after last: [Float]) -> ArraySlice<Float> {
        let tail = last.suffix(32)
        guard tail.count == 32 else { return window[...] }
        var end = window.count
        while end >= tail.count {
            if window[(end - tail.count)..<end].elementsEqual(tail) { return window[end...] }
            end -= 1
        }
        return window[...]
    }

    /// From 0 in a quiet room to 1 for a close voice.
    static func voice(_ samples: some Collection<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)
        guard power > 0 else { return 0 }
        let level = min(1, max(0, (10 * log10(power) + 50) / 35))
        return pow(min(1, max(0, (level - 0.08) / 0.92)), 0.9)
    }

    // MARK: Drawing

    /// A bar on whole pixels, around the middle line.
    static func frame(_ bar: Int, height: Double, scale: CGFloat) -> CGRect {
        let pixels = (CGFloat(height) * scale).rounded()
        let top = ((size.height * scale - pixels) / 2).rounded(.down)
        return CGRect(x: CGFloat(bar) * pitch, y: top / scale, width: width, height: pixels / scale)
    }
}

/// White for dictation, blue to purple for a spoken task.
struct DictationMeterView: View {
    let bars: DictationBarMeter
    let meter: LevelMeter
    let motion: DictationBarMeter.Motion
    let assistant: Bool
    @ReduceMotion private var reduceMotion
    @Environment(\.displayScale) private var scale

    var body: some View {
        TimelineView(.animation) { context in
            let shown = bars.advance(
                to: context.date, window: motion == .voice ? meter.window : [], motion: motion,
                reduceMotion: reduceMotion)
            Canvas { graphics, _ in
                for (index, bar) in shown.enumerated() {
                    let frame = DictationBarMeter.frame(index, height: bar.height, scale: scale)
                    graphics.fill(
                        Path(roundedRect: frame, cornerRadius: DictationBarMeter.width / 2),
                        with: .color(color(index).opacity(bar.opacity)))
                }
            }
        }
        .frame(width: DictationBarMeter.size.width, height: DictationBarMeter.size.height)
        .accessibilityHidden(true)
    }

    private func color(_ bar: Int) -> Color {
        guard assistant else { return .white }
        let part = Double(bar) / Double(DictationBarMeter.count - 1)
        func mix(_ from: Double, _ to: Double) -> Double { (from + (to - from) * part) / 255 }
        return Color(red: mix(0x8f, 0xc7), green: mix(0xb0, 0x9b), blue: mix(0xee, 0xf0))
    }
}
