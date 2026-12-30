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
    /// How strongly the light that crosses a title at work also crosses the field.
    package var light = 0.0
    /// 0 hides every particle.
    package var shown = 1.0
    /// Milliseconds; fixed at zero when motion is reduced.
    package var time = 0.0
    /// Radians, summed frame by frame: `time` is so large that a turning speed which changes during
    /// the move must never multiply it, or every frame lands on an unrelated angle.
    package var rotation = 0.0
    package var stage = CGRect.zero
    package var slot: CGRect?
}

/// Smooths the capture state into a frame. Kept by the view between display frames.
@MainActor
final class CaptureParticleMotion {
    private var frame = CaptureParticleFrame()
    private var last: Date?
    private var dockVelocity = 0.0

    func advance(
        to date: Date, gathered: Bool, compact: Bool, thinking: Bool, level: Double, still: Bool,
        stage: CGRect, slot: CGRect?
    ) -> CaptureParticleFrame {
        let gather = gathered ? 1.0 : 0
        let dock = compact && slot != nil ? 1.0 : 0
        // The title row leaves before the sphere has grown back; keep the place it grows from.
        let slot = slot ?? (frame.dock > 0.001 ? frame.slot : nil)
        let light = thinking && !compact ? 1.0 : 0
        let shown = thinking && compact ? 0.0 : 1
        let volume = gathered ? sqrt(min(1, max(0, level))) : 0
        if still || last == nil {
            frame.gather = gather
            frame.dock = dock
            dockVelocity = 0
            frame.volume = 0
            frame.light = light
            frame.shown = shown
            frame.rotation = 0
        } else {
            // The prototype eased once per 60 Hz frame; scale by elapsed time for other refresh rates.
            let frames = min(6, max(0, date.timeIntervalSince(last ?? date) * 60))
            frame.gather += (gather - frame.gather) * (1 - pow(0.95, frames))
            // A critically damped spring starts and stops at rest and can turn back midway.
            let seconds = frames / 60
            let speed = 6.5
            let offset = frame.dock - dock
            let drive = (dockVelocity + speed * offset) * seconds
            let decay = exp(-speed * seconds)
            frame.dock = dock + (offset + drive) * decay
            dockVelocity = (dockVelocity - speed * drive) * decay
            frame.rotation += seconds * (0.22 + 0.2 * frame.dock)
            frame.volume += (volume - frame.volume) * (1 - pow(0.88, frames))
            frame.light += (light - frame.light) * (1 - pow(0.95, frames))
            frame.shown += (shown - frame.shown) * (1 - pow(0.88, frames))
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
/// a transcript. After the recording the sphere is gone: it spreads back into the field, where a
/// light keeps time with the title's, or fades out beside a transcript. Decorative only; the state
/// it shows is always written next to it.
package struct CaptureParticles: View {
    package let gathered: Bool
    package let compact: Bool
    package let thinking: Bool
    package let meter: LevelMeter?
    package let active: Bool
    package let stage: CGRect
    package let slot: CGRect?

    @ReduceMotion private var reduceMotion
    @State private var motion = CaptureParticleMotion()
    /// Between two forms, drawn at the full 60 frames a second; 30 are enough otherwise.
    @State private var moving = false

    package init(
        gathered: Bool, compact: Bool, thinking: Bool, meter: LevelMeter?, active: Bool, stage: CGRect,
        slot: CGRect?
    ) {
        self.gathered = gathered
        self.compact = compact
        self.thinking = thinking
        self.meter = meter
        self.active = active
        self.stage = stage
        self.slot = slot
    }

    /// The glow fades out before the stage's edges.
    static func stageGlow(height: CGFloat) -> some View {
        EllipticalGradient(
            colors: [MainTheme.brandDeep.opacity(0.26), MainTheme.brandDeep.opacity(0)])
            .frame(width: height * 2.8, height: height)
    }

    package var body: some View {
        // Paused while the window is hidden, and with Reduce Motion, where one still frame is drawn.
        TimelineView(.animation(minimumInterval: moving ? 1.0 / 60 : 1.0 / 30, paused: !active || reduceMotion)) {
            context in
            let frame = motion.advance(
                to: context.date, gathered: gathered, compact: compact, thinking: thinking,
                level: Double(meter?.level ?? 0), still: reduceMotion, stage: stage, slot: slot)
            Canvas(rendersAsynchronously: true) { graphics, _ in
                CaptureParticleRenderer.draw(frame, in: &graphics)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: [gathered, compact, thinking]) {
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
    /// Dots of the small sphere: enough to read as a sphere, few enough to stay apart.
    private static let docked = 170
    private static let golden = Double.pi * (3 - sqrt(5))

    /// The field grid and its correspondence to the sphere do not change between frames.
    private struct Seed: Sendable {
        let z, perspective, baseline, fieldOffset, waveX, waveZ: Double
        let y, ring, angle, delay: Double
        let sphereMember: Bool
        /// Its direction on the large sphere, and that of the small sphere's dot it moves to.
        let place: SIMD3<Double>
        var dockPlace: SIMD3<Double>
        /// One dot of the large sphere becomes each dot of the small one; the rest fade.
        var stays = false

        init(index: Int) {
            let total = columns * rows
            let x = Double(index % columns) / Double(columns - 1) - 0.5
            z = Double(index / columns) / Double(rows - 1)
            perspective = 0.3 + z * z * 1.5
            baseline = 0.20 + z * z * 0.76
            fieldOffset = x * perspective * 1.35
            waveX = x * 10 + z * 5
            waveZ = z * 8 + x * 3
            let point = index * sphere / total
            sphereMember = (index + 1) * sphere / total > point
            y = 1 - Double(point) / Double(sphere - 1) * 2
            ring = sqrt(max(0, 1 - y * y))
            angle = golden * Double(point)
            delay = noise(index)
            place = direction(point, of: sphere)
            dockPlace = place
        }
    }

    /// Docking can overlap gathering in either direction. Assign each dock position to the
    /// nearest available sphere member in the field so all three passes use the same dots.
    private static let fieldSeeds: [Seed] = {
        var seeds = (0..<(columns * rows)).map(Seed.init)
        var available = seeds.indices.filter { seeds[$0].sphereMember }
        for point in 0..<docked {
            let place = direction(point, of: docked)
            guard
                let index = available.indices.max(by: {
                    dot(seeds[available[$0]].place, place) < dot(seeds[available[$1]].place, place)
                })
            else { break }
            let nearest = available.remove(at: index)
            seeds[nearest].stays = true
            seeds[nearest].dockPlace = place
        }
        return seeds
    }()
    private static let sphereSeeds = fieldSeeds.filter(\.sphereMember)
    private static let dockSeeds = sphereSeeds.filter(\.stays)

    /// The unit vector of one dot of an even spiral of `count` dots.
    private static func direction(_ point: Int, of count: Int) -> SIMD3<Double> {
        let y = 1 - (Double(point) + 0.5) / Double(count) * 2
        let ring = sqrt(max(0, 1 - y * y))
        let angle = golden * Double(point)
        return SIMD3(cos(angle) * ring, y, sin(angle) * ring)
    }

    private static func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { (a * b).sum() }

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
        let k = frame.slot == nil ? 0 : min(1, max(0, frame.dock))
        let dockRadius = Double(frame.slot?.width ?? 0) / 2
        let startX = hx + hw / 2
        let startY = hy + hh * 0.44
        var centerX = startX
        var centerY = startY
        if let slot = frame.slot {
            centerX += (Double(slot.midX) - startX) * k
            // The sphere leaves along an arc that rises before it settles.
            centerY += (Double(slot.midY) - startY) * k - sin(.pi * k) * 14
        }
        // Shrinks by an even ratio, so the change of size reads as steady.
        let radius =
            pow(hh * (0.24 + 0.06 * volume), 1 - k) * pow(max(1, dockRadius * (0.74 + 0.08 * volume)), k)
        let rotation = frame.rotation
        let turnX = cos(rotation)
        let turnZ = sin(rotation)
        let settle = ease(k / 0.85)
        let light = WorkingText.center(at: WorkingText.phase(at: time / 1000))
        let others = 1 - ease((k - 0.02) / 0.5)
        // Once the field has gathered, its non-members are transparent. The docked sphere
        // keeps one dot for each of its places. Both cutoffs are below the alpha threshold.
        let particles = gather < 0.999 ? fieldSeeds : (k < 0.9 ? sphereSeeds : dockSeeds)
        for seed in particles {
            let wave =
                sin(seed.waveX + time * 0.0008) * cos(seed.waveZ - time * 0.0006)
            let fieldX = startX + seed.fieldOffset * hw
            let fieldY = hy + hh * seed.baseline - wave * 20 * seed.perspective
            let theta = seed.angle + rotation
            var place = seed.place + (seed.dockPlace - seed.place) * settle
            place /= max(0.001, sqrt(dot(place, place)))
            let across = place.x * turnX - place.z * turnZ
            let depth = (place.z * turnX + place.x * turnZ + 1) / 2
            let ripple =
                1
                + ((0.02 + 0.11 * volume) * sin(seed.y * 7 + time * 0.0016)
                    + (0.012 + 0.055 * volume) * sin(theta * 3 - time * 0.0011))
                * (1 - 0.8 * k)
            let e = ease(gather * 1.5 - seed.delay * 0.5)
            let swirl = sin(.pi * e) * 26
            let px =
                fieldX + (centerX + across * radius * ripple - fieldX) * e + cos(
                    theta) * swirl
            let py =
                fieldY + (centerY + place.y * radius * ripple - fieldY) * e + sin(theta) * swirl
                * 0.5
            let outside =
                k < 0.01
                ? px < hx || px > hx + hw || py < hy || py > hy + hh
                : e < 0.02 && (fieldX < hx || fieldX > hx + hw || fieldY > hy + hh)
            if outside { continue }

            let stays = seed.stays
            let keep = stays ? 1 : others
            // The field thins out toward the bottom, where the stage's title is written.
            let below = (fieldY - (hy + hh * 0.56)) / (hh * 0.44)
            var floorFade = 1.0
            if below > 0 {
                floorFade =
                    below < 0.74
                    ? 1 - 0.84 * below / 0.74 : max(0, 0.16 - 0.16 * (below - 0.74) / 0.26)
            }
            let field = (0.28 + 0.76 * seed.z) * (0.68 + 0.32 * wave) * floorFade * (1 - e)
            // Seen this small, the far side would show between the near dots and blur the pattern.
            let large = (0.18 + depth * 0.78) * (0.65 + 0.45 * volume)
            let small = ease((depth - 0.3) / 0.55) * (0.88 + 0.12 * volume)
            let distance = ((px - hx) / hw - light) / 0.16
            let lit = frame.light * (1 - e) * exp(-distance * distance)
            let lifted = field * (1 - 0.25 * frame.light + 2 * lit)
            let orb = seed.sphereMember ? (large + (small - large) * k) * e : 0
            let alpha = min(1, (lifted + orb) * keep) * frame.shown
            if alpha <= 0.02 { continue }
            let size =
                ((0.98 + seed.perspective * 1.04) * (1 + 0.7 * lit) * (1 - e) + (0.8 + depth * 1.8 + volume * 0.8) * e)
                * (1 - 0.18 * k) * (0.4 + 0.6 * keep)

            var color = MainTheme.brandBright
            if e < 0.5 {
                color =
                    wave > 0.72
                    ? MainTheme.brandBright
                    : (wave > 0.45 ? MainTheme.brandDeep : MainTheme.particle)
            }
            // Every particle is a round dot, as the design system requires.
            let rect = CGRect(x: px - size / 2, y: py - size / 2, width: size, height: size)
            graphics.fill(Path(ellipseIn: rect), with: .color(color.opacity(alpha)))
        }
    }
}
