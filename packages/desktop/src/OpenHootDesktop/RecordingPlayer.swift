import AVFoundation
import Foundation
import Observation

/// Plays one kept recording at a time, and works out how loud it is for its waveform.
@MainActor
@Observable
package final class RecordingPlayer {
    package private(set) var playing = false
    package private(set) var position: TimeInterval = 0
    package private(set) var duration: TimeInterval = 0
    /// See `RecordingLevels`; empty until they are read.
    package private(set) var levels: [Double] = []
    /// While the microphone is on it would hear the recording, so nothing plays.
    package var microphoneOn = false {
        didSet { if microphoneOn, playing { stop() } }
    }
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?

    package init() {}

    /// Opens a recording at its start. False when it cannot be played.
    @discardableResult package func open(_ url: URL) -> Bool {
        close()
        guard let player = try? AVAudioPlayer(contentsOf: url), player.duration > 0 else { return false }
        self.player = player
        duration = player.duration
        reading = Task.detached(priority: .userInitiated) { [weak self] in
            guard let levels = try? RecordingLevels.read(url) else { return }
            await self?.show(levels)
        }
        return true
    }

    private func show(_ levels: [Double]) {
        // Another recording may have been opened while this one was read.
        if !Task.isCancelled { self.levels = levels }
    }

    /// Pausing keeps the place.
    package func toggle() {
        guard let player else { return }
        if playing {
            player.pause()
            position = player.currentTime
            ended()
        } else if !microphoneOn, player.play() {
            playing = true
            follow(player)
        }
    }

    /// Back to the start.
    package func stop() {
        player?.stop()
        player?.currentTime = 0
        position = 0
        ended()
    }

    package func close() {
        stop()
        reading?.cancel()
        player = nil
        duration = 0
        levels = []
    }

    private func ended() {
        playing = false
        following?.cancel()
        following = nil
    }

    private func follow(_ player: AVAudioPlayer) {
        following = Task { [weak self] in
            while !Task.isCancelled {
                // It stops by itself at the end, where the next play starts over.
                guard player.isPlaying else {
                    self?.stop()
                    return
                }
                self?.position = player.currentTime
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}

/// How loud a recording is in equal parts of its length, against its loudest part.
package enum RecordingLevels {
    package static let count = 60
    /// Against this at least, so that silence is not drawn as speech.
    private static let quietest = 0.02

    package static func read(_ url: URL) throws -> [Double] {
        let file = try AVAudioFile(forReading: url)
        let frames = Int(file.length)
        guard frames > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384)
        else { return [] }
        var energy = [Double](repeating: 0, count: count)
        var samples = [Int](repeating: 0, count: count)
        var frame = 0
        while frame < frames, !Task.isCancelled {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { break }
            for index in 0..<Int(buffer.frameLength) {
                let part = min(count - 1, (frame + index) * count / frames)
                let sample = Double(channel[index])
                energy[part] += sample * sample
                samples[part] += 1
            }
            frame += Int(buffer.frameLength)
        }
        let loudness = zip(energy, samples).map { $1 > 0 ? ($0 / Double($1)).squareRoot() : 0 }
        let loudest = max(quietest, loudness.max() ?? 0)
        return loudness.map { $0 / loudest }
    }
}
