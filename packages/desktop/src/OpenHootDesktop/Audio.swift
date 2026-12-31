@preconcurrency import AVFoundation
import Foundation
import OpenHootContracts
import OpenHootInterface
import OpenHootTelemetry
import Synchronization

/// 16 kHz mono s16le, the contract's audio format.
package enum Wire {
    package static let sampleRate = 16_000.0
    package static let frameBytes = 3_200  // 100 ms
    package static let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)!
}

/// What the waveform draws, written by the audio thread and read by the display: the loudness, 0...1,
/// and the latest samples at the wire rate, which the waveform turns into a spectrum.
package final class LevelMeter: @unchecked Sendable {
    /// One spectrum's worth: 128 ms at the wire rate.
    package static let windowSize = 2048

    package init() {}
    private let lock = NSLock()
    private var value: Float = 0
    private var samples = [Float](repeating: 0, count: windowSize)
    private var next = 0
    private var beats: [Float] = []
    private var beatCount = 0
    private var beatSum: Float = 0
    private var beatSamples = 0

    /// The loudness of each 60 ms of sound, however the microphone groups its samples.
    package static let beatSize = 960
    private static let beatsKept = 8

    /// How many beats there have been, and the loudness, 0...1, of the latest ones, oldest first.
    package var latestBeats: (count: Int, levels: [Float]) {
        lock.withLock { (beatCount, beats) }
    }

    package var level: Float {
        lock.withLock { value }
    }

    /// The latest `windowSize` samples, oldest first.
    package var window: [Float] {
        lock.withLock { Array(samples[next...] + samples[..<next]) }
    }

    /// `pcm` is in the wire format: 16 kHz mono s16le.
    package func record(_ pcm: Data, level: Float) {
        lock.withLock {
            value = level
            pcm.withUnsafeBytes { raw in
                for offset in stride(from: 0, to: raw.count - 1, by: 2) {
                    let sample = raw.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                    samples[next] = Float(Int16(littleEndian: sample)) / 32_768
                    beatSum += samples[next] * samples[next]
                    beatSamples += 1
                    if beatSamples == Self.beatSize { endBeat() }
                    next = (next + 1) % Self.windowSize
                }
            }
        }
    }

    private func endBeat() {
        beats.append(Self.normalized(rms: (beatSum / Float(beatSamples)).squareRoot()))
        if beats.count > Self.beatsKept { beats.removeFirst() }
        beatCount += 1
        beatSum = 0
        beatSamples = 0
    }

    package func silence() {
        lock.withLock {
            value = 0
            beats = []
            beatSum = 0
            beatSamples = 0
            samples = [Float](repeating: 0, count: Self.windowSize)
            next = 0
        }
    }

    /// Quiet-room noise sits near -60 dBFS and close speech peaks near -10 dBFS on the built-in microphone.
    package static func normalized(rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        let decibels = 20 * log10(rms)
        return min(1, max(0, (decibels + 50) / 40))
    }

    package static func rms(_ samples: UnsafeBufferPointer<Int16>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples {
            let value = Float(sample) / 32_768
            sum += value * value
        }
        return (sum / Float(samples.count)).squareRoot()
    }
}

package protocol AudioSource: Sendable {
    /// True while the user has never been asked: `authorize` will then show the system prompt.
    var needsPermissionPrompt: Bool { get }
    /// Whether the user allows this source; may show the system prompt.
    func authorize() async -> Bool
    func start(
        boundary: AudioSampleBoundary, onFrame: @escaping @Sendable (SampledAudioFrame) -> Void,
        onFailure: @escaping @Sendable (AudioSourceError) -> Void,
        meter: LevelMeter) throws
    func stop()
}

package struct AudioSourceError: LocalizedError, AppTextError, Equatable {
    /// Native errors may only supply display text.
    package let reason: AudioInputError?
    package let message: AppText

    package init(reason: AudioInputError? = nil, message: AppText) {
        self.reason = reason
        self.message = message
    }

    package init(_ error: any Error, message: AppText? = nil) {
        reason = (error as? Self)?.reason ?? error as? AudioInputError
        self.message = message ?? AppText(error: error)
    }

    package var errorDescription: String? { message.text }
}

