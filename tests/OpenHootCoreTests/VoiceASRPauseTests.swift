import XCTest

@testable import OpenHootApplication
@testable import OpenHootKit
@testable import OpenHootLocalSpeech
@testable import OpenHootModelLibrary

/// Feed a deterministic activity trace through the real sample buffer,
/// segmentation, token conversion and utterance assembly. No model files.
final class VoiceASRPauseTests: XCTestCase {
    struct Detector: StreamSpeechDetector {
        let frameSamples = 160
        func feed(_ samples: [Float]) -> [Float] {
            stride(from: 0, to: samples.count, by: frameSamples).map { samples[$0] }
        }
        func finish() -> [Float] { [] }
    }

    private final class Decoder: LocalRecognizer {
        var maxChunkSamples = 400_000
        var inputs: [[Float]] = []
        var failFirst = false
        func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
            inputs.append(Array(samples))
            if failFirst && inputs.count == 1 { throw OpenHootKitError.inferenceFailed("Preview unavailable") }
            return "decoded \(inputs.count)"
        }
    }

    private func stream(
        _ decoder: Decoder, voice: Bool = true, anticipate: Bool = true, floor: Int = 600
    ) throws -> AudioStreamTranscriber {
        try AudioStreamTranscriber(
            model: LocalSpeechModel.catalog[0], recognizer: decoder, offlinePartials: true,
            minimumPauseMS: floor, voiceSession: voice, anticipateVoicePause: anticipate, detector: Detector())
    }

    private func pcm(_ milliseconds: Int, value: Float = 0) -> [Float] {
        Array(repeating: value, count: 16 * milliseconds)
    }

    private func committed(_ events: [LiveSegmentEvent]) -> [String] {
        var capture = VoiceCapture()
        return events.compactMap { event in
            let token = LocalSpeechStream.token(event)
            if case .words(let text) = capture.accept(token) { return text }
            return nil
        }
    }

    func testQuietPreviewCostsOneLocalDecodeAndProducesOnlyOneConfirmedUtterance() throws {
        let decoder = Decoder()
        let session = try stream(decoder)
        XCTAssertTrue(try session.append(pcm(400, value: 1) + pcm(240)).isEmpty)
        XCTAssertTrue(decoder.inputs.isEmpty)
        XCTAssertTrue(try session.append(pcm(10)).isEmpty)
        XCTAssertTrue(try session.append(pcm(340)).isEmpty)
        XCTAssertTrue(session.speaking)
        XCTAssertEqual(decoder.inputs.map(\.count), [650 * 16])
        let events = try session.append(pcm(10))
        XCTAssertFalse(session.speaking)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(committed(events), ["decoded 1"])
        XCTAssertEqual(decoder.inputs.count, 1)
        XCTAssertEqual(LocalSpeechStream.token(events[1]).utteranceRangeMS, 0..<1_000)
        XCTAssertTrue(try session.finish().isEmpty)
    }

    func testResumedSpeechReplacesTheCopyWithoutLosingEarlierAudio() throws {
        let decoder = Decoder()
        let session = try stream(decoder)
        let prefix = pcm(200, value: 1) + pcm(250)
        let resumed = pcm(80, value: 0.7) + pcm(250)
        XCTAssertTrue(try session.append(prefix).isEmpty)
        XCTAssertTrue(try session.append(resumed).isEmpty)
        XCTAssertEqual(decoder.inputs, [prefix, prefix + resumed])
        XCTAssertEqual(committed(try session.append(pcm(350))), ["decoded 2"])
        XCTAssertEqual(decoder.inputs.count, 2)
    }

    func testResumptionAndEndpointInOnePacketNeverCommitAStalePrediction() throws {
        let decoder = Decoder()
        let session = try stream(decoder)
        let prefix = pcm(100, value: 1) + pcm(300)
        let rest = pcm(10, value: 1) + pcm(600)
        XCTAssertTrue(try session.append(prefix).isEmpty)
        XCTAssertEqual(committed(try session.append(rest)), ["decoded 2"])
        XCTAssertEqual(decoder.inputs.last, prefix + rest)
    }

    func testFailureRetriesOnlyAtTheTrueBoundaryAndHonorsALongerFloor() throws {
        let decoder = Decoder()
        decoder.failFirst = true
        let session = try stream(decoder, floor: 800)
        XCTAssertTrue(try session.append(pcm(200, value: 1) + pcm(250)).isEmpty)
        XCTAssertTrue(try session.append(pcm(540)).isEmpty)
        XCTAssertEqual(decoder.inputs.count, 1)
        XCTAssertEqual(committed(try session.append(pcm(10))), ["decoded 2"])
        XCTAssertEqual(decoder.inputs.last?.count, 1_000 * 16)
    }

    func testExplicitFinishBeforeConfirmationDrainsTheFullWindow() throws {
        let decoder = Decoder()
        let session = try stream(decoder)
        let full = pcm(300, value: 1) + pcm(360)
        XCTAssertTrue(try session.append(full).isEmpty)
        XCTAssertEqual(committed(try session.finish()), ["decoded 2"])
        XCTAssertEqual(decoder.inputs.last, full)
    }

    func testDisabledVoiceAndUnrelatedCapturesKeepTheirOwnTiming() throws {
        let decoder = Decoder()
        let original = try stream(decoder, anticipate: false, floor: 0)
        XCTAssertTrue(try original.append(pcm(100, value: 1) + pcm(510)).isEmpty)
        XCTAssertTrue(decoder.inputs.isEmpty)
        XCTAssertEqual(committed(try original.append(pcm(10))), ["decoded 1"])
        let other = try stream(decoder, voice: false, floor: 0)
        XCTAssertTrue(try other.append(pcm(100, value: 1) + pcm(250)).isEmpty)
        XCTAssertEqual(decoder.inputs.count, 1)
        XCTAssertTrue(other.speaking)
    }

    func testSessionAnticipationDoesNotExtendTheShortOrLongSpeechBoundary() throws {
        for (speech, silence) in [(300, 520), (2_000, 420)] {
            let decoder = Decoder()
            let session = try stream(decoder, floor: 0)
            XCTAssertTrue(try session.append(pcm(speech, value: 1) + pcm(250)).isEmpty)
            XCTAssertTrue(try session.append(pcm(silence - 260)).isEmpty)
            XCTAssertTrue(session.speaking)
            XCTAssertEqual(committed(try session.append(pcm(10))), ["decoded 1"])
            XCTAssertEqual(decoder.inputs.count, 1)
            XCTAssertFalse(session.speaking)
        }
    }
}
