import OpenHootDesktop
import SwiftUI

/// One drawn particle of the echo.
package struct ParticleFieldDot: Sendable {
    package var x = 0.0
    package var y = 0.0
    package var size = 0.0
    package var alpha = 0.0
    /// 0 plain, 1 deep brand, 2 bright brand.
    package var tint = 0
}

/// Where the echo is drawn and in which form, reported by the view that leaves room for it.
package struct ParticleEchoPlace {
    package var bounds: Anchor<CGRect>
    /// The mark itself (a centre, six dots, ten fainter ones) rather than the breathing rings.
    package var mark: Bool
}

package struct ParticleEchoAnchor: PreferenceKey {
    package static var defaultValue: ParticleEchoPlace? { nil }
    package static func reduce(value: inout ParticleEchoPlace?, nextValue: () -> ParticleEchoPlace?) {
        value = nextValue() ?? value
    }
}

/// The particles behind onboarding: the echo mark alive. At rest they are rings of
/// dots that breathe outward from one point; while listening they gather into the sphere of the
/// capture stage. A few motes drift across the rest of the page. The pointer pushes the particles
/// near it aside and drags a wake along its path, and a spring brings them back with a little
/// overshoot. The pointer the particles feel trails the real one, so a fast sweep leaves a curved
/// trail instead of a row of holes.
@MainActor
package final class ParticleFieldPhysics {
    /// Dots on each ring, from the centre outward.
    private static let rings = [1, 8, 16, 26, 38, 52, 68]
    private static let echo = rings.reduce(0, +)
    private static let motes = 46
    /// Points; particles farther than this from the pointer are not pushed.
    private static let reach = 175.0
    private static let golden = Double.pi * (3 - sqrt(5))

    private var offsets: [SIMD2<Double>]
    private var velocities: [SIMD2<Double>]
    private var target: SIMD2<Double>?
    private var pointer: SIMD2<Double>?
    private var pointerVelocity = SIMD2<Double>.zero
    private var presence = 0.0
    private var gather = 0.0
    /// The microphone's level as the sphere shows it, 0 silence to 1 loud speech, only while
    /// listening.
    private var volume = 0.0
    /// The ripple's phase: it runs faster while the voice is louder, so it is kept, not derived
    /// from the clock.
    private var wave = 0.0
    /// The light behind the sphere, as bright as the voice; nil without an echo on the page.
    package private(set) var glow: (center: CGPoint, radius: Double, strength: Double)?
    /// The meter reads about 0.1 for a quiet room and 0.4–0.8 for speech in front of the
    /// built-in microphone: below the floor is silence, and speech spreads over the whole range.
    private static let quietLevel = 0.15
    private static let loudLevel = 0.7
    /// 0 the rings, 1 the mark; it only rests at one or the other.
    private var markAmount: Double?
    /// Where the echo is now; it glides to wherever the page next leaves room for it.
    private var center: SIMD2<Double>?
    private var radius = 0.0
    private var last: Date?
    private var dots: [ParticleFieldDot]

    package init() {
        let count = Self.echo + Self.motes
        offsets = Array(repeating: .zero, count: count)
        velocities = Array(repeating: .zero, count: count)
        dots = Array(repeating: ParticleFieldDot(), count: count)
    }

    /// The pointer's place in the field's own coordinates, or nil once it has left.
    package func pointerMoved(to point: CGPoint?) {
        target = point.map { SIMD2(Double($0.x), Double($0.y)) }
    }

    private static func noise(_ index: Int) -> Double {
        let value = sin(Double(index) * 12.9898) * 43758.5453
        return value - floor(value)
    }

    private static func ease(_ value: Double) -> Double {
        let clamped = min(1, max(0, value))
        return clamped * clamped * (3 - 2 * clamped)
    }

    /// Moves the particles to `date` and returns what to draw. `echo` is the square the rings fill,
    /// or nil on a page without them; `listening` gathers them into the sphere, which swells and
    /// ripples with the microphone's `level` (0...1) as the capture stage's does; `still` draws one
    /// resting frame for Reduce Motion.
    package func advance(
        to date: Date, size: CGSize, echo: CGRect?, mark asMark: Bool = false, listening: Bool,
        level: Double = 0, still: Bool
    ) -> [ParticleFieldDot] {
        let width = Double(size.width)
        let height = Double(size.height)
        guard width > 0, height > 0 else { return [] }
        let step = still ? 0 : min(1.0 / 20, max(0, date.timeIntervalSince(last ?? date)))
        last = date
        let time = still ? 0 : date.timeIntervalSinceReferenceDate
        gather += ((listening ? 1 : 0) - gather) * (still ? 1 : 1 - exp(-step * 3.2))
        let heard =
            listening && !still
            ? min(1, max(0, (level - Self.quietLevel) / (Self.loudLevel - Self.quietLevel))) : 0
        // Each syllable lifts it at once and it falls back over a few tenths of a second, so
        // speech reads as beats rather than as a sphere that is a little larger while talking.
        let rate = heard > volume ? 30.0 : 4.5
        volume = still ? 0 : volume + (heard - volume) * (1 - exp(-step * rate))
        wave += step * (1.6 + 6 * volume)

        var felt = SIMD2<Double>.zero
        if let target, !still {
            let before = pointer ?? target
            let after = before + (target - before) * (1 - exp(-step * 14))
            if step > 0 {
                let speed = (after - before) / step
                pointerVelocity += (speed - pointerVelocity) * (1 - exp(-step * 10))
            }
            pointer = after
            felt = after
            presence += (1 - presence) * (1 - exp(-step * 8))
        } else {
            if let pointer { felt = pointer }
            presence += (0 - presence) * (1 - exp(-step * 5))
            pointerVelocity *= exp(-step * 6)
            if presence < 0.001 { pointer = nil }
        }
        let drag = exp(-step * 6.5)

        /// `give` is how much the pointer moves this particle: 1 fully, 0 not at all.
        func settle(_ index: Int, _ home: SIMD2<Double>, give: Double = 1) -> (
            SIMD2<Double>, Double
        ) {
            var offset = offsets[index]
            var velocity = velocities[index]
            if still {
                offset = .zero
                velocity = .zero
            } else {
                var force = offset * -70
                if presence > 0.001, give > 0.001 {
                    let away = home + offset - felt
                    let distance = max(0.001, (away * away).sum().squareRoot())
                    if distance < Self.reach {
                        let near = 1 - distance / Self.reach
                        let push = near * near * presence * give
                        force += away / distance * (6400 * push)
                        force += pointerVelocity * (8 * push)
                    }
                }
                velocity = (velocity + force * step) * drag
                offset += velocity * step
            }
            offsets[index] = offset
            velocities[index] = velocity
            return (home + offset, min(1, (offset * offset).sum().squareRoot() / 46))
        }

        if let echo {
            let wanted = SIMD2(Double(echo.midX), Double(echo.midY))
            let size = Double(min(echo.width, echo.height)) / 2
            let glide = still || self.center == nil ? 1 : 1 - exp(-step * 5)
            let center = (self.center ?? wanted) + (wanted - (self.center ?? wanted)) * glide
            radius += (size - radius) * glide
            self.center = center
            let radius = self.radius
            // The dots keep their weight down to a small mark, then thin with it.
            let weight = max(0.5, min(1, radius / 150))
            // As the mark, only its seventeen dots stay; the other particles would crowd it, so
            // they fade. The page says which form it wants, so a resting echo is wholly one.
            let wantedMark = asMark ? 1.0 : 0
            let amount = markAmount ?? wantedMark
            markAmount = amount + (wantedMark - amount) * (still ? 1 : 1 - exp(-step * 5))
            let mark = Self.ease(markAmount ?? wantedMark)
            let pulse = 0.5 + 0.5 * sin(time * 2.4)
            let sphere = radius * (0.56 + 0.035 * pulse * gather) * (1 + 0.3 * volume)
            glow = (CGPoint(x: center.x, y: center.y), sphere, volume * gather)
            let last = Double(Self.rings.count - 1)
            var index = 0
            for (ring, count) in Self.rings.enumerated() {
                let k = Double(ring)
                // Each ring swells a moment after the one inside it: the echo travelling out.
                let phase = time * 1.3 - k * 0.75
                let reach = radius * (k / last) * (1 + 0.03 * sin(phase))
                let turn = time * 0.05 * (ring % 2 == 0 ? 1 : -1)
                for slot in 0..<count {
                    let angle = Double(slot) / Double(count) * 2 * .pi + turn + k * 0.4
                    var rest = center + SIMD2(sin(angle), -cos(angle)) * reach
                    var restSize = (ring == 0 ? 9 : 4.6 - k * 0.42) * weight
                    var restAlpha = (1 - k / (last + 1.6)) * (0.5 + 0.5 * (0.5 + 0.5 * sin(phase)))
                    if mark > 0 {
                        // Its place in the mark, on the mark's 56-unit half grid, or none.
                        var spot: (angle: Double, reach: Double, size: Double, alpha: Double)?
                        if ring == 0 {
                            spot = (0, 0, 22, 1)
                        } else if ring == 1, slot < 6 {
                            spot = (Double(slot) * .pi / 3, 25, 16, 1)
                        } else if ring == 2, slot < 10 {
                            spot = (
                                (Double(slot) + 0.5) * .pi / 5, 45, 11.2,
                                0.5 + 0.1 * sin(time * 1.3 - Double(slot) * 0.6)
                            )
                        }
                        if let spot {
                            let unit = radius / 56
                            let place =
                                center + SIMD2(sin(spot.angle), -cos(spot.angle)) * (spot.reach * unit)
                            rest += (place - rest) * mark
                            restSize += (spot.size * unit - restSize) * mark
                            restAlpha += (spot.alpha - restAlpha) * mark
                        } else {
                            restAlpha *= (1 - mark) * (1 - mark)
                        }
                    }

                    let yy = 1 - Double(index) / Double(Self.echo - 1) * 2
                    let band = sqrt(max(0, 1 - yy * yy))
                    let theta = Self.golden * Double(index) + time * 0.35
                    let depth = (sin(theta) * band + 1) / 2
                    // Waves across the surface, and a tremble of each particle on its own.
                    let ripple =
                        1 + (0.03 + 0.12 * volume) * sin(yy * 7 + wave)
                        + (0.018 + 0.07 * volume) * sin(theta * 3 - time * 1.1)
                        + 0.045 * volume * sin(wave * 2.3 + Self.noise(index + 9) * 40)
                    let ball = center + SIMD2(cos(theta) * band, yy) * (sphere * ripple)

                    let e = Self.ease(gather * 1.5 - Self.noise(index) * 0.5)
                    let swirl = sin(.pi * e) * 22 * weight
                    let home =
                        rest + (ball - rest) * e + SIMD2(cos(theta), sin(theta) * 0.5) * swirl
                    // As the small mark it is a logo, and holds still under the pointer.
                    let (place, moved) = settle(index, home, give: 1 - mark)

                    let resting = restAlpha
                    let gathered = (0.2 + depth * 0.8) * (0.8 + 0.5 * volume)
                    var dot = ParticleFieldDot()
                    dot.x = place.x
                    dot.y = place.y
                    dot.size =
                        (restSize * (1 - e) + (1.4 + depth * 2.2 + volume * 1.6) * e)
                        * (1 + moved * 0.5)
                    dot.alpha = min(1, resting * (1 - e) + gathered * e + moved * 0.35)
                    dot.tint =
                        e > 0.5
                        ? (Self.noise(index + 5) < 0.22 + 0.45 * volume ? 2 : 0)
                        : (ring < (mark > 0.5 ? 2 : 3) ? 1 : 2)
                    dots[index] = dot
                    index += 1
                }
            }
        } else {
            for index in 0..<Self.echo { dots[index].alpha = 0 }
            center = nil
            glow = nil
            markAmount = nil
        }

        // Motes: a few slow points across the page, so the pointer always has something to move.
        for mote in 0..<Self.motes {
            let index = Self.echo + mote
            let seed = Self.noise(mote + 301)
            let drift = time * (0.012 + 0.02 * Self.noise(mote + 77))
            let across = (Self.noise(mote + 11) + drift).truncatingRemainder(dividingBy: 1)
            let home = SIMD2(
                across * (width + 40) - 20,
                Self.noise(mote + 53) * height + sin(time * 0.3 + seed * 20) * 14)
            let (place, moved) = settle(index, home)
            var dot = ParticleFieldDot()
            dot.x = place.x
            dot.y = place.y
            dot.size = (1.2 + seed * 1.6) * (1 + moved * 0.6)
            dot.alpha = min(
                1, (0.1 + 0.22 * seed) * (0.6 + 0.4 * sin(time * 0.8 + seed * 40)) + moved * 0.5)
            dot.tint = moved > 0.15 || seed > 0.8 ? 2 : 0
            dots[index] = dot
        }
        return dots
    }
}

