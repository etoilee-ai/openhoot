import CoreGraphics
import Foundation

/// Compare observations from the same source and window. Retain only hashes.
/// A change alone cannot prove success.
struct SkydiveFrameChange: Sendable {
    let window: SkydiveLiveFrames.Window
    let region: CGRect
    private let columns: Int
    private let rows: Int
    private let sourceSize: CGSize
    private let hashes: [Int]

    init?(window: SkydiveLiveFrames.Window, region: CGRect, image: CGImage) {
        guard !region.isEmpty, window.bounds.contains(region) else { return nil }
        self.window = window
        self.region = region
        sourceSize = CGSize(width: image.width, height: image.height)
        let columns = min(72, max(1, Int(ceil(region.width / 20))))
        let rows = min(48, max(1, Int(ceil(region.height / 20))))
        self.columns = columns
        self.rows = rows
        let side = 12
        let width = columns * side
        let height = rows * side
        guard
            let bitmap = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            let base = bitmap.data
        else { return nil }
        bitmap.interpolationQuality = .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var fingerprints = [Int]()
        fingerprints.reserveCapacity(columns * rows)
        for y in 0..<rows {
            for x in 0..<columns {
                var hash = Hasher()
                for line in 0..<side {
                    let offset = ((y * side + line) * width + x * side) * 4
                    hash.combine(bytes: UnsafeRawBufferPointer(start: base.advanced(by: offset), count: side * 4))
                }
                fingerprints.append(hash.finalize())
            }
        }
        hashes = fingerprints
    }

    /// Count changed tiles near the intended screen point, independently of
    /// distant motion. A single blinking caret or badge isn't enough to retire
    /// a target. A changed neighborhood still says nothing about goal success.
    func nearbyChanges(from previous: Self, at point: CGPoint) -> Int? {
        guard window == previous.window, region == previous.region, region.contains(point) else { return nil }
        let x = Int((point.x - region.minX) * CGFloat(columns) / region.width)
        let y = Int((point.y - region.minY) * CGFloat(rows) / region.height)
        var count = 0
        for row in max(0, y - 1)...min(rows - 1, y + 1) {
            for column in max(0, x - 1)...min(columns - 1, x + 1) {
                let index = row * columns + column
                if hashes[index] != previous.hashes[index] { count += 1 }
            }
        }
        return count
    }

    func sameGeometry(as other: Self) -> Bool {
        window == other.window && region == other.region && sourceSize == other.sourceSize
    }

    /// An animation can touch several tiles on one side of a stationary
    /// control. Require an exact, nonuniform patch surrounding the point,
    /// including the closest half tile in every direction. No new pixels
    /// are retained. A blank patch is not evidence of target identity.
    func preservedTarget(from previous: Self, at point: CGPoint) -> Bool {
        guard sameGeometry(as: previous), region.contains(point) else { return false }
        let x = Int(floor((point.x - region.minX) * CGFloat(columns) / region.width - 0.5))
        let y = Int(floor((point.y - region.minY) * CGFloat(rows) / region.height - 0.5))
        guard x >= 0, y >= 0, x + 1 < columns, y + 1 < rows else { return false }
        let start = y * columns + x
        let patch = [start, start + 1, start + columns, start + columns + 1]
        return patch.allSatisfy { hashes[$0] == previous.hashes[$0] }
            && Set(patch.map { hashes[$0] }).count >= 3
    }

    func unchanged(from previous: Self) -> Bool {
        window == previous.window && region == previous.region && hashes == previous.hashes
    }

    struct VisibleDifference {
        let bounds: CGRect?
        let changed: Int
        let sampled: Int
        let centerChanged: Int
        let centerSampled: Int
        var requiresAlignment: Bool {
            percent >= 35 || (centerSampled > 0 && centerChanged * 3 >= centerSampled * 2)
        }
        var percent: Int { 100 * changed / sampled }
        var stable: Bool { changed * 16 <= sampled }
    }

    /// The union locates changes but can span the entire window for two
    /// unrelated animations. Only counted, fully visible tiles measure scope.
    func visibleDifference(from previous: Self, inside visible: CGRect, masks: [CGRect]) -> VisibleDifference? {
        guard window == previous.window, region == previous.region, sourceSize == previous.sourceSize,
            !visible.isEmpty, region.contains(visible)
        else { return nil }
        let width = region.width / CGFloat(columns)
        let height = region.height / CGFloat(rows)
        let center = visible.insetBy(dx: visible.width / 4, dy: visible.height / 4)
        var centerChanged = 0
        var centerSampled = 0
        var sampled = 0
        var changed = 0
        var area = CGRect.null
        for index in hashes.indices {
            let box = CGRect(
                x: region.minX + CGFloat(index % columns) * width,
                y: region.minY + CGFloat(index / columns) * height, width: width, height: height
            ).integral
            guard visible.contains(box), !masks.contains(where: { $0.intersects(box) }) else { continue }
            let central = center.contains(CGPoint(x: box.midX, y: box.midY))
            sampled += 1
            if central { centerSampled += 1 }
            if hashes[index] != previous.hashes[index] {
                changed += 1
                if central { centerChanged += 1 }
                area = area.union(box)
            }
        }
        guard sampled > 0 else { return nil }
        return VisibleDifference(
            bounds: changed > 1 ? area : nil, changed: changed, sampled: sampled, centerChanged: centerChanged,
            centerSampled: centerSampled)
    }

    func difference(from previous: Self?, at point: CGPoint? = nil) -> String? {
        guard let previous, window == previous.window, region == previous.region else { return nil }
        let width = region.width / CGFloat(columns)
        let height = region.height / CGFloat(rows)
        // Preserve local changes even if a far-away indicator also animated.
        // Use eight neighbors so narrow diagonal changes remain connected.
        var pending = hashes.indices.map { hashes[$0] != previous.hashes[$0] }
        var regions = [(start: Int, count: Int, bounds: CGRect)]()
        var total = 0
        for start in hashes.indices where pending[start] {
            var queue = [start]
            pending[start] = false
            var bounds = CGRect.null
            var head = 0
            while head < queue.count {
                let index = queue[head]
                head += 1
                let row = index / columns
                let col = index % columns
                let x = region.minX + CGFloat(col) * width
                let y = region.minY + CGFloat(row) * height
                bounds = bounds.union(CGRect(x: x, y: y, width: width, height: height))
                for r in max(row - 1, 0)...min(row + 1, rows - 1) {
                    for c in max(col - 1, 0)...min(col + 1, columns - 1) {
                        let neighbor = r * columns + c
                        if pending[neighbor] {
                            pending[neighbor] = false
                            queue.append(neighbor)
                        }
                    }
                }
            }
            total += queue.count
            regions.append((start, queue.count, bounds.integral))
        }
        guard total > 0 else { return "No visible changes detected at sampled resolution." }
        regions.sort { ($1.count, $0.start) < ($0.count, $1.start) }
        let list = regions.prefix(6).map { item in
            let box = item.bounds
            let values = [box.minX, box.minY, box.width, box.height].map { String(Int($0)) }.joined(separator: ",")
            return "[\(values)] x\(item.count)"
        }
        let local =
            point.flatMap { nearbyChanges(from: previous, at: $0) }.map {
                $0 == 0 ? "Change only away from input target. " : "Change near input target. "
            } ?? ""
        return local
            + "Changed tiles \(total)/\(hashes.count) in \(regions.count) regions, largest bounds and tile counts: "
            + list.joined(separator: ", ")
    }
}
