@preconcurrency import AVFoundation
import OpenHootInterface
import ScreenCaptureKit

/// An optional second track for one dictation. The existing microphone owner continues to select,
/// meter and recover its device. Only audio from other processes is requested from the display.
@MainActor
package final class SystemDictationAudio {
    private let output: (Data) -> Void
    private let failure: (AudioSourceError) -> Void
    private var tracks: DictationAudioTracks
    private var stream: SCStream?
    private var opening: Task<Void, Never>?
    private var active = true

    private lazy var sink = SystemDictationSink(
        ready: { [weak self] in self?.receiveSystemAudio() },
        failure: { [weak self] error in
            guard let self, active else { return }
            failure(error)
        })

    package init(output: @escaping (Data) -> Void, failure: @escaping (AudioSourceError) -> Void) {
        self.output = output
        self.failure = failure
        tracks = DictationAudioTracks(startedAt: AudioSampleBoundary.now)
    }

    package func start() {
        opening = Task {
            do {
                let filter = try await Self.systemAudioFilter()
                try Task.checkCancellation()
                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 16_000
                config.channelCount = 1
                config.width = 2
                config.height = 2
                config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                let capture = SCStream(filter: filter, configuration: config, delegate: sink)
                try capture.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
                try await capture.startCapture()
                guard active else {
                    try? await capture.stopCapture()
                    return
                }
                stream = capture
            } catch {
                if active { failure(SystemDictationSink.problem(error)) }
            }
        }
    }

    // Keep the shareable-content snapshot on the executor that fetched it. Transfer only the new filter.
    private nonisolated static func systemAudioFilter() async throws -> sending SCContentFilter {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw AudioSourceError(
                message: AppText("录制系统音频需要可用的显示器", "System audio recording needs an active display."))
        }
        return SCContentFilter(display: display, excludingWindows: [])
    }

    package var isRecording: Bool { stream != nil }

    package func microphone(_ frame: SampledAudioFrame) {
        append(frame.bytes, from: .microphone, at: frame.sampledAt)
    }

    private func receiveSystemAudio() {
        for chunk in sink.take() { append(chunk.bytes, from: .system, at: chunk.sampledAt) }
    }

    private func append(_ pcm: Data, from source: DictationAudioTracks.Source, at time: CMTime) {
        guard active else { return }
        do { try tracks.append(pcm, from: source, at: time).forEach(output) } catch { failure(AudioSourceError(error)) }
    }

    package func stop(deliverTail: Bool) {
        guard active else { return }
        // Serialize with the output queue so the last system callback precedes capture.stop on the wire.
        let remaining = sink.close()
        if deliverTail {
            for chunk in remaining { append(chunk.bytes, from: .system, at: chunk.sampledAt) }
            tracks.drain(finishing: true).forEach(output)
        }
        active = false
        opening?.cancel()
        opening = nil
        if let stream {
            self.stream = nil
            Task { try? await stream.stopCapture() }
        }
    }
}

private final class SystemDictationSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "openhoot.dictation.system-audio")
    private let converter = MicrophonePCMConverter(boundary: AudioSampleBoundary())
    private let ready: @MainActor @Sendable () -> Void
    private let failure: @MainActor @Sendable (AudioSourceError) -> Void
    private var pending: [MicrophonePCMConverter.Chunk] = []
    private var closed = false

    init(
        ready: @escaping @MainActor @Sendable () -> Void,
        failure: @escaping @MainActor @Sendable (AudioSourceError) -> Void
    ) {
        self.ready = ready
        self.failure = failure
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, !closed else { return }
        do {
            guard
                let chunk = try CaptureSessionMicrophone.convert(buffer, clock: CMClock.hostTimeClock, using: converter)
            else { return }
            pending.append(chunk)
            if pending.count == 1 { DispatchQueue.main.async { self.ready() } }
        } catch { report(error) }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { report(error) }

    private func report(_ error: any Error) {
        let problem = Self.problem(error)
        DispatchQueue.main.async { self.failure(problem) }
    }

    static func problem(_ error: any Error) -> AudioSourceError {
        if let problem = error as? AudioSourceError { return problem }
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.Code.userDeclined.rawValue {
            return AudioSourceError(
                message: AppText(
                    "请在系统设置中允许 OpenHoot 录制屏幕与系统音频，然后重新开始语音输入",
                    "Allow OpenHoot in Screen & System Audio Recording, then start dictation again."))
        }
        return AudioSourceError(
            message: AppText(
                "系统音频录制失败：\(error.localizedDescription)", "System audio recording failed: \(error.localizedDescription)"
            ))
    }

    func take() -> [MicrophonePCMConverter.Chunk] {
        queue.sync {
            defer { pending.removeAll(keepingCapacity: true) }
            return pending
        }
    }

    func close() -> [MicrophonePCMConverter.Chunk] {
        queue.sync {
            closed = true
            defer { pending.removeAll() }
            return pending
        }
    }
}
