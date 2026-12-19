import CoreGraphics
import Foundation
import ImageIO
import OpenHootContracts

/// Estimate translation on the shared workspace only. Require both broad agreement
/// after alignment and an independently consistent center to reject new panels.
enum SkydiveFrameAlignment {
    /// The exact tile test also detects a pulsing fill. Only tolerate small
    /// channel changes around a distinctive stationary mark. Never search for
    /// a nearby match, move the click or match a flat background or border.
    @concurrent static func stationaryLabel(
        _ png: Data, pixels: [Int], bounds: CGRect, current: CGImage, at point: CGPoint
    ) async -> Bool {
        guard !Task.isCancelled, pixels.count == 4, bounds.contains(point),
            let source = CGImageSourceCreateWithData(png as CFData, nil),
            let old = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return false }
        let area = CGRect(x: pixels[0], y: pixels[1], width: pixels[2], height: pixels[3])
        let sx = area.width / bounds.width
        let sy = area.height / bounds.height
        let center = CGPoint(x: (point.x - bounds.minX) * sx, y: (point.y - bounds.minY) * sy)
        let patch = CGRect(x: center.x - 24 * sx, y: center.y - 16 * sy, width: 48 * sx, height: 32 * sy).integral
        let full = CGRect(origin: .zero, size: area.size)
        guard full.contains(patch), patch.width >= 12, patch.height >= 10, patch.width <= 128, patch.height <= 128,
            let original = old.cropping(to: patch.offsetBy(dx: area.minX, dy: area.minY))
        else { return false }
        let w = Int(patch.width)
        let h = Int(patch.height)
        func render(_ image: CGImage, _ rect: CGRect) -> [UInt8]? {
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
        // exactly the published scale, even on a Retina display.
        guard let before = render(original, CGRect(origin: .zero, size: patch.size)),
            let after = render(current, full.offsetBy(dx: -patch.minX, dy: patch.maxY - full.height))
        else { return false }
        var horizontal = 0
        var vertical = 0
        for i in 0..<(w * h) {
            let p = i * 4
            for c in p..<(p + 3) where abs(Int(before[c]) - Int(after[c])) > 28 { return false }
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
        return horizontal >= 4 && vertical >= 4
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

    private static func matches(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        // Search within a fifth of the viewport. Select a shift on a sparse grid,
        // then test the entire overlap, including pixels outside the search grid.
        let dx = width / 5
        let dy = height / 5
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
        guard best.count * 5 >= samples.count * 4, best.count - stationary >= samples.count / 12 else { return false }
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