package enum ParticleFieldRenderer {
    package static func draw(
        _ dots: [ParticleFieldDot],
        glow: (center: CGPoint, radius: Double, strength: Double)? = nil,
        in graphics: inout GraphicsContext, size: CGSize
    ) {
        if let glow, glow.strength > 0.01 {
            // The voice lights the sphere from behind.
            let reach = glow.radius * 1.9
            graphics.fill(
                Path(
                    ellipseIn: CGRect(
                        x: glow.center.x - reach, y: glow.center.y - reach, width: 2 * reach,
                        height: 2 * reach)),
                with: .radialGradient(
                    Gradient(colors: [
                        MainTheme.particleSpark.opacity(0.16 * glow.strength),
                        MainTheme.brandDeep.opacity(0.06 * glow.strength),
                        MainTheme.brandDeep.opacity(0),
                    ]), center: glow.center, startRadius: 0, endRadius: reach))
        }
        let tints = [MainTheme.particle, MainTheme.brandDeep, MainTheme.brandBright]
        for dot in dots {
            guard dot.alpha > 0.02, dot.x > -6, dot.y > -6, dot.x < Double(size.width) + 6,
                dot.y < Double(size.height) + 6
            else { continue }
            let rect = CGRect(
                x: dot.x - dot.size / 2, y: dot.y - dot.size / 2, width: dot.size,
                height: dot.size)
            graphics.fill(
                Path(ellipseIn: rect), with: .color(tints[dot.tint].opacity(dot.alpha)))
        }
    }
}

