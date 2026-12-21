import CoreGraphics
import Foundation
import ImageIO
import OpenHootContracts

/// Estimate translation on the shared workspace only. Require both broad agreement
/// after alignment and an independently consistent center to reject new panels.
enum SkydiveFrameAlignment {
    static func stationaryTargets(
        _ png: Data, pixels: [Int], bounds: CGRect, current: CGImage, points: [CGPoint],
        masks: [CGRect], sharedPixels: [Int], motionTarget: CGPoint? = nil
    ) async -> Bool {
        guard (1...2).contains(points.count) else { return false }
        @Sendable func matched(_ point: CGPoint) async -> Bool {
            await stationaryLabel(
                png, pixels: pixels, bounds: bounds, current: current,
                at: point, masks: masks, sharedPixels: sharedPixels, allowMotion: motionTarget == point)
        }
        if points.count == 1 { return await matched(points[0]) }
        async let start = matched(points[0])
        async let end = matched(points[1])
        let both = await (start, end)
        return both.0 && both.1
    }

    /// A control can pulse at the same point. Compare only the visible patch
    /// centered on the requested click. Never search for a nearby match.
    @concurrent static func stationaryLabel(
        _ png: Data, pixels: [Int], bounds: CGRect, current: CGImage, at point: CGPoint, masks: [CGRect] = [],
        sharedPixels: [Int]? = nil, allowMotion: Bool = false
    ) async -> Bool {
        let shared = sharedPixels ?? pixels
        guard !Task.isCancelled, pixels.count == 4, shared.count == 4,
            shared[2] > 0, shared[3] > 0, bounds.contains(point),
            let source = CGImageSourceCreateWithData(png as CFData, nil),
            let old = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return false }
        let area = CGRect(x: pixels[0], y: pixels[1], width: pixels[2], height: pixels[3])
        let sx = area.width / bounds.width
        let sy = area.height / bounds.height
        let center = CGPoint(x: (point.x - bounds.minX) * sx, y: (point.y - bounds.minY) * sy)
        let patch = CGRect(x: center.x - 24 * sx, y: center.y - 16 * sy, width: 48 * sx, height: 32 * sy).integral
        let full = CGRect(origin: .zero, size: area.size)
        // A two-pixel margin on the compact image can hide more of the
        // workspace than the same margin on our detailed local reference.
        let published = CGRect(x: 0, y: 0, width: shared[2], height: shared[3])
        func visible(_ region: CGRect) -> Bool {
            guard full.contains(region) else { return false }
            guard !masks.isEmpty else { return true }
            func unobscured(in grid: CGRect) -> Bool {
                let x = grid.width / full.width
                let y = grid.height / full.height
                let sample = CGRect(
                    x: region.minX * x, y: (full.height - region.maxY) * y,
                    width: region.width * x, height: region.height * y
                ).integral
                return !masks.contains {
                    SkydiveWorkspaceImage.nativeMask($0, bounds: bounds, content: grid).intersects(sample)
                }
            }
            return unobscured(in: full) && (published == full || unobscured(in: published))
        }
        guard patch.width >= 12, patch.height >= 10, patch.width <= 128, patch.height <= 128
        else { return false }
        let w = Int(patch.width)
        let h = Int(patch.height)
        func render(_ image: CGImage, _ rect: CGRect, size: CGSize) -> [UInt8]? {
            let w = Int(size.width)
            let h = Int(size.height)
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let ok = pixels.withUnsafeMutableBytes { bytes -> Bool in
                guard
                    let bitmap = CGContext(
                        data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { return false }
                bitmap.interpolationQuality = .high
                bitmap.draw(image, in: rect)
                return true
            }
            return ok ? pixels : nil
        }
        // Quartz draws from the lower left. Both grids must be sampled at
        // exactly the reference scale, even on a Retina display.
        func samples(_ region: CGRect, size: CGSize? = nil) -> ([UInt8], [UInt8])? {
            let size = size ?? region.size
            let scale = CGAffineTransform(scaleX: size.width / region.width, y: size.height / region.height)
            let rect = full.offsetBy(dx: -region.minX, dy: region.maxY - full.height)
            guard visible(region),
                let original = old.cropping(to: region.offsetBy(dx: area.minX, dy: area.minY)),
                let before = render(original, CGRect(origin: .zero, size: size), size: size),
                let after = render(current, rect.applying(scale), size: size)
            else { return nil }
            return (before, after)
        }
        guard let (before, after) = samples(patch) else { return false }
        // An icon may have a low-contrast center and animated surroundings.
        // Only expand the comparison when the click patch itself is stable.
        // Sample all four sides in one pass, inside the same masking boundary.
        func anchoredIcon() -> Bool {
            let outer = patch.insetBy(dx: -patch.width, dy: -patch.height)
            guard !Task.isCancelled, let (a, b) = samples(outer) else { return false }
            if stationaryIcon(a, b, width: w * 3, height: h * 3) { return true }
            // Only a hover or the destination of a single drag can follow
            // local motion. A click and a drag origin still need fixed detail.
            guard allowMotion, let (first, second) = samples(outer, size: CGSize(width: width, height: height)),
                detailedCenter(first), detailedCenter(second)
            else { return false }
            return littleChange(first, second) || matches(first, second, local: true)
        }
        var horizontal = 0
        var vertical = 0
        for i in 0..<(w * h) {
            let p = i * 4
            for c in p..<(p + 3) where abs(Int(before[c]) - Int(after[c])) > 28 {
                return centeredDetail(before, after, width: w, height: h) || anchoredIcon()
            }
            let x = i % w
            let y = i / w
            guard (w / 6..<(w - w / 6)).contains(x), (h / 6..<(h - h / 6)).contains(y) else { continue }
            func edge(_ offset: Int) -> Bool {
                let old = Int(before[p + 1]) - Int(before[p + 1 - offset])
                let new = Int(after[p + 1]) - Int(after[p + 1 - offset])
                return abs(old) >= 64 && abs(new) >= 64 && old.signum() == new.signum()
            }
            if edge(4) { horizontal += 1 }
            if edge(w * 4) { vertical += 1 }
        }
        if (horizontal >= 4 && vertical >= 4) || centeredDetail(before, after, width: w, height: h) { return true }
        // A lightly textured fill can change under a fixed label. Widen only
        // within the same fill tolerance used to trace the enclosing row.
        let seed = (h / 2 * w + w / 2) * 4
        for i in stride(from: 0, to: before.count, by: 4) {
            for c in 0..<3
            where abs(Int(before[i + c]) - Int(before[seed + c])) > fillTolerance
                || abs(Int(after[i + c]) - Int(after[seed + c])) > fillTolerance
            { return anchoredIcon() }
        }
        let band = patch.insetBy(dx: -4 * patch.width, dy: -1.5 * patch.height).integral.intersection(full)
        guard !Task.isCancelled, let (a, b) = samples(band) else { return false }
        return stationaryRow(
            a, b, width: Int(band.width), height: Int(band.height),
            x: Int(center.x - band.minX), y: Int(center.y - band.minY))
    }

