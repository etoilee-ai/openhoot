@preconcurrency import AVFoundation
import OpenHootInterface
import ScreenCaptureKit

/// One serial producer per channel. Schedule only one main-queue drain.
/// Meetings cap the backlog at ten seconds per track.
struct PendingAudioFrames {
    enum Action { case notify, none, overflow }
    struct Failure: Sendable {
        let error: AudioSourceError
        let time = ContinuousClock.now
    }
    typealias Tail = (frames: [SampledAudioFrame], failure: Failure?)
    static let overflow = AudioSourceError(
        message: AppText("录音处理速度跟不上，已停止录音。", "Recording stopped because audio processing fell behind."))
    private var frames: [SampledAudioFrame] = []
    private let limit: Int
    private var bytes = 0
    private var failure: Failure?
    private enum State { case open, overflowed, finalized }
    private var state = State.open
    var closed: Bool { state != .open }

    init(forMeeting: Bool) { limit = forMeeting ? 100 * Wire.frameBytes : .max }

    mutating func append(_ frame: SampledAudioFrame) -> Action {
        guard !closed else { return .none }
        guard frame.bytes.count <= limit - bytes else {
            state = .overflowed
            return record(Failure(error: Self.overflow)) ? .overflow : .none
        }
        bytes += frame.bytes.count
        frames.append(frame)
        return frames.count == 1 ? .notify : .none
    }

    // A delegate failure can predate a queued sample's error. Only the first record needs a notification.
    mutating func record(_ problem: Failure) -> Bool {
        guard state != .finalized else { return false }
        if let failure {
            if problem.time < failure.time { self.failure = problem }
            return false
        }
        failure = problem
        return true
    }

    mutating func take() -> [SampledAudioFrame] {
        bytes = 0
        defer { frames.removeAll() }
        return frames
    }

    // A normal drain may run before Stop while the failure callback is still queued.
    mutating func close() -> Tail {
        state = .finalized
        return (take(), failure)
    }
}

/// Shared by dictation and meetings. Only audio from other processes is requested.
@MainActor
protocol SystemAudioSource {
    func start(
        onSamples: @escaping ([SampledAudioFrame]) -> Void,
        onFailure: @escaping (AudioSourceError) -> Void
    ) async throws
    func stopWithStatus() -> PendingAudioFrames.Tail
}

@MainActor
final class ScreenAudioSource: SystemAudioSource {
    private var stream: SCStream?
    private var sink: ScreenAudioSink?
    private let forMeeting: Bool

    init(forMeeting: Bool = false) { self.forMeeting = forMeeting }

    var isRecording: Bool { stream != nil }

    func start(
        onSamples: @escaping ([SampledAudioFrame]) -> Void,
        onFailure: @escaping (AudioSourceError) -> Void
    ) async throws {
        do {
            try Task.checkCancellation()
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
            let sink = installSink(onSamples: onSamples, onFailure: onFailure)
            let capture = SCStream(filter: filter, configuration: config, delegate: sink)
            try capture.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
            try await capture.startCapture()
            guard self.sink === sink, !Task.isCancelled else {
                try? await capture.stopCapture()
                throw CancellationError()
            }
            stream = capture
        } catch { throw ScreenAudioSink.problem(error, forMeeting: forMeeting) }
    }

    func installSink(
        onSamples: @escaping ([SampledAudioFrame]) -> Void, onFailure: @escaping (AudioSourceError) -> Void
    ) -> ScreenAudioSink {
        let sink = ScreenAudioSink(
            forMeeting: forMeeting,
            ready: { [weak self] sink in
                guard self?.sink === sink else { return }
                onSamples(sink.take())
            },
            failure: { [weak self] sink, problem in
                if self?.sink === sink { onFailure(problem) }
            })
        self.sink = sink
        return sink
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

    func stop() -> [SampledAudioFrame] { stopWithStatus().frames }

    func stopWithStatus() -> PendingAudioFrames.Tail {
        // Serialize with the output queue so the last callback precedes the stop on the wire.
        let remaining = sink?.close() ?? ([], nil)
        sink = nil
        if let stream {
            self.stream = nil
            Task { try? await stream.stopCapture() }
        }
        return remaining
    }
}

final class ScreenAudioSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "openhoot.system-audio")
    private let converter = MicrophonePCMConverter(boundary: AudioSampleBoundary())
    private let ready: @MainActor @Sendable (ScreenAudioSink) -> Void
    private let failure: @MainActor @Sendable (ScreenAudioSink, AudioSourceError) -> Void
    private let forMeeting: Bool
    private var pending: PendingAudioFrames

    init(
        forMeeting: Bool, ready: @escaping @MainActor @Sendable (ScreenAudioSink) -> Void,
        failure: @escaping @MainActor @Sendable (ScreenAudioSink, AudioSourceError) -> Void
    ) {
        self.forMeeting = forMeeting
        pending = PendingAudioFrames(forMeeting: forMeeting)
        self.ready = ready
        self.failure = failure
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, !pending.closed else { return }
        do {
            guard
                let chunk = try CaptureSessionMicrophone.convert(buffer, clock: CMClock.hostTimeClock, using: converter)
            else { return }
            append(SampledAudioFrame(bytes: chunk.bytes, sampledAt: chunk.sampledAt, level: chunk.level))
        } catch {
            record(.init(error: Self.problem(error, forMeeting: forMeeting)))
        }
    }

    func append(_ frame: SampledAudioFrame) {
        switch pending.append(frame) {
        case .notify: DispatchQueue.main.async { self.ready(self) }
        case .none: break
        case .overflow: DispatchQueue.main.async { self.failure(self, PendingAudioFrames.overflow) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { report(error) }

    func report(_ error: any Error) {
        // SCStreamDelegate can call from outside the sample queue. Order it before close().
        let problem = PendingAudioFrames.Failure(error: Self.problem(error, forMeeting: forMeeting))
        queue.async { self.record(problem) }
    }

    private func record(_ problem: PendingAudioFrames.Failure) {
        guard pending.record(problem) else { return }
        DispatchQueue.main.async { self.failure(self, problem.error) }
    }

    static func problem(_ error: any Error, forMeeting: Bool) -> AudioSourceError {
        if let problem = error as? AudioSourceError { return problem }
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.Code.userDeclined.rawValue {
            return AudioSourceError(
                message: forMeeting
                    ? AppText(
                        "请在系统设置中允许 OpenHoot 录制屏幕与系统音频，然后重新开始会议。",
                        "Allow OpenHoot in Screen & System Audio Recording, then start a new meeting.")
                    : AppText(
                        "请在系统设置中允许 OpenHoot 录制屏幕与系统音频，然后重新开始语音输入",
                        "Allow OpenHoot in Screen & System Audio Recording, then start dictation again."))
        }
        return AudioSourceError(
            message: AppText(
                "系统音频录制失败：\(error.localizedDescription)", "System audio recording failed: \(error.localizedDescription)"
            ))
    }

    func take() -> [SampledAudioFrame] { queue.sync { pending.take() } }

    func close() -> PendingAudioFrames.Tail { queue.sync { pending.close() } }
}
