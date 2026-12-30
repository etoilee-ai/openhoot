import CoreMedia
import Foundation
import OpenHootInterface

/// Put the selected microphone and digital playback on their shared host clock. A silent or
/// late input occupies its own channel, so it can never be mistaken for the other source.
struct DictationAudioTracks {
    enum Source: Int { case microphone, system }
    private static let rate = 16_000
    private let origin: CMTime
    private var offset = 0
    private var samples = [[Int16](), [Int16]()]
    private var next = [Int?](repeating: nil, count: 2)

    init(startedAt: CMTime) { origin = startedAt }

    mutating func append(_ data: Data, from source: Source, at time: CMTime) throws -> [Data] {
        try enqueue(data, from: source, at: time)
        return drain(finishing: false)
    }

    /// A meeting queues both tails before deciding which samples are missing.
    mutating func enqueue(_ data: Data, from source: Source, at time: CMTime) throws {
        guard !data.isEmpty, time.isNumeric, data.count.isMultiple(of: 2) else { return }
        let channel = source.rawValue
        var start = Int(CMTimeConvertScale(time - origin, timescale: 16_000, method: .roundHalfAwayFromZero).value)
        // Converted buffers are continuous even when the callback timestamp jitters by a few milliseconds.
        if let expected = next[channel], abs(start - expected) <= Self.rate / 20 { start = expected }
        let position = offset + samples[channel].count
        let missing = start - position
        guard missing <= 5 * Self.rate else {
            throw AudioSourceError(
                message: AppText("录音设备时钟已中断，请重新开始语音输入", "The recording clock was interrupted. Start dictation again."))
        }
        let count = data.count / 2
        guard start + count > position else { return }
        if missing > 0 { samples[channel].append(contentsOf: repeatElement(0, count: missing)) }
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in max(0, -missing)..<count {
                samples[channel].append(bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
            }
        }
        next[channel] = start + count
    }

    mutating func drain(finishing: Bool) -> [Data] {
        let longest = max(samples[0].count, samples[1].count)
        let shortest = min(samples[0].count, samples[1].count)
        // Allow 250 ms of skew before filling the lagging side with silence.
        var available = finishing ? longest : max(shortest, longest - Self.rate / 4)
        let block = Self.rate / 10
        if !finishing { available -= available % block }
        var packets: [Data] = []
        while available > 0 {
            let count = min(available, block)
            var pcm = [Int16](repeating: 0, count: count * 2)
            for channel in samples.indices {
                let used = min(count, samples[channel].count)
                for i in 0..<used { pcm[2 * i + channel] = samples[channel][i] }
                samples[channel].removeFirst(used)
            }
            packets.append(pcm.withUnsafeBytes { Data($0) })
            offset += count
            available -= count
        }
        return packets
    }
}
