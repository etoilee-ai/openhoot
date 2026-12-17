import CoreGraphics
import Foundation
import ImageIO

/// Compare only tiles touched by this gesture, in the reviewed image's pixel space.
/// Decode on the device actor. No pixels or tile coordinates go into diagnostics.
enum GestureRegion {
    private static let side = 8

    static func matches(_ before: Data, _ after: WindowPicture, gesture: DesktopGesture) -> Bool {
        let width = after.width
        let height = after.height
        let frame = after.frame
        guard !frame.isEmpty, width > 0, height > 0,
            width <= WindowPictures.longestSide, height <= WindowPictures.longestSide
        else { return false }
        let columns = (width + side - 1) / side
        var tiles = Set<Int>()
        func pixel(_ p: CGPoint) -> CGPoint {
            CGPoint(
                x: (p.x - frame.minX) * CGFloat(width) / frame.width,
                y: (p.y - frame.minY) * CGFloat(height) / frame.height)
        }
        func cover(_ p: CGPoint, radius: Int) {
            let x = Int(p.x)
            let y = Int(p.y)
            let left = max(0, x - radius) / side
            let right = min(width - 1, x + radius) / side
            let top = max(0, y - radius) / side
            let bottom = min(height - 1, y + radius) / side
            for row in top...bottom {
                for col in left...right { tiles.insert(row * columns + col) }
            }
        }

        let path = gesture.inputPath
        guard !path.isEmpty, path.allSatisfy({ frame.contains($0) }) else { return false }
        let start = pixel(gesture.start)
        switch gesture.kind {
        case .click:
            cover(start, radius: 16)
        case .scroll:
            cover(start, radius: 48)
        case .drag(let end):
            cover(start, radius: 12)
            cover(pixel(end), radius: 12)
            // Use the same interpolated path as the mouse. Fill gaps between
            // samples on long strokes without including the whole bounding box.
            var previous = start
            for point in path.dropFirst() {
                let next = pixel(point)
                let dx = next.x - previous.x
                let dy = next.y - previous.y
                let steps = max(1, Int(ceil(hypot(dx, dy) / CGFloat(side))))
                for i in 1...steps {
                    let t = CGFloat(i) / CGFloat(steps)
                    cover(CGPoint(x: previous.x + t * dx, y: previous.y + t * dy), radius: 6)
                }
                previous = next
            }
        }

        guard !tiles.isEmpty,
            let a = pixels(before, width: width, height: height),
            let b = pixels(after.jpeg, width: width, height: height)
        else { return false }

        // A wheel targets a scrolling surface. Tolerate changing items inside
        // it while the native hit is rechecked. Clicks and strokes need every tile.
        var tolerance = 0
        if case .scroll = gesture.kind { tolerance = tiles.count / 3 }
        for tile in tiles {
            let x = tile % columns * side
            let y = tile / columns * side
            var changes = 0
            for row in y..<min(height, y + side) {
                for col in x..<min(width, x + side) {
                    let index = (row * width + col) * 4
                    // Allow small quantization differences between video and still JPEGs.
                    let delta =
                        abs(Int(a[index]) - Int(b[index]))
                        + abs(Int(a[index + 1]) - Int(b[index + 1]))
                        + abs(Int(a[index + 2]) - Int(b[index + 2]))
                    if delta > 90 { changes += 1 }
                }
            }
            if changes >= min(3, (width - x) * (height - y)) {
                if tolerance == 0 { return false }
                tolerance -= 1
            }
        }
        return true
    }

    private static func pixels(_ data: Data, width: Int, height: Int) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetStatus(source) == .statusComplete,
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            image.width == width, image.height == height,
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ok = bytes.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok && CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete ? bytes : nil
    }
}
