import Foundation
import XCTest

@testable import OpenHootKit
@testable import OpenHootLocalSpeech
@testable import OpenHootModelLibrary

final class SkydiveAudioTests: XCTestCase {
    func testSkydiveDraftEndUsesDecodedAudioWithoutChangingOtherTranscription() {
        let event = LiveSegmentEvent.partial(startSample: 1600, text: "Open")
        let token = LocalSpeechStream.token(event, through: 840)
        XCTAssertEqual(token.startMS, 100)
        XCTAssertEqual(token.endMS, 840)
        XCTAssertNil(LocalSpeechStream.token(event).endMS)
    }

    func testSkydiveUsesTheSamePreviewTimingForQwenMetalAndWindowedSpeechOnly() {
        let custom = StreamingPreset(chunkMs: 240, lookaheadMs: 80, firstPreviewMs: 760, minDecodeIntervalMs: 900)
        for mode in [GGUFModel.StreamingMode.qwenMetal, .windowed, .otherNative] {
            let live = AudioStreamTranscriber.previewTiming(for: mode, skydive: true, dictationPreset: nil)
            if mode == .otherNative {
                XCTAssertNil(live)
            } else {
                XCTAssertEqual(live?.firstPreviewMs, 480)
                XCTAssertEqual(live?.minDecodeIntervalMs, 360)
            }
            XCTAssertNil(AudioStreamTranscriber.previewTiming(for: mode, skydive: false, dictationPreset: nil))
            XCTAssertEqual(
                AudioStreamTranscriber.previewTiming(for: mode, skydive: false, dictationPreset: custom), custom)
        }
        XCTAssertEqual(
            AudioStreamTranscriber.previewTiming(for: .otherNative, skydive: true, dictationPreset: custom), custom)
    }

    func testContinuousSpeechClosesTwoCommandsOnTheInputClock() {
        let frame = 512
        var live = SpeechSegmenter(frameSamples: frame, maxSamples: 400_000, skydive: true)
        var original = SpeechSegmenter(frameSamples: frame, maxSamples: 400_000)
        let phrase = [Float](repeating: 1, count: 12)
        let pause = [Float](repeating: 0, count: 2)
        let samples = phrase + pause
        XCTAssertEqual(live.accept(samples, through: samples.count * frame), [.speechBegan(0)])
        XCTAssertTrue(live.approachingEndpoint)
        let one = live.accept([0], through: 15 * frame)
        XCTAssertFalse(live.approachingEndpoint)
        XCTAssertEqual(one, [.window(0..<15 * frame), .utteranceEnded(0..<12 * frame)])
        let two = live.accept(samples + [0], through: 30 * frame)
        XCTAssertEqual(
            two, [.speechBegan(15 * frame), .window(15 * frame..<30 * frame), .utteranceEnded(15 * frame..<27 * frame)])
        XCTAssertTrue(original.accept(samples + [0], through: 15 * frame).isEmpty)
        XCTAssertFalse(original.approachingEndpoint)
    }

    func testConfirmedSpeechStartsOnTheFirstVoicedFrameWithoutDecoderPreRoll() {
        var live = SpeechSegmenter(frameSamples: 512, maxSamples: 400_000, skydive: true)
        let start = 20 * 512
        let silence = [Float](repeating: 0, count: 20)
        XCTAssertTrue(live.accept(silence + [1], through: start + 512).isEmpty)
        XCTAssertEqual(live.accept([1], through: start + 1024), [.speechBegan(start)])
        XCTAssertTrue(live.accept([1], through: start + 1536).isEmpty)
        let range = (start - 7200)..<(start + 1536)
        XCTAssertEqual(live.finish(), [.window(range), .utteranceEnded(range)])
        XCTAssertTrue(live.finish().isEmpty)

        let token = LocalSpeechStream.token(.speechBegan(startSample: start))
        XCTAssertTrue(token.isSpeechBegan)
        XCTAssertEqual(token.startMS, 640)
        XCTAssertTrue(token.text.isEmpty)
        XCTAssertFalse(token.isFinal || token.isEndpoint || token.isSpeechPause)
    }

    func testAFalseStartAndAShortHesitationKeepTheTurnOpen() {
        var segmenter = SpeechSegmenter(frameSamples: 512, maxSamples: 400_000, skydive: true)
        let noise: [Float] = [1] + Array(repeating: 0, count: 19)
        XCTAssertTrue(segmenter.accept(noise, through: 20 * 512).isEmpty)
        XCTAssertFalse(segmenter.hearingSpeech)
        var boundary = SkydiveCommandBoundary()
        let range = 0..<8_000
        XCTAssertTrue(boundary.holdIfIncomplete("Open the…", range: range))
        XCTAssertNil(boundary.settled(through: 23_999, hearingSpeech: false))
        XCTAssertNil(boundary.settled(through: 24_000, hearingSpeech: true))
        XCTAssertFalse(boundary.holdIfIncomplete("Notes.", range: 24_000..<29_000))
        XCTAssertNil(boundary.settled(through: 48_000, hearingSpeech: false))
        XCTAssertTrue(boundary.holdIfIncomplete("打开日历，然后，", range: range))
        XCTAssertEqual(boundary.settled(through: 24_000, hearingSpeech: false), range)
        XCTAssertNil(boundary.settled(through: 28_000, hearingSpeech: false))
    }

