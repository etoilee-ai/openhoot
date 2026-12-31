import AppKit
import OpenHootInterface

/// Draws the sound bar icons on the 1024-point grid of a Mac icon.
enum SoundBarsArt {
    /// The bars on their tile, with the standard margin of a Mac icon.
    static func icon(_ bars: AppIconChoice.Bars, _ look: AppIconChoice.Look) -> NSImage {
        image(showing: CGRect(x: 0, y: 0, width: 1024, height: 1024)) { context in
            let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
            context.addPath(outline(radius: 412))
            if let colors = ground(look) {
                fill(context, colors, from: tile.origin, to: CGPoint(x: tile.maxX, y: tile.maxY))
                context.addPath(shape(bars))
                context.setFillColor(color(0xffffff))
                context.fillPath()
            } else {
                context.setFillColor(color(0xffffff))
                context.fillPath()
                // White on white would have no edge.
                context.addPath(outline(radius: 406.5))
                context.setStrokeColor(color(0x111214, opacity: 0.12))
                context.setLineWidth(11)
                context.strokePath()
                context.addPath(shape(bars))
                fillBars(context, look)
            }
        }
    }

    /// The bars alone. White bars take the color of their tile instead.
    static func mark(_ bars: AppIconChoice.Bars, _ look: AppIconChoice.Look) -> NSImage {
        let square = CGRect(x: 237, y: 237, width: 550, height: 550)
        return image(showing: square) { context in
            context.addPath(shape(bars))
            if let colors = ground(look) {
                fill(context, colors, from: square.origin, to: CGPoint(x: square.maxX, y: square.maxY))
            } else {
                fillBars(context, look)
            }
        }
    }

    private static func image(showing part: CGRect, draw: @escaping @Sendable (CGContext) -> Void) -> NSImage {
        NSImage(size: CGSize(width: 512, height: 512), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: rect.width / part.width, y: rect.height / part.height)
            context.translateBy(x: -part.minX, y: -part.minY)
            draw(context)
            return true
        }
    }

    private static func shape(_ bars: AppIconChoice.Bars) -> CGPath {
        let (heights, width, pitch): ([CGFloat], CGFloat, CGFloat) =
            switch bars {
            case .wave, .rise: ([64, 224, 460, 224, 64], 52, 112)
            case .fade: ([200, 460, 200, 116, 60], 60, 122)
            }
        let path = CGMutablePath()
        for (index, height) in heights.enumerated() {
            let bar = CGRect(
                x: 512 + CGFloat(index - 2) * pitch - width / 2,
                y: bars == .rise ? 742 - height : 512 - height / 2, width: width, height: height)
            path.addRoundedRect(in: bar, cornerWidth: width / 2, cornerHeight: width / 2)
        }
        return path
    }

    /// The tile's edge, a superellipse of the fifth degree.
    private static func outline(radius: CGFloat) -> CGPath {
        func reach(_ part: Double) -> CGFloat { radius * CGFloat(copysign(pow(abs(part), 0.4), part)) }
        let path = CGMutablePath()
        path.addLines(
            between: (0..<360).map { step in
                let angle = Double(step) * .pi / 180
                return CGPoint(x: 512 + reach(cos(angle)), y: 512 + reach(sin(angle)))
            })
        path.closeSubpath()
        return path
    }

    /// The colors of a colored tile; nothing for a white one.
    private static func ground(_ look: AppIconChoice.Look) -> [Int]? {
        switch look {
        case .cyan: [0x62d6cf, 0x3960e0]
        case .violet: [0x5a89f8, 0x8147dc]
        case .white, .cyanOnWhite, .violetOnWhite, .aquaOnWhite, .sunsetOnWhite: nil
        }
    }

    /// Fills the bars of a white tile, whose gradient runs across all five.
    private static func fillBars(_ context: CGContext, _ look: AppIconChoice.Look) {
        let falling = (CGPoint(x: 262, y: 300), CGPoint(x: 762, y: 724))
        let rising = (CGPoint(x: 700, y: 282), CGPoint(x: 324, y: 742))
        let (colors, line) =
            switch look {
            case .cyanOnWhite: ([0x2fbdb4, 0x3960e0], falling)
            case .violetOnWhite: ([0x4f7ff7, 0x8a3fdc], falling)
            case .aquaOnWhite: ([0x5ecb45, 0x27b0a3, 0x2f7bf6], rising)
            case .sunsetOnWhite: ([0xff8a3d, 0xe4509f, 0x3f78ff], rising)
            case .white, .cyan, .violet: ([0x4a3db8, 0x4a3db8], falling)
            }
        fill(context, colors, from: line.0, to: line.1)
    }

    /// Fills the context's path with a gradient.
    private static func fill(_ context: CGContext, _ colors: [Int], from: CGPoint, to: CGPoint) {
        guard
            let gradient = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map { color($0) } as CFArray,
                locations: nil)
        else { return }
        context.saveGState()
        context.clip()
        context.drawLinearGradient(
            gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    private static func color(_ hex: Int, opacity: CGFloat = 1) -> CGColor {
        CGColor(
            srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255,
            alpha: opacity)
    }
}
