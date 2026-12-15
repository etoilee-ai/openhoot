import CoreMedia
import XCTest

@testable import OpenHootDesktop

final class DictationAudioTracksTests: XCTestCase {
    private func bytes(_ samples: [Int16]) -> Data { samples.withUnsafeBytes { Data($0) } }
    private func time(_ sample: Int) -> CMTime { CMTime(value: Int64(sample), timescale: 16_000) }

    func testMicrophoneFramesFromOneLargeCallbackAdvanceOnTheSampleClock() {
        var framer = PCMFramer()
        let frames = framer.append(
            .init(bytes: Data(repeating: 0, count: 6_400), level: 0, sampledAt: time(160), segmentStart: .zero))
        XCTAssertEqual(frames.map(\.sampledAt), [time(160), time(1_760)])
    }

    func testHostTimesAlignTheTwoSourcesEvenWhenSystemAudioArrivesFirst() throws {
        var tracks = DictationAudioTracks(startedAt: .zero)
        XCTAssertTrue(try tracks.append(bytes([7, 8]), from: .system, at: time(2)).isEmpty)
        XCTAssertTrue(try tracks.append(bytes([1, 2, 3]), from: .microphone, at: .zero).isEmpty)
        XCTAssertEqual(tracks.drain(finishing: true), [bytes([1, 0, 2, 0, 3, 7, 0, 8])])
        XCTAssertTrue(tracks.drain(finishing: true).isEmpty)
    }

    func testSilentTrackCannotHoldBackTheOtherAndLateAudioCannotRewriteSentPackets() throws {
        var tracks = DictationAudioTracks(startedAt: .zero)
        let microphone = Array(repeating: Int16(9), count: 6_400)
        let first = try tracks.append(bytes(microphone), from: .microphone, at: .zero)
        XCTAssertEqual(first, [bytes(Array(repeating: [Int16(9), 0], count: 1_600).flatMap { $0 })])
        XCTAssertTrue(try tracks.append(bytes([7]), from: .system, at: .zero).isEmpty)
        let rest = tracks.drain(finishing: true)
        XCTAssertEqual(rest.count, 3)
        XCTAssertTrue(rest.allSatisfy { $0 == first[0] })
    }
}
