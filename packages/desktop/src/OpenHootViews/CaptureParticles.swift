import OpenHootDesktop
import SwiftUI

/// Where the capture particles are drawn, reported by the view that owns that place.
package struct CaptureParticleStage: PreferenceKey {
    package static var defaultValue: Anchor<CGRect>? { nil }
    package static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// The voice as a row of thin bars: a new one comes in at the right every 60 ms and moves left.
package enum CaptureWave {
    package static let barWidth = 2.5
    package static let pitch = 5.5
    /// What the loudest bar adds to the dot a silent one is.
    package static let growth = 65.5
    package static let height: CGFloat = 68
    static let beat = Double(LevelMeter.beatSize) / 16_000

    /// How many bars end exactly on both edges of a place.
    package static func bars(in width: Double) -> Int { max(2, Int((width - barWidth) / pitch) + 1) }

    /// A bar's share of its growth. A quiet room stays a row of dots, and the curve undoes most
    /// of the level's decibel scale, on which every syllable would look equally loud.
    package static func share(of level: Double) -> Double {
        func strength(_ level: Double) -> Double { pow(10, (level - 0.825) * 1.55) }
        let quiet = strength(0.12)
        return min(1, max(0, (strength(level) - quiet) / (1 - quiet)))
    }
}

/// One instant of the particles: a field (`gather` 0), or a sphere (`gather` 1) that unfolds into the
/// voice's row of bars (`unfold` 1).
package struct CaptureParticleFrame: Sendable {
    package var gather = 0.0
    package var unfold = 0.0
    /// The loudness the sphere swells with, 0...1.
    package var volume = 0.0
    /// Radians, summed frame by frame. It rests while the sphere unfolds, so each dot keeps its bar.
    package var rotation = 0.0
    /// Each bar's share of its growth, oldest first. The last one is still coming in.
    package var levels: [Double] = []
    /// How far the bars have moved toward the next one's place, 0...1.
    package var slide = 0.0
    /// How strongly the light that crosses a title at work also crosses the particles.
    package var light = 0.0
    /// Milliseconds; fixed at zero when motion is reduced.
    package var time = 0.0
    package var stage = CGRect.zero
    package var wave = CGRect.zero
}

/// Smooths the capture state into a frame. Kept by the view between display frames.
@MainActor
final class CaptureParticleMotion {
    private var frame = CaptureParticleFrame()
    private var last: Date?
    /// More bars than any window shows.
    private static let kept = 720
    private var waiting: [Double] = []
    private var heard: Int?
    private var missed = 0

    /// The next form starts only once the last one is complete.
    nonisolated static let settled = 0.985

    /// `row` asks for the bars instead of the sphere. `beats` is the microphone's, or nothing once
    /// the recording is over.
    func advance(
        to date: Date, gathered: Bool, row: Bool, thinking: Bool, beats: (count: Int, levels: [Float])?, still: Bool,
        stage: CGRect, wave: CGRect
    ) -> CaptureParticleFrame {
        let gather = gathered ? 1.0 : 0
        let light = thinking ? 1.0 : 0
        if still || last == nil {
            frame.gather = gather
            frame.unfold = row ? 1 : 0
            frame.volume = 0
            frame.rotation = 0
            frame.light = light
            frame.levels = []
            frame.slide = 0
        } else {
            // Eased once per 60 Hz frame; scale by elapsed time for other refresh rates.
            let frames = min(6, max(0, date.timeIntervalSince(last ?? date) * 60))
            let ease = 1 - pow(0.95, frames)
            if frame.gather < 0.01 {
                frame.levels = []
                frame.unfold = row ? 1 : 0
            }
            if frame.gather >= Self.settled {
                let unfold = gathered ? (row ? 1.0 : 0) : frame.unfold.rounded()
                frame.unfold += (unfold - frame.unfold) * ease
                if abs(unfold - frame.unfold) < 0.003 { frame.unfold = unfold }
            }
            if gathered || frame.unfold == frame.unfold.rounded() { frame.gather += (gather - frame.gather) * ease }
            if frame.unfold == 0 { frame.rotation += frames / 60 * 0.22 }
            let volume = gathered && !thinking ? frame.levels.suffix(4).max() ?? 0 : 0
            frame.volume += (volume - frame.volume) * (1 - pow(0.88, frames))
            frame.light += (light - frame.light) * ease
            if gathered, !thinking, let beats {
                listen(to: beats)
                frame.slide += frames / 60 / CaptureWave.beat
                while frame.slide >= 1 {
                    frame.slide -= 1
                    frame.levels.append(nextLevel())
                }
                if frame.levels.count > Self.kept { frame.levels.removeFirst(frame.levels.count - Self.kept) }
            } else {
                // The recording is over: the bars settle into dots where they are.
                let rest = pow(0.88, frames)
                frame.levels = frame.levels.map { $0 * rest }
                frame.slide *= rest
                waiting = []
                heard = nil
            }
        }
        last = date
        frame.time = still ? 0 : date.timeIntervalSinceReferenceDate * 1000
        frame.stage = stage
        frame.wave = wave
        return frame
    }

    /// The microphone hands over several beats at once; they wait here to be shown one by one.
    private func listen(to beats: (count: Int, levels: [Float])) {
        let new = min(beats.levels.count, max(0, beats.count - (heard ?? beats.count)))
        heard = beats.count
        waiting += beats.levels.suffix(new).map { CaptureWave.share(of: Double($0)) }
        if waiting.count > 5 { waiting.removeFirst(waiting.count - 3) }
    }

    private func nextLevel() -> Double {
        if !waiting.isEmpty {
            missed = 0
            return waiting.removeFirst()
        }
        // A beat that is late takes the place of the one before it, so speech has no holes.
        missed += 1
        return missed > 2 ? 0 : (frame.levels.last ?? 0) * 0.8
    }
}

/// The "capture to conversation" particles: a slow field before capture, a sphere that swells with
/// the voice while listening, and the voice's bars once there are words to stand above. After the recording a light keeps time with the title's: it
/// crosses the field, or the row of dots the bars leave above the words. Decorative only; the
/// state it shows is always written next to it.
package struct CaptureParticles: View {
    package let gathered: Bool
    package let row: Bool
    package let thinking: Bool
    package let meter: LevelMeter?
    package let active: Bool
    package let stage: CGRect
    package let wave: CGRect

    @ReduceMotion private var reduceMotion
    @State private var motion = CaptureParticleMotion()
    /// Between two forms, drawn at the full 60 frames a second.
    @State private var moving = false

    package init(
        gathered: Bool, row: Bool, thinking: Bool, meter: LevelMeter?, active: Bool, stage: CGRect, wave: CGRect
    ) {
        self.gathered = gathered
        self.row = row
        self.thinking = thinking
        self.meter = meter
        self.active = active
        self.stage = stage
        self.wave = wave
    }

    /// The glow fades out before the stage's edges.
    static func stageGlow(height: CGFloat) -> some View {
        EllipticalGradient(
            colors: [MainTheme.brandDeep.opacity(0.26), MainTheme.brandDeep.opacity(0)])
            .frame(width: height * 2.8, height: height)
    }

    package var body: some View {
        // The bars move all the time, so they need 60 frames too; 30 are enough for the field.
        // Paused while the window is hidden, and with Reduce Motion, where one still frame is drawn.
        let interval = moving || gathered && !thinking ? 1.0 / 60 : 1.0 / 30
        TimelineView(.animation(minimumInterval: interval, paused: !active || reduceMotion)) { context in
            let frame = motion.advance(
                to: context.date, gathered: gathered, row: row, thinking: thinking, beats: meter?.latestBeats,
                still: reduceMotion, stage: stage, wave: wave)
            Canvas(rendersAsynchronously: true) { graphics, _ in
                CaptureParticleRenderer.draw(frame, in: &graphics)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: [gathered, row, thinking]) {
            moving = true
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { moving = false }
        }
    }
}

package enum CaptureParticleRenderer {
    private static let columns = 84
    private static let rows = 30
    private static let sphere = 1100
    private static let golden = Double.pi * (3 - sqrt(5))

    /// The field grid and its correspondence to the sphere do not change between frames.
    private struct Seed: Sendable {
        let z, perspective, baseline, fieldOffset, waveX, waveZ, turn, delay: Double
        let y, ring, angle: Double
        let sphereMember: Bool

        init(index: Int) {
            let x = Double(index % columns) / Double(columns - 1) - 0.5
            z = Double(index / columns) / Double(rows - 1)
            perspective = 0.3 + z * z * 1.5
            baseline = 0.20 + z * z * 0.76
            fieldOffset = x * perspective * 1.35
            waveX = x * 10 + z * 5
            waveZ = z * 8 + x * 3
            turn = noise(index + 7) * 2 * .pi
            delay = noise(index)
            let total = columns * rows
            let point = index * sphere / total
            sphereMember = (index + 1) * sphere / total > point
            y = 1 - Double(point) / Double(sphere - 1) * 2
            ring = sqrt(max(0, 1 - y * y))
            angle = golden * Double(point)
        }
    }

    /// From left to right, so every dot goes to a bar near it.
    private static let seeds = (0..<(columns * rows)).map(Seed.init).sorted { $0.fieldOffset < $1.fieldOffset }

    private static let sphereSeeds = seeds.filter(\.sphereMember)

    private static func noise(_ index: Int) -> Double {
        let value = sin(Double(index) * 12.9898) * 43758.5453
        return value - floor(value)
    }

    private static func ease(_ value: Double) -> Double {
        let clamped = min(1, max(0, value))
        return clamped * clamped * (3 - 2 * clamped)
    }

    private struct Dot {
        var x, y, size, alpha: Double
    }

    private static func place(_ seed: Seed, in frame: CaptureParticleFrame) -> Dot {
        let volume = frame.volume
        let theta = seed.angle + frame.rotation
        let depth = (sin(theta) * seed.ring + 1) / 2
        let ripple =
            1 + (0.015 + 0.035 * volume) * sin(seed.y * 7 + frame.time * 0.0016)
            + (0.01 + 0.02 * volume) * sin(theta * 3 - frame.time * 0.0011)
        let height = Double(frame.stage.height)
        let radius = height * (0.24 + 0.06 * volume)
        return Dot(
            x: Double(frame.stage.midX) + cos(theta) * seed.ring * radius * ripple,
            y: Double(frame.stage.minY) + height * 0.44 + seed.y * radius * ripple,
            size: 0.8 + depth * 1.8 + volume * 0.8, alpha: (0.18 + depth * 0.78) * (0.65 + 0.45 * volume))
    }

    private struct Bar {
        var x, width, height, alpha: Double
    }

    /// The bar at a place from the left; the one after the last place is still coming in.
    private static func bar(_ index: Int, of count: Int, in frame: CaptureParticleFrame) -> Bar {
        let width = Double(frame.wave.width)
        let pitch = (width - CaptureWave.barWidth) / Double(count - 1)
        let x = Double(frame.wave.minX) + CaptureWave.barWidth / 2 + (Double(index) - frame.slide) * pitch
        let level = frame.levels.count - 1 - (count - index)
        let share = frame.levels.indices.contains(level) ? frame.levels[level] : 0
        let edge = index == count ? frame.slide : (index == 0 ? 1 - frame.slide : 1)
        let across = (x - Double(frame.wave.minX)) / width
        // Older sound is fainter. At work the row is even, and the light alone tells its place.
        let listening = 0.3 + 0.7 * min(1, max(0, across) * 1.6)
        let lit = lit(at: x, in: frame)
        let alpha = min(1, listening + (0.38 - listening) * frame.light + 0.62 * lit)
        let dot = CaptureWave.barWidth * (1 + 0.5 * lit)
        return Bar(x: x, width: dot, height: dot + share * CaptureWave.growth, alpha: alpha * edge)
    }

    private static func lit(at x: Double, in frame: CaptureParticleFrame) -> Double {
        guard frame.light > 0.001 else { return 0 }
        let light = WorkingText.center(at: WorkingText.phase(at: frame.time / 1000))
        let distance = ((x - Double(frame.stage.minX)) / Double(frame.stage.width) - light) / 0.16
        return frame.light * exp(-distance * distance)
    }

    package static func draw(_ frame: CaptureParticleFrame, in graphics: inout GraphicsContext) {
        let hx = Double(frame.stage.minX)
        let hy = Double(frame.stage.minY)
        let hw = Double(frame.stage.width)
        let hh = Double(frame.stage.height)
        guard hw > 0, hh > 0 else { return }
        let time = frame.time
        let gather = frame.gather
        let row = Double(frame.wave.midY)
        let count = frame.wave.width > 0 ? CaptureWave.bars(in: Double(frame.wave.width)) : 0

        func fill(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ color: Color) {
            // Round ends, as the design system requires.
            let rect = CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
            graphics.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(color))
        }

        if gather >= CaptureParticleMotion.settled, frame.unfold < 1 || count == 0 {
            // From left to right, so the sphere opens without its dots crossing.
            var dots = sphereSeeds.map { (seed: $0, dot: place($0, in: frame)) }
            if frame.unfold > 0 {
                dots.sort {
                    cos($0.seed.angle + frame.rotation) * $0.seed.ring < cos($1.seed.angle + frame.rotation)
                        * $1.seed.ring
                }
            }
            // The voice lifts all the bars together, once they are in their places.
            let lift = ease((frame.unfold - 0.86) / 0.13)
            for (order, item) in dots.enumerated() {
                let e = count == 0 ? 0 : ease(frame.unfold * 1.4 - item.seed.delay * 0.4)
                var dot = item.dot
                var height = dot.size
                if e > 0 {
                    let place = order * (count + 1) / dots.count
                    let becomes = (order + 1) * (count + 1) / dots.count > place
                    let bar = bar(place, of: count, in: frame)
                    dot.x += (bar.x - dot.x) * e
                    dot.y += (row - dot.y) * e
                    dot.alpha += ((becomes ? bar.alpha : 0) - dot.alpha) * e
                    dot.size += (bar.width - dot.size) * e
                    height = dot.size + (becomes ? (bar.height - bar.width) * lift : 0)
                }
                if dot.alpha > 0.02 {
                    fill(dot.x, dot.y, dot.size, height, MainTheme.brandBright.opacity(min(1, dot.alpha)))
                }
            }
            return
        }
        if gather >= CaptureParticleMotion.settled {
            for index in 0...count {
                let bar = bar(index, of: count, in: frame)
                guard bar.alpha > 0.02 else { continue }
                fill(bar.x, row, bar.width, bar.height, MainTheme.brandBright.opacity(bar.alpha))
            }
            return
        }

        for (order, seed) in seeds.enumerated() {
            let wave = sin(seed.waveX + time * 0.0008) * cos(seed.waveZ - time * 0.0006)
            let fieldX = hx + hw / 2 + seed.fieldOffset * hw
            let fieldY = hy + hh * seed.baseline - wave * 20 * seed.perspective
            let toRow = frame.unfold >= 0.5 && count > 0
            let e = ease(gather * 1.5 - seed.delay * 0.5)
            let outside = fieldX < hx || fieldX > hx + hw || fieldY < hy || fieldY > hy + hh

            // The field thins out toward the bottom, where the stage's title is written.
            let below = (fieldY - (hy + hh * 0.56)) / (hh * 0.44)
            var floorFade = 1.0
            if below > 0 {
                floorFade =
                    below < 0.74
                    ? 1 - 0.84 * below / 0.74 : max(0, 0.16 - 0.16 * (below - 0.74) / 0.26)
            }
            let lit = lit(at: fieldX, in: frame)
            let field =
                outside
                ? 0
                : (0.28 + 0.76 * seed.z) * (0.68 + 0.32 * wave) * floorFade * (1 - 0.25 * frame.light + 2 * lit)
            var x = fieldX
            var y = fieldY
            var alpha = min(1, field) * (1 - e)
            var width = (0.98 + seed.perspective * 1.04) * (1 + 0.7 * lit)
            var height = width
            if e > 0, !toRow {
                let swirl = sin(.pi * e) * 26
                let dot = place(seed, in: frame)
                x += (dot.x - fieldX) * e + cos(seed.angle + frame.rotation) * swirl
                y += (dot.y - fieldY) * e + sin(seed.angle + frame.rotation) * swirl * 0.5
                if seed.sphereMember { alpha += dot.alpha * e }
                width += (dot.size - width) * e
                height = width
            } else if e > 0 {
                // One dot becomes each bar; the others fade on their way to it.
                let place = order * (count + 1) / seeds.count
                let becomes = (order + 1) * (count + 1) / seeds.count > place
                let bar = bar(place, of: count, in: frame)
                let swirl = sin(.pi * e) * 12
                x += (bar.x - fieldX) * e + cos(seed.turn) * swirl
                y += (row - fieldY) * e + sin(seed.turn) * swirl
                if becomes { alpha += bar.alpha * e }
                width += (bar.width - width) * e
                // The dots take their places before the voice lifts them.
                let grown = becomes ? (bar.height - bar.width) * ease((gather - 0.86) / 0.12) : 0
                height += (bar.width - height) * e + grown
            }
            if alpha <= 0.02 { continue }
            var color = MainTheme.brandBright
            if e < 0.5 {
                color =
                    wave > 0.72
                    ? MainTheme.brandBright
                    : (wave > 0.45 ? MainTheme.brandDeep : MainTheme.particle)
            }
            fill(x, y, width, height, color.opacity(alpha))
        }
    }
}