    /// Look for registered detail surrounding the point, never the closest
    /// matching object. Small highlights outside the center can flicker.
    /// Require an unchanged center and aligned edges on every side.
    private static func stationaryIcon(_ a: [UInt8], _ b: [UInt8], width: Int, height: Int) -> Bool {
        func agrees(_ i: Int) -> Bool {
            for c in i..<(i + 3) where abs(Int(a[c]) - Int(b[c])) > 28 { return false }
            return true
        }
        var changed = 0
        let w = width / 3
        let h = height / 3
        var low = 255
        var high = 0
        for y in h..<(2 * h) {
            for x in w..<(2 * w) {
                let i = 4 * (y * width + x)
                if !agrees(i) {
                    changed += 1
                    if changed * 20 > w * h || (abs(x - width / 2) <= 2 && abs(y - height / 2) <= 2) {
                        return false
                    }
                } else {
                    low = min(low, Int(a[i + 1]))
                    high = max(high, Int(a[i + 1]))
                }
            }
        }
        guard high - low >= 48 else { return false }
        // A stable object can have a single straight line at its center.
        // Require two-dimensional detail within the larger unchanged patch.
        if changed == 0 {
            var xEdges = 0
            var yEdges = 0
            for p in 0..<(width * height) {
                let i = p * 4
                guard agrees(i) else { break }
                if p % width != 0, abs(Int(a[i + 1]) - Int(a[i - 3])) >= 48 { xEdges += 1 }
                if p >= width, abs(Int(a[i + 1]) - Int(a[i + 1 - width * 4])) >= 48 { yEdges += 1 }
                if p == width * height - 1, min(xEdges, yEdges) >= 8 { return true }
            }
        }
        // Follow rays from the center. The first strong edge in either
        // sample must be at the same offset, with the same polarity.
        var votes = 0
        var rays = 0
        func anchored(step: Int, across: Int, extent: Int, span: Int) -> Bool {
            var matches = 0
            for line in -span...span {
                var i = 4 * (height / 2 * width + width / 2) + line * across
                for _ in 1..<extent {
                    let j = i + step
                    let da = Int(a[j + 1]) - Int(a[i + 1])
                    let db = Int(b[j + 1]) - Int(b[i + 1])
                    if max(abs(da), abs(db)) >= 48 {
                        if min(abs(da), abs(db)) >= 36, da.signum() == db.signum(), agrees(i), agrees(j) {
                            matches += 1
                        }
                        break
                    }
                    i = j
                }
            }
            let count = 2 * span + 1
            rays += count
            votes += matches
            return matches >= 4 && matches * 4 >= count
        }
        let row = width * 4
        for sign in [-1, 1] {
            guard anchored(step: 4 * sign, across: row, extent: width / 2, span: h / 3),
                anchored(step: row * sign, across: 4, extent: height / 2, span: w / 3)
            else { return false }
        }
        return votes * 2 > rays
    }

