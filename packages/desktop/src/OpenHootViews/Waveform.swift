import OpenHootDesktop
import OpenHootInterface
import SpectrumCore
import SpectrumUI
import SwiftUI

/// Bar heights for the waveform: the voice's spectrum, one bar per band from a low voice's pitch to
/// the hiss of an "s", each rising and settling on the capsule spring of apple-like-waves.
@MainActor
package final class WaveformEngine {
    package static let bars = 6

    static let speech = TuningProfile(
        version: "openhoot-speech-1",
        baseEdges: [90, 190, 400, 850, 1800, 3800, 8000],
        gains: [1.173, 0.700, 0.528, 0.478, 0.686, 1.812],
        exponents: Array(repeating: 0.5, count: bars),
        punch: Array(repeating: 3, count: bars),
        multiBandLowEdge: 90,
        windowCalibration: Array(repeating: 1, count: bars),
        subBandTrim: 1)

    private static let attack = 0.045
    private static let release = 0.22
    /// How long the bars take to turn to the listening gradient, and back.
    private static let wakeTransition = 0.28

    package private(set) var envelope = 0.0
    package private(set) var heights = [Double](repeating: 0, count: bars)
    private lazy var analyzer = SpectrumAnalyzer(
        bandCount: Self.bars, sampleRate: Wire.sampleRate, tuningProfile: Self.speech)
    private let spring = CapsuleSpringFollower(
        count: bars,
        solver: .fromDuration(speech.spring.duration, dampingFraction: speech.spring.damping))
    private var clock: Date?
    private var wakeTarget = false
    private var wakeFrom = 0.0
    private var wakeChanged: Date?

    package init() {}

    package func advance(
        to date: Date, level: Double, window: [Float], voiceReach: Double, silentSwell: Double
    ) {
        let elapsed = min(0.1, max(0, clock.map { date.timeIntervalSince($0) } ?? 0))
        clock = date
        guard elapsed > 0 else { return }
        envelope += (level - envelope) * (1 - exp(-elapsed / (level > envelope ? Self.attack : Self.release)))
        analyzer.pushSamples(window)
        let spectrum = analyzer.step(dt: elapsed)
        let quiet = silentSwell * (1 - voiced)
        let time = date.timeIntervalSinceReferenceDate
        let targets = (0..<Self.bars).map {
            max(Double(spectrum[$0]) * voiceReach * voiced, quiet * Self.idle(bar: $0, at: time))
        }
        heights = spring.step(targets: targets, dt: elapsed)
    }

    /// From 0 in silence to 1 once a voice is clearly there.
    package var voiced: Double { min(1, max(0, (envelope - 0.03) / 0.15)) }

    /// The small swell the bars keep while nothing is heard, from 0 to 1: a slow wave that runs
    /// out from the middle, highest in the middle, so a silent capsule still looks alive rather
    /// than a row of dots (owner 2026-12-04).
    package static func idle(bar: Int, at time: TimeInterval) -> Double {
        let distance = abs(Double(bar) - Double(bars - 1) / 2)
        let wave = (sin(2 * .pi * time / 1.6 - distance * 0.9) + 1) / 2
        return wave * (1 - distance * 0.24)
    }

    /// From 0 (plain bars) to 1 (the listening gradient). A change of mind halfway eases back from where
    /// the bars are, so a wake that ends at once does not flash.
    package func wake(_ listening: Bool, at date: Date) -> Double {
        if listening != wakeTarget {
            wakeFrom = wakeProgress(at: date)
            wakeTarget = listening
            wakeChanged = date
        }
        return wakeProgress(at: date)
    }

    private func wakeProgress(at date: Date) -> Double {
        let target = wakeTarget ? 1.0 : 0
        guard let wakeChanged else { return target }
        let elapsed = min(1, max(0, date.timeIntervalSince(wakeChanged) / Self.wakeTransition))
        return wakeFrom + (target - wakeFrom) * (1 - pow(1 - elapsed, 3))
    }
}

