import CoreGraphics
import Foundation

/// A short-lived local text pass. Hash every pixel in horizontal bands so
/// a small edit can be recognized without reading the entire window again.
struct SkydiveLiveText: Sendable {
    struct Bands: Sendable {
        private static let rows = 32
        private let width: Int
        private let height: Int
        private let hashes: [Int]

        init?(_ image: CGImage) {
            let stride = image.bytesPerRow
            guard image.bitsPerPixel == 32, image.width > 0, image.height > 0,
                stride >= image.width * 4, let data = image.dataProvider?.data,
                let bytes = CFDataGetBytePtr(data), CFDataGetLength(data) / stride >= image.height
            else { return nil }
            width = image.width
            height = image.height
            var values = [Int]()
            for row in Swift.stride(from: 0, to: height, by: Self.rows) {
                guard !Task.isCancelled else { return nil }
                var hash = Hasher()
                hash.combine(
                    bytes: UnsafeRawBufferPointer(
                        start: bytes.advanced(by: row * stride), count: min(Self.rows, height - row) * stride))
                values.append(hash.finalize())
            }
            hashes = values
        }

        /// Nil means a full pass. A zero rectangle means every band matched.
        func crop(since previous: Self, text: SkydiveWindowText) -> CGRect? {
            guard previous.width == width, previous.height == height, text.size.height > 0 else { return nil }
            let changes = hashes.indices.filter { hashes[$0] != previous.hashes[$0] }
            guard let first = changes.first, let last = changes.last else { return .zero }
            let scale = CGFloat(height) / text.size.height
            let padding = max(Self.rows, Int(ceil(24 * scale)))
            var top = max(0, first * Self.rows - padding)
            var bottom = min(height, (last + 1) * Self.rows + padding)
            // Split only in a gap between old lines. Discard the entire old
            // line when even one of its pixels may have changed.
            let rows = text.labels.sorted { $0.rect.minY < $1.rect.minY }
            for row in rows.reversed() where row.rect.maxY * scale > CGFloat(top) {
                top = min(top, Int(floor(row.rect.minY * scale)))
            }
            for row in rows where row.rect.minY * scale < CGFloat(bottom) {
                bottom = max(bottom, Int(ceil(row.rect.maxY * scale)))
            }
            guard top >= 0, bottom <= height, (bottom - top) * 2 < height else { return nil }
            return CGRect(x: 0, y: top, width: width, height: bottom - top)
        }
    }

    let text: SkydiveWindowText
    let bands: Bands?

    @concurrent static func read(_ frame: SkydiveLiveFrames.Frame, previous: Self?) async throws -> Self {
        let bands = Bands(frame.image)
        try Task.checkCancellation()
        if let previous, previous.text.size == frame.bounds.size, let old = previous.bands,
            let crop = bands?.crop(since: old, text: previous.text)
        {
            if crop.isEmpty { return previous }
            let scale = frame.bounds.height / CGFloat(frame.image.height)
            let height = crop.height * scale
            if let image = frame.image.cropping(to: crop),
                let updated = try? await SkydiveWindowText.read(
                    image: image, size: CGSize(width: frame.bounds.width, height: height), hints: [], confidence: 0.45),
                updated.labels.allSatisfy({
                    (crop.minY == 0 || $0.rect.minY > 1)
                        && (crop.maxY == CGFloat(frame.image.height) || $0.rect.maxY < height - 1)
                })
            {
                let y = crop.minY * scale
                let remainder = previous.text.labels.filter { $0.rect.maxY <= y || $0.rect.minY >= y + height }
                let fresh = updated.labels.map {
                    SkydiveWindowText.Label(text: $0.text, rect: $0.rect.offsetBy(dx: 0, dy: y))
                }
                let labels = (remainder + fresh).sorted { $0.rect.minY < $1.rect.minY }
                return Self(text: .init(size: frame.bounds.size, labels: labels), bands: bands)
            }
        }
        return Self(text: try await SkydiveWindowText.read(frame, hints: []), bands: bands)
    }
}
