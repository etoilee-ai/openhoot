import Foundation
import Testing

@testable import OpenHootDesktop
@testable import OpenHootViews

/// The eleven bars follow a voice from the middle outwards, without the steps the microphone delivers in.
@Suite @MainActor
struct DictationBarMeterTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    /// A tone that never repeats a delivery exactly.
    private func tone(_ loudness: Float, from sample: Int, count: Int = 1_600) -> [Float] {
        (0..<count).map { sin(Float(sample + $0) * 0.0861) * loudness }
    }

    private func pcm(_ samples: [Float]) -> Data {
        let values = samples.map { Int16($0 * 32_767) }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Sixty looks a second at a microphone that delivers every 100 ms. Returns every look.
    private func listen(
        to loudness: (Int) -> Float, deliveries: Int, with bars: DictationBarMeter = .init()
    ) -> [[DictationBarMeter.Bar]] {
        let meter = LevelMeter()
        return (0..<deliveries * 6).map { look in
            if look.isMultiple(of: 6) {
                let delivery = look / 6
                meter.record(pcm(tone(loudness(delivery), from: delivery * 1_600)), level: 0)
            }
            return bars.advance(
                to: start.addingTimeInterval(Double(look) / 60), window: meter.window, motion: .voice)
        }
    }

    @Test func silenceIsARowOfDots() {
        let bars = DictationBarMeter()
        #expect(bars.bars.count == 11 && bars.bars.allSatisfy { $0.height == 2 && $0.opacity == 0.65 })
        let quiet = listen(to: { _ in 0.0008 }, deliveries: 6).last ?? []
        #expect(quiet.allSatisfy { $0.height < 2.2 }, "A quiet room is not a voice")
        #expect(DictationBarMeter.voice([Float]()) == 0 && DictationBarMeter.voice([0, 0]) == 0)
    }

    @Test func aVoiceRisesInTheMiddleAndRunsOutwards() throws {
        let looks = listen(to: { _ in 0.5 }, deliveries: 8)
        func first(_ bar: Int) -> Int? {
            looks.firstIndex { ($0[bar].height - 2) > (DictationBarMeter.height(bar, voice: 1) - 2) / 2 }
        }
        let (middle, half, edge) = (try #require(first(5)), try #require(first(3)), try #require(first(0)))
        #expect(middle < half && half < edge)
        let last = try #require(looks.last)
        #expect(last[5].height > 18 && last[5].height <= 20 && last[5].opacity > 0.94)
        for bar in 0..<5 {
            #expect(last[bar].height < last[bar + 1].height)
            #expect(abs(last[bar].height - last[10 - bar].height) < 0.01)
        }
    }

    @Test func barsFallMoreSlowlyThanTheyRise() throws {
        let looks = listen(to: { $0 < 5 ? 0.5 : 0 }, deliveries: 12)
        let middle = looks.map { $0[5].height }
        let peak = try #require(middle.max())
        let rise = try #require(middle.firstIndex { $0 > peak * 0.9 }) - (middle.firstIndex { $0 > 3 } ?? 0)
        let falling = middle.suffix(from: 30)
        let fall =
            try #require(falling.firstIndex { $0 < peak * 0.3 })
            - (try #require(falling.firstIndex { $0 < peak * 0.95 }))
        #expect(rise < fall)
    }

    /// The trap: levels that arrive ten times a second must not be drawn ten times a second.
    @Test func aDeliveryIsSpreadOverItsOwnTime() {
        let bars = DictationBarMeter()
        let meter = LevelMeter()
        let parts: [Float] = [0.02, 0.06, 0.2, 0.7]
        meter.record(
            pcm(parts.enumerated().flatMap { tone($1, from: $0 * 400, count: 400) }), level: 0)
        var heights: [Double] = []
        for look in 0..<8 {
            heights.append(
                bars.advance(
                    to: start.addingTimeInterval(Double(look) / 60), window: meter.window, motion: .voice)[5].height)
        }
        #expect(zip(heights, heights.dropFirst()).filter { $1 - $0 > 0.5 }.count >= 4)
        #expect(heights[3] < heights[7] - 4)
    }

    @Test func onlyNewSamplesCount() {
        let first = tone(0.4, from: 0, count: 2_048)
        #expect(DictationBarMeter.fresh(in: first, after: []).count == 2_048)
        #expect(DictationBarMeter.fresh(in: first, after: first).isEmpty)
        for count in [160, 512, 1_600] {
            let next = Array(first.dropFirst(count)) + tone(0.3, from: 5_000, count: count)
            #expect(DictationBarMeter.fresh(in: next, after: first).count == count)
        }
        #expect(DictationBarMeter.fresh(in: tone(0.2, from: 9_999, count: 2_048), after: first).count == 2_048)
        let silence = [Float](repeating: 0, count: 2_048)
        #expect(DictationBarMeter.fresh(in: silence, after: silence).isEmpty)
    }

    @Test func theSweepRunsFromEndToEndAndBack() {
        func strongest(at time: Double) -> Int {
            (0..<11).max {
                DictationBarMeter.swept($0, at: time).height < DictationBarMeter.swept($1, at: time).height
            } ?? -1
        }
        #expect(strongest(at: 0) == 0 && strongest(at: 0.275) == 5 && strongest(at: 0.55) == 10)
        #expect(strongest(at: 1.1) == 0)
        let still = DictationBarMeter.swept(5, at: 0, reduceMotion: true)
        #expect(still == DictationBarMeter.swept(5, at: 0.4, reduceMotion: true) && still.height == 8)
        #expect(DictationBarMeter.swept(10, at: 0).opacity < 0.31)
    }

    @Test func theEndingPressShowsInTheSameFrame() {
        let bars = DictationBarMeter()
        let loud = listen(to: { _ in 0.5 }, deliveries: 8, with: bars).last ?? []
        let end = start.addingTimeInterval(47.0 / 60)
        let pressed = bars.advance(to: end, window: [], motion: .sweep)
        #expect(pressed[5].height < loud[5].height * 0.75)
        #expect(pressed[10].opacity < loud[10].opacity - 0.2)
    }

    @Test func aNewRecordingStartsAtRest() {
        let bars = DictationBarMeter()
        _ = listen(to: { _ in 0.5 }, deliveries: 8, with: bars)
        let later = bars.advance(to: start.addingTimeInterval(20), window: [], motion: .voice)
        #expect(later.allSatisfy { $0.height == 2 })
    }

    @Test func barsStandOnWholePixels() {
        for scale in [1.0, 2.0] as [CGFloat] {
            for height in stride(from: 2.0, through: 20, by: 0.37) {
                let frame = DictationBarMeter.frame(3, height: height, scale: scale)
                #expect(frame.minX == 15 && frame.width == 2)
                for edge in [frame.minY * scale, frame.maxY * scale] { #expect(edge == edge.rounded()) }
                #expect(abs(frame.midY - 10) <= 0.5 / scale && frame.minY >= 0 && frame.maxY <= 20)
            }
        }
    }
}
