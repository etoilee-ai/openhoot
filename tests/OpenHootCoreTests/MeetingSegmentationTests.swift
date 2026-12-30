import XCTest

@testable import OpenHootKit

final class MeetingSegmentationTests: XCTestCase {
    func testMeetingCommitsLongMonologuesToBoundTheEditableSuffix() {
        var assembler = DictationTurnAssembler(meeting: true)
        let pieces = [
            DictationTurn(source: .microphone, startSeconds: 0, endSeconds: 13, text: "Part one."),
            DictationTurn(source: .microphone, startSeconds: 13, endSeconds: 25, text: "Part two."),
            DictationTurn(source: .microphone, startSeconds: 26, endSeconds: 27, text: "Part three."),
        ]
        XCTAssertEqual(assembler.append(pieces, settledThrough: 27).map(\.text), ["Part one. Part two."])
        XCTAssertEqual(assembler.append([], settledThrough: .infinity).map(\.text), ["Part three."])
    }

    func testReplyCutsOnlyDuringAPauseAndDoubleTalkStaysOnBothTracks() {
        let bothSpeak = [Float](repeating: 1, count: 39) + [Float](repeating: 0, count: 11)
        var microphone = DictationChunker(source: .microphone, cadence: .windowedDefault, meetingFrameSamples: 512)
        var system = DictationChunker(source: .system, cadence: .windowedDefault, meetingFrameSamples: 512)
        let packet = [Float](repeating: 0.02, count: 25_600)
        XCTAssertTrue(
            microphone.appendMeeting(packet, probabilities: bothSpeak, otherTrack: bothSpeak, finishing: false).isEmpty)
        XCTAssertTrue(
            system.appendMeeting(packet, probabilities: bothSpeak, otherTrack: bothSpeak, finishing: false).isEmpty)

        let next = [Float](repeating: 0.02, count: 6_144)
        let reply = [Float](repeating: 1, count: 12)
        let silence = [Float](repeating: 0, count: 12)
        let cuts = microphone.appendMeeting(next, probabilities: silence, otherTrack: reply, finishing: false)
        XCTAssertEqual(cuts.count, 1)
        XCTAssertEqual(cuts.first?.start, 0)
        XCTAssertEqual(cuts.first?.end, 28_160)
        XCTAssertTrue(system.appendMeeting(next, probabilities: reply, otherTrack: silence, finishing: false).isEmpty)
        let last = system.appendMeeting([], probabilities: [], otherTrack: [], finishing: true)
        XCTAssertEqual(last.first?.start, 0)
        XCTAssertEqual(last.first?.end, 31_744)
    }

    func testLongSilenceRetainsOnlyPrerollAndShortSpeechClosesAfterThreeSeconds() {
        var track = DictationChunker(source: .system, cadence: .windowedDefault, meetingFrameSamples: 320)
        let silent = [Float](repeating: 0, count: 16_000)
        for _ in 0..<20 {
            XCTAssertTrue(
                track.appendMeeting(
                    silent, probabilities: [Float](repeating: 0, count: 50), otherTrack: [], finishing: false
                ).isEmpty)
        }
        XCTAssertGreaterThan(track.bufferStart, 19 * 16_000)
        let speech = [Float](repeating: 1, count: 48) + [0, 0]
        let first = track.appendMeeting(silent, probabilities: speech, otherTrack: [], finishing: false)
        XCTAssertTrue(first.isEmpty)
        let cuts = track.appendMeeting(
            silent + silent + silent, probabilities: [Float](repeating: 0, count: 150), otherTrack: [], finishing: false
        )
        XCTAssertEqual(cuts.first?.start, 312_800)
        XCTAssertEqual(cuts.first?.end, 383_360)
        XCTAssertTrue(track.appendMeeting([], probabilities: [], otherTrack: [], finishing: true).isEmpty)
    }

    func testDelayMatchedBleedIsRemovedButAnIndependentVoiceOverItSurvives() {
        var mic = [Float]()
        var system = [Float]()
        for frame in 0..<240 {
            let amplitude: Float = (frame % 7 < 3) ? 0.08 : (frame % 17 < 4 ? 0.02 : 0.04)
            system += [Float](repeating: amplitude, count: 320)
        }
        let delay = 8 * 320
        mic = [Float](repeating: 0, count: delay) + system.dropLast(delay).map { $0 / 8 }
        let remote = DictationTurn(source: .system, startSeconds: 0, endSeconds: 4.8, text: "A remote speaker")
        let local = DictationTurn(source: .microphone, startSeconds: 1, endSeconds: 3, text: "Different words")
        var echo = DictationEcho(meeting: true)
        echo.append(microphone: mic, system: system)
        XCTAssertTrue(echo.isPlayback(local, system: [remote]))
        for i in 24_000..<40_000 { mic[i] += 0.2 }
        var doubleTalk = DictationEcho(meeting: true)
        doubleTalk.append(microphone: mic, system: system)
        XCTAssertFalse(doubleTalk.isPlayback(local, system: [remote]))
    }

