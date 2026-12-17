import Foundation
import Testing

@testable import OpenHootApplication

struct SkydiveSpeechLevelTests {
    private func pcm(_ amplitude: Int16, ms: Int) -> Data {
        [Int16](repeating: amplitude.littleEndian, count: ms * 16).withUnsafeBytes { Data($0) }
    }

    @Test func revisionsAddUncertaintyWithoutSharingOrExecutingTheOldWords() throws {
        let growing = SkydiveSpeechInput("Open the tab.", draft: "open, the", level: nil, reference: nil)
        #expect(growing.hint == nil)
        let revised = SkydiveSpeechInput("Open the tab.", draft: "Close the app", level: nil, reference: nil)
        #expect(!revised.unreliable)
        let hint = try #require(revised.hint)
        #expect(!hint.contains("Close the app"))
    }

    @Test func readsLittleEndianSamplesAcrossUnalignedPacketsWithoutOverflow() throws {
        var level = SkydiveSpeechLevel()
        let bytes = Data([0]) + pcm(.min, ms: 100) + pcm(-16_384, ms: 100)
        level.push(bytes[1..<35])
        level.push(bytes[35..<1109])
        level.push(bytes[1109...])
        let full = try #require(level.level(in: 0..<100))
        let half = try #require(level.level(in: 100..<200))
        #expect(full == 0)
        #expect(abs(half + 6.0206) < 0.001)
    }

    @Test func ignoresBriefPeaksSilentPaddingAndLowBackground() throws {
        var level = SkydiveSpeechLevel()
        level.push(pcm(0, ms: 80))
        level.push(pcm(4096, ms: 100))
        level.push(pcm(.max, ms: 40))
        level.push(pcm(32, ms: 480))
        level.push(pcm(0, ms: 400))
        let active = try #require(level.level(in: 0..<1100))
        #expect(abs(active + 18.0618) < 0.001)
        #expect(level.level(in: 700..<1100) == nil)
        var impulse = SkydiveSpeechLevel()
        impulse.push(pcm(0, ms: 75) + pcm(.max, ms: 10) + pcm(0, ms: 75))
        #expect(impulse.level(in: 0..<160) == nil)
    }

    @Test func endpointsRejectMissingInvalidFutureOrInsufficientAudio() throws {
        var level = SkydiveSpeechLevel()
        level.push(Data([1, 2, 3]))
        level.push(pcm(8192, ms: 105))
        #expect(level.level(in: nil) == nil)
        #expect(level.level(in: -1..<80) == nil)
        #expect(level.level(in: 40..<40) == nil)
        #expect(level.level(in: 0..<59.999) == nil)
        #expect(level.level(in: 0..<Double.infinity) == nil)
        #expect(level.level(in: 0..<Double.greatestFiniteMagnitude) == nil)
        #expect(level.level(in: 0..<106) == nil)
        let active = try #require(level.level(in: 0.0625..<105))
        #expect(abs(active + 12.0412) < 0.001)
    }

    @Test func oldEndpointsCannotAliasNewBlocksAfterWraparound() throws {
        var level = SkydiveSpeechLevel()
        let second = pcm(8192, ms: 1000)
        for _ in 0..<60 { level.push(second) }
        level.push(pcm(.min, ms: 100))
        #expect(level.level(in: 0..<100) == nil)
        #expect(level.level(in: 80..<200) == nil)
        let delayed = try #require(level.level(in: 100..<200))
        #expect(abs(delayed + 12.0412) < 0.001)
        #expect(level.level(in: 60_000..<60_100) == 0)
    }
}
