import CoreMedia
import Foundation
import Synchronization

/// Wire PCM and the host time of the first input buffer used to assemble the frame.
package struct SampledAudioFrame: Sendable {
    package let bytes: Data
    package let sampledAt: CMTime
    /// The waveform meter reading when the source delivered this frame.
    package let level: Float
}

/// Shared by the logical capture and its native callbacks, including callbacks from a replaced tap.
package final class AudioSampleBoundary: Sendable {
    struct Segment: Sendable {
        let start: CMTime
        let voiceSession: Bool
    }
    private let cutoff = Mutex(Segment(start: .zero, voiceSession: false))

    package init() {}

    package static var now: CMTime { CMClock.hostTimeClock.time }
    var segment: Segment { cutoff.withLock { $0 } }
    var start: CMTime { segment.start }

    func advance(voiceSession: Bool = false) -> CMTime {
        cutoff.withLock {
            $0 = Segment(start: Self.now, voiceSession: voiceSession)
            return $0.start
        }
    }
}

/// Short packets keep voice interruptions responsive. Dictation and reply
/// listeners use their existing cadence. Never move a partial packet across a handoff.
package struct PCMFramer {
    private var pending = Data()
    private var pendingSince = CMTime.zero
    private var segmentStart = CMTime.zero

    package mutating func append(_ chunk: MicrophonePCMConverter.Chunk, voiceSession: Bool = false)
        -> [SampledAudioFrame]
    {
        guard chunk.segmentStart >= segmentStart else { return [] }
        if chunk.segmentStart != segmentStart {
            pending.removeAll(keepingCapacity: true)
            segmentStart = chunk.segmentStart
        }
        if pending.isEmpty { pendingSince = chunk.sampledAt }
        pending.append(chunk.bytes)
        var frames: [SampledAudioFrame] = []
        let bytes = voiceSession ? Wire.voiceFrameBytes : Wire.frameBytes
        let duration = CMTime(value: Int64(bytes), timescale: Int32(Wire.bytesPerSecond))
        while pending.count >= bytes {
            let frame = SampledAudioFrame(
                bytes: pending.prefix(bytes), sampledAt: pendingSince, level: chunk.level)
            frames.append(frame)
            pending.removeFirst(bytes)
            pendingSince = pendingSince + duration
        }
        return frames
    }
}
