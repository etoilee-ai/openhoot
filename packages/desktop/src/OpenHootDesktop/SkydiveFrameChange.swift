import CoreGraphics
import Foundation

/// Compare observations from the same source and window. Retain hashes and
/// optional appearance labels, never a bitmap. A change alone cannot prove success.
struct SkydiveFrameChange: Sendable {
    let window: SkydiveLiveFrames.Window
    let region: CGRect
    private let columns: Int
    private let rows: Int
    private let sourceSize: CGSize
    private let hashes: [Int]

    struct Appearance: Sendable {
        let point: CGPoint
        let rgb: String
    }

    let appearances: [Appearance]
    let flatRegions: String

    init?(
        window: SkydiveLiveFrames.Window, region: CGRect, image: CGImage, centers: [CGPoint] = [],
        measureRegions: Bool = false
    ) {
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
        // Label only uniform opaque neighborhoods at actual AX centers. Quantize
        // to 12-bit RGB and retain one location per distinct appearance.
        func color(_ index: Int) -> Int? {
            let rgba = base.advanced(by: index * 4).assumingMemoryBound(to: UInt8.self)
            guard rgba[3] == 255 else { return nil }
            return (Int(rgba[0] >> 4) << 8) | (Int(rgba[1] >> 4) << 4) | Int(rgba[2] >> 4)
        }
        var labels = [Appearance]()
        var seen = Set<Int>()
        for point in centers where region.contains(point) {
            let x = Int((point.x - region.minX) / region.width * CGFloat(width))
            let y = Int((point.y - region.minY) / region.height * CGFloat(height))
            guard x > 0, y > 0, x < width - 1, y < height - 1 else { continue }
            let index = y * width + x
            guard let rgb = color(index), !seen.contains(rgb),
                (-1...1).allSatisfy({ row in (-1...1).allSatisfy { col in color(index + row * width + col) == rgb } })
            else { continue }
            seen.insert(rgb)
            labels.append(Appearance(point: point, rgb: String(format: "#%03X", rgb)))
            if labels.count == 24 { break }
        }
        appearances = labels.count > 1 ? labels : []
        // Consecutive rows of equal fill provide visual landmarks even when no
        // accessibility node describes the surface. Avoid transmitting a pixel grid.
        if measureRegions {
            flatRegions = Self.flatAreas(columns: columns, rows: rows, region: region) { column, row in
                let origin = (row * side * width) + column * side
                guard let first = color(origin + 2 * width + 2) else { return nil }
                for y in [2, 6, 10] {
                    for x in [2, 6, 10] where color(origin + y * width + x) != first { return nil }
                }
                return first
            }
        } else {
            flatRegions = ""
        }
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

    private static func flatAreas(columns: Int, rows: Int, region: CGRect, sample: (Int, Int) -> Int?) -> String {
        struct Run: Hashable {
            let x: Int
            let end: Int
            let rgb: Int
        }
        var active = [Run: Int]()
        var areas = [(count: Int, text: String)]()
        for row in 0...rows {
            var next = [Run: Int]()
            if row < rows {
                var x = 0
                while x < columns {
                    let start = x
                    let fill = sample(x, row)
                    x += 1
                    guard let fill else { continue }
                    while x < columns && sample(x, row) == fill { x += 1 }
                    guard x - start > 1 else { continue }
                    let run = Run(x: start, end: x, rgb: fill)
                    next[run] = active.removeValue(forKey: run) ?? row
                }
            }
            for (run, y) in active {
                let size = (row - y) * (run.end - run.x)
                guard row - y > 1, size * 32 >= rows * columns else { continue }
                let w = region.width / CGFloat(columns)
                let h = region.height / CGFloat(rows)
                let bounds = [
                    region.minX + CGFloat(run.x) * w, region.minY + CGFloat(y) * h,
                    CGFloat(run.end - run.x) * w, CGFloat(row - y) * h,
                ]
                let coords = bounds.map { String(Int($0.rounded())) }.joined(separator: ",")
                areas.append((size, "[\"" + String(format: "#%03X", run.rgb) + "\"," + coords + "]"))
            }
            active = next
        }
        areas.sort { $0.count == $1.count ? $0.text < $1.text : $0.count > $1.count }
        return areas.prefix(4).map(\.text).joined(separator: ",")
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

    /// The caret alone cannot account for changes across a newly inserted line.
    func spansNewText(from previous: Self, in line: CGRect) -> Bool {
        guard window == previous.window, region == previous.region, sourceSize == previous.sourceSize,
            !line.isEmpty, region.contains(line)
        else {
            return false
        }
        let width = region.width / CGFloat(columns)
        let height = region.height / CGFloat(rows)
        var first: Int?
        for column in 0..<columns {
            let x = region.minX + CGFloat(column) * width
            guard x < line.maxX, x + width > line.minX else { continue }
            for row in 0..<rows {
                let y = region.minY + CGFloat(row) * height
                guard y < line.maxY, y + height > line.minY else { continue }
                let index = row * columns + column
                guard hashes[index] != previous.hashes[index] else { continue }
                if let first, column - first >= 2, CGFloat(column - first) * width >= line.width * 0.5 { return true }
                first = first ?? column
                break
            }
        }
        return false
    }

    /// Verify that a distant click and new text belong to one previously empty
    /// editor. Require a visible upper and left edge near the text origin and
    /// an uninterrupted rectangle of identical tiles through the click. A blank
    /// screen, separator, existing line or simultaneous unrelated edit fails.
    func sharesEmptyRegion(from previous: Self, line: CGRect, click: CGPoint) -> Bool {
        guard region.contains(click), line.minX <= click.x, line.minY <= click.y,
            spansNewText(from: previous, in: line)
        else { return false }
        let width = region.width / CGFloat(columns)
        let height = region.height / CGFloat(rows)
        func column(_ x: CGFloat) -> Int { Int((x - region.minX) / width) }
        func row(_ y: CGFloat) -> Int { Int((y - region.minY) / height) }
        let x = column(click.x)
        let y = row(click.y)
        let last = max(column(line.maxX.nextDown), x)
        guard last < columns, y < rows else { return false }
        let blank = previous.hashes[y * columns + x]
        // Start inside the editor. The edge tile can contain both the border
        // and the start of the text. OCR bounds also move by a few pixels.
        var first = x
        var top = y
        while first > 0, previous.hashes[y * columns + first - 1] == blank { first -= 1 }
        while top > 0, previous.hashes[(top - 1) * columns + x] == blank { top -= 1 }
        let interior = CGRect(
            x: region.minX + CGFloat(first) * width, y: region.minY + CGFloat(top) * height,
            width: CGFloat(columns - first) * width, height: CGFloat(rows - top) * height)
        let dx = line.minX - interior.minX
        let dy = line.minY - interior.minY
        guard first > 0, top > 0, dx >= -min(width, line.width / 4), dx <= 2 * width,
            dy >= -min(height, line.height * 2 / 3), dy <= 2 * height,
            spansNewText(from: previous, in: line.intersection(interior))
        else { return false }
        guard (first...last).allSatisfy({ previous.hashes[(top - 1) * columns + $0] != blank }),
            (top...y).allSatisfy({ previous.hashes[$0 * columns + first - 1] != blank })
        else { return false }
        // A caret can straddle a tile edge just outside the recognized glyphs.
        let padding = min(6, line.height / 3)
        let caret = CGRect(x: line.minX, y: line.minY, width: 0, height: line.height)
            .insetBy(dx: -padding, dy: -padding)
        for r in top...y {
            for c in first...last {
                let i = r * columns + c
                let insideLine =
                    c >= column(line.minX) && c <= column(line.maxX)
                    && r >= row(line.minY) && r <= row(line.maxY)
                if previous.hashes[i] != blank {
                    guard c >= column(caret.minX), c <= column(caret.maxX),
                        r >= row(caret.minY), r <= row(caret.maxY), hashes[i] != previous.hashes[i]
                    else { return false }
                }
                if !insideLine, hashes[i] != blank { return false }
            }
        }
        return true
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
