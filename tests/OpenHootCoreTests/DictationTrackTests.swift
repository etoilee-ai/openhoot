import OpenHootContracts
import OpenHootModelLibrary
import XCTest

@testable import OpenHootKit

final class DictationTrackTests: XCTestCase {
    private func turn(_ start: Double, _ end: Double, _ text: String, from source: DictationSource = .microphone)
        -> DictationTurn
    {
        DictationTurn(source: source, startSeconds: start, endSeconds: end, text: text)
    }

    #if arch(arm64)
        func testSavedVocabularyIsIndependentOfAudioReview() throws {
            let catalog = LocalSpeechModel.catalog
            let whisper = try XCTUnwrap(catalog.first { $0.id == LocalSpeechModel.whisperSmallEnglishQ4 })
            XCTAssertTrue(whisper.supportsSavedVocabulary)
            XCTAssertFalse(whisper.supportsAstraReview)
            let small = try XCTUnwrap(catalog.first { $0.id == LocalSpeechModel.qwen06Q4 })
            XCTAssertFalse(try small.withLanguage("zh").supportsSavedVocabulary)
            XCTAssertTrue(try small.withLanguage("en").supportsSavedVocabulary)
            let large = try XCTUnwrap(catalog.first { $0.id == LocalSpeechModel.qwen17Q4 })
            XCTAssertTrue(large.supportsSavedVocabulary)
            XCTAssertTrue(try large.withLanguage("zh").supportsSavedVocabulary)
            XCTAssertFalse(try large.withLanguage("fr").supportsSavedVocabulary)
            let parakeet = try XCTUnwrap(catalog.first { $0.id == LocalSpeechModel.parakeetEnglishQ4 })
            XCTAssertTrue(parakeet.supportsSavedVocabulary)
        }
    #endif

    func testVocabularyAllowsZeroOneOrSeveralMentions() throws {
        let terms = ["Aster", "BlueDock", "Vireo", "RiverBay"]
        for text in ["Tomorrow", "Ask Aster", "Aster BlueDock Vireo", "Vireo and RiverBay"] {
            try DictationTrackTranscriber.checkVocabularyDisclosure(in: text, vocabulary: terms)
        }
        try DictationTrackTranscriber.checkVocabularyDisclosure(in: "Aster", vocabulary: ["Aster"])
        try DictationTrackTranscriber.checkVocabularyDisclosure(in: "Aster", vocabulary: [])
    }

    func testEntireVocabularyStopsDeliveryWithoutExposingTheWordsInTheError() {
        for terms in [["BlueDock", "青岚"], ["BlueDock", "青岚", "Vireo", "RiverBay"]] {
            let text = "现在 Blue Dock、" + terms.dropFirst().joined(separator: "，") + " 可以继续运行了。"
            XCTAssertThrowsError(
                try DictationTrackTranscriber.checkVocabularyDisclosure(in: text, vocabulary: terms)
            ) { error in
                XCTAssertFalse(error.localizedDescription.contains("青岚"))
            }
        }
    }

