import AVFoundation
import Testing

@testable import OpenHootDesktop

struct MicrophoneFormatTests {
    @Test func onlySkydiveRequestsShorterNativeBuffers() {
        #expect(Wire.frameBytes == 3200)
        for (rate, frames) in [(24_000.0, 480), (44_100.0, 882), (48_000.0, 960)] {
            #expect(TappedMicrophone.tapBufferSize(for: .standard, sampleRate: rate) == 4800)
            #expect(TappedMicrophone.tapBufferSize(for: .skydive, sampleRate: rate) == AVAudioFrameCount(frames))
        }
    }

    @Test(arguments: [24_000.0, 44_100.0], [AudioFrameDuration.standard, .skydive])
    func tapRefreshesCachedOutputAfterARouteChange(rate: Double, duration: AudioFrameDuration) throws {
        // Manual rendering never opens a physical microphone. Reproduce a format change between
        // availability validation and tap installation, while output still caches the old rate.
        let engine = AVAudioEngine()
        let cached = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let hardware = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: cached, maximumFrameCount: 4_800)
        let input = engine.inputNode
        #expect(input.setManualRenderingInputPCMFormat(cached) { _ in nil })
        engine.connect(input, to: engine.mainMixerNode, format: cached)
        engine.disconnectNodeOutput(input)
        let beforeChange = try TappedMicrophone.recordingFormat(for: input)
        #expect(beforeChange.sampleRate == 48_000)
        #expect(input.setManualRenderingInputPCMFormat(hardware) { _ in nil })
        #expect(input.inputFormat(forBus: 0).sampleRate == rate)
        #expect(input.outputFormat(forBus: 0).sampleRate == 48_000)