    private static let fillTolerance = 10

    /// A matching fill alone is never sufficient. Trace the band containing
    /// the actual point and require matching borders and interior lettering.
    private static func stationaryRow(_ a: [UInt8], _ b: [UInt8], width: Int, height: Int, x: Int, y: Int) -> Bool {
        func offset(_ col: Int, _ row: Int) -> Int { (row * width + col) * 4 }
        let seed = offset(x, y)
        func extent(_ pixels: [UInt8]) -> CGRect? {
            func filled(_ col: Int, _ row: Int) -> Bool {
                let i = offset(col, row)
                return (0..<3).allSatisfy { abs(Int(pixels[i + $0]) - Int(pixels[seed + $0])) <= fillTolerance }
            }
            var top = y
            var bottom = y
            while top > 0 && filled(x, top - 1) { top -= 1 }
            while bottom < height - 1 && filled(x, bottom + 1) { bottom += 1 }
            guard top > 0, bottom < height - 1, bottom - top >= 10 else { return nil }
            func connected(_ col: Int) -> Bool { filled(col, top + 2) && filled(col, bottom - 2) }
            var left = x
            var right = x
            while left > 0 && connected(left - 1) { left -= 1 }
            while right < width - 1 && connected(right + 1) { right += 1 }
            guard left > 0, right < width - 1, right - left > bottom - top else { return nil }
            return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        }
        guard let rect = extent(a), extent(b) == rect else { return false }
        var horizontal = 0
        var vertical = 0
        for row in Int(rect.minY) + 2..<Int(rect.maxY) - 2 {
            for col in Int(rect.minX) + 2..<Int(rect.maxX) - 2 {
                let i = offset(col, row)
                for c in i..<(i + 3) where abs(Int(a[c]) - Int(b[c])) > 28 { return false }
                func edge(_ stride: Int) -> Bool {
                    let u = Int(a[i + 1]) - Int(a[i + 1 - stride])
                    let v = Int(b[i + 1]) - Int(b[i + 1 - stride])
                    return min(abs(u), abs(v)) >= 48 && u.signum() == v.signum()
                }
                if edge(4) { horizontal += 1 }
                if edge(width * 4) { vertical += 1 }
            }
        }
        return horizontal >= 8 && vertical >= 8
    }

