import CoreGraphics
import CoreText
import Foundation

/// Coordinates belong to the original screen, even when the content is a
/// Retina crop or a reduced stream frame. Only the preview has a margin.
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

    init(bounds: CGRect, pixels: CGSize, edge: Int, rulers: Bool = true) {
        let limit = CGFloat(edge)
        let fit = min(1, limit / max(pixels.width, pixels.height))
        let marked =
            rulers && pixels.width * fit >= 500 && pixels.height * fit >= 300
            && !bounds.isEmpty
            && [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy {
                Int32(exactly: $0.rounded()) != nil
            }
        func margin(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            9 + 7 * CGFloat(max(String(Int(a.rounded())).count, String(Int(b.rounded())).count))
        }
        let left = marked ? max(30, margin(bounds.minY, bounds.maxY)) : 0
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
        let pitch = max(48, margin(bounds.minX, bounds.maxX)) / min(width / bounds.width, height / bounds.height)
        // A regular 1, 2, 5 sequence keeps numbers short and labels separated.
        var unit = 1
        while CGFloat(unit * 5) < pitch { unit *= 10 }
        let step = [unit, 2 * unit, 5 * unit].first { CGFloat($0) >= pitch } ?? unit * 5
        func ticks(start: CGFloat, length: CGFloat, span: CGFloat, padding: CGFloat) -> [Tick] {
            let first = Int(ceil(start / CGFloat(step))) * step
            return stride(from: first, through: Int(floor(start + length)), by: step).compactMap { value in
                let offset = (CGFloat(value) - start) * span / length
                guard offset >= padding && offset <= span - padding else { return nil }
                return Tick(value: value, offset: offset)
            }
        }
        horizontal = ticks(
            start: bounds.minX, length: bounds.width, span: width,
            padding: margin(bounds.minX, bounds.maxX) / 2)
        vertical = ticks(start: bounds.minY, length: bounds.height, span: height, padding: 8)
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
        // Quartz bitmap coordinates increase upward. Screen coordinates increase downward.
        for tick in vertical {
            let y = content.maxY - tick.offset.rounded()
            bitmap.fill(CGRect(x: content.minX - 4, y: y, width: 4, height: 1))
            label(tick.value, at: CGPoint(x: content.minX - 6, y: y - 4), alignment: 1)
        }
    }
}
