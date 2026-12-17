import CoreGraphics
import Foundation
import ImageIO
import OpenHootConnectorContracts

/// Local evidence only. An uncertain result is not permission to repeat a wheel event.
enum ScrollFeedback: Equatable, Sendable {
    case moved, opposite, unconfirmed

    func annotate(_ result: LocalToolOutput) -> LocalToolOutput {
        let message: String
        switch self {
        case .moved:
            VoiceDiagnostics.record("scroll_moved", tool: "gesture")
            message = "Scroll moved in the requested direction. Check whether the goal is visible."
        case .opposite:
            VoiceDiagnostics.record("scroll_opposite", tool: "gesture")
            message = "Content moved opposite to the requested direction. Reassess the scroll target."
        case .unconfirmed:
            VoiceDiagnostics.record("scroll_unconfirmed", tool: "gesture")
            message = "Scroll movement unconfirmed. Check the intended pane before continuing. Do not repeat blindly."
        }
        return .init(
            data: Data((message + "\n").utf8) + result.data, pictures: result.pictures, outcome: result.outcome)
    }

    static func compare(before: Data, after: Data, at: CGPoint, lines: Int32) -> Self {
        guard lines != 0, (0...1).contains(at.x), (0...1).contains(at.y), before != after,
            let first = Frame(before), let last = Frame(after), first.size == last.size
        else { return .unconfirmed }

        // A fixed header can hide most source patches after a scroll. In that case
        // match the newly visible patches back to the old image without capturing again.
        // Near a pane edge the outer columns can be on a stationary
        // neighbor. Retry closer to the wheel using the very same images.
        let span = first.width / 8
        for dx in [span, max(12, span / 2)] {
            if let shift = displacement(from: first, to: last, at: at, dx: dx) {
                return (shift < 0) == (lines < 0) ? .moved : .opposite
            }
            if let reverse = displacement(from: last, to: first, at: at, dx: dx) {
                return (reverse > 0) == (lines < 0) ? .moved : .opposite
            }
            if span == 12 { break }
        }
        return .unconfirmed
    }

    private static func displacement(from first: Frame, to last: Frame, at: CGPoint, dx: Int) -> Int? {
        // Sample the pane under the pointer, not a different scrollable area of the window.
        let dy = first.height / 8
        let x = min(max(Int(at.x * CGFloat(first.width)), dx + 6), first.width - dx - 6)
        let y = min(max(Int(at.y * CGFloat(first.height)), 2 * dy + 6), first.height - 2 * dy - 6)
        var votes: [(x: Int, y: Int, shift: Int)] = []
        var textured: [Int] = []
        for row in -2...2 {
            for column in -1...1 {
                let left = x + column * dx - 6
                let top = y + row * dy - 6
                guard first.textured(left, top) else { continue }
                textured.append(top)
                if let shift = first.displacement(to: last, x: left, y: top) {
                    votes.append((left, top, shift))
                }
            }
        }
        guard votes.count >= 4 else { return nil }
        let shift = votes.map(\.shift).sorted()[votes.count / 2]
        let consistent = votes.filter { abs($0.shift - shift) <= 1 }
        // Only direction is reported. Edge patches can match a different row
        // once their actual destination is clipped out of the frame.
        let aligned = votes.filter { ($0.shift < 0) == (shift < 0) }
        // Compare against patches that remain within the sampled pane. The leading
        // rows may have scrolled under a fixed header even on a tall display.
        let overlap = (y - 2 * dy - 6)...(y + 2 * dy - 6)
        let visible = textured.filter { overlap.contains($0 + shift) }
        guard consistent.count >= 4, consistent.count * 3 >= visible.count * 2,
            consistent.count * 5 >= textured.count * 2,
            consistent.count * 3 >= votes.count * 2, aligned.count * 5 >= votes.count * 4,
            Set(consistent.map(\.x)).count >= 2, Set(consistent.map(\.y)).count >= 2,
            dx == first.width / 8 || consistent.contains(where: { $0.x == x - 6 })
        else { return nil }
        // Pixel rows run from the top down. Negative wheel lines move the content up.
        return shift
    }

    private struct Frame {
        let size: CGSize
        let width: Int
        let height: Int
        let pixels: [UInt8]

        init?(_ data: Data) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                CGImageSourceGetStatus(source) == .statusComplete,
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return nil }
            size = CGSize(width: image.width, height: image.height)
            let fitted = WindowPictures.fitted(width: image.width, height: image.height, limit: 384)
            guard fitted.width >= 96, fitted.height >= 96 else { return nil }
            width = fitted.width
            height = fitted.height
            var bytes = [UInt8](repeating: 0, count: width * height)
            let drawn = bytes.withUnsafeMutableBytes { buffer in
                guard
                    let context = CGContext(
                        data: buffer.baseAddress, width: fitted.width, height: fitted.height, bitsPerComponent: 8,
                        bytesPerRow: fitted.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
                else { return false }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: fitted.width, height: fitted.height))
                return true
            }
            guard drawn, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
            pixels = bytes
        }

        func textured(_ x: Int, _ y: Int) -> Bool {
            var edges = 0
            for row in y..<(y + 11) {
                let start = row * width + x
                for i in start..<(start + 12) where abs(Int(pixels[i]) - Int(pixels[i + width])) > 12 {
                    edges += 1
                }
            }
            return edges >= 16
        }

        /// Match a 12×12 patch vertically. Reject noise, a stationary match, or
        /// a second plausible position (e.g. identical rows in a list).
        func displacement(to next: Frame, x: Int, y: Int) -> Int? {
            let low = max(-height / 2, -y)
            let high = min(height / 2, height - y - 12)
            let scores = (low...high).map { offset in
                let delta = offset * width
                var sum = 0
                for row in y..<(y + 12) {
                    let start = row * width + x
                    for i in start..<(start + 12) {
                        sum += abs(Int(pixels[i]) - Int(next.pixels[i + delta]))
                    }
                }
                return sum
            }
            guard let best = scores.indices.min(by: { scores[$0] < scores[$1] }),
                abs(best + low) >= 2, scores[best] < 144 * 18, scores[best] * 2 < scores[-low],
                let other = scores.indices.filter({ abs($0 - best) > 1 }).map({ scores[$0] }).min(),
                scores[best] + 144 * 2 < other, scores[best] * 5 < other * 4
            else { return nil }
            return best + low
        }
    }
}