/// The selected microphone, converted to the wire format. Callers never wait for it:
/// all engine work runs on the `AudioEngineQueue`, and failures arrive through `onFailure`.
package final class MicrophoneSource: AudioSource, @unchecked Sendable {
    /// Shared by every source, so one source's teardown finishes before another's start begins (the
    /// draft listener and a capture take the microphone over from each other).
    private static let engineQueue = DispatchQueue(label: "openhoot.microphone")

    private let log: any RuntimeLogging
    private let selectedDeviceUID: @Sendable () -> String
    private let work: AudioEngineQueue
    private var queue: DispatchQueue { work.queue }

    package init(
        log: any RuntimeLogging = DisabledRuntimeLog(),
        selectedDeviceUID: @escaping @Sendable () -> String = { AppPreferences.microphoneUID() }
    ) {
        self.log = log
        self.selectedDeviceUID = selectedDeviceUID
        work = AudioEngineQueue(queue: Self.engineQueue) {
            log.record(
                .audioEngineRebuilt, level: .error, code: .audioEngineStartFailed,
                ["outcome": "failed"])
        }
    }
    private let tappedInput = TappedMicrophone()
    private var backend: MicrophoneBackend?
    private var framer = PCMFramer()
    private var sampleBoundary = AudioSampleBoundary()
    private var onFrame: (@Sendable (SampledAudioFrame) -> Void)?
    /// The caller's capture this queue is serving; failures are reported to it.
    private var capture = 0
    private var meter: LevelMeter?
    private var deviceObservation: AudioInputObservation?
    private var deviceUID = ""
    private var inputFormat: AVAudioFormat?
    private var recovery = MicrophoneRecovery()
    private let meetingTap = Mutex<Int?>(nil)
    private var captureGeneration = 0
    private var forcedRebuild = false
    private var hasStarted = false

    package var needsPermissionPrompt: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
    }

    /// How the device of the running capture is connected (`built_in`, `usb`, …), for analytics.
    /// Read without waiting for the microphone queue.
    package var transport: String? { transportLock.withLock { currentTransport } }
    /// A device change or engine rebuild during a capture; the App counts it in the core.
    package var onAudioEvent: (@Sendable (CaptureAudioEvent) -> Void)?
    private let transportLock = NSLock()
    private var currentTransport: String?
    private var selectedTransport: String? {
        get { transport }
        set { transportLock.withLock { currentTransport = newValue } }
    }

    package func authorize() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// Returns at once and never throws: failures, including an unavailable selection, arrive
    /// through `onFailure`.
    package func start(
        boundary: AudioSampleBoundary, onFrame: @escaping @Sendable (SampledAudioFrame) -> Void,
        onFailure: @escaping @Sendable (AudioSourceError) -> Void,
        meter: LevelMeter
    ) throws {
        guard let capture = work.begin(onFailure: onFailure) else { return }
        work.async {
            guard self.work.isActive(capture) else { return }
            self.startSource(capture: capture, boundary: boundary, onFrame: onFrame, meter: meter)
        }
    }

    /// Returns at once; the engine stops on the microphone queue. The queued work keeps this source
    /// alive, so a caller that drops it right after `stop()` still gets its engine torn down.
    package func stop() {
        guard work.end() else { return }
        work.async { self.stopSource() }
    }

    private func startSource(
        capture: Int, boundary: AudioSampleBoundary,
        onFrame: @escaping @Sendable (SampledAudioFrame) -> Void, meter: LevelMeter
    ) {
        stopSource()
        self.capture = capture
        sampleBoundary = boundary
        deviceUID = selectedDeviceUID()
        let selected: AudioInputDevice
        do {
            // Fail an unavailable explicit selection immediately; never use another device.
            selected = try AudioInputHardware.snapshot().selectedDevice(uid: deviceUID)
        } catch {
            work.fail(capture, AudioSourceError(error))
            return
        }
        _ = recovery.recordDevice(selected.objectID)
        selectedTransport = selected.transport
        self.onFrame = onFrame
        self.meter = meter
        let generation = captureGeneration
        deviceObservation = AudioInputObservation { [weak self] in
            self?.queue.async { [weak self] in
                guard let self, self.captureGeneration == generation else { return }
                self.scheduleRebuild(generation: self.recovery.generation)
            }
        }
        do {
            let started = try startEngine()
            _ = recovery.recordDevice(started.objectID)
        } catch {
            // Negotiation can race the first start too. Keep the capture alive for the
            // same bounded, asynchronous recovery used after a route change.
            recoverFailedStart(error)
        }
    }

    private func stopSource(reuseEngine: Bool = true) {
        captureGeneration += 1
        recovery.stop()
        hasStarted = false
        selectedTransport = nil
        deviceObservation = nil
        stopEngine(reuse: reuseEngine)
        inputFormat = nil
        onFrame = nil
        meter?.silence()
        meter = nil
    }

    func chunkHandler(
        boundary: AudioSampleBoundary, generation: Int, onFrame: (@Sendable (SampledAudioFrame) -> Void)?
    ) -> @Sendable (MicrophonePCMConverter.Chunk) -> Void {
        // MeetingAudio buffers converted samples under its own lock. Deliver them before
        // queueing watchdog work so Stop never waits on an engine start, rebuild or teardown.
        if boundary.isMeeting { meetingTap.withLock { $0 = generation } }
        return { [weak self] chunk in
            guard let self else { return }
            if boundary.isMeeting {
                meetingTap.withLock { active in
                    guard active == generation, chunk.segmentStart == boundary.start else { return }
                    onFrame?(SampledAudioFrame(bytes: chunk.bytes, sampledAt: chunk.sampledAt, level: chunk.level))
                }
            }
            queue.async { [weak self] in self?.receive(chunk, generation: generation) }
        }
    }

    @discardableResult
    private func startEngine() throws -> AudioInputDevice {
        let selected = try AudioInputHardware.snapshot().selectedDevice(uid: deviceUID)
        let generation = recovery.replaceEngine()
        forcedRebuild = false
        framer = PCMFramer()
        let onChunk = chunkHandler(boundary: sampleBoundary, generation: generation, onFrame: onFrame)
        let onInputError: @Sendable () -> Void = { [weak self] in
            self?.rebuildAfterRouteChange(generation: generation, force: true)
        }
        let format: AVAudioFormat
        if MicrophoneBackend.prefersCaptureSession(for: selected) {
            tappedInput.discardStoppedEngine()
            let input = CaptureSessionMicrophone(
                boundary: sampleBoundary, onChunk: onChunk, onInputError: onInputError)
            backend = .captureSession(input)
            format = try input.start(deviceUID: selected.uid)
        } else {
            backend = .tap(tappedInput)
            format = try tappedInput.start(
                on: selected, boundary: sampleBoundary, onChunk: onChunk,
                onConfigurationChange: { [weak self] in self?.rebuildAfterRouteChange(generation: generation) },
                onInputError: onInputError)
        }
        inputFormat = format
        selectedTransport = selected.transport
        if !hasStarted {
            hasStarted = true
            log.record(
                .audioStarted,
                [
                    "sample_rate": .int(Int(format.sampleRate)),
                    "channels": .int(Int(format.channelCount)),
                    "mic_transport": .token(selected.transport),
                    "mic_selection": deviceUID.isEmpty ? "system_default" : "selected",
                ])
        }
        watchForAudio(generation: generation)
        return selected
    }

    private func receive(_ chunk: MicrophonePCMConverter.Chunk, generation: Int) {
        guard recovery.accepts(generation), chunk.segmentStart == sampleBoundary.start, let onFrame
        else { return }
        if sampleBoundary.isMeeting {
            _ = recovery.delivered(chunk.bytes, generation: generation, allowSilence: true)
            return
        }
        meter?.record(chunk.bytes, level: chunk.level)
        for frame in framer.append(chunk) {
            onFrame(frame)
            switch recovery.delivered(frame.bytes, generation: generation) {
            case .none: continue
            case .rebuild:
                forcedRebuild = true
                work.run(for: capture) { rebuildEngine(forSilence: true) }
            case .fail:
                work.run(for: capture) { failRecovery(AudioInputError.silent) }
            }
            return  // A replacement tap owns the next frame.
        }
    }

    private func stopEngine(reuse: Bool = false) {
        meetingTap.withLock { $0 = nil }
        _ = recovery.replaceEngine()
        backend?.stop(reuse: reuse)
        backend = nil
        framer = PCMFramer()
        meter?.silence()
    }

    private func rebuildAfterRouteChange(generation: Int, force: Bool = false) {
        queue.async { [weak self] in
            self?.scheduleRebuild(generation: generation, force: force)
        }
    }

    /// All recovery state is confined to the microphone queue. Coalescing does not keep postponing
    /// the timer, and stale engine notifications cannot rebuild a new capture.
    private func scheduleRebuild(generation: Int, force: Bool = false) {
        guard onFrame != nil, recovery.accepts(generation) else { return }
        forcedRebuild = forcedRebuild || force
        guard recovery.requestRetry(for: generation) else { return }
        queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.onFrame != nil, self.recovery.takeRetry(for: generation) else {
                return
            }
            self.work.run(for: self.capture) { self.rebuildEngine() }
        }
    }

    private func rebuildEngine(forSilence: Bool = false) {
        let previousDevice = recovery.deviceID
        let previous = inputFormat
        do {
            let selected = try AudioInputHardware.snapshot().selectedDevice(uid: deviceUID)
            // An explicit selection never silently falls back to the default input.
            if !forcedRebuild, selected.objectID == previousDevice, backend?.isHealthy(on: selected) == true {
                return
            }
        } catch {
            // A disappearing device can be a transient part of Bluetooth negotiation.
        }
        guard recovery.beginAttempt(forSilence: forSilence) else {
            failRecovery(AudioInputError.unavailable)
            return
        }
        stopEngine()
        do {
            let selected = try startEngine()
            let deviceChanged = recovery.recordDevice(selected.objectID)
            // The App counts both in the core for this capture's stability summary.
            if deviceChanged { onAudioEvent?(.deviceChanged) }
            onAudioEvent?(.engineRebuilt)
            var details: [String: LogValue] = [
                "outcome": "done", "device_changed": .bool(deviceChanged),
                "to_rate": .int(Int(inputFormat?.sampleRate ?? 0)),
                "to_channels": .int(Int(inputFormat?.channelCount ?? 0)),
                "mic_transport": .token(selected.transport),
            ]
            if let previous {
                details["from_rate"] = .int(Int(previous.sampleRate))
                details["from_channels"] = .int(Int(previous.channelCount))
            }
            log.record(.audioEngineRebuilt, details)
        } catch {
            recoverFailedStart(error)
        }
    }

    private func recoverFailedStart(_ error: Error) {
        stopEngine()
        guard recovery.canRetryStart else {
            failRecovery(error)
            return
        }
        scheduleRebuild(generation: recovery.generation, force: true)
    }

    private func failRecovery(_ error: Error) {
        log.record(
            .audioEngineRebuilt, level: .error, code: .audioEngineStartFailed,
            ["outcome": "failed"])
        work.fail(capture, AudioSourceError(error))
        stopSource(reuseEngine: false)
    }

    private func watchForAudio(generation: Int) {
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.onFrame != nil, self.recovery.accepts(generation) else { return }
            if self.recovery.hasProgress(generation: generation) {
                self.watchForAudio(generation: generation)
            } else {
                self.scheduleRebuild(generation: generation, force: true)
            }
        }
    }
}

