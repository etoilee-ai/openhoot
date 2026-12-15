@preconcurrency import AVFoundation
import Foundation

/// Owned by one tap, including its late callbacks. The converter is made from delivered buffers,
/// never a hardware format read before Bluetooth finished negotiating its sample rate.
package final class MicrophonePCMConverter: @unchecked Sendable {
    private let boundary: AudioSampleBoundary
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var segmentStart = CMTime.zero

    init(boundary: AudioSampleBoundary) { self.boundary = boundary }

    package struct Chunk: Sendable {
        package let bytes: Data
        package let level: Float
        let sampledAt: CMTime
        let segmentStart: CMTime
    }

    package func convert(_ buffer: AVAudioPCMBuffer, sampledAt: CMTime) throws -> Chunk? {
        lock.lock()
        defer { lock.unlock() }
        guard buffer.frameLength > 0 else { return nil }
        guard sampledAt.isNumeric else { throw AudioInputError.unavailable }
        let cutoff = boundary.start
        // Drop a whole native buffer if its first sample predates the handoff.
        guard sampledAt >= cutoff else { return nil }
        let format = buffer.format
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioInputError.unavailable
        }
        if segmentStart != cutoff || converter?.inputFormat != format {
            // The resampler can retain input samples even after it returned output.
            converter = AVAudioConverter(from: format, to: Wire.format)
            segmentStart = cutoff
        }
        guard let converter else { throw AudioInputError.unavailable }
        let capacity = Double(buffer.frameLength) * Wire.sampleRate / format.sampleRate + 32
        guard capacity < Double(UInt32.max),
            let output = AVAudioPCMBuffer(
                pcmFormat: Wire.format, frameCapacity: AVAudioFrameCount(capacity))
        else { throw AudioInputError.unavailable }
        nonisolated(unsafe) var consumed = false
        nonisolated(unsafe) let source = buffer
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return source
        }
        guard failure == nil, status != .error else { throw AudioInputError.unavailable }
        guard output.frameLength > 0, let samples = output.int16ChannelData?[0] else { return nil }
        let count = Int(output.frameLength)
        return Chunk(
            bytes: Data(bytes: samples, count: count * 2),
            level: LevelMeter.normalized(
                rms: LevelMeter.rms(UnsafeBufferPointer(start: samples, count: count))),
            sampledAt: sampledAt, segmentStart: segmentStart)
    }
}
