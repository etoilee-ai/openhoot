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
    private let cutoff = Mutex<CMTime>(.zero)
    let isMeeting: Bool

    package init(isMeeting: Bool = false) { self.isMeeting = isMeeting }

    package static var now: CMTime { CMClock.hostTimeClock.time }
    var start: CMTime { cutoff.withLock { $0 } }

    func advance() -> CMTime {
        cutoff.withLock {
            $0 = Self.now
            return $0
        }
    }
}

/// Cuts converted PCM into 100 ms frames. A partial frame belongs to the consumer that started it.
package struct PCMFramer {
    private var pending = Data()
    private var pendingSince = CMTime.zero
    private var segmentStart = CMTime.zero

    package mutating func append(_ chunk: MicrophonePCMConverter.Chunk) -> [SampledAudioFrame] {
        guard chunk.segmentStart >= segmentStart else { return [] }
        if chunk.segmentStart != segmentStart {
            pending.removeAll(keepingCapacity: true)
            segmentStart = chunk.segmentStart
        }
        if pending.isEmpty { pendingSince = chunk.sampledAt }
        pending.append(chunk.bytes)
        var frames: [SampledAudioFrame] = []
        while pending.count >= Wire.frameBytes {
            let frame = SampledAudioFrame(
                bytes: pending.prefix(Wire.frameBytes), sampledAt: pendingSince, level: chunk.level)
            frames.append(frame)
            pending.removeFirst(Wire.frameBytes)
            pendingSince = pendingSince + CMTime(value: 1, timescale: 10)
        }
        return frames
    }
}
