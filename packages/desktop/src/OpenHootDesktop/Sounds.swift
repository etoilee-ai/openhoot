import AVFoundation
import Foundation
import OpenHootContracts
import OpenHootInterface

/// The prototype's water-drop cues, rendered once at launch instead of scheduled on a WebAudio context.
/// They always play: Settings has no switch for them (owner 2026-12-04), and the
/// `openhoot.taskSoundsEnabled` value earlier builds saved is no longer read.
@MainActor
package final class Sounds {
    /// What the app can sound: the core's task cues and the wake acknowledgement the app plays
    /// itself, with the other listening cues (owner 2026-12-04). Dictation starts with
    /// `inputStart`. A spoken task starts with `wake`, which is `inputStart` followed by
    /// `taskFromInput`: a double tap's first tap has already sounded `inputStart`, so its second tap
    /// adds only `taskFromInput`, and nothing waits out the double-tap window. Both end with `end`
    /// when the person finishes speaking.
    package enum Sound: String, CaseIterable, Sendable {
        case inputStart, taskFromInput, wake, end, dispatch, done, failed, asking

        package init(_ cue: Cue) {
            switch cue {
            // A task that will continue later sounds like a dispatch: it was taken on.
            case .dispatch, .waiting: self = .dispatch
            case .done: self = .done
            case .failed: self = .failed
            case .asking: self = .asking
            }
        }
    }

    /// One sine drop: pitch glides `from` -> `to` in 60 ms; gain rises to `peak` in 5 ms, then decays until `duration`.
    private struct Drop {
        var from: Double
        var to: Double
        var at: Double
        var duration: Double
        var peak: Double
    }

    /// Peaks give each cue the loudness of a standard macOS alert sound (owner decision 2026-11-18): the
    /// loudest 50 ms of the task cues is about -18 dBFS RMS, as loud as the louder half of
    /// `/System/Library/Sounds` (median about -20 dBFS; the cues are shorter, so they sit at its upper
    /// half to sound as loud). The listening cues stay 2 to 4 dB lighter than "dispatch", and `end`
    /// 7 to 9 dB lighter: it follows every dictation (owner 2026-12-04).
    /// `SoundsTests` holds these levels.
    private static let drops: [Sound: [Drop]] = [
        // Not in the prototype; the listening cues were chosen by ear (owner 2026-12-04).
        // One small rising drop.
        .inputStart: [Drop(from: 523, to: 659, at: 0, duration: 0.12, peak: 0.29)],
        // Two drops so close they sound as one rising flick, above `inputStart`.
        .taskFromInput: [
            Drop(from: 659, to: 784, at: 0, duration: 0.07, peak: 0.28),
            Drop(from: 784, to: 1_047, at: 0.035, duration: 0.12, peak: 0.28),
        ],
        // `inputStart`, then `taskFromInput` right after it.
        .wake: [
            Drop(from: 523, to: 659, at: 0, duration: 0.12, peak: 0.28),
            Drop(from: 659, to: 784, at: 0.09, duration: 0.07, peak: 0.28),
            Drop(from: 784, to: 1_047, at: 0.125, duration: 0.12, peak: 0.28),
        ],
        // One drop falling back down the start's interval; quieter than the other listening cues.
        // Two falling drops sounded like a cancel (owner 2026-12-04).
        .end: [Drop(from: 659, to: 523, at: 0, duration: 0.14, peak: 0.15)],
        .dispatch: [Drop(from: 520, to: 880, at: 0, duration: 0.22, peak: 0.32)],
        .done: [
            Drop(from: 440, to: 740, at: 0, duration: 0.2, peak: 0.32),
            Drop(from: 620, to: 988, at: 0.14, duration: 0.26, peak: 0.32),
        ],
        // Not in the prototype. A question: two drops, the second ending higher, so it does not
        // read as "done".
        .asking: [
            Drop(from: 523, to: 587, at: 0, duration: 0.16, peak: 0.16),
            Drop(from: 659, to: 988, at: 0.16, duration: 0.24, peak: 0.16),
        ],
        // Not in the prototype. Same voice as the drops, but falling, and no longer than "done".
        .failed: [
            Drop(from: 466, to: 349, at: 0, duration: 0.22, peak: 0.31),
            Drop(from: 349, to: 262, at: 0.12, duration: 0.26, peak: 0.31),
        ],
    ]

    private var players: [Sound: AVAudioPlayer] = [:]
    /// Starting a player wakes the output device, which blocks for tens of milliseconds; the toast that
    /// belongs to the cue is drawn in the same turn of the main thread and must not wait for that.
    private let playback = DispatchQueue(
        label: "ai.adastralab.openhoot.cues", qos: .userInteractive)

    package init() {
        for (sound, data) in Self.renderedCues() {
            guard let player = try? AVAudioPlayer(data: data) else { continue }
            player.prepareToPlay()
            players[sound] = player
        }
    }

    package func play(_ cue: Cue) { play(Sound(cue)) }

    package func play(_ sound: Sound) {
        guard let player = players[sound] else { return }
        nonisolated(unsafe) let started = player
        playback.async {
            started.currentTime = 0
            started.play()
        }
    }

    /// Each cue as a WAV file: what the players are loaded with, and what `--render-cues` writes out so the
    /// cues can be measured without listening.
    package static func renderedCues() -> [Sound: Data] {
        drops.mapValues { wave(render($0)) }
    }

    private static let sampleRate = 44_100.0

    private static func render(_ drops: [Drop]) -> [Float] {
        let length = drops.map { $0.at + $0.duration + 0.05 }.max() ?? 0
        var samples = [Float](repeating: 0, count: Int(length * sampleRate))
        let floor = 0.0001
        for drop in drops {
            let first = Int(drop.at * sampleRate)
            var phase = 0.0
            for index in first..<samples.count {
                let time = Double(index - first) / sampleRate
                let frequency = drop.from * pow(drop.to / drop.from, min(time / 0.06, 1))
                phase += 2 * .pi * frequency / sampleRate
                let gain: Double =
                    if time < 0.005 {
                        floor * pow(drop.peak / floor, time / 0.005)
                    } else if time < drop.duration {
                        drop.peak * pow(floor / drop.peak, (time - 0.005) / (drop.duration - 0.005))
                    } else {
                        0
                    }
                samples[index] += Float(sin(phase) * gain)
            }
        }
        return lowPass(samples, cutoff: 2_400)
    }

    /// WebAudio's default low-pass biquad: its Q is 1 dB.
    private static func lowPass(_ input: [Float], cutoff: Double) -> [Float] {
        let quality = pow(10, 1.0 / 20)
        let omega = 2 * .pi * cutoff / sampleRate
        let alpha = sin(omega) / (2 * quality)
        let a0 = 1 + alpha
        let b0 = Float((1 - cos(omega)) / 2 / a0)
        let b1 = Float((1 - cos(omega)) / a0)
        let a1 = Float(-2 * cos(omega) / a0)
        let a2 = Float((1 - alpha) / a0)
        var output = input
        var x1: Float = 0
        var x2: Float = 0
        var y1: Float = 0
        var y2: Float = 0
        for index in input.indices {
            let x = input[index]
            let y = b0 * x + b1 * x1 + b0 * x2 - a1 * y1 - a2 * y2
            x2 = x1
            x1 = x
            y2 = y1
            y1 = y
            output[index] = y
        }
        return output
    }

    private static func wave(_ samples: [Float]) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(36 + byteCount)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate) * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(byteCount)
        for sample in samples { append(Int16(max(-1, min(1, sample)) * 32_767)) }
        return data
    }
}
