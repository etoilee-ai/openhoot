import CoreGraphics
import Foundation
import ImageIO

/// Compare approved pixels in place. Only geometry can be reused. Never look
/// for a similar object elsewhere, or supply prior labels to the observer.
struct SkydiveLandmarks: Sendable {
    struct Box: Sendable {
        let label: String
        let rect: CGRect
        var coordinates: String {
            "(\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.maxX)),\(Int(rect.maxY)))"
        }
    }

    let boxes: [Box]

    var cue: String {
        guard !boxes.isEmpty else { return "" }
        let list = boxes.enumerated().map { "@\($0.offset + 1)=\($0.element.coordinates)" }.joined(separator: " ")
        return
            "\nMatching regions \(list). For an enabled target still visible there, use its exact label @number | current facts instead of the rectangle. Give new coordinates for any change."
    }

    /// Restore the usual wire format before indexing, caching or reporting.
    /// A numeric alias by itself can neither identify nor enable a control.
    func expand(_ text: String) -> String {
        guard !boxes.isEmpty, text.contains("@") else { return text }
        return text.components(separatedBy: "\n").map { line in
            guard let match = line.wholeMatch(of: #/(.+?) +@([1-9][0-9]?)( *[|｜—].*| *)/#),
                let n = Int(match.2), boxes.indices.contains(n - 1),
                match.1 == boxes[n - 1].label[...]
            else { return line }
            return "\(match.1) \(boxes[n - 1].coordinates)\(match.3)"
        }.joined(separator: "\n")
    }

    @concurrent static func match(
        _ boxes: [Box], before: Data, priorSize: CGSize, current: Data, size: CGSize
    ) async -> Self {
        let empty = Self(boxes: [])
        guard !boxes.isEmpty, !Task.isCancelled,
            [size.width, size.height, priorSize.width, priorSize.height].allSatisfy({ (1...1280).contains($0) }),
            abs(priorSize.height * size.width - size.height * priorSize.width) <= max(priorSize.width, size.width)
        else { return empty }
        func decode(_ data: Data, at size: CGSize) -> CGImage? {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                image.width == Int(size.width), image.height == Int(size.height)
            else { return nil }
            return image
        }
        guard let a = decode(before, at: priorSize), let b = decode(current, at: size) else { return empty }
        let projection = CGAffineTransform(scaleX: priorSize.width / size.width, y: priorSize.height / size.height)
        let extent = CGRect(origin: .zero, size: size)
        func sample(_ image: CGImage, in rect: CGRect, quality: CGInterpolationQuality) -> [UInt8]? {
            guard let crop = image.cropping(to: rect) else { return nil }
            var bytes = [UInt8](repeating: 0, count: 32 * 24 * 4)
            let ok = bytes.withUnsafeMutableBytes { storage in
                guard
                    let bitmap = CGContext(
                        data: storage.baseAddress, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 128,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                bitmap.interpolationQuality = quality
                bitmap.draw(crop, in: CGRect(x: 0, y: 0, width: 32, height: 24))
                return true
            }
            return ok ? bytes : nil
        }
        var matched = [Box]()
        for box in boxes.prefix(16) {
            if Task.isCancelled { return empty }
            let rect = box.rect
            let prior = rect.applying(projection)
            let quality: CGInterpolationQuality =
                min(prior.width, rect.width) <= 32 || min(prior.height, rect.height) <= 24 ? .low : .high
            guard min(prior.width, rect.width) >= 12, min(prior.height, rect.height) >= 10, extent.contains(rect),
                let old = sample(a, in: prior, quality: quality), let new = sample(b, in: rect, quality: quality)
            else { continue }
            var across = 0
            var down = 0
            var error = 0
            var changed = 0
            // Quantization and resampling can change a few pixels even in a
            // static region. Require aligned detail along both axes as well.
            for p in stride(from: 0, to: old.count, by: 4) {
                var difference = 0
                for i in p..<(p + 3) { difference = max(difference, abs(Int(old[i]) - Int(new[i]))) }
                error += difference
                if difference > 24 { changed += 1 }
                if changed > 16 || error > 32 * 24 * 5 { break }
                func aligned(_ offset: Int) -> Bool {
                    let i = p + 1
                    let lhs = Int(old[i]) - Int(old[i - offset])
                    let rhs = Int(new[i]) - Int(new[i - offset])
                    return min(abs(lhs), abs(rhs)) >= 32 && lhs.signum() == rhs.signum()
                }
                if p % 128 >= 4, aligned(4) { across += 1 }
                if p >= 128, aligned(128) { down += 1 }
            }
            if changed <= 16, error <= 32 * 24 * 5, min(across, down) >= 8 { matched.append(box) }
        }
        return Self(boxes: matched)
    }
}
