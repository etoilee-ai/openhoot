import AVFoundation
import Foundation
import Testing

@testable import OpenHootDesktop

/// History plays a kept recording and draws how loud it is.
@MainActor
@Suite
struct RecordingPlayerTests {
    /// A second of sound for each loudness, 0 to 1, unless told otherwise.
    private func recording(_ loudness: [Double], samples count: Int = 16_000) throws -> (URL, DictationRecordings) {
        let recordings = DictationRecordings(
            home: FileManager.default.temporaryDirectory.appendingPathComponent("openhoot-play-\(UUID().uuidString)"))
        var recording = DictationRecording()
        for level in loudness {
            let samples = (0..<count).map { Int16(sin(Double($0) / 12) * level * 20_000) }
            recording.append(samples.withUnsafeBytes { Data($0) })
        }
        let id = UUID().uuidString
        try recordings.save(recording, id: id)
        return (try #require(recordings.url(for: id)), recordings)
    }

    private func delete(_ recordings: DictationRecordings) {
        try? FileManager.default.removeItem(at: recordings.directory.deletingLastPathComponent())
    }

    @Test func levelsFollowTheSoundAgainstItsLoudestPart() throws {
        let (url, recordings) = try recording([0.2, 1, 0])
        defer { delete(recordings) }
        let levels = try RecordingLevels.read(url)
        #expect(levels.count == 60)
        #expect(abs(levels[10] - 0.2) < 0.05 && levels[30] > 0.95 && levels[50] < 0.05)
        #expect(levels.max() == 1)
    }

    @Test func silenceStaysFlat() throws {
        let (url, recordings) = try recording([0.0005])
        defer { delete(recordings) }
        #expect(try RecordingLevels.read(url).allSatisfy { $0 < 0.1 })
    }

    @Test func aRecordingOpensAtItsStartAndAnUnreadableOneDoesNot() async throws {
        let (url, recordings) = try recording([0])
        defer { delete(recordings) }
        let player = RecordingPlayer()
        player.toggle()
        #expect(!player.playing, "Nothing is open")
        #expect(player.open(url))
        #expect(abs(player.duration - 1) < 0.2 && player.position == 0)
        let deadline = ContinuousClock.now + .seconds(2)
        while player.levels.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(player.levels.count == RecordingLevels.count)
        player.close()
        #expect(player.duration == 0 && player.levels.isEmpty)

        let broken = recordings.directory.appendingPathComponent("broken.m4a")
        try Data("no sound".utf8).write(to: broken)
        #expect(!player.open(broken))
        #expect(player.duration == 0)
    }

    /// Silent, and skipped where no sound device can play it.
    @Test func pausingKeepsThePlaceAndStoppingGoesBackToTheStart() async throws {
        // Long enough not to end while other tests hold the main actor.
        let (url, recordings) = try recording([0], samples: 480_000)
        defer { delete(recordings) }
        let player = RecordingPlayer()
        #expect(player.open(url))
        player.toggle()
        guard player.playing else { return }
        let deadline = ContinuousClock.now + .seconds(5)
        while player.position == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        player.toggle()
        #expect(!player.playing && player.position > 0)
        player.stop()
        #expect(player.position == 0)
    }

    @Test func nothingPlaysWhileTheMicrophoneIsOn() throws {
        let (url, recordings) = try recording([0], samples: 480_000)
        defer { delete(recordings) }
        let player = RecordingPlayer()
        #expect(player.open(url))
        player.microphoneOn = true
        player.toggle()
        #expect(!player.playing)
        player.microphoneOn = false
        player.toggle()
        guard player.playing else { return }
        player.microphoneOn = true
        #expect(!player.playing && player.position == 0, "It would hear the recording")
    }

    @Test func theEndGoesBackToTheStart() async throws {
        let (url, recordings) = try recording([0], samples: 1_600)
        defer { delete(recordings) }
        let player = RecordingPlayer()
        #expect(player.open(url))
        player.toggle()
        let deadline = ContinuousClock.now + .seconds(2)
        while player.playing, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!player.playing && player.position == 0)
    }
}
