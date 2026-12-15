import SwiftUI

/// The Catch echo mark: one voice leaves a point and comes back in rings. A solid centre, six dots
/// around it, and ten fainter ones outside; at 24 points and below only the centre and inner ring.
package struct EchoMark: View {
    package var size: CGFloat = 28

    package init(size: CGFloat = 28) { self.size = size }

    package var body: some View {
        Canvas { graphics, canvas in
            // Drawn on the mark's own 112-unit grid.
            let unit = min(canvas.width, canvas.height) / 112
            let full = size > 24
            // Without the outer ring the inner one fills the frame.
            let spread = full ? 1.0 : 1.5
            func dot(angle: Double, distance: Double, radius: Double, color: Color) {
                let x = 56 + sin(angle) * distance * spread
                let y = 56 - cos(angle) * distance * spread
                let r = radius * spread
                graphics.fill(
                    Path(
                        ellipseIn: CGRect(
                            x: (x - r) * unit, y: (y - r) * unit, width: 2 * r * unit,
                            height: 2 * r * unit)), with: .color(color))
            }
            dot(angle: 0, distance: 0, radius: 11, color: MainTheme.brandDeep)
            for index in 0..<6 {
                dot(
                    angle: Double(index) * .pi / 3, distance: 25, radius: 8,
                    color: MainTheme.brandDeep)
            }
            guard full else { return }
            for index in 0..<10 {
                dot(
                    angle: (Double(index) + 0.5) * .pi / 5, distance: 45, radius: 5.6,
                    color: MainTheme.brandBright.opacity(0.55))
            }
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }
}