    /// Test the original size and modest scaling around the fixed center.
    /// Require two-dimensional detail, matching colors, and strong correlation
    /// across the whole patch. A single flat edge or a translated label fails.
    private static func centeredDetail(_ before: [UInt8], _ after: [UInt8], width: Int, height: Int) -> Bool {
        func distinctive(_ pixels: [UInt8], channel: Int) -> Bool {
            var edges = [Int](repeating: 0, count: 4)
            for y in height / 6..<(height - height / 6) {
                for x in width / 6..<(width - width / 6) {
                    let i = (y * width + x) * 4 + channel
                    let dx = Int(pixels[i + 4]) - Int(pixels[i - 4])
                    let dy = Int(pixels[i + width * 4]) - Int(pixels[i - width * 4])
                    if abs(dx) >= 48 { edges[dx > 0 ? 0 : 1] += 1 }
                    if abs(dy) >= 48 { edges[dy > 0 ? 2 : 3] += 1 }
                }
            }
            return edges.allSatisfy { $0 >= 4 }
        }
        func sharedDetail(_ channel: Int) -> Bool {
            distinctive(before, channel: channel) && distinctive(after, channel: channel)
        }
        let cx = Double(width - 1) * 0.5
        let cy = Double(height - 1) * 0.5
        // Cubic interpolation keeps thin strokes distinct when a small
        // glyph expands. Linear interpolation blurs them a second time.
        func cubic(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ t: Double) -> Double {
            let c1 = 0.5 * (c - a)
            let c2 = a - 2.5 * b + 2 * c - 0.5 * d
            let c3 = 0.5 * (d - a) + 1.5 * (b - c)
            return ((c3 * t + c2) * t + c1) * t + b
        }
        func matches(_ large: [UInt8], _ small: [UInt8], scale: Double, detail: Int = 1) -> Bool {
            var a = 0.0
            var b = 0.0
            var aa = 0.0
            var bb = 0.0
            var ab = 0.0
            var error = 0.0
            for y in 0..<height {
                let py = cy + (Double(y) - cy) * scale
                // At scale 1 the last row and column are exact endpoints.
                let row = min(Int(py), height - 2)
                let fy = py - Double(row)
                for x in 0..<width {
                    let px = cx + (Double(x) - cx) * scale
                    let column = min(Int(px), width - 2)
                    let fx = px - Double(column)
                    let i = (y * width + x) * 4
                    for channel in 0..<3 {
                        func line(_ y: Int) -> Double {
                            let p = (min(height - 1, max(0, y)) * width + column) * 4 + channel
                            let left = column > 0 ? p - 4 : p
                            let right = column + 2 < width ? p + 8 : p + 4
                            return cubic(
                                Double(small[left]), Double(small[p]), Double(small[p + 4]), Double(small[right]), fx)
                        }
                        let first = Double(large[i + channel])
                        let second =
                            scale == 1
                            ? Double(small[i + channel])
                            : cubic(line(row - 1), line(row), line(row + 1), line(row + 2), fy)
                        let difference = abs(first - second)
                        guard difference <= (detail == 1 ? 64 : 40) else { return false }
                        error += difference
                        if channel == detail {
                            a += first
                            b += second
                            aa += first * first
                            bb += second * second
                            ab += first * second
                        }
                    }
                }
            }
            let n = Double(width * height)
            let varianceA = aa - a * a / n
            let varianceB = bb - b * b / n
            return error <= n * 3 * 20 && min(varianceA, varianceB) >= n * 400
                && ab - a * b / n >= 0.96 * sqrt(varianceA * varianceB)
        }
        // A moving background can trip the strict pixel check while the
        // label stays fixed. Rescaling first would displace its sharp edges.
        let green = sharedDetail(1)
        if green && matches(before, after, scale: 1) { return true }
        // A tinted control can pulse in green while retaining a sharply
        // defined label in red or blue. Require exact registration with a
        // tighter per-channel bound. Do not combine this with scaling.
        for channel in [0, 2] where sharedDetail(channel) {
            if matches(before, after, scale: 1, detail: channel) { return true }
        }
        guard green else { return false }
        // A 2.5% increment moves an edge 20 pixels from the center by half
        // a pixel. Bound the size ratio to 1.5 in both directions.
        for step in 1...20 {
            guard !Task.isCancelled else { return false }
            let scale = 1 / (1 + Double(step) * 0.025)
            if matches(before, after, scale: scale) || matches(after, before, scale: scale) { return true }
        }
        return false
    }

    /// Local comparison data for one authorized crop. The grid excludes
    /// the coordinate rulers and is never sent across the helper boundary.
    struct Grid: Sendable {
        fileprivate let pixels: [UInt8]

        init?(_ image: CGImage, content: CGRect) {
            guard let crop = image.cropping(to: content), let pixels = grid(crop) else { return nil }
            self.pixels = pixels
        }

        @concurrent func translates(to next: Self) async -> Bool {
            !Task.isCancelled && matches(pixels, next.pixels)
        }

        @concurrent func continues(to next: Self) async -> Bool {
            !Task.isCancelled && continuous(pixels, next.pixels)
        }