    func testIncompleteInputVerbWaitsForItsLiteralOnTheAudioClock() throws {
        for (spoken, prefix) in [
            ("啊！输入。", "输入"), ("请帮我输 入 文 字。", "输入"), ("嗯，输入一下。", "输入"), ("键入！", "输入"),
            ("Um, type.", "type "), ("Please type…", "type "), ("Input.", "type "), ("Enter text.", "type "),
        ] {
            var boundary = SkydiveCommandBoundary()
            var previous = spoken
            var initial = [LiveSegmentEvent.final(samples: 0..<9_536, text: spoken)]
            boundary.record(initial[0])
            boundary.close(0..<8_000, previousText: &previous, events: &initial)
            XCTAssertEqual(previous, prefix, spoken)
            XCTAssertEqual(initial.count, 1, spoken)
            let held = try XCTUnwrap(initial.first.map(LocalSpeechStream.token))
            XCTAssertEqual(held.text, prefix)
            XCTAssertFalse(held.isEndpoint)
            XCTAssertNil(boundary.settled(through: 23_999, hearingSpeech: false))
            XCTAssertNil(boundary.settled(through: 24_000, hearingSpeech: true))
            // A literal can itself end in a verb. No second delay or rewrite is allowed.
            let body = "请打开。"
            let seam = AudioStreamTranscriber.separator(after: previous, before: body)
            previous = body
            var next = [LiveSegmentEvent.final(samples: 20_000..<31_536, text: seam + body)]
            boundary.record(next[0])
            boundary.close(20_000..<30_000, previousText: &previous, events: &next)
            XCTAssertEqual(next.count, 2)
            let tokens = next.map(LocalSpeechStream.token)
            XCTAssertEqual(held.text + tokens[0].text, prefix + body)
            XCTAssertTrue(tokens.last?.isEndpoint == true)
            XCTAssertTrue(previous.isEmpty)
            XCTAssertNil(boundary.settled(through: 46_000, hearingSpeech: false))
        }
    }

    func testStandaloneInputExpiresOnceWithoutDelayingCompleteRequests() {
        let range = 0..<8_000
        var boundary = SkydiveCommandBoundary()
        for phrase in ["输入。", "输入文字", "啊！输入。", "Type!", "Um, type.", "Enter text."] {
            XCTAssertTrue(boundary.holdIfIncomplete(phrase, range: range), phrase)
            XCTAssertEqual(boundary.settled(through: 24_000, hearingSpeech: false), range)
            XCTAssertNil(boundary.settled(through: 24_001, hearingSpeech: false))
        }
        for phrase in [
            "输入文字现在打开。", "输入打开", "输入「输入」", "输入“啊！”", "输入内容", "type open.", "Type ‘type’.",
            "Type next click", "Open Notes.", "点击输入", "选择输入文字", "切换输入法",
        ] {
            var previous = phrase
            var events = [LiveSegmentEvent.final(samples: range, text: phrase)]
            boundary.record(events[0])
            boundary.close(range, previousText: &previous, events: &events)
            XCTAssertEqual(events.count, 2, phrase)
            if case .final(_, let text) = events.first { XCTAssertEqual(text, phrase) } else { XCTFail(phrase) }
            XCTAssertTrue(previous.isEmpty)
        }
    }

    func testEmptyInterruptionsNeitherConsumeThePrefixNorExtendItsDeadline() {
        for phrase in ["输入", "打开", "Open the"] {
            var boundary = SkydiveCommandBoundary()
            let start = 0..<8_000
            var previous = phrase
            var events = [LiveSegmentEvent.final(samples: start, text: phrase)]
            boundary.record(events[0])
            boundary.close(start, previousText: &previous, events: &events)
            XCTAssertEqual(events.count, 1)
            XCTAssertTrue(boundary.awaitingContinuation)

            // The first false start had a draft, the second produced no text at all.
            events = [.final(samples: 12_000..<15_536, text: "")]
            boundary.record(events[0])
            boundary.close(12_000..<14_000, previousText: &previous, events: &events)
            XCTAssertEqual(events.count, 1)
            events = []
            boundary.close(17_000..<20_000, previousText: &previous, events: &events)
            XCTAssertTrue(events.isEmpty)
            XCTAssertEqual(previous, phrase)
            XCTAssertTrue(boundary.awaitingContinuation)
            XCTAssertNil(boundary.settled(through: 23_999, hearingSpeech: false))
            XCTAssertEqual(boundary.settled(through: 24_000, hearingSpeech: false), start)
            XCTAssertFalse(boundary.awaitingContinuation)
            XCTAssertNil(boundary.settled(through: 48_000, hearingSpeech: false))

            previous = ""
            boundary.close(50_000..<52_000, previousText: &previous, events: &events)
            XCTAssertEqual(events.count, 1)
            XCTAssertTrue(events.first.map(LocalSpeechStream.token)?.isEndpoint == true)
        }
    }

    func testContinuationAcrossDecoderWindowsKeepsEarlierWordsAfterAnEmptyTail() {
        var boundary = SkydiveCommandBoundary()
        var previous = "输入"
        XCTAssertTrue(boundary.holdIfIncomplete(previous, range: 0..<8_000))
        var events: [LiveSegmentEvent] = []
        boundary.close(10_000..<12_000, previousText: &previous, events: &events)
        XCTAssertTrue(events.isEmpty)
        XCTAssertNil(boundary.settled(through: 24_000, hearingSpeech: true))

        // A nonempty window was delivered in a previous packet. The last packet
        // carries only a retracted draft. Its endpoint still completes the literal.
        previous = "然后打开"
        boundary.record(.final(samples: 16_000..<416_000, text: previous))
        events = [.final(samples: 416_000..<419_536, text: "")]
        boundary.record(events[0])
        boundary.close(16_000..<418_000, previousText: &previous, events: &events)
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.last.map(LocalSpeechStream.token)?.isEndpoint == true)
        XCTAssertTrue(previous.isEmpty)
        XCTAssertNil(boundary.settled(through: 450_000, hearingSpeech: false))
    }
}
