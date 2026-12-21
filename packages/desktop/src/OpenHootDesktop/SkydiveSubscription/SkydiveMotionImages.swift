import Accelerate
import Foundation
import ImageIO
import OpenHootContracts

/// A transport-only representation of already authorized control frames.
/// Local frame comparisons and coordinate bindings keep their original PNGs.
struct SkydiveMotionImages: Sendable {
    private struct Prepared {
        let url: String
        let image: CGImage
        let sourceWidth: Int
        let sourceHeight: Int
    }

    private struct Frame: Sendable {
        enum Use { case single, earlier, current }

        let text: String
        let url: String

        init?(_ message: [String: Any]) {
            guard message.count == 2, message["role"] as? String == "user",
                let parts = message["content"] as? [[String: String]], parts.count == 2,
                parts[0].count == 2, parts[0]["type"] == "input_text", let text = parts[0]["text"],
                parts[1].count == 2, parts[1]["type"] == "input_image", let url = parts[1]["image_url"]
            else { return nil }
            self.text = text
            self.url = url
        }

        func message(_ image: String, hint: String? = nil) -> [String: any Sendable] {
            [
                "role": "user",
                "content": [
                    ["type": "input_text", "text": (hint.map { $0 + "\n" } ?? "") + text],
                    ["type": "input_image", "image_url": image],
                ],
            ]
        }