private struct ParticleBackdrop: ViewModifier {
    let listening: Bool
    /// The microphone while practice listens; nil leaves the sphere at its own breathing.
    let meter: LevelMeter?
    @ReduceMotion private var reduceMotion
    @State private var physics = ParticleFieldPhysics()

    func body(content: Content) -> some View {
        content
            .backgroundPreferenceValue(ParticleEchoAnchor.self) { anchor in
                GeometryReader { proxy in
                    let echo = anchor.map { proxy[$0.bounds] }
                    let mark = anchor?.mark ?? false
                    ZStack {
                        MainTheme.stage
                        if let echo {
                            EllipticalGradient(
                                colors: [
                                    // The small mark needs only a hint of light behind it.
                                    MainTheme.brandDeep.opacity(echo.width < 120 ? 0.06 : 0.13),
                                    MainTheme.brandDeep.opacity(0),
                                ])
                                .frame(width: echo.width * 2.6, height: echo.height * 2.1)
                                .blur(radius: 30).position(x: echo.midX, y: echo.midY)
                                .animation(
                                    reduceMotion ? nil : .easeInOut(duration: 0.6), value: echo)
                        }
                        TimelineView(.animation(paused: reduceMotion)) { context in
                            let dots = physics.advance(
                                to: context.date, size: proxy.size, echo: echo, mark: mark,
                                listening: listening, level: Double(meter?.level ?? 0),
                                still: reduceMotion)
                            let glow = physics.glow
                            Canvas { graphics, size in
                                ParticleFieldRenderer.draw(
                                    dots, glow: glow, in: &graphics, size: size)
                            }
                        }
                    }
                }
                .accessibilityHidden(true)
            }
            // On the page itself, so the particles feel the pointer under the words and buttons too.
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point): physics.pointerMoved(to: point)
                case .ended: physics.pointerMoved(to: nil)
                }
            }
    }
}

extension View {
    /// Fills the view's background with the echo particles, which the pointer pushes aside. While
    /// `listening`, they gather into the sphere, which moves with `meter`'s level.
    package func particleBackdrop(listening: Bool = false, meter: LevelMeter? = nil) -> some View {
        modifier(ParticleBackdrop(listening: listening, meter: meter))
    }

    /// Marks this view's frame as the square the echo fills: as breathing rings, or as the mark.
    package func particleEcho(mark: Bool = false) -> some View {
        anchorPreference(key: ParticleEchoAnchor.self, value: .bounds) {
            ParticleEchoPlace(bounds: $0, mark: mark)
        }
    }
}