    func testCaptureStartNegotiatesStereoOnlyWhenRequested() throws {
        let decoder = JSONDecoder()
        let legacy = Data(#"{"type":"capture.start","kind":"dictation","id":"d"}"#.utf8)
        guard
            case .dictationStart("d", false, false, false, false, false, false) = try decoder.decode(
                AppMessage.self, from: legacy)
        else { return XCTFail("A legacy capture must receive mono samples") }
        let dual = try JSONEncoder().encode(AppMessage.dictationStart(id: "d", sensitive: true, systemAudio: true))
        guard
            case .dictationStart("d", true, true, false, false, false, false) = try decoder.decode(
                AppMessage.self, from: dual)
        else { return XCTFail("The second channel and the sensitive flag must survive the wire") }
        let mono = try JSONEncoder().encode(AppMessage.dictationStart(id: "d"))
        XCTAssertNil((try JSONSerialization.jsonObject(with: mono) as? [String: Any])?["systemAudio"])
    }

    func testReviewRequestedOnlyForOrdinaryMonoAndReturnedOnlyOnTheFinalEvent() throws {
        for sensitive in [false, true] {
            for systemAudio in [false, true] {
                let value = AppMessage.dictationStart(
                    id: "d", sensitive: sensitive, systemAudio: systemAudio, astraReview: true)
                let data = try JSONEncoder().encode(value)
                guard
                    case .dictationStart("d", _, _, let requested, false, false, false) = try JSONDecoder().decode(
                        AppMessage.self, from: data)
                else { return XCTFail("Capture start was lost") }
                XCTAssertEqual(requested, !sensitive && !systemAudio)
            }
        }
        var result = DictationTranscript(text: "test", id: "d")
        result.reviewRisk = .init(score: 0.8, suspects: [.init(startUTF8: 0, endUTF8: 4, risk: 0.7)])
        result.reviewTranscript = "test"
        for ended in [false, true] {
            result.ended = ended
            let wire = try JSONEncoder().encode(result)
            let decoded = try JSONDecoder().decode(DictationTranscript.self, from: wire)
            XCTAssertEqual(decoded.reviewTranscript, ended ? result.reviewTranscript : nil)
            XCTAssertEqual(decoded.reviewRisk, ended ? result.reviewRisk : nil)
        }
        let old = Data(#"{"type":"capture.start","kind":"dictation","id":"d","reviewWords":true}"#.utf8)
        guard
            case .dictationStart("d", false, false, false, false, false, false) = try JSONDecoder().decode(
                AppMessage.self, from: old)
        else { return XCTFail("Local word review must never opt anyone into Astra.") }
        result.failed = true
        let failed = try JSONDecoder().decode(DictationTranscript.self, from: JSONEncoder().encode(result))
        XCTAssertNil(failed.reviewTranscript)
        XCTAssertNil(failed.reviewRisk)
    }

    func testRawOnlyRequiresAnOrdinaryTaggedMicrophoneAndACompleteFinalReply() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for id: String? in [nil, "", "d"] {
            for sensitive in [false, true] {
                for systemAudio in [false, true] {
                    for mixed in [false, true] {
                        let request = AppMessage.dictationStart(
                            id: id, sensitive: sensitive, systemAudio: systemAudio,
                            astraReview: mixed, rawOnly: true, earlyReview: true)
                        let data = try encoder.encode(request)
                        guard
                            case .dictationStart(_, _, _, let astra, false, let raw, let early) =
                                try decoder.decode(AppMessage.self, from: data)
                        else { return XCTFail("Lost the capture request") }
                        let allowed = id == "d" && !sensitive && !systemAudio
                        XCTAssertEqual(raw, allowed)
                        XCTAssertEqual(early, allowed && !mixed)
                        XCTAssertFalse(raw && astra)
                    }
                }
            }
        }
        let old = Data(#"{"text":"Hello","ended":true,"id":"d"}"#.utf8)
        XCTAssertFalse(try decoder.decode(DictationTranscript.self, from: old).rawOnly)
        var result = DictationTranscript(text: "Hello", ended: true, id: "d")
        result.rawOnly = true
        func roundTrip(_ value: DictationTranscript) throws -> Bool {
            try decoder.decode(DictationTranscript.self, from: encoder.encode(value)).rawOnly
        }
        XCTAssertTrue(try roundTrip(result))
        result.unconfirmed = "…"
        XCTAssertFalse(try roundTrip(result))
        result.unconfirmed = ""
        result.ended = false
        XCTAssertFalse(try roundTrip(result))
        result.ended = true
        result.failed = true
        XCTAssertFalse(try roundTrip(result))
    }

    func testEarlyReviewRequiresAnExplicitTaggedRequestAndASeparateEvent() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for mode in ["on", "off", "sensitive", "system", "untagged", "empty", "local", "raw", "legacy"] {
            let request = AppMessage.dictationStart(
                id: mode == "untagged" ? nil : (mode == "empty" ? "" : "d"), sensitive: mode == "sensitive",
                systemAudio: mode == "system", astraReview: mode != "off", localRiskOnly: mode == "local",
                rawOnly: mode == "raw", earlyReview: mode != "legacy")
            let data = try encoder.encode(request)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(object["earlyReview"] as? Bool, mode == "on" ? true : nil, mode)
            guard case .dictationStart(_, _, _, _, _, _, let early) = try decoder.decode(AppMessage.self, from: data)
            else { return XCTFail("Lost the capture request") }
            XCTAssertEqual(early, mode == "on", mode)
        }
        var message = DictationTranscript(text: "", id: "d")
        let prefix = DictationTranscript.ReviewPrefix(text: "Ready.", endSample: 16_001)
        message.reviewPrefix = prefix
        func roundTrip(_ value: DictationTranscript) throws -> DictationTranscript.ReviewPrefix? {
            let data = try encoder.encode(CoreMessage.dictation(value))
            guard case .dictation(let decoded) = try decoder.decode(CoreMessage.self, from: data)
            else {
                XCTFail("Lost the dictation event")
                return nil
            }
            return decoded.reviewPrefix
        }
        XCTAssertEqual(try roundTrip(message), prefix)
        message.unconfirmed = "Draft"
        XCTAssertNil(try roundTrip(message))
        message.unconfirmed = ""
        message.polishing = true
        XCTAssertNil(try roundTrip(message))
        message.polishing = false
        message.ended = true
        XCTAssertNil(try roundTrip(message))
    }

    func testLocalRiskOnlyRequiresTaggedSensitiveMicrophoneDictationOnTheWire() throws {
        for id: String? in [nil, "d"] {
            for sensitive in [false, true] {
                for systemAudio in [false, true] {
                    let message = AppMessage.dictationStart(
                        id: id, sensitive: sensitive, systemAudio: systemAudio, astraReview: sensitive,
                        localRiskOnly: true)
                    let data = try JSONEncoder().encode(message)
                    guard
                        case .dictationStart(_, _, _, false, let local, false, false) = try JSONDecoder().decode(
                            AppMessage.self, from: data)
                    else { return XCTFail("Local risk cannot request Astra") }
                    XCTAssertEqual(local, id != nil && sensitive && !systemAudio)
                }
            }
        }
    }

    func testParagraphsSplitOnlyAfterThreeSecondsOrASourceChange() {
        var assembler = DictationTurnAssembler()
        let turns = assembler.append(
            [
                turn(0, 25, "第一句。"), turn(26, 27.1, "第二句。"), turn(30.1, 31, "继续。"),
                turn(34 + 1.0 / 16_000, 35, "另起一段。"),
                turn(34.5, 36, "这个我来。", from: .system), turn(36, 37, "好。"),
            ], settledThrough: .infinity)
        XCTAssertEqual(turns.map(\.text), ["第一句。第二句。继续。", "另起一段。", "这个我来。", "好。"])
        XCTAssertEqual(turns.map(\.source), [.microphone, .microphone, .system, .microphone])
    }

    func testPendingTurnCanBePreviewedWithoutCommittingAnEarlyParagraphBreak() {
        var assembler = DictationTurnAssembler()
        XCTAssertTrue(assembler.append([turn(0, 2, "One.")], settledThrough: 5).isEmpty)
        var preview = assembler
        XCTAssertEqual(preview.append([turn(4, 5, "Two.")], settledThrough: .infinity).first?.text, "One. Two.")
        XCTAssertEqual(assembler.append([turn(4, 5, "Three.")], settledThrough: 9).first?.text, "One. Three.")
    }

    func testReviewPrefixesGrowBeforeParagraphClosureWithoutCommittingTheLivePreview() throws {
        let rate = AudioClip.sampleRate
        var assembler = DictationTurnAssembler()
        XCTAssertTrue(assembler.append([turn(0, 8, "One.")], settledThrough: 8, review: true).isEmpty)
        let first = try XCTUnwrap(assembler.takeReviewPrefix())
        XCTAssertEqual(first.text, "One.")
        XCTAssertEqual(first.endSample, 8 * rate)
        XCTAssertNil(assembler.takeReviewPrefix())
        var preview = assembler
        _ = preview.append([turn(9, 10, "Tentative")], settledThrough: .infinity)
        XCTAssertNil(preview.takeReviewPrefix())
        XCTAssertTrue(assembler.append([turn(9, 15, "Two.")], settledThrough: 15, review: true).isEmpty)
        let second = try XCTUnwrap(assembler.takeReviewPrefix())
        XCTAssertEqual(second.text, "One. Two.")
        XCTAssertEqual(second.endSample, 15 * rate)
        let closed = assembler.append([], settledThrough: 19, review: true)
        XCTAssertNil(assembler.takeReviewPrefix())
        XCTAssertTrue(assembler.append([turn(20, 26, "Three.")], settledThrough: 26, review: true).isEmpty)
        let third = try XCTUnwrap(assembler.takeReviewPrefix())
        XCTAssertEqual(third.text, "One. Two.\n\nThree.")
        XCTAssertEqual(third.endSample, 26 * rate)
        let final = closed + assembler.append([turn(27, 28, "Four.")], settledThrough: .infinity)
        XCTAssertEqual(final.map(\.text), ["One. Two.", "Three. Four."])
        XCTAssertNil(assembler.takeReviewPrefix())
    }

    func testUntimedRecognitionKeepsAReplyAndALongPauseInsideOneWindowInSpeakingOrder() {
        let rate = AudioClip.sampleRate
        let chunk = DictationChunk(
            start: rate, freshStart: rate, end: 13 * rate, trailingOverlap: 0,
            samples: Array(repeating: 0, count: 12 * rate))
        let speech = [0..<rate, (2 * rate)..<(3 * rate), (6 * rate)..<(7 * rate), (11 * rate)..<(12 * rate)]
        let micOnly = chunk.spokenPieces(speech, otherTrack: [])
        XCTAssertEqual(micOnly.map { $0.chunk.start + $0.speech.lowerBound }, [rate, 12 * rate])
        let reply = (2 * rate)..<(3 * rate)  // Absolute capture time between the first two microphone phrases.
        let dual = chunk.spokenPieces(speech, otherTrack: [reply])
        XCTAssertEqual(dual.map { $0.chunk.start + $0.speech.lowerBound }, [rate, 3 * rate, 12 * rate])
        XCTAssertEqual(dual.flatMap { $0.chunk.samples }.count, chunk.samples.count)
    }

    func testWordTimingPaddingDoesNotHideAThreeSecondParagraphBreak() {
        let rate = AudioClip.sampleRate
        var track = DictationTranscriptTrack(source: .microphone)
        let words = DictationRecognition(text: "Yes.", words: [.init(start: 0, end: 5 * rate, text: "Yes.")])
        let first = DictationChunk(start: 0, freshStart: 0, end: 5 * rate, trailingOverlap: 0, samples: [])
        let next = DictationChunk(
            start: 5 * rate, freshStart: 5 * rate, end: 10 * rate, trailingOverlap: 0, samples: [])
        let pieces =
            track.accept(first, recognition: words, speech: 0..<(3 * rate))
            + track.accept(next, recognition: words, speech: (rate + 1)..<(4 * rate))
        var assembler = DictationTurnAssembler()
        XCTAssertEqual(assembler.append(pieces, settledThrough: .infinity).map(\.text), ["Yes.", "Yes."])
    }

    func testHardCutSplicesSharedWordsButRetainsARepetitionAfterSilence() {
        let rate = 16_000
        var track = DictationTranscriptTrack(source: .microphone)
        func chunk(_ start: Int, _ fresh: Int, _ end: Int, overlap: Int) -> DictationChunk {
            DictationChunk(
                start: start * rate, freshStart: fresh * rate, end: end * rate, trailingOverlap: overlap * rate,
                samples: [])
        }
        let first = track.accept(
            chunk(0, 0, 14, overlap: 2), recognition: .init(text: "先看这个设计风格"), speech: 0..<(14 * rate))
        XCTAssertTrue(first.isEmpty)
        var assembler = DictationTurnAssembler()
        XCTAssertTrue(assembler.append(first, settledThrough: 12, review: true).isEmpty)
        XCTAssertNil(assembler.takeReviewPrefix())
        let continued = track.accept(
            chunk(12, 14, 20, overlap: 0), recognition: .init(text: "设计风格再决定。"), speech: 0..<(8 * rate))
        XCTAssertTrue(assembler.append(continued, settledThrough: 20, review: true).isEmpty)
        let prefix = assembler.takeReviewPrefix()
        XCTAssertEqual(prefix?.text, "先看这个设计风格再决定。")
        XCTAssertEqual(prefix?.endSample, 20 * rate)
        let repeated = track.accept(
            chunk(25, 25, 27, overlap: 0), recognition: .init(text: "再决定。"), speech: 0..<(2 * rate))
        XCTAssertEqual(
            assembler.append(repeated, settledThrough: .infinity).map(\.text), ["先看这个设计风格再决定。", "再决定。"])
    }

    private func audio(milliseconds: Int, pauses: [Range<Int>] = [], dc: Float = 0) -> [Float] {
        let samplesPerMS = AudioClip.sampleRate / 1_000
        var audio = Array(repeating: dc + 0.2, count: milliseconds * samplesPerMS)
        for i in stride(from: 1, to: audio.count, by: 2) { audio[i] = dc - 0.2 }
        for pause in [0..<20] + pauses {
            let range = (pause.lowerBound * samplesPerMS)..<(pause.upperBound * samplesPerMS)
            audio.replaceSubrange(range, with: repeatElement(dc, count: range.count))
        }
        return audio
    }

    func testDictationCutsAtTheFirstEligiblePauseAcrossArbitraryPacketSizes() {
        let samples = audio(milliseconds: 12_000, pauses: [4_000..<4_800, 7_800..<8_600], dc: 0.25)
        for packetSize in [517, samples.count] {
            var chunker = DictationChunker(source: .system, cadence: nil)
            var chunks: [DictationChunk] = []
            for start in stride(from: 0, to: samples.count, by: packetSize) {
                chunks += chunker.append(
                    Array(samples[start..<min(start + packetSize, samples.count)]), finishing: false)
            }
            chunks += chunker.append([], finishing: true)
            // The 4 s pause is held. The pause at 7.8 s reaches 480 ms at 8.28 s, with a midpoint at 8.04 s.
            XCTAssertEqual(chunks.map(\.end), [8_040 * 16, samples.count])
            XCTAssertEqual(chunks.map(\.trailingOverlap), [0, 0])
        }
    }

    func testDictationPauseTakesSixHundredMillisecondsBeforeEightSeconds() {
        var chunker = DictationChunker(source: .system, cadence: nil)
        let samples = audio(milliseconds: 7_400, pauses: [6_000..<6_580, 6_800..<7_400])
        XCTAssertEqual(chunker.append(samples, finishing: false).map(\.end), [7_100 * 16])
        XCTAssertEqual(chunker.append([], finishing: true).map(\.end), [samples.count])
    }

    func testFourteenSecondWindowPrefersABreathOtherwiseCarriesTwoSecondsIntoTheNextDecode() throws {
        let rate = AudioClip.sampleRate
        var continuous = DictationChunker(source: .system, cadence: nil)
        let hard = try XCTUnwrap(continuous.append(audio(milliseconds: 14_700), finishing: false).first)
        XCTAssertEqual(hard.end, 14 * rate)
        XCTAssertEqual(hard.trailingOverlap, 2 * rate)
        let tail = try XCTUnwrap(continuous.append([], finishing: true).first)
        XCTAssertEqual(tail.start, 12 * rate)
        XCTAssertEqual(tail.freshStart, hard.end)
        XCTAssertEqual(tail.end, 14_700 * 16)

        var breathing = DictationChunker(source: .microphone, cadence: nil)
        let breaths = audio(milliseconds: 14_000, pauses: [4_000..<4_800, 8_000..<8_200, 11_000..<11_320])
        let cut = try XCTUnwrap(breathing.append(breaths, finishing: false).first)
        XCTAssertEqual(cut.end, 11_160 * 16)
        XCTAssertEqual(cut.trailingOverlap, 0)

        var early = DictationChunker(source: .system, cadence: nil)
        XCTAssertEqual(
            early.append(audio(milliseconds: 14_000, pauses: [4_000..<4_800]), finishing: false).first?.end,
            4_300 * 16)
    }

    func testStoppingJustAfterAHardCutDeliversTheShortTailWithItsOverlap() throws {
        let rate = AudioClip.sampleRate
        let speech = audio(milliseconds: 14_000)
        var atCut = DictationChunker(source: .system, cadence: nil)
        let first = try XCTUnwrap(atCut.append(speech, finishing: false).first)
        XCTAssertEqual(first.trailingOverlap, 2 * rate)
        var endedAtCut = atCut
        XCTAssertTrue(endedAtCut.append([], finishing: true).isEmpty)

        for count in [rate / 5, 1] {
            var recording = atCut
            let ending = Array(repeating: Float(0.1), count: count)
            XCTAssertTrue(recording.append(ending, finishing: false).isEmpty)
            let tail = try XCTUnwrap(recording.append([], finishing: true).first)
            XCTAssertEqual(tail.start, first.end - first.trailingOverlap)
            XCTAssertEqual(tail.freshStart, first.end)
            XCTAssertEqual(tail.end, first.end + count)
            XCTAssertEqual(tail.trailingOverlap, 0)
            XCTAssertTrue(tail.samples.elementsEqual(speech.suffix(first.trailingOverlap) + ending))
            XCTAssertTrue(recording.append([], finishing: true).isEmpty)
        }
    }

    func testOverlappingTimedWordsJoinAtTheirSharedWordDespiteSlightTimestampDrift() {
        let first = DictationChunk(start: 0, freshStart: 0, end: 224_000, trailingOverlap: 32_000, samples: [])
        let next = DictationChunk(start: 192_000, freshStart: 224_000, end: 256_000, trailingOverlap: 0, samples: [])
        var track = DictationTranscriptTrack(source: .system)
        var pieces = track.accept(
            first,
            recognition: .init(
                text: "Hello again",
                words: [
                    .init(start: 185_000, end: 192_000, text: "Hello"),
                    .init(start: 204_000, end: 213_000, text: "again"),
                ]), speech: 185_000..<213_000)
        pieces += track.accept(
            next,
            recognition: .init(
                text: "again everyone.",
                words: [
                    .init(start: 13_000, end: 23_000, text: "again"),
                    .init(start: 33_000, end: 50_000, text: "everyone."),
                ]), speech: 13_000..<50_000)
        var assembler = DictationTurnAssembler()
        XCTAssertEqual(assembler.append(pieces, settledThrough: .infinity).map(\.text), ["Hello again everyone."])
    }

    func testPlaybackCopyDoesNotBecomeASecondSpeakerAndALaterReplySurvives() {
        var echo = DictationEcho()
        let remote = turn(1, 3, "Let's check the first paragraph.", from: .system)
        XCTAssertTrue(echo.isPlayback(turn(1.1, 3.1, remote.text), system: [remote]))
        XCTAssertFalse(echo.isPlayback(turn(3.1, 5, remote.text), system: [remote]))
        XCTAssertFalse(echo.isPlayback(turn(1.1, 3, "I have a different question."), system: [remote]))
    }
}