        // A long decision may span many small animations. Accept accumulated
        // peripheral motion only when both recent views still agree with the
        // original scene and their incremental difference is small.
        @concurrent func supportsSteering(via prior: Self?, to next: Self) async -> Bool {
            guard !Task.isCancelled else { return false }
            if let prior, Track.sameScene(pixels, prior.pixels), Track.sameScene(pixels, next.pixels),
                littleChange(prior.pixels, next.pixels)
            {
                return true
            }
            return continuous(pixels, next.pixels)
        }
    }

    @concurrent static func supportsForecast(_ old: SkydiveActionPreview, _ new: SkydiveActionPreview) async -> Bool {
        guard let rect = old.pixelBounds, rect == new.pixelBounds, rect.count == 4,
            let before = grid(old.png, rect), !Task.isCancelled,
            let after = grid(new.png, rect)
        else { return false }
        return continuous(before, after)
    }

    private static func continuous(_ before: [UInt8], _ after: [UInt8]) -> Bool {
        littleChange(before, after) || matches(before, after)
    }

    private static func detailedCenter(_ grid: [UInt8]) -> Bool {
        var horizontal = 0
        var vertical = 0
        for y in height / 3..<(height * 2 / 3) {
            for x in width / 3..<(width * 2 / 3) {
                let i = (y * width + x) * 4 + 1
                if abs(Int(grid[i]) - Int(grid[i - 4])) >= 32 { horizontal += 1 }
                if abs(Int(grid[i]) - Int(grid[i - 4 * width])) >= 32 { vertical += 1 }
            }
        }
        return min(horizontal, vertical) >= 8
    }

    private static func littleChange(_ before: [UInt8], _ after: [UInt8]) -> Bool {
        // Fine motion distributed across many tiles can change most hashes.
        // Admit it only if both the center and the whole grid remain close.
        let delta = differences(before, after, tolerance: 24)
        let area = width * height
        return delta.changed * 20 <= area && delta.center * 100 <= area
    }

    private static let width = 64
    private static let height = 48

