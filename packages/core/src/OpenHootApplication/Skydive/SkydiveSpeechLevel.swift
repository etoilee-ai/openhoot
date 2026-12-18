import Foundation

/// An acoustic cue for a recognizer endpoint. Level alone cannot identify a speaker.
struct SkydiveSpeechLevel {
    private static let blockMS = 20
    private static let samplesPerBlock = 16 * blockMS
    private static let capacity = 60_000 / blockMS
    private var energies = [Int64](repeating: 0, count: capacity)
    private var completed = 0
    private var partialCount = 0
    private var partialEnergy: Int64 = 0
    var milliseconds: Double { Double(completed * Self.samplesPerBlock + partialCount) / 16 }

    /// The recognizer accepts whole little-endian PCM16 samples at 16 kHz.
    /// Packets can split a block. Keep only accumulated energy across calls.
    mutating func push(_ pcm: Data) {
        guard pcm.count.isMultiple(of: 2) else { return }
        pcm.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < bytes.count {
                let count = min(Self.samplesPerBlock - partialCount, (bytes.count - offset) / 2)
                let end = offset + 2 * count
                var sum = partialEnergy
                while offset < end {
                    let raw = bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                    let sample = Int64(Int16(littleEndian: raw))
                    sum += sample * sample
                    offset += 2
                }
                partialCount += count
                partialEnergy = sum
                if partialCount == Self.samplesPerBlock {
                    energies[completed % Self.capacity] = partialEnergy
                    completed += 1
                    partialCount = 0
                    partialEnergy = 0
                }
            }
        }
    }

    /// Approximate active RMS in dBFS. Only use complete blocks inside the
    /// endpoint, so a loud neighboring phrase cannot affect a delayed result.
    func level(in rangeMS: Range<Double>?) -> Double? {
        let ms = Double(Self.blockMS)
        guard let rangeMS, rangeMS.lowerBound >= 0, rangeMS.upperBound > rangeMS.lowerBound,
            rangeMS.upperBound <= Double(completed) * ms + Double(partialCount) / 16,
            let first = Int(exactly: (rangeMS.lowerBound / ms).rounded(.up)),
            let end = Int(exactly: (rangeMS.upperBound / ms).rounded(.down)),
            first >= completed - Self.capacity, end <= completed, end - first >= 3
        else { return nil }

        // A single impulse can straddle two blocks. Use the third strongest
        // block as the reference and exclude quiet tails over 20 dB below it.
        let sorted = (first..<end).map { energies[$0 % Self.capacity] }.sorted(by: >)
        let reference = sorted[2]
        guard reference > 0 else { return nil }
        let activeCount = sorted.prefix { $0 > reference / 100 }.count
        let typical = sorted[max(2, activeCount / 2)]
        let meanSquare = Double(typical) / Double(Self.samplesPerBlock)
        return 10 * log10(meanSquare / (32_768.0 * 32_768.0))
    }
}
