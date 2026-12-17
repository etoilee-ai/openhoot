@preconcurrency import AVFoundation
import CoreAudio
import OpenHootAudioTap
import OpenHootInterface

/// Owns the engine, tap, observer and stopped-engine cache on the microphone queue.
final class TappedMicrophone {
    private let stoppedEngine = StoppedMicrophoneEngine()
    private var engine: AVAudioEngine?
    private var installed: (device: AudioInputDevice, format: AVAudioFormat)?
    private var routeObserver: NSObjectProtocol?
    private var tapInstalled = false

    func isHealthy(on device: AudioInputDevice) -> Bool {
        guard let engine, let installed, installed.device.uid == device.uid else { return false }
        return engine.isRunning && engine.inputNode.inputFormat(forBus: 0) == installed.format
    }

    func discardStoppedEngine() { stoppedEngine.discard() }

    func start(
        on selected: AudioInputDevice, boundary: AudioSampleBoundary,
        onChunk: @escaping @Sendable (MicrophonePCMConverter.Chunk) -> Void,
        onConfigurationChange: @escaping @Sendable () -> Void, onInputError: @escaping @Sendable () -> Void
    ) throws -> AVAudioFormat {
        let reused = stoppedEngine.take(for: selected) { engine in
            guard let unit = engine.inputNode.audioUnit else { return false }
            var id = AudioDeviceID()
            var size = UInt32(MemoryLayout.size(ofValue: id))
            return AudioUnitGetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, &size
            ) == noErr && id == selected.objectID
        }
        let engine = reused ?? AVAudioEngine()
        self.engine = engine
        // Observe before device selection/start: negotiation can stop the engine during startup.
        routeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in onConfigurationChange() }
        let input = engine.inputNode
        if reused == nil {
            guard let unit = input.audioUnit else {
                throw AudioInputError.selectionFailed(kAudio_ParamError)
            }
            var id = selected.objectID
            let status = AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            guard status == noErr else { throw AudioInputError.selectionFailed(status) }
        }
        let converter = MicrophonePCMConverter(boundary: boundary)
        let tap: AVAudioNodeTapBlock = { buffer, time in
            do {
                guard time.isHostTimeValid else { throw AudioInputError.unavailable }
                let sampledAt = CMClockMakeHostTimeFromSystemUnits(time.hostTime)
                if let chunk = try converter.convert(buffer, sampledAt: sampledAt) { onChunk(chunk) }
            } catch {
                onInputError()
            }
        }
        do {
            let installedFormat = try Self.installRecordingTap(
                on: input, frameDuration: boundary.frameDuration, block: tap)
            tapInstalled = true
            try engine.start()
            installed = (selected, installedFormat)
            return installedFormat
        } catch {
            throw AudioSourceError(
                error,
                message: AppText(
                    "麦克风打不开：\(error.localizedDescription)",
                    "Cannot open the microphone: \(error.localizedDescription)"))
        }
    }

    static func recordingFormat(for input: AVAudioInputNode) throws -> AVAudioFormat {
        // The hardware scope is authoritative; the output bus may still cache the old device rate.
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioInputError.unavailable
        }
        return format
    }

    @discardableResult
    static func installRecordingTap(
        on input: AVAudioInputNode, frameDuration: AudioFrameDuration = .standard,
        block: @escaping AVAudioNodeTapBlock
    ) throws -> AVAudioFormat {
        let format = try recordingFormat(for: input)
        // nil retains the stale output format and can fail at engine.start (-10868).
        // Applying the hardware format fixes that mismatch. If hardware changes again,
        // the Objective-C boundary contains AVFAudio's exception so recovery can rebuild.
        var failure: NSError?
        let bufferSize = tapBufferSize(for: frameDuration, sampleRate: format.sampleRate)
        guard OpenHootInstallMicrophoneTap(input, format, bufferSize, block, &failure) else {
            throw failure ?? NSError(domain: "OpenHootAudioTap", code: 1)
        }
        return format
    }

    /// AVAudioEngine may deliver larger buffers than requested. The PCM framer handles either.
    static func tapBufferSize(for duration: AudioFrameDuration, sampleRate: Double) -> AVAudioFrameCount {
        guard duration == .skydive else { return 4_800 }
        let requested = (sampleRate * Double(duration.rawValue) / 1000).rounded()
        return AVAudioFrameCount(min(Double(AVAudioFrameCount.max), max(1, requested)))
    }

    func stop(reuse: Bool) {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
        if tapInstalled { engine?.inputNode.removeTap(onBus: 0) }
        tapInstalled = false
        if let engine {
            engine.stop()
            if reuse, let installed {
                stoppedEngine.store(engine, device: installed.device, format: installed.format)
            } else {
                StoppedMicrophoneEngine.retire(engine)
            }
        }
        engine = nil
        installed = nil
    }
}
