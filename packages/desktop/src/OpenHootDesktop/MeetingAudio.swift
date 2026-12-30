import Foundation
import OpenHootInterface
import Synchronization

/// One meeting's two independent, host-timed channels. The app owns this until stop,
/// including while the user is granting access and while the note view is closed.
@MainActor
package final class MeetingAudio {
    private let system: any SystemAudioSource
    private let output: (Data) -> Void
    private let failure: (AudioSourceError) -> Void
    private var microphone: CaptureAudioSession?
    private var opening: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var tracks: DictationAudioTracks?
    private var earlySystem = PendingAudioFrames(forMeeting: true)
    private var drainScheduled = false
    private nonisolated let pending = Mutex(PendingAudioFrames(forMeeting: true))

    package convenience init(output: @escaping (Data) -> Void, failure: @escaping (AudioSourceError) -> Void) {
        self.init(system: ScreenAudioSource(forMeeting: true), output: output, failure: failure)
    }

    init(system: any SystemAudioSource, output: @escaping (Data) -> Void, failure: @escaping (AudioSourceError) -> Void)
    {
        self.system = system
        self.output = output
        self.failure = failure
    }

    package func start(microphone input: AudioInputCoordinator, ready: @escaping @MainActor () -> Void = {}) {
        guard opening == nil else { return }
        guard let session = input.meeting() else {
            failure(AudioSourceError(AudioInputError.unavailable))
            return
        }
        microphone = session
        opening = Task {
            let allowed = await session.authorize()
            guard !Task.isCancelled else { return }
            guard allowed else {
                fail(
                    AudioSourceError(
                        message: AppText(
                            "请在系统设置中允许 OpenHoot 使用麦克风。", "Allow microphone access for OpenHoot in System Settings.")))
                return
            }
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled else { return }
                self?.fail(
                    AudioSourceError(
                        message: AppText(
                            "录音启动超时，请检查麦克风和系统音频权限。",
                            "Recording timed out. Check microphone and system audio access.")))
            }
            do {
                try await system.start(
                    onSamples: { [weak self] chunks in self?.receiveSystem(chunks) },
                    onFailure: { [weak self] error in self?.fail(error) })
                try Task.checkCancellation()
                try session.listenToMeeting(
                    onFrame: { [weak self] frame in
                        guard let self else { return }
                        switch pending.withLock({ $0.append(frame) }) {
                        case .notify: DispatchQueue.main.async { self.receiveMicrophone(ready: ready) }
                        case .none: break
                        case .overflow: DispatchQueue.main.async { self.fail(PendingAudioFrames.overflow) }
                        }
                    },
                    onFailure: { [weak self] error in
                        guard let self, pending.withLock({ $0.record(.init(error: error)) }) else { return }
                        DispatchQueue.main.async { self.fail(error) }
                    })
            } catch {
                if !Task.isCancelled { fail(AudioSourceError(error)) }
            }
        }
    }

    private func receiveSystem(_ frames: [SampledAudioFrame]) {
        guard microphone != nil else { return }
        if tracks != nil { return append(frames, from: .system) }
        // System capture starts first. Only the first microphone timestamp tells
        // us which samples to trim, including within a single system buffer.
        for frame in frames where !frame.bytes.isEmpty {
            if earlySystem.append(frame) == .overflow { return fail(PendingAudioFrames.overflow) }
        }
    }

    private func receiveMicrophone(ready: () -> Void) {
        guard microphone != nil else { return }
        let frames = pending.withLock { $0.take() }
        if tracks == nil, let first = frames.first {
            timeout?.cancel()
            tracks = DictationAudioTracks(startedAt: first.sampledAt)
            ready()
            append(frames, from: .microphone)
            return append(earlySystem.take(), from: .system)
        }
        append(frames, from: .microphone)
    }

    private func enqueue(_ frames: [SampledAudioFrame], from source: DictationAudioTracks.Source) -> AudioSourceError? {
        do {
            for frame in frames { try tracks?.enqueue(frame.bytes, from: source, at: frame.sampledAt) }
        } catch {
            return AudioSourceError(
                message: AppText("录音设备时钟已中断，请重新开始会议。", "The recording clock was interrupted. Start a new meeting."))
        }
        return nil
    }

    private func append(_ frames: [SampledAudioFrame], from source: DictationAudioTracks.Source) {
        guard tracks != nil else { return }
        if let error = enqueue(frames, from: source) { return fail(error) }
        // A busy main queue can release several hundred milliseconds of one source
        // immediately before the other. Drain after both queued callbacks get a turn.
        guard microphone != nil, !drainScheduled else { return }
        drainScheduled = true
        DispatchQueue.main.async {
            self.drainScheduled = false
            self.tracks?.drain(finishing: false).forEach(self.output)
        }
    }

    private func fail(_ error: AudioSourceError) {
        close(deliverTail: true, problem: error)
    }

    package func stop(deliverTail: Bool) {
        close(deliverTail: deliverTail, problem: nil)
    }

    private func close(deliverTail: Bool, problem: AudioSourceError?) {
        guard let session = microphone else { return }
        microphone = nil
        opening?.cancel()
        timeout?.cancel()
        session.stop()
        let mic = pending.withLock { $0.close() }
        let early = earlySystem.take()
        let playback = system.stopWithStatus()
        defer { tracks = nil }
        guard deliverTail else { return }
        // Stop may precede the first main-queue callback. Keep the brief recording
        // without switching back to the recording state.
        if tracks == nil, let first = mic.frames.first { tracks = DictationAudioTracks(startedAt: first.sampledAt) }
        // Drain both valid prefixes before reporting a clock gap on either input.
        let microphoneError = enqueue(mic.frames, from: .microphone)
        let systemError = enqueue(early + playback.frames, from: .system)
        tracks?.drain(finishing: true).forEach(output)
        let first = [mic.failure, playback.failure].compactMap { $0 }.min { $0.time < $1.time }
        if let error = first?.error ?? problem ?? microphoneError ?? systemError { failure(error) }
    }
}