package struct Waveform: View {
    package let meter: LevelMeter
    package let active: Bool
    package let weak: Bool
    /// After "hey catch", while the request is being heard: the bars take a slowly flowing blue-to-purple
    /// gradient. Still the waveform, so it keeps answering the sound of the speaker.
    package var listening = false

    @ReduceMotion private var reduceMotion
    @State private var engine = WaveformEngine()

    /// A slow network is told by colour and size alone: yellow, and a third of the swing.
    private static let weakSwing = 0.35
    /// How far the bars still swell in silence: a quarter of a voice's swing.
    private static let idleSwell = 0.25

    private func heights(at date: Date) -> [Double] {
        if active {
            engine.advance(
                to: date, level: Double(meter.level), window: meter.window,
                voiceReach: weak ? Self.weakSwing : 1,
                // The silent swell gives way as a voice comes in; Reduce Motion keeps the bars still.
                silentSwell: reduceMotion ? 0 : Self.idleSwell)
        }
        return engine.heights
    }

    private struct Shade {
        var red: Double
        var green: Double
        var blue: Double
        var opacity: Double

        func mixed(with other: Shade, _ amount: Double) -> Shade {
            func mix(_ from: Double, _ to: Double) -> Double { from + (to - from) * amount }
            return Shade(
                red: mix(red, other.red), green: mix(green, other.green),
                blue: mix(blue, other.blue), opacity: mix(opacity, other.opacity))
        }

        var color: Color { Color(red: red, green: green, blue: blue).opacity(opacity) }
    }

    /// Apple's dark-mode system blue and purple, the two ends of the listening gradient.
    private static let listeningStart = Shade(
        red: 0x0A / 255, green: 0x84 / 255, blue: 1, opacity: 1)
    private static let listeningEnd = Shade(
        red: 0xBF / 255, green: 0x5A / 255, blue: 0xF2 / 255, opacity: 1)

    private func barColors(at date: Date) -> [Color] {
        let time = date.timeIntervalSinceReferenceDate
        // Silence stays bright and breathes a little: dim grey dots looked broken (owner 2026-12-04).
        let breath = reduceMotion ? 0.86 : 0.84 + 0.06 * sin(2 * .pi * time / 2.6)
        let strength = breath + (0.95 - breath) * engine.voiced
        // Yellow stays at full strength: it is the whole message of the weak state and must not dim into olive.
        let plain =
            weak
            ? Shade(red: 1, green: 0xD6 / 255, blue: 0x0A / 255, opacity: 0.92)
            : Shade(red: 1, green: 1, blue: 1, opacity: strength)
        let wake = reduceMotion ? (listening ? 1 : 0) : engine.wake(listening, at: date)
        guard wake > 0 else { return Array(repeating: plain.color, count: WaveformEngine.bars) }
        return (0..<WaveformEngine.bars).map { bar in
            // The gradient drifts across the bars; with Reduce Motion it holds still, blue to purple.
            let position =
                reduceMotion
                ? Double(bar) / Double(WaveformEngine.bars - 1)
                : (sin(time * 1.4 + Double(bar) * 0.5) + 1) / 2
            var tint = Self.listeningStart.mixed(with: Self.listeningEnd, position)
            // Never as faint as the white dots: the colour has to read even in silence.
            tint.opacity = max(strength, 0.75)
            return plain.mixed(with: tint, wake).color
        }
    }

    package var body: some View {
        // Paused when hidden: the bars keep their last heights while the wing fades out.
        TimelineView(.animation(paused: !active)) { context in
            WaveformBars(heights: heights(at: context.date), colors: barColors(at: context.date))
        }
        .accessibilityElement()
        .accessibilityLabel(
            listening
                ? L10n.text("正在聆听请求", "Listening for a request")
                : weak
                    ? L10n.text("正在采集，网络较慢", "Capturing, slow network")
                    : L10n.text("正在采集", "Capturing")
        )
    }
}

/// The same six bars in the recording capsule and the settings previews.
struct WaveformBars: View {
    let heights: [Double]
    let colors: [Color]

    private static let capsuleWidth: CGFloat = 4
    private static let capsuleSpacing: CGFloat = 3

    var body: some View {
        Canvas { graphics, canvas in
            let metrics = CapsuleMetrics.centered(
                bounds: CGRect(origin: .zero, size: canvas), count: WaveformEngine.bars,
                capsuleWidth: Self.capsuleWidth, capsuleSpacing: Self.capsuleSpacing,
                widthExpansion: CGFloat(WaveformEngine.speech.spring.widthExpansion))
            for (bar, (height, color)) in zip(heights, colors).enumerated() {
                let rect = metrics.frame(for: bar, normalizedHeight: CGFloat(height))
                graphics.fill(Path(roundedRect: rect, cornerRadius: rect.width / 2), with: .color(color))
            }
        }
        .frame(
            width: CGFloat(WaveformEngine.bars) * (Self.capsuleWidth + Self.capsuleSpacing),
            height: 22
        )
    }
}