/// Development stand-in for the microphone (`OPENHOOT_NO_MIC=tone`): a 220 Hz tone in syllable-like bursts
/// with pauses, so the waveform and the audio frames can be checked without microphone permission.
package final class ToneSource: AudioSource, @unchecked Sendable {
    package init() {}
    private let queue = DispatchQueue(label: "openhoot.tone")
    private var timer: DispatchSourceTimer?
    private var sampleIndex = 0

    package var needsPermissionPrompt: Bool { false }
    package func authorize() async -> Bool { true }

    package func start(
        boundary: AudioSampleBoundary, onFrame: @escaping @Sendable (SampledAudioFrame) -> Void,
        onFailure: @escaping @Sendable (AudioSourceError) -> Void,
        meter: LevelMeter
    ) throws {
        queue.sync {
            sampleIndex = 0
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(100))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let sampledAt = AudioSampleBoundary.now
                let samples = self.nextSamples()
                let level = samples.withUnsafeBufferPointer { LevelMeter.normalized(rms: LevelMeter.rms($0)) }
                let bytes = samples.withUnsafeBufferPointer { Data(buffer: $0) }
                meter.record(bytes, level: level)
                onFrame(SampledAudioFrame(bytes: bytes, sampledAt: sampledAt, level: level))
            }
            timer.resume()
            self.timer = timer
        }
    }

    package func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }

    private func nextSamples() -> [Int16] {
        let count = Wire.frameBytes / 2
        let samples = (0..<count).map { offset -> Int16 in
            let time = Double(sampleIndex + offset) / Wire.sampleRate
            let phrase = sin(2 * .pi * 0.22 * time) > -0.3 ? 1.0 : 0
            let loudness =
                0.002 + 0.25 * phrase * pow(abs(sin(2 * .pi * 1.9 * time)), 3)
                * (0.55 + 0.45 * sin(2 * .pi * 0.7 * time))
            return Int16(sin(2 * .pi * 220 * time) * loudness * 32_767)
        }
        sampleIndex += count
        return samples
    }
}