    func testOnlyMeetingSplitsTheDelayedCopyFromTwoShortReplyPhrases() {
        let start = 64_000
        let delay = 13 * 320
        var system = [Float](repeating: 0, count: start + 48_000)
        var mic = system
        for i in 0..<16_000 {
            let amplitude = Float(0.08 + 0.04 * sin(Double(i / 320) * 0.7))
            system[start - delay + i] = amplitude
            mic[start + i] = amplitude * 0.22
        }
        let speech = [0..<16_000, 24_000..<32_000, 40_000..<48_000]
        for phrase in speech.dropFirst() {
            for i in phrase { mic[start + i] = 0.01 }
        }
        let window = DictationChunk(
            start: start, freshStart: start, end: mic.count, trailingOverlap: 0, samples: Array(mic[start...]))
        for meeting in [false, true] {
            var echo = DictationEcho(meeting: meeting)
            echo.append(microphone: mic, system: system)
            let pieces = window.spokenPieces(speech, otherTrack: []) { echo.endsPlayback($0, before: $1) }
            XCTAssertEqual(pieces.map { $0.chunk.start }, meeting ? [start, start + 20_000] : [start])
            XCTAssertEqual(pieces.flatMap { $0.chunk.samples }, window.samples)
        }
    }

    func testQuietDoubleTalkInsideADelayedCopyPreservesDistinctWords() {
        // Two carriers whose energy adds on each 20 ms frame. The microphone
        // contains both the delayed loudspeaker and a voice at a similar level.
        let lag = 8 * 320
        var system = [Float](repeating: 0, count: 240 * 320)
        var microphone = system
        let low = (0..<320).map { Float(sin(Double($0) * .pi / 80)) }
        let high = (0..<320).map { Float(cos(Double($0) * .pi / 40)) }
        for frame in 8..<240 {
            let speaker = Float(0.065 + 0.04 * sin(0.53 * Double(frame)))
            let voice = (50..<150).contains(frame) ? Float(0.013 + 0.008 * cos(0.31 * Double(frame))) : 0
            for sample in 0..<320 {
                let i = frame * 320 + sample
                system[i - lag] = speaker * low[sample]
                microphone[i] = system[i - lag] / 5 + voice * high[sample]
            }
        }
        var echo = DictationEcho(meeting: true)
        echo.append(microphone: microphone, system: system)
        let remote = DictationTurn(source: .system, startSeconds: 0, endSeconds: 4.5, text: "We could meet at noon.")
        let reply = DictationTurn(source: .microphone, startSeconds: 1, endSeconds: 3, text: "Can we do it later?")
        let bleed = DictationTurn(source: .microphone, startSeconds: 1, endSeconds: 3, text: remote.text)
        XCTAssertFalse(echo.isPlayback(reply, system: [remote]))
        XCTAssertTrue(echo.isPlayback(bleed, system: [remote]))
    }

    func testAnIndependentReplyFadingWithPlaybackIsNotAnEcho() {
        // Both inputs trail off together, but the microphone fades much faster.
        // Their dB envelopes correlate even though the relative level isn't stable.
        let delay = 8 * 320
        var microphone = [Float](repeating: 0, count: delay)
        var system = [Float]()
        for frame in 0..<60 {
            let fade = Double(max(0, frame - 35))
            system += [Float](repeating: Float(0.1 * pow(10, -fade / 20)), count: 320)
            microphone += [Float](repeating: Float(0.04 * pow(10, -2.5 * fade / 20)), count: 320)
        }
        system += [Float](repeating: 0, count: delay)
        let reply = DictationTurn(source: .microphone, startSeconds: 0.16, endSeconds: 1.36, text: "Yes.")
        var echo = DictationEcho(meeting: true)
        echo.append(microphone: microphone, system: system)
        XCTAssertFalse(echo.isPlayback(reply, system: []))
    }

    func testAWeakEnvelopeMatchCannotEraseAnIndependentReplyAtTheSameLevel() {
        // Independent syllables with a common beat and a 160 ms start offset.
        var microphone = [Float](repeating: 0, count: 8 * 320)
        var system = [Float]()
        for frame in 0..<100 {
            let beat = sin(Double(frame) * 0.6)
            let remote = Float(0.08 + 0.02 * beat + 0.03 * cos(Double(frame) * 1.5))
            let local = Float(0.08 + 0.02 * beat + 0.03 * sin(Double(frame) * 1.9))
            microphone += [Float](repeating: local, count: 320)
            system += [Float](repeating: remote, count: 320)
        }
        system += [Float](repeating: 0, count: 8 * 320)
        let remote = DictationTurn(source: .system, startSeconds: 0, endSeconds: 2, text: "Do we need more time?")
        let local = DictationTurn(
            source: .microphone, startSeconds: 0.16, endSeconds: 2.16, text: "Let's ask the team.")
        var echo = DictationEcho(meeting: true)
        echo.append(microphone: microphone, system: system)
        XCTAssertFalse(echo.isPlayback(local, system: [remote]))
    }
}
