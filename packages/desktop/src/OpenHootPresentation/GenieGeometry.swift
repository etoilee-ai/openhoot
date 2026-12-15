import Foundation
import OpenHootContracts
import OpenHootInterface

/// All rectangles use Cocoa's global, bottom-left screen coordinates.
package struct GenieGeometry {
    package init(window: CGRect, aperture: CGRect) {
        self.window = window
        self.aperture = aperture
    }
    package let window: CGRect
    package let aperture: CGRect

    package static func aperture(screen: CGRect, safeTop: CGFloat, left: CGRect?, right: CGRect?)
        -> CGRect
    {
        if safeTop > 0, let left, let right, right.minX > left.maxX {
            return CGRect(
                x: left.maxX, y: screen.maxY - safeTop, width: right.minX - left.maxX, height: 2)
        }
        // External displays have no camera housing: use the same top-center origin.
        return CGRect(x: screen.midX - 48, y: screen.maxY - 2, width: 96, height: 2)
    }

    /// The island while it hangs from the window's display. The island follows the pointer to other
    /// displays and the animation is drawn on the window's display alone, so a page that stayed behind
    /// folds into the top of its own display instead of being cut off at its edge.
    package static func aperture(
        island: CGRect?, screen: CGRect, safeTop: CGFloat, left: CGRect?, right: CGRect?
    ) -> CGRect {
        if let island, screen.contains(island) { return island }
        return aperture(screen: screen, safeTop: safeTop, left: left, right: right)
    }

    /// 0 is the undistorted window; 1 is fully inside the camera aperture.
    /// The leading edge bends toward the aperture before the trailing edge follows.
    package func point(u: CGFloat, v: CGFloat, collapse: CGFloat) -> CGPoint {
        let p = min(1, max(0, collapse))
        if p == 0 {
            return CGPoint(x: window.minX + u * window.width, y: window.minY + v * window.height)
        }
        if p == 1 {
            return CGPoint(
                x: aperture.minX + u * aperture.width, y: aperture.minY + v * aperture.height)
        }
        let bend = Self.smooth(p / 0.42)
        let travel = Self.smooth((p - 0.18) / 0.82)
        let bottom = mix(window.minY, aperture.minY, travel)
        let top = mix(window.maxY, aperture.maxY, Self.smooth(p / 0.65))
        let y = mix(bottom, top, v)
        let funnel = Self.smooth((y - window.minY) / max(1, aperture.minY - window.minY)) * bend
        let width = mix(window.width, aperture.width, funnel)
        let center = mix(window.midX, aperture.midX, funnel)
        return CGPoint(x: center + (u - 0.5) * width, y: y)
    }

    package static func smooth(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
}