        let applied = try TappedMicrophone.installRecordingTap(on: input, frameDuration: duration) { _, _ in }
        defer { input.removeTap(onBus: 0) }
        // Hardware capture requires matching formats; manual rendering alone would allow
        // this mismatch and hide the -10868 failure seen when starting the real device.
        #expect(applied.sampleRate == rate)
        #expect(input.inputFormat(forBus: 0).sampleRate == rate)
        #expect(input.outputFormat(forBus: 0).sampleRate == rate)
    }

    @Test func avfAudioTapExceptionBecomesARecoverableSwiftError() throws {
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: Wire.format, maximumFrameCount: 4_800)
        let input = engine.inputNode
        #expect(input.setManualRenderingInputPCMFormat(Wire.format) { _ in nil })
        try TappedMicrophone.installRecordingTap(on: input) { _, _ in }
        defer { input.removeTap(onBus: 0) }
        // A duplicate tap deterministically raises NSException without opening a microphone.
        // The same native boundary contains hardware-format races in production.
        #expect(throws: (any Error).self) {
            try TappedMicrophone.installRecordingTap(on: input) { _, _ in }
        }
    }

    @Test(arguments: [24_000.0, 44_100.0, 48_000.0], [AVAudioChannelCount(1), 2])
    func deliveredAudioBecomesSixteenKilohertzMonoPCM(rate: Double, channels: AVAudioChannelCount)
        throws
    {
        let converter = MicrophonePCMConverter(boundary: AudioSampleBoundary())
        try assertWireAudio(converter, rate: rate, channels: channels)
    }

    @Test func converterFollowsDeliveredFormatChangesWithoutWaitingForNotifications() throws {
        let converter = MicrophonePCMConverter(boundary: AudioSampleBoundary())
        for rate in [48_000.0, 24_000.0, 44_100.0, 48_000.0] {
            try assertWireAudio(converter, rate: rate, channels: 1)
        }
    }

    @Test func emptyBufferDoesNotProduceAudio() throws {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: Wire.format, frameCapacity: 1))
        let converter = MicrophonePCMConverter(boundary: AudioSampleBoundary())
        #expect(try converter.convert(buffer, sampledAt: .zero) == nil)
    }

    @Test(arguments: [16_000.0, 24_000.0, 48_000.0])
    func bluetoothCaptureBuffersPreserveTheSamePCMAndMeterAsTheTap(rate: Double) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let frames = Int(rate / 10)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(frames)))
        pcm.frameLength = pcm.frameCapacity
        let values = try #require(pcm.floatChannelData?[0])
        for index in 0..<frames { values[index] = Float(index % 23) / 64 }
        // Simulate a capture clock with a different epoch: its zero is "now" on the host clock.
        let sampledAt = AudioSampleBoundary.now
        let clock = try CMTimebase(sourceClock: CMClock.hostTimeClock)
        try clock.setRateAndAnchorTime(rate: 1, anchorTime: .zero, referenceTime: sampledAt)
        let samples = try CMSampleBuffer(
            dataBuffer: nil, formatDescription: format.formatDescription, numSamples: frames,
            sampleTimings: [
                .init(
                    duration: CMTime(value: 1, timescale: Int32(rate)),
                    presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            ],
            sampleSizes: [MemoryLayout<Float>.size])
        try samples.setDataBuffer(fromAudioBufferList: pcm.audioBufferList)

        let boundary = AudioSampleBoundary()
        let tap = MicrophonePCMConverter(boundary: boundary)
        let expected = try #require(try tap.convert(pcm, sampledAt: sampledAt))
        let bluetooth = MicrophonePCMConverter(boundary: boundary)
        let chunk = try #require(try CaptureSessionMicrophone.convert(samples, clock: clock, using: bluetooth))
        #expect(!chunk.bytes.isEmpty && chunk.level > 0)
        #expect(chunk.bytes == expected.bytes)
        #expect(chunk.level == expected.level)
        #expect(chunk.sampledAt == sampledAt)
        _ = boundary.advance()
        #expect(try CaptureSessionMicrophone.convert(samples, clock: clock, using: bluetooth) == nil)
        #expect(throws: AudioInputError.unavailable) {
            try CaptureSessionMicrophone.convert(samples, clock: nil, using: bluetooth)
        }
    }

    @Test(arguments: [24_000.0, 44_100.0, 48_000.0])
    func handoffDoesNotCarryResamplerHistoryIntoTheNextCapture(rate: Double) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 10)))
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData?[0])
        let count = Int(buffer.frameLength)
        samples.update(repeating: 0.75, count: count)
        let boundary = AudioSampleBoundary()
        let live = MicrophonePCMConverter(boundary: boundary)
        let old = try #require(try live.convert(buffer, sampledAt: .zero))
        #expect(old.level > 0)

        let start = boundary.advance()
        samples.update(repeating: 0, count: count)
        let next = try #require(try live.convert(buffer, sampledAt: start))
        let fresh = MicrophonePCMConverter(boundary: boundary)
        let expected = try #require(try fresh.convert(buffer, sampledAt: start))
        #expect(!next.bytes.isEmpty)
        #expect(next.bytes == expected.bytes)
        #expect(next.bytes.allSatisfy { $0 == 0 })
    }

    @Test func stoppedEngineSurvivesRepeatedCapturesAndIsReplacedWhenTheRouteChanges() throws {
        let cache = StoppedMicrophoneEngine()
        let device = AudioInputDevice(uid: "headset", objectID: 1, name: "Headset")
        let engine = AVAudioEngine()
        let rate24 = try #require(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: rate24, maximumFrameCount: 4_800)
        let input = engine.inputNode
        #expect(input.setManualRenderingInputPCMFormat(rate24) { _ in nil })
        engine.connect(input, to: engine.mainMixerNode, format: rate24)
        for _ in 0..<50 {
            let format = try TappedMicrophone.installRecordingTap(on: input) { _, _ in }
            try engine.start()
            input.removeTap(onBus: 0)
            engine.stop()
            cache.store(engine, device: device, format: format)
            #expect(!engine.isRunning)
            #expect(cache.take(for: device, stillSelected: { _ in true }) === engine)
        }
        cache.store(engine, device: device, format: rate24)
        #expect(cache.take(for: device, stillSelected: { _ in false }) == nil)
        cache.store(engine, device: device, format: rate24)
        let other = AudioInputDevice(uid: "other", objectID: 2, name: "Other")
        #expect(cache.take(for: other, stillSelected: { _ in true }) == nil)
        cache.store(engine, device: device, format: rate24)
        engine.disconnectNodeOutput(input)
        let rate48 = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        #expect(input.setManualRenderingInputPCMFormat(rate48) { _ in nil })
        #expect(cache.take(for: device, stillSelected: { _ in true }) == nil)
    }

    @Test func aSilent24kHzMicrophoneTriggersRecoveryThroughTheWireConverter() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_400))
        buffer.frameLength = buffer.frameCapacity
        try #require(buffer.floatChannelData)[0].update(repeating: 0, count: 2_400)
        let converter = MicrophonePCMConverter(boundary: AudioSampleBoundary())
        var framer = PCMFramer()
        var recovery = MicrophoneRecovery()
        let generation = recovery.replaceEngine()
        var actions: [MicrophoneRecovery.SilenceAction] = []
        for _ in 0..<21 {
            let chunk = try #require(try converter.convert(buffer, sampledAt: .zero))
            for frame in framer.append(chunk) {
                actions.append(recovery.delivered(frame.bytes, generation: generation))
            }
        }
        #expect(actions.firstIndex(of: .rebuild) == 19)
    }

    private func assertWireAudio(
        _ converter: MicrophonePCMConverter, rate: Double, channels: AVAudioChannelCount
    ) throws {
        let format = try #require(
            AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 10)))
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData)
        for channel in 0..<Int(channels) {
            for index in 0..<Int(buffer.frameLength) {
                samples[channel][index] = 0.25 * sin(2 * .pi * 200 * Float(index) / Float(rate))
            }
        }
        var framer = PCMFramer()
        var frames: [Data] = []
        for _ in 0..<10 {
            let chunk = try #require(try converter.convert(buffer, sampledAt: .zero))
            #expect(chunk.level > 0)
            frames += framer.append(chunk).map(\.bytes)
        }
        #expect((9...10).contains(frames.count))  // Converter priming may retain a partial frame.
        #expect(frames.allSatisfy { $0.count == 3_200 })
        let lastFrame = try #require(frames.last)
        let values = lastFrame.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        // A 200 Hz tone has 20 rising zero crossings per 100 ms at the 16 kHz wire rate.
        let crossings = zip(values, values.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
        #expect((19...21).contains(crossings))
        #expect((7_500...8_800).contains(Int(values.max() ?? 0)))
    }
}
