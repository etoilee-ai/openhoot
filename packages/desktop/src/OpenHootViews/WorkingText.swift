import SwiftUI

/// A title with a light passing over its letters while its work goes on. Still with Reduce Motion.
struct WorkingText: View {
    let text: String
    /// Paused while the window is hidden.
    let active: Bool

    @ReduceMotion private var reduceMotion
    nonisolated private static let period = 2.0

    /// How far the light has come at a time in seconds. Whatever shows it reads the same clock.
    nonisolated static func phase(at time: Double) -> Double {
        time.truncatingRemainder(dividingBy: period) / period
    }

    /// Where the light is, as a part of the width it crosses. It enters before the left edge at
    /// phase 0 and has left the right one at 1.
    nonisolated static func center(at phase: Double) -> Double { -0.45 + 1.9 * phase }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active || reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Text(text).foregroundStyle(
                reduceMotion
                    ? AnyShapeStyle(MainTheme.text)
                    : AnyShapeStyle(Self.light(at: Self.phase(at: time))))
        }
    }

    static func light(at phase: Double) -> LinearGradient {
        let center = center(at: phase)
        return LinearGradient(
            colors: [MainTheme.text, MainTheme.particleSpark, MainTheme.text],
            startPoint: UnitPoint(x: center - 0.4, y: 0.5), endPoint: UnitPoint(x: center + 0.4, y: 0.5))
    }
}
