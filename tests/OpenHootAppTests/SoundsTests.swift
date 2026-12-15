import Foundation
import Testing

@testable import OpenHootDesktop

/// The cues sound as loud as a standard macOS alert sound (owner decision 2026-11-18): the loudest
/// 50 ms of `/System/Library/Sounds` measures -26 to -14 dBFS RMS, median about -20.
struct SoundsTests {
    /// Peak and loudest-50-ms RMS of a rendered 16-bit mono WAV, in dBFS.
    private func levels(_ wav: Data) -> (peak: Double, loudest: Double) {
        let bytes = [UInt8](wav.dropFirst(44))
        let samples = stride(from: 0, to: bytes.count - 1, by: 2).map {
            Double(Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)) / 32_768
        }
        let window = 2_205
        var loudest = 0.0
        for start in stride(from: 0, to: max(1, samples.count - window), by: window / 2) {
            let slice = samples[start..<min(samples.count, start + window)]
            loudest = max(
                loudest, (slice.reduce(0) { $0 + $1 * $1 } / Double(slice.count)).squareRoot())
        }
        let peak = samples.map(abs).max() ?? 0
        return (20 * log10(peak), 20 * log10(loudest))
    }

    @Test @MainActor func taskCuesAreAsLoudAsAStandardAlertSound() throws {
        let cues = Sounds.renderedCues()
        for sound in [Sounds.Sound.dispatch, .done, .failed] {
            let level = levels(try #require(cues[sound]))
            #expect((-19...(-17)).contains(level.loudest), "\(sound): \(level.loudest) dBFS")
            #expect(level.peak < -6, "\(sound) leaves headroom: \(level.peak) dBFS")
        }
    }

    /// The cues around speaking (owner 2026-12-04) stay lighter than the task cues, and the end of
    /// speaking, which follows every dictation, lighter still.
    @Test @MainActor func theListeningCuesStayLighterThanTheDispatch() throws {
        let cues = Sounds.renderedCues()
        let dispatch = levels(try #require(cues[.dispatch])).loudest
        let lighter: [Sounds.Sound: ClosedRange<Double>] = [
            .inputStart: 2...4, .taskFromInput: 2...4, .wake: 2...4, .end: 7...9,
        ]
        for (sound, range) in lighter {
            let under = dispatch - levels(try #require(cues[sound])).loudest
            #expect(range.contains(under), "\(sound) is \(under) dB under dispatch")
        }
    }
}
