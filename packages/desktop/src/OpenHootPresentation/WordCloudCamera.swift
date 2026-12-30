import CoreGraphics
import Foundation

package struct WordCloudCamera: Equatable, Sendable {
    package static let zoomRange = 0.28...2.4
    package static let buttonStep = 1.3

    package var panX: Double
    package var panY: Double
    package var zoom: Double

    package init(panX: Double = 0, panY: Double = 0, zoom: Double = 1) {
        self.panX = panX
        self.panY = panY
        self.zoom = Self.clamped(zoom)
    }

    package static func centering(_ point: CGPoint, zoom: Double) -> WordCloudCamera {
        WordCloudCamera(panX: -point.x * zoom, panY: -point.y * zoom, zoom: zoom)
    }

    package var pillScale: Double { zoom <= 1 ? zoom : pow(zoom, 0.68) }

    package func screen(_ world: CGPoint, in viewport: CGSize) -> CGPoint {
        CGPoint(
            x: viewport.width * 0.5 + panX + world.x * zoom, y: viewport.height * 0.5 + panY + world.y * zoom)
    }

    package func scaled(by factor: Double) -> WordCloudCamera {
        let next = Self.clamped(zoom * factor)
        let ratio = next / zoom
        return WordCloudCamera(panX: panX * ratio, panY: panY * ratio, zoom: next)
    }

    package mutating func pan(by delta: CGVector) {
        panX += delta.dx
        panY += delta.dy
        clampPan()
    }

    package mutating func wheel(deltaY: Double, pinch: Bool, at pointer: CGPoint, in viewport: CGSize) {
        zoom(to: zoom * exp(-deltaY * (pinch ? 0.009 : 0.0022)), at: pointer, in: viewport)
    }

    package mutating func zoom(to target: Double, at pointer: CGPoint, in viewport: CGSize) {
        let x = pointer.x - viewport.width * 0.5
        let y = pointer.y - viewport.height * 0.5
        let next = Self.clamped(target)
        let ratio = next / zoom
        panX = x - (x - panX) * ratio
        panY = y - (y - panY) * ratio
        zoom = next
        clampPan()
    }

    package static func fit(_ boxes: [(center: CGPoint, size: CGSize)], in viewport: CGSize) -> Double {
        guard !boxes.isEmpty else { return 1 }
        var halfWidth = 110.0
        var halfHeight = 85.0
        for box in boxes {
            halfWidth = max(halfWidth, abs(box.center.x) + box.size.width * 0.5)
            halfHeight = max(halfHeight, abs(box.center.y) + box.size.height * 0.5)
        }
        let width = max(240, viewport.width - 72)
        let height = max(200, viewport.height - 136)
        return max(zoomRange.lowerBound, min(1.25, min(width / (halfWidth * 2), height / (halfHeight * 2))))
    }

    private mutating func clampPan() {
        let limit = 1350 * max(0.65, zoom)
        panX = max(-limit, min(limit, panX))
        panY = max(-limit, min(limit, panY))
    }

    private static func clamped(_ zoom: Double) -> Double {
        max(zoomRange.lowerBound, min(zoomRange.upperBound, zoom))
    }
}