        func compressed(_ use: Use) throws -> Prepared? {
            try Task.checkCancellation()
            let prefix = "data:image/png;base64,"
            // Explicit workspace previews may span multiple transport chunks.
            // Neither member of a motion pair gets the larger allowance.
            let limit = use == .single ? SkydiveRequest.maximumWorkspaceBytes : SkydiveRequest.screenshotChunkBytes
            guard url.hasPrefix(prefix), url.utf8.count <= prefix.utf8.count + (limit + 2) / 3 * 4,
                let png = Data(base64Encoded: String(url.dropFirst(prefix.count))), png.count <= limit,
                let source = CGImageSourceCreateWithData(png as CFData, nil),
                CGImageSourceGetType(source) as String? == "public.png", CGImageSourceGetCount(source) == 1,
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...1280).contains(width),
                let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...1280).contains(height)
            else { throw SkydiveCodexIssue.isolation }
            let shrink = use == .earlier && max(width, height) > 384
            let image: CGImage?
            if shrink {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 384,
                ]
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            } else {
                image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            }
            try Task.checkCancellation()
            guard let image, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
                throw SkydiveCodexIssue.isolation
            }
            if use == .single {
                // Avoid flattening transparency, rotating a tagged image, or
                // converting high-depth input. Workspace renders are opaque RGB.
                guard image.width == width, image.height == height, image.bitsPerComponent == 8,
                    image.colorSpace?.model == .rgb, [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo),
                    (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1
                else { return nil }
            }
            let output = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)
            else { return nil }
            let quality =
                switch use {
                case .single: 0.94
                case .earlier: 0.80
                case .current: 0.90
                }
            CGImageDestinationAddImage(
                writer, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(writer), output.length > 0 else { return nil }
            // Lossy transfer must save at least one fifth of the PNG.
            if use == .single && output.length * 5 > png.count * 4 { return nil }
            let keepOriginal = !shrink && output.length >= png.count
            guard keepOriginal || output.length <= limit else { return nil }
            let resolved = keepOriginal ? url : "data:image/jpeg;base64," + (output as Data).base64EncodedString()
            return Prepared(url: resolved, image: image, sourceWidth: width, sourceHeight: height)
        }
    }

    private let before: Frame?
    private let current: Frame
    var isPair: Bool { before != nil }

    init?(_ input: Any?) {
        guard let messages = input as? [[String: Any]], (1...2).contains(messages.count),
            let last = messages.last, let current = Frame(last)
        else { return nil }
        if messages.count == 2 {
            guard let before = Frame(messages[0]) else { return nil }
            self.before = before
        } else {
            // Skip ImageIO and the off-actor handoff for small single frames.
            guard current.url.utf8.count >= "data:image/png;base64,".utf8.count + (64 * 1024 + 2) / 3 * 4
            else { return nil }
            before = nil
        }
        self.current = current
    }

    @concurrent func messages() async throws -> [[String: any Sendable]] {
        guard let before else {
            let image = try current.compressed(.single)
            try Task.checkCancellation()
            return [current.message(image?.url ?? current.url)]
        }
        // Never substitute the older view for an invalid current frame.
        if let latest = try current.compressed(.current), let old = try? before.compressed(.earlier) {
            try Task.checkCancellation()
            let hint = before.url == current.url ? nil : Self.motion(from: old, to: latest)
            try Task.checkCancellation()
            return [before.message(old.url), current.message(latest.url, hint: hint)]
        }
        try Task.checkCancellation()
        return [
            current.message(current.url, hint: "Only the current image is attached. The previous frame is unavailable.")
        ]
    }

    private struct Patch {
        let x: Int
        let y: Int
        let samples: [Float]
    }

    // Keep at most one high-contrast patch per cell. This bounds comparisons
    // independently of Retina resolution and prevents a single icon from dominating.
    private static func patches(_ image: CGImage, width: Int, height: Int) -> [Patch] {
        guard
            let bitmap = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
            let buffer = bitmap.data
        else { return [] }
        bitmap.interpolationQuality = .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        defer { withExtendedLifetime(bitmap) {} }
        let pixels = buffer.assumingMemoryBound(to: UInt8.self)
        // Borders, rulers and toolbars can supply more exact matches than all
        // moving content together. Sample the interior on a denser grid instead.
        let columns = (width / 8)..<(width * 7 / 8)
        let rows = (height / 8)..<(height * 7 / 8)
        let step = 5
        var result = [Patch]()
        for row in stride(from: rows.lowerBound, to: rows.upperBound, by: step) {
            for col in stride(from: columns.lowerBound, to: columns.upperBound, by: step) {
                var peak = 0
                var contrast = 24
                for y in row..<min(row + step, rows.upperBound) {
                    for x in col..<min(col + step, columns.upperBound) {
                        let i = y * width + x
                        let score = min(
                            abs(Int(pixels[i + 1]) - Int(pixels[i - 1])),
                            abs(Int(pixels[i + width]) - Int(pixels[i - width])))
                        if score > contrast {
                            contrast = score
                            peak = i
                        }
                    }
                }
                guard peak > 0 else { continue }
                var samples = [Float]()
                samples.reserveCapacity(49)
                for dy in -3...3 {
                    for dx in -3...3 { samples.append(Float(pixels[peak + dy * width + dx])) }
                }
                result.append(Patch(x: peak % width, y: peak / width, samples: samples))
            }
        }
        return result
    }

    private struct Match {
        let x: Int
        let y: Int
        let dx: Int
        let dy: Int

        var magnitude: Int { max(abs(dx), abs(dy)) }
    }

    private struct Nearest {
        var index = -1
        var best = Float.infinity
        var second = Float.infinity

        mutating func consider(_ candidate: Int, distance: Float) {
            if distance < best {
                second = best
                best = distance
                index = candidate
            } else if distance < second {
                second = distance
            }
        }

        // Reject both bad matches and equally plausible repeated textures.
        var unique: Bool { best < 49 * 18 * 18 && best < second * 0.5 }
    }

    private static func motion(from old: Prepared, to latest: Prepared) -> String? {
        guard old.sourceWidth == latest.sourceWidth, old.sourceHeight == latest.sourceHeight else { return nil }
        let side = max(old.sourceWidth, old.sourceHeight)
        let width = old.sourceWidth * min(144, side) / side
        let height = old.sourceHeight * min(144, side) / side
        guard min(width, height) >= 48 else { return nil }
        let before = patches(old.image, width: width, height: height)
        let now = patches(latest.image, width: width, height: height)
        guard min(before.count, now.count) >= 6 else { return nil }
        var forward = Array(repeating: Nearest(), count: before.count)
        var backward = Array(repeating: Nearest(), count: now.count)
        for (i, a) in before.enumerated() {
            for (j, b) in now.enumerated() {
                var distance: Float = 0
                vDSP_distancesq(a.samples, 1, b.samples, 1, &distance, 49)
                forward[i].consider(j, distance: distance)
                backward[j].consider(i, distance: distance)
            }
        }
        let matches = forward.enumerated().compactMap { i, nearest -> Match? in
            let j = nearest.index
            guard nearest.unique, backward[j].unique, backward[j].index == i else { return nil }
            let a = before[i]
            let b = now[j]
            return Match(x: b.x, y: b.y, dx: b.x - a.x, dy: b.y - a.y)
        }
        // Only use a dominant shift supported by landmarks across the view.
        // Smaller coherent motions are reported relative to that shift.
        func consensus(_ candidates: [Match], local: Bool) -> [Match] {
            var largest = [Match]()
            for anchor in candidates {
                // Perspective changes the size of a shift across the view.
                // A local cluster still needs tight agreement.
                let tolerance = local ? 1 : max(1, anchor.magnitude / 2)
                let group = candidates.filter {
                    abs($0.dx - anchor.dx) <= tolerance && abs($0.dy - anchor.dy) <= tolerance
                        && (!local || (abs($0.x - anchor.x) <= width / 6 && abs($0.y - anchor.y) <= height / 6))
                }
                if group.count > largest.count { largest = group }
                if largest.count == candidates.count { break }
            }
            return largest
        }
        let dominant = consensus(matches, local: false)
        guard dominant.count >= 6, dominant.count * 2 > matches.count,
            Set(dominant.map { ($0.y < height / 2 ? 0 : 2) + ($0.x < width / 2 ? 0 : 1) }).count >= 3
        else { return nil }
        func median(_ group: [Match], _ key: KeyPath<Match, Int>) -> Int {
            group.map { $0[keyPath: key] }.sorted()[group.count / 2]
        }
        func percent(_ x: Int, _ y: Int) -> String {
            "(\(Int((Double(x * 100) / Double(width)).rounded())),\(Int((Double(y * 100) / Double(height)).rounded())))"
        }
        let dx = median(dominant, \.dx)
        let dy = median(dominant, \.dy)
        // Fixed overlays and differences on the scale of the pan itself are
        // weak evidence for independent motion. Leave those to the images.
        let drift = max(1, abs(dx), abs(dy))
        let moving = matches.filter { $0.magnitude >= 2 && max(abs($0.dx - dx), abs($0.dy - dy)) > drift }
        let local = consensus(moving, local: true)
        guard abs(dx) >= 2 || abs(dy) >= 2 || local.count >= 3 else { return nil }
        var hint = "Estimated frame displacement (% width,height, +right,+down). Dominant \(percent(dx, dy))."
        if local.count >= 3 {
            let at = percent(median(local, \.x), median(local, \.y))
            let relative = percent(median(local, \.dx) - dx, median(local, \.dy) - dy)
            hint += " Local near \(at) now moved \(relative) relative to dominant."
        }
        return hint
    }
}
