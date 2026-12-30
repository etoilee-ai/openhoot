import CoreMedia
import Foundation

/// An optional second track for one dictation. The existing microphone owner continues to select,
/// meter and recover its device. Only audio from other processes is requested from the display.
@MainActor
package final class SystemDictationAudio {
    private let output: (Data) -> Void
    private let failure: (AudioSourceError) -> Void
    private var tracks: DictationAudioTracks
    private let system = ScreenAudioSource()
    private var opening: Task<Void, Never>?
    private var active = true

    package init(output: @escaping (Data) -> Void, failure: @escaping (AudioSourceError) -> Void) {
        self.output = output
        self.failure = failure
        tracks = DictationAudioTracks(startedAt: AudioSampleBoundary.now)
    }

    package func start() {
        opening = Task {
            do {
                try await system.start(
                    onSamples: { [weak self] chunks in
                        for chunk in chunks { self?.append(chunk.bytes, from: .system, at: chunk.sampledAt) }
                    }, onFailure: { [weak self] error in self?.failure(error) })
            } catch {
                if active { failure(AudioSourceError(error)) }
            }
        }
    }

    package var isRecording: Bool { system.isRecording }

    package func microphone(_ frame: SampledAudioFrame) {
        append(frame.bytes, from: .microphone, at: frame.sampledAt)
    }

    private func append(_ pcm: Data, from source: DictationAudioTracks.Source, at time: CMTime) {
        guard active else { return }
        do { try tracks.append(pcm, from: source, at: time).forEach(output) } catch { failure(AudioSourceError(error)) }
    }

    package func stop(deliverTail: Bool) {
        guard active else { return }
        let remaining = system.stop()
        if deliverTail {
            for chunk in remaining { append(chunk.bytes, from: .system, at: chunk.sampledAt) }
            tracks.drain(finishing: true).forEach(output)
        }
        active = false
        opening?.cancel()
        opening = nil
    }
}