    private static func grid(_ png: Data, _ rect: [Int]) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let crop = image.cropping(to: CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3]))
        else { return nil }
        return grid(crop)
    }

    private static func grid(_ crop: CGImage) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { bytes in
            guard
                let bitmap = CGContext(
                    data: bytes.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return nil }
            bitmap.interpolationQuality = .high
            bitmap.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return Array(bytes)
        }
    }

    /// A sequence of small changes can cover more distance than a single
    /// registration. Keep only timestamps and the most recent comparison.
    /// Never bridge a dropped interval or an image that wasn't sampled.
    struct Track: Sendable {
        private var origin: String?
        private var last: [UInt8]?
        private var times: [ContinuousClock.Instant] = []
        static let maxGap = Duration.milliseconds(250)

        init(id: String, baseline: Grid?) {
            origin = baseline == nil ? nil : id
            last = baseline?.pixels
        }

        fileprivate mutating func record(_ current: [UInt8], at time: ContinuousClock.Instant) {
            defer { last = current }
            let gap = times.last.map { time <= $0 || time - $0 > Self.maxGap } ?? false
            if gap || last.map({ !Self.neighbors($0, current) }) == true {
                times.removeAll()
                origin = nil
            }
            times.append(time)
        }

        fileprivate static func sameScene(_ old: [UInt8], _ new: [UInt8]) -> Bool {
            // At stream cadence peripheral animation is expected. A central
            // obstruction or a cut must not be mistaken for continuous motion.
            let delta = differences(old, new, tolerance: 36)
            let area = width * height
            return delta.changed * 5 <= area && delta.center * 16 <= area
        }

        private static func neighbors(_ old: [UInt8], _ new: [UInt8]) -> Bool {
            sameScene(old, new) || matches(old, new)
        }

        @concurrent func connects(
            from id: String, sample: ContinuousClock.Instant? = nil, to next: Grid, at end: ContinuousClock.Instant
        ) async -> Bool {
            guard !Task.isCancelled, let last, times.count >= 2, let time = times.last,
                end >= time, end - time <= Self.maxGap
            else { return false }
            if let sample {
                guard times.contains(sample) else { return false }
            } else {
                guard id == origin else { return false }
            }
            return Self.neighbors(last, next.pixels)
        }
    }

    /// A hold owns this history. A transition can only shorten that hold.
    /// Compare consecutive stream frames to distinguish a camera pan from a
    /// new surface. Require a second view or a stream heartbeat to rule out flashes.
    struct Monitor: Sendable {
        var track: Track?
        private var previous: [UInt8]?
        private var pending: [UInt8]?
        var verifying: Bool { pending != nil }
        private(set) var interrupted = false

        @concurrent func reading(_ frame: SkydiveLiveFrames.Frame, document: CGRect?) async -> Self {
            let image: CGImage?
            if let document {
                image = SkydiveWorkspaceImage.documentCrop(frame, bounds: document)?.0
            } else {
                image = frame.image
            }
            guard let image, let current = grid(image), !Task.isCancelled else { return Self() }
            var next = self
            next.track?.record(current, at: frame.capturedAt)
            next.compare(current)
            return next
        }

        private mutating func compare(_ current: [UInt8]) {
            defer { previous = current }
            guard let previous else { return }
            if let pending {
                // Keep the original baseline through intermediate frames.
                // A return to it cancels the candidate. A settled new view wins.
                if !Self.cut(pending, current) {
                    self.pending = nil
                } else if !Self.cut(previous, current) {
                    interrupted = true
                    self.pending = nil
                }
            } else if Self.cut(previous, current) {
                pending = previous
            }
        }

        private static func cut(_ old: [UInt8], _ new: [UInt8]) -> Bool {
            let (changed, center) = differences(old, new, tolerance: 48)
            let area = width * height
            let panel = center * 6 > area && (changed - center) * 8 < area
            let replacement = changed * 2 > area && center * 8 > area
            return (panel || replacement) && !matches(old, new)
        }
    }

    private static func differences(_ old: [UInt8], _ new: [UInt8], tolerance: Int) -> (changed: Int, center: Int) {
        var changed = 0
        var center = 0
        for pixel in 0..<(width * height) {
            let i = pixel * 4
            guard
                abs(Int(old[i]) - Int(new[i])) > tolerance
                    || abs(Int(old[i + 1]) - Int(new[i + 1])) > tolerance
                    || abs(Int(old[i + 2]) - Int(new[i + 2])) > tolerance
            else { continue }
            changed += 1
            if (width / 4..<width * 3 / 4).contains(pixel % width),
                (height / 4..<height * 3 / 4).contains(pixel / width)
            {
                center += 1
            }
        }
        return (changed, center)
    }

    private static func matches(_ old: [UInt8], _ new: [UInt8], local: Bool = false) -> Bool {
        // Search within a fifth of the viewport or a twelfth of a local patch. Select a shift on a sparse grid,
        // then test the entire overlap, including pixels outside the search grid.
        let dx = width / (local ? 12 : 5)
        let dy = height / (local ? 12 : 5)
        func agrees(_ i: Int, _ offset: Int) -> Bool {
            let a = i * 4
            let b = (i + offset) * 4
            return abs(Int(old[a]) - Int(new[b])) <= 32
                && abs(Int(old[a + 1]) - Int(new[b + 1])) <= 32
                && abs(Int(old[a + 2]) - Int(new[b + 2])) <= 32
        }
        let samples = stride(from: dy, to: height - dy, by: 2).flatMap { y in
            stride(from: dx, to: width - dx, by: 2).map { y * width + $0 }
        }
        func score(_ offset: Int) -> Int {
            var count = 0
            for i in samples where agrees(i, offset) { count += 1 }
            return count
        }
        let stationary = score(0)
        var best = (x: 0, y: 0, count: stationary)
        for y in -dy...dy {
            for x in -dx...dx {
                let n = score(y * width + x)
                if n > best.count { best = (x, y, n) }
            }
        }
        // A small translation can fix most of the mismatches on a detailed
        // target without changing a twelfth of the entire patch. Still require
        // a clear gain and strong agreement throughout the full overlap.
        let gain = best.count - stationary
        let localized =
            local && gain >= 12 && gain * 3 >= samples.count - stationary && best.count * 10 >= samples.count * 9
        guard best.count * 5 >= samples.count * 4, gain >= samples.count / 12 || localized else { return false }
        var disagreements = 0
        var central = 0
        for y in max(0, -best.y)..<min(height, height - best.y) {
            for x in max(0, -best.x)..<min(width, width - best.x) {
                if agrees(y * width + x, best.y * width + best.x) { continue }
                disagreements += 1
                if abs(x + best.x - width / 2) < width / 4 && abs(y + best.y - height / 2) < height / 4 { central += 1 }
            }
        }
        let overlap = (width - abs(best.x)) * (height - abs(best.y))
        return disagreements * 5 <= overlap && central * 20 <= width * height
    }
}
