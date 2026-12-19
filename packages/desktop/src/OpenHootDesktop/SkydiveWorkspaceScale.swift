import CoreGraphics
import CoreText
import Foundation

/// Rulers use the same top-left pixels as frame-bound input. Moving the
/// window or changing display scale must never change a pixel's label.
struct SkydiveWorkspaceScale {
    struct Tick {
        let value: Int
        /// Pixels from the content's left or top edge.
        let offset: CGFloat
    }

    let content: CGRect
    let size: CGSize
    let horizontal: [Tick]
    let vertical: [Tick]

    init(pixels: CGSize, edge: Int, rulers: Bool = true) {
        let limit = CGFloat(edge)
        let fit = min(1, limit / max(pixels.width, pixels.height))
        let marked = rulers && pixels.width * fit >= 500 && pixels.height * fit >= 300
        let left: CGFloat = marked ? (pixels.height * fit >= 1000 ? 37 : 30) : 0
        let top: CGFloat = marked ? 22 : 0
        let scale = min(1, (limit - left) / pixels.width, (limit - top) / pixels.height)
        let width = max(1, (pixels.width * scale).rounded())
        let height = max(1, (pixels.height * scale).rounded())
        content = CGRect(x: left, y: 0, width: width, height: height)
        size = CGSize(width: left + width, height: top + height)
        guard marked else {
            horizontal = []
            vertical = []
            return
        }
        func ticks(margin: CGFloat, span: CGFloat, padding: CGFloat) -> [Tick] {
            let step = span > 850 ? 100 : 50
            return stride(from: step, through: Int(margin + span - padding), by: step).compactMap { value in
                let offset = CGFloat(value) - margin
                return offset < padding ? nil : Tick(value: value, offset: offset)
            }
        }
        horizontal = ticks(margin: left, span: width, padding: 16)
        vertical = ticks(margin: top, span: height, padding: 8)
    }

    func draw(in bitmap: CGContext) {
        guard content.minX > 0 else { return }
        bitmap.saveGState()
        defer { bitmap.restoreGState() }
        bitmap.setFillColor(gray: 0.96, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: content.maxY, width: size.width, height: size.height - content.height))
        bitmap.fill(CGRect(x: 0, y: 0, width: content.minX, height: content.height))
        bitmap.textMatrix = .identity
        let font = CTFontCreateWithName("Menlo" as CFString, 11, nil)
        let ink = CGColor(gray: 0.18, alpha: 1)
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): ink,
        ]
        func label(_ value: Int, at point: CGPoint, alignment: CGFloat) {
            let text = NSAttributedString(string: String(value), attributes: attributes)
            let line = CTLineCreateWithAttributedString(text)
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            bitmap.textPosition = CGPoint(x: (point.x - width * alignment).rounded(), y: point.y)
            CTLineDraw(line, bitmap)
        }
        bitmap.setFillColor(ink)
        for tick in horizontal {
            let x = content.minX + tick.offset.rounded()
            bitmap.fill(CGRect(x: x, y: content.maxY, width: 1, height: 4))
            label(tick.value, at: CGPoint(x: x, y: content.maxY + 8), alignment: 0.5)
        }
        // Quartz bitmap coordinates increase upward. Image coordinates increase downward.
        for tick in vertical {
            let y = content.maxY - tick.offset.rounded()
            bitmap.fill(CGRect(x: content.minX - 4, y: y - 1, width: 4, height: 1))
            label(tick.value, at: CGPoint(x: content.minX - 6, y: y - 4), alignment: 1)
        }
    }
}
