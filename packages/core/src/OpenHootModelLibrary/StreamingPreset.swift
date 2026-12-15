import Foundation

package enum LiveTextSpeed: Double, Codable, CaseIterable, Sendable {
    case finalOnly = 0
    case quarter = 0.25
    case half = 0.5
    case standard = 1
    case double = 2
    case quadruple = 4
}

/// Audio-time settings for native decoding or revisable previews of the current utterance.
package struct StreamingPreset: Codable, Hashable, Sendable {
    package static let windowedDefault = Self(firstPreviewMs: 1_000, minDecodeIntervalMs: 1_250)
    package let chunkMs: Int32?
    package let lookaheadMs: Int32?
    package let firstPreviewMs: Int32?
    package let minDecodeIntervalMs: Int32?

    enum CodingKeys: String, CodingKey {
        case chunkMs = "chunk_ms"
        case lookaheadMs = "lookahead_ms"
        case firstPreviewMs = "first_preview_ms"
        case minDecodeIntervalMs = "min_decode_interval_ms"
    }

    package init(
        chunkMs: Int32? = nil, lookaheadMs: Int32? = nil,
        firstPreviewMs: Int32? = nil, minDecodeIntervalMs: Int32? = nil
    ) {
        self.chunkMs = chunkMs
        self.lookaheadMs = lookaheadMs
        self.firstPreviewMs = firstPreviewMs
        self.minDecodeIntervalMs = minDecodeIntervalMs
    }

    package var firstPreviewSamples: Int { Int(firstPreviewMs ?? 1_000) * 16_000 / 1_000 }

    /// Budget at most half the incoming audio time for repeat decodes on slower models.
    package func nextPreview(after end: Int, decodeMs: Double) -> Int {
        let intervalMs = max(Double(minDecodeIntervalMs ?? 1_250), 2 * decodeMs)
        return end + Int(ceil(intervalMs * Double(16_000) / 1_000))
    }

    /// Scale continuous intervals directly and keep native chunk/lookahead pairs in the model's menu.
    package func scaled(by speed: LiveTextSpeed, choices: [Self]) -> Self? {
        guard speed != .finalOnly else { return nil }
        guard speed != .standard else { return self }
        func milliseconds(_ value: Int32?) -> Int32? {
            guard let value, value > 0 else { return value }
            return Int32(clamping: Int64(max(1, (Double(value) / speed.rawValue).rounded())))
        }

        var window = self
        if let lookaheadMs {
            let targetChunk = Double(chunkMs ?? 0) / speed.rawValue
            let targetLookahead = Double(lookaheadMs) / speed.rawValue
            func distance(_ choice: Self) -> Double {
                let chunkDelta = Double(choice.chunkMs ?? 0) - targetChunk
                let lookaheadDelta = Double(choice.lookaheadMs ?? 0) - targetLookahead
                return chunkDelta * chunkDelta + lookaheadDelta * lookaheadDelta
            }
            window =
                choices.min { lhs, rhs in
                    let leftDistance = distance(lhs)
                    let rightDistance = distance(rhs)
                    if leftDistance != rightDistance { return leftDistance < rightDistance }
                    // At a midpoint, retain the larger context.
                    return (lhs.lookaheadMs ?? 0, lhs.chunkMs ?? 0) > (rhs.lookaheadMs ?? 0, rhs.chunkMs ?? 0)
                } ?? self
        }
        return Self(
            chunkMs: window.chunkMs, lookaheadMs: window.lookaheadMs,
            firstPreviewMs: milliseconds(firstPreviewMs), minDecodeIntervalMs: milliseconds(minDecodeIntervalMs))
    }
}
