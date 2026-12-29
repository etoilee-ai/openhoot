import AppKit
import OpenHootDesktop
import SwiftUI

/// One instant of the particles: a calm wave (`gather` 0), a sphere in the stage (`gather` 1), or a
/// small sphere in the round slot beside the title (`dock` 1).
package struct CaptureParticleFrame: Sendable {
    package var gather = 0.0
    package var dock = 0.0
    package var volume = 0.0
    /// Milliseconds; one chosen instant when motion is reduced.
    package var time = CaptureParticleFrame.stillTime
    /// Radians, summed frame by frame: `time` is so large that a turning speed which changes during
    /// the move must never multiply it, or every frame lands on an unrelated angle.
    package var rotation = 0.0
    package var stage = CGSize.zero
    package var slot = CaptureParticles.slot
    /// The words on the wave, which its dots step back for.
    package var caption: CGRect?

    /// The wave rises over the middle and leaves the title's corner quiet.
    package static let stillTime = 52_000.0
}

/// Smooths the capture state into a frame. Kept by the view between display frames.
@MainActor
final class CaptureParticleMotion {
    private var frame = CaptureParticleFrame()
    private var last: Date?
    private var dockVelocity = 0.0

    func advance(
        to date: Date, gathered: Bool, compact: Bool, level: Double, still: Bool, stage: CGSize, caption: CGRect?
    ) -> CaptureParticleFrame {
        let gather = gathered ? 1.0 : 0
        let dock = compact ? 1.0 : 0
        let volume = gathered ? sqrt(min(1, max(0, level))) : 0
        if still || last == nil {
            frame.gather = gather
            frame.dock = dock
            dockVelocity = 0
            frame.volume = 0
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
        }
        last = date
        frame.time = still ? CaptureParticleFrame.stillTime : date.timeIntervalSinceReferenceDate * 1000
        frame.stage = stage
        frame.caption = caption
        return frame
    }
}

/// The approved "capture to conversation" particles, filling the capture stage: a slow wave before
/// capture, a sphere that swells with the microphone while listening, and a small sphere beside the
/// title once there is a transcript. Decorative only; the state it shows is always written next to it.
package struct CaptureParticles: View {
    /// The round place beside the title of a capture with words, from the stage's top left corner.
    nonisolated package static let slot = CGRect(x: 22, y: 16, width: 56, height: 56)

    package let gathered: Bool
    package let compact: Bool
    package let meter: LevelMeter?
    package let active: Bool
    package let caption: CGRect?

    @ReduceMotion private var reduceMotion
    @State private var motion = CaptureParticleMotion()
    /// Between two forms, drawn at the full 60 frames a second; 30 are enough otherwise.
    @State private var moving = false
    /// Other windows hide all of this one, or it is on another Space.
    @State private var covered = false

    package init(gathered: Bool, compact: Bool, meter: LevelMeter?, active: Bool, caption: CGRect?) {
        self.gathered = gathered
        self.compact = compact
        self.meter = meter
        self.active = active
        self.caption = caption
    }

    /// Light behind the particles, centred 100 below the stage's top edge at every height.
    static var stageGlow: some View {
        EllipticalGradient(colors: [MainTheme.brandDeep.opacity(0.34), MainTheme.brandDeep.opacity(0)])
            .frame(width: 640, height: 320).offset(y: -60)
    }

    package var body: some View {
        GeometryReader { stage in
            // Paused while nobody can see it, and with Reduce Motion, where one still frame is drawn.
            TimelineView(
                .animation(
                    minimumInterval: moving ? 1.0 / 60 : 1.0 / 30, paused: !active || covered || reduceMotion)
            ) { context in
                let frame = motion.advance(
                    to: context.date, gathered: gathered, compact: compact,
                    level: Double(meter?.level ?? 0), still: reduceMotion, stage: stage.size, caption: caption)
                Canvas(rendersAsynchronously: true) { graphics, _ in
                    CaptureParticleRenderer.draw(frame, in: &graphics)
                }
            }
        }
        .background { WindowSight { covered = !$0 } }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: [gathered, compact]) {
            moving = true
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { moving = false }
        }
    }
}

/// Says when any of the window comes into sight, and when none of it is left to see.
struct WindowSight: NSViewRepresentable {
    let changed: (Bool) -> Void

    final class Marker: NSView {
        var changed: (Bool) -> Void = { _ in }

        override func viewWillMove(toWindow next: NSWindow?) {
            super.viewWillMove(toWindow: next)
            let name = NSWindow.didChangeOcclusionStateNotification
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            guard let next else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(look), name: name, object: next)
        }

        @objc private func look() {
            if let window { changed(window.occlusionState.contains(.visible)) }
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ marker: Marker, context: Context) { marker.changed = changed }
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
        let width = Double(frame.stage.width)
        let height = Double(frame.stage.height)
        guard width > 0, height > 0 else { return }
        let time = frame.time
        let volume = frame.volume
        let gather = frame.gather
        let k = min(1, max(0, frame.dock))
        let dockRadius = Double(frame.slot.width) / 2
        let startX = width / 2
        let startY = height * 0.47
        let centerX = startX + (Double(frame.slot.midX) - startX) * k
        // The sphere leaves along an arc that rises before it settles.
        let centerY = startY + (Double(frame.slot.midY) - startY) * k - sin(.pi * k) * 14
        // Shrinks by an even ratio, so the change of size reads as steady.
        let radius =
            pow(height * (0.3 + 0.06 * volume), 1 - k) * pow(max(1, dockRadius * (0.74 + 0.08 * volume)), k)
        let rotation = frame.rotation
        let turnX = cos(rotation)
        let turnZ = sin(rotation)
        let settle = ease(k / 0.85)
        let others = 1 - ease((k - 0.02) / 0.5)
        // Once the field has gathered, its non-members are transparent. The docked sphere
        // keeps one dot for each of its places. Both cutoffs are below the alpha threshold.
        let particles = gather < 0.999 ? fieldSeeds : (k < 0.9 ? sphereSeeds : dockSeeds)
        for seed in particles {
            let wave =
                sin(seed.waveX + time * 0.0008) * cos(seed.waveZ - time * 0.0006)
            let fieldX = startX + seed.fieldOffset * width
            let fieldY = height * seed.baseline - wave * 20 * seed.perspective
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
                ? px < 0 || px > width || py < 0 || py > height
                : e < 0.02 && (fieldX < 0 || fieldX > width || fieldY > height)
            if outside { continue }

            let stays = seed.stays
            let keep = stays ? 1 : others
            // The field thins out toward the bottom, where the stage's title is written.
            let below = (fieldY - height * 0.56) / (height * 0.44)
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
            let orb = seed.sphereMember ? (large + (small - large) * k) * e : 0
            var alpha = min(1, (field + orb) * keep)
            if alpha <= 0.02 { continue }
            if e < 0.5, let caption = frame.caption, px < caption.maxX, py > caption.minY - 3 {
                if alpha < 0.1 { continue }
                alpha *= 0.3
            }
            let size =
                ((0.98 + seed.perspective * 1.04) * (1 - e) + (0.8 + depth * 1.8 + volume * 0.8) * e)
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
