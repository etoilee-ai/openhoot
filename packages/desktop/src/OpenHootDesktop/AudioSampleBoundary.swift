import CoreMedia
import Foundation
import Synchronization

/// Fixed for one microphone reservation, including listener changes and route recovery.
package enum AudioFrameDuration: Int, Sendable {
    case standard = 100
    case skydive = 20

    var bytes: Int { Int(Wire.sampleRate) * rawValue / 1000 * MemoryLayout<Int16>.size }
    var time: CMTime { CMTime(value: Int64(rawValue), timescale: 1000) }
}

/// Wire PCM and the host time of the first input buffer used to assemble the frame.
package struct SampledAudioFrame: Sendable {
    package let bytes: Data
    package let sampledAt: CMTime
    /// The waveform meter reading when the source delivered this frame.
    package let level: Float
    /// A native buffer may span multiple wire frames. Never route its tail to a new listener.
    let segmentStart: CMTime
}

/// Shared by the logical capture and its native callbacks, including callbacks from a replaced tap.
package final class AudioSampleBoundary: Sendable {
    private let cutoff = Mutex<CMTime>(.zero)
    let frameDuration: AudioFrameDuration

    package init(frameDuration: AudioFrameDuration = .standard) {
        self.frameDuration = frameDuration
    }

    package static var now: CMTime { CMClock.hostTimeClock.time }
    var start: CMTime { cutoff.withLock { $0 } }

    func advance() -> CMTime {
        cutoff.withLock {
            $0 = Self.now
            return $0
        }
    }
}

/// Frame times follow the sample clock. A partial frame belongs to the consumer that started it.
package struct PCMFramer {
    private let frameBytes: Int
    private let interval: CMTime
    private var pending = Data()
    private var pendingSince = CMTime.zero
    private var segmentStart = CMTime.zero

    package init(frameDuration: AudioFrameDuration = .standard) {
        frameBytes = frameDuration.bytes
        interval = frameDuration.time
    }

    package mutating func append(_ chunk: MicrophonePCMConverter.Chunk) -> [SampledAudioFrame] {
        guard chunk.segmentStart >= segmentStart else { return [] }
        if chunk.segmentStart != segmentStart {
            pending.removeAll(keepingCapacity: true)
            segmentStart = chunk.segmentStart
        }
        if pending.isEmpty { pendingSince = chunk.sampledAt }
        pending.append(chunk.bytes)
        var frames: [SampledAudioFrame] = []
        while pending.count >= frameBytes {
            let frame = SampledAudioFrame(
                bytes: pending.prefix(frameBytes), sampledAt: pendingSince, level: chunk.level,
                segmentStart: segmentStart)
            frames.append(frame)
            pending.removeFirst(frameBytes)
            pendingSince = pendingSince + interval
        }
        return frames
    }
}
