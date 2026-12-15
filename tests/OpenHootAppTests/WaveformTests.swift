import Foundation
import OpenHootDesktop
import Testing

@testable import OpenHootViews

@MainActor
struct WaveformTests {
    private static let rate = 16_000

    private struct Noise {
        var state: UInt64 = 7

        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53) * 2 - 1
        }
    }

    private static func pcm(seconds: Double, _ sample: (Double) -> Double) -> [Int16] {
        (0..<Int(Double(rate) * seconds)).map {
            Int16(max(-32_767, min(32_767, sample(Double($0) / Double(rate)) * 32_768)))
        }
    }

    private static func syllables(seconds: Double) -> [Int16] {
        var noise = Noise()
        return pcm(seconds: seconds) { time in
            switch time.truncatingRemainder(dividingBy: 0.4) {
            case ..<0.22:
                (1...25).reduce(0) { $0 + sin(2 * .pi * 140 * Double($1) * time) / Double($1) } * 0.04
            case ..<0.32: noise.next() * 0.03
            default: 0
            }
        }
    }

    private static func roomNoise(seconds: Double) -> [Int16] {
        var noise = Noise()
        return pcm(seconds: seconds) { _ in noise.next() * 0.0017 }
    }

    private static func peaks(_ samples: [Int16]) -> [Double] {
        let meter = LevelMeter()
        let engine = WaveformEngine()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var peaks = [Double](repeating: 0, count: WaveformEngine.bars)
        let chunk = rate / 10
        for (index, offset) in stride(from: 0, to: samples.count, by: chunk).enumerated() {
            let frame = samples[offset..<min(samples.count, offset + chunk)]
            meter.record(
                frame.withUnsafeBufferPointer { Data(buffer: $0) },
                level: frame.withUnsafeBufferPointer { LevelMeter.normalized(rms: LevelMeter.rms($0)) })
            for step in 0..<12 {
                engine.advance(
                    to: start.addingTimeInterval(Double(index) / 10 + Double(step) / 120),
                    level: Double(meter.level), window: meter.window, voiceReach: 1, silentSwell: 0)
                peaks = zip(peaks, engine.heights).map { max($0, $1) }
            }
        }
        return peaks
    }

    @Test func everyBarRespondsToSpeechFromItsPitchToItsHiss() {
        let peaks = Self.peaks(Self.syllables(seconds: 3))
        #expect(peaks.allSatisfy { $0 > 0.25 }, "\(peaks)")
    }

    @Test func aQuietRoomLeavesTheBarsDown() {
        let peaks = Self.peaks(Self.roomNoise(seconds: 2))
        #expect(peaks.allSatisfy { $0 < 0.05 }, "\(peaks)")
    }

    @Test func theMeterHoldsTheLatestSamplesUntilSilenced() {
        let meter = LevelMeter()
        let samples = (1...3_000).map { Int16($0) }
        meter.record(samples.withUnsafeBufferPointer { Data(buffer: $0) }, level: 0.5)
        #expect(meter.window == samples.suffix(LevelMeter.windowSize).map { Float($0) / 32_768 })
        meter.silence()
        #expect(meter.level == 0)
        #expect(meter.window.allSatisfy { $0 == 0 })
    }

    @Test func aQuietCapsuleStillSwellsAndPeaksInTheMiddle() {
        let bars = 0..<WaveformEngine.bars
        let now = bars.map { WaveformEngine.idle(bar: $0, at: 10) }
        let later = bars.map { WaveformEngine.idle(bar: $0, at: 10.4) }
        #expect(now != later)
        #expect(now.allSatisfy { (0...1).contains($0) })
        let peaks = bars.map { bar in
            stride(from: 0.0, to: 1.6, by: 0.05).map { WaveformEngine.idle(bar: bar, at: $0) }
                .max()!
        }
        #expect(peaks[WaveformEngine.bars / 2] == peaks.max())
        #expect(peaks == peaks.reversed())
        #expect(WaveformEngine().voiced == 0)
    }
}
