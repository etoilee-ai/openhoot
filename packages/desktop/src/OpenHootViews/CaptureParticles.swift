import OpenHootDesktop
import SwiftUI

/// Where the capture particles are drawn, reported by the views that own those places.
package enum CaptureParticlePlace: Hashable, Sendable { case stage, slot }

package struct CaptureParticleAnchors: PreferenceKey {
    package static var defaultValue: [CaptureParticlePlace: Anchor<CGRect>] { [:] }
    package static func reduce(
        value: inout [CaptureParticlePlace: Anchor<CGRect>],
        nextValue: () -> [CaptureParticlePlace: Anchor<CGRect>]
    ) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// One instant of the particles: a field (`gather` 0), a sphere in the stage (`gather` 1), or a
/// small sphere in the slot (`dock` 1).
package struct CaptureParticleFrame: Sendable {
    package var gather = 0.0
    package var dock = 0.0
    package var volume = 0.0
    /// Milliseconds; fixed at zero when motion is reduced.
    package var time = 0.0
    package var stage = CGRect.zero
    package var slot: CGRect?
}

/// Smooths the capture state into a frame. Kept by the view between display frames.
@MainActor
final class CaptureParticleMotion {
    private var frame = CaptureParticleFrame()
    private var last: Date?

    func advance(
        to date: Date, gathered: Bool, compact: Bool, level: Double, still: Bool, stage: CGRect,
        slot: CGRect?
    ) -> CaptureParticleFrame {
        let gather = gathered ? 1.0 : 0
        let dock = compact && slot != nil ? 1.0 : 0
        let volume = gathered ? sqrt(min(1, max(0, level))) : 0
        if still || last == nil {
            frame.gather = gather
            frame.dock = dock
            frame.volume = 0
        } else {
            // The prototype eased once per 60 Hz frame; scale by elapsed time for other refresh rates.
            let frames = min(6, max(0, date.timeIntervalSince(last ?? date) * 60))
            frame.gather += (gather - frame.gather) * (1 - pow(0.95, frames))
            frame.dock += (dock - frame.dock) * (1 - pow(0.945, frames))
            frame.volume += (volume - frame.volume) * (1 - pow(0.88, frames))
        }
        last = date
        frame.time = still ? 0 : date.timeIntervalSinceReferenceDate * 1000
        frame.stage = stage
        frame.slot = slot
        return frame
    }
}

/// The approved "capture to conversation" particles: a slow field before capture, a sphere that
/// swells with the microphone while listening, and a small sphere beside the title once there is
/// a transcript. Decorative only; the state it shows is always written next to it.
package struct CaptureParticles: View {
    package let gathered: Bool
    package let compact: Bool
    package let meter: LevelMeter?
    package let active: Bool
    package let stage: CGRect
    package let slot: CGRect?

    @ReduceMotion private var reduceMotion
    @State private var motion = CaptureParticleMotion()

    package init(
        gathered: Bool, compact: Bool, meter: LevelMeter?, active: Bool, stage: CGRect, slot: CGRect?
    ) {
        self.gathered = gathered
        self.compact = compact
        self.meter = meter
        self.active = active
        self.stage = stage
        self.slot = slot
    }

    static var stageGlow: some View {
        EllipticalGradient(
            colors: [MainTheme.brandDeep.opacity(0.3), MainTheme.brandDeep.opacity(0)])
            .frame(width: 640, height: 320).blur(radius: 24).offset(y: -8)
    }

    package var body: some View {
        // Paused while the window is hidden, and with Reduce Motion, where one still frame is drawn.
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active || reduceMotion)) { context in
            let frame = motion.advance(
                to: context.date, gathered: gathered, compact: compact,
                level: Double(meter?.level ?? 0), still: reduceMotion, stage: stage, slot: slot)
            Canvas(rendersAsynchronously: true) { graphics, _ in
                CaptureParticleRenderer.draw(frame, in: &graphics)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

package enum CaptureParticleRenderer {
    private static let columns = 84
    private static let rows = 30
    private static let sphere = 1100
    private static let golden = Double.pi * (3 - sqrt(5))

    /// The field grid and its correspondence to the sphere do not change between frames.
    private struct Seed: Sendable {
        let z, perspective, baseline, fieldOffset, waveX, waveZ: Double
        let y, ring, angle, delay, twinklePhase: Double
        let sphereMember, stays, spark: Bool

        init(index: Int) {
            let total = columns * rows
            let x = Double(index % columns) / Double(columns - 1) - 0.5
            z = Double(index / columns) / Double(rows - 1)
            perspective = 0.3 + z * z * 1.5
            baseline = 0.3 + z * z * 0.72
            fieldOffset = x * perspective * 1.35
            waveX = x * 10 + z * 5
            waveZ = z * 8 + x * 3
            let point = index * sphere / total
            sphereMember = (index + 1) * sphere / total > point
            y = 1 - Double(point) / Double(sphere - 1) * 2
            ring = sqrt(max(0, 1 - y * y))
            angle = golden * Double(point)
            delay = noise(index)
            twinklePhase = Double(point) * 1.7
            stays = sphereMember && noise(point + 77) < 0.3
            spark = stays && noise(point + 5) < 0.42
        }
    }

    private static let fieldSeeds = (0..<(columns * rows)).map(Seed.init)
    private static let sphereSeeds = fieldSeeds.filter(\.sphereMember)
    private static let dockSeeds = sphereSeeds.filter(\.stays)

    private static func noise(_ index: Int) -> Double {
        let value = sin(Double(index) * 12.9898) * 43758.5453
        return value - floor(value)
    }

    private static func ease(_ value: Double) -> Double {
        let clamped = min(1, max(0, value))
        return clamped * clamped * (3 - 2 * clamped)
    }

    package static func draw(_ frame: CaptureParticleFrame, in graphics: inout GraphicsContext) {
        let hx = Double(frame.stage.minX)
        let hy = Double(frame.stage.minY)
        let hw = Double(frame.stage.width)
        let hh = Double(frame.stage.height)
        guard hw > 0, hh > 0 else { return }
        let time = frame.time
        let volume = frame.volume
        let gather = frame.gather
        let k = frame.slot == nil ? 0 : ease(frame.dock)
        let dockRadius = Double(frame.slot?.width ?? 0) / 2
        let startX = hx + hw / 2
        let startY = hy + hh * 0.44
        var centerX = startX
        var centerY = startY
        if let slot = frame.slot {
            centerX += (Double(slot.midX) - startX) * k
            // The sphere leaves along an arc that rises before it settles.
            centerY += (Double(slot.midY) - startY) * k - sin(.pi * k) * 26
        }
        let radius =
            hh * (0.24 + 0.06 * volume) * (1 - k) + dockRadius * (0.6 + 0.14 * volume) * k
        let rotation = time * (0.00022 + k * 0.0002)
        // Once the field has gathered, its non-members are transparent. The docked sphere
        // retains only its original highlight dots. Both cutoffs are below the alpha threshold.
        let particles = gather < 0.999 ? fieldSeeds : (k < 0.99 ? sphereSeeds : dockSeeds)
        for seed in particles {
            let wave =
                sin(seed.waveX + time * 0.0008) * cos(seed.waveZ - time * 0.0006)
            let fieldX = startX + seed.fieldOffset * hw
            let fieldY = hy + hh * seed.baseline - wave * 20 * seed.perspective
            let theta = seed.angle + rotation
            let depth = (sin(theta) * seed.ring + 1) / 2
            let ripple =
                1
                + ((0.02 + 0.11 * volume) * sin(seed.y * 7 + time * 0.0016)
                    + (0.012 + 0.055 * volume) * sin(theta * 3 - time * 0.0011))
                * (1 - 0.35 * k)
            let e = ease(gather * 1.5 - seed.delay * 0.5)
            let swirl = sin(.pi * e) * 26
            let px =
                fieldX + (centerX + cos(theta) * seed.ring * radius * ripple - fieldX) * e + cos(
                    theta) * swirl
            let py =
                fieldY + (centerY + seed.y * radius * ripple - fieldY) * e + sin(theta) * swirl
                * 0.5
            let outside =
                k < 0.01
                ? px < hx || px > hx + hw || py < hy || py > hy + hh
                : e < 0.02 && (fieldX < hx || fieldX > hx + hw || fieldY > hy + hh)
            if outside { continue }

            let stays = seed.stays
            let keep = stays ? 1 : 1 - k
            // The field thins out toward the bottom, where the stage's title is written.
            let below = (fieldY - (hy + hh * 0.56)) / (hh * 0.44)
            var floorFade = 1.0
            if below > 0 {
                floorFade =
                    below < 0.74
                    ? 1 - 0.84 * below / 0.74 : max(0, 0.16 - 0.16 * (below - 0.74) / 0.26)
            }
            let field = (0.28 + 0.76 * seed.z) * (0.68 + 0.32 * wave) * floorFade * (1 - e)
            let orb = seed.sphereMember ? (0.18 + depth * 0.78) * (0.65 + 0.45 * volume) * e : 0
            let twinkle = 1 - 0.35 * k * (0.5 + 0.5 * sin(time * 0.004 + seed.twinklePhase))
            let alpha = min(1, (field + orb) * keep * twinkle)
            if alpha <= 0.02 { continue }
            let size =
                ((0.98 + seed.perspective * 1.04) * (1 - e) + (0.8 + depth * 1.8 + volume * 0.8) * e)
                * (1 - 0.2 * k)

            var color = MainTheme.brandBright
            if e < 0.5 {
                color =
                    wave > 0.72
                    ? MainTheme.brandBright
                    : (wave > 0.45 ? MainTheme.brandDeep : MainTheme.particle)
            } else if k > 0.6 && seed.spark {
                color = MainTheme.particleSpark
            }
            // Every particle is a round dot, as the design system requires.
            let rect = CGRect(x: px - size / 2, y: py - size / 2, width: size, height: size)
            graphics.fill(Path(ellipseIn: rect), with: .color(color.opacity(alpha)))
        }
    }
}
