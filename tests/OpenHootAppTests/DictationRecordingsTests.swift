import AVFoundation
import Foundation
import Testing

@testable import OpenHootDesktop

/// Recordings exist only while Keep recordings is on, and for seven days.
@Suite
struct DictationRecordingsTests {
    private func recordings() -> DictationRecordings {
        DictationRecordings(
            home: FileManager.default.temporaryDirectory.appendingPathComponent("openhoot-rec-\(UUID().uuidString)"))
    }

    private var second: DictationRecording {
        var recording = DictationRecording()
        let samples = (0..<16_000).map { Int16(sin(Double($0) / 12) * 9_000) }
        recording.append(samples.withUnsafeBytes { Data($0) })
        return recording
    }

    @Test func aRecordingPlaysBackPrivatelyAndExpires() throws {
        let recordings = recordings()
        defer { try? FileManager.default.removeItem(at: recordings.directory.deletingLastPathComponent()) }
        let id = UUID().uuidString
        #expect(recordings.url(for: id) == nil)
        try recordings.save(second, id: id)
        let url = try #require(recordings.url(for: id))
        let file = try AVAudioFile(forReading: url)
        #expect(abs(Double(file.length) / file.processingFormat.sampleRate - 1) < 0.2)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        let kept = try FileManager.default.contentsOfDirectory(atPath: recordings.directory.path)
        #expect(kept == ["\(id).m4a"], "Nothing half-written is left")
        recordings.expire(at: Date().addingTimeInterval(6 * 24 * 60 * 60))
        #expect(recordings.url(for: id) != nil)
        recordings.expire(at: Date().addingTimeInterval(8 * 24 * 60 * 60))
        #expect(recordings.url(for: id) == nil)
    }

    @Test func onlyADictationIdNamesAFile() throws {
        let recordings = recordings()
        try recordings.save(second, id: "../history")
        #expect(!FileManager.default.fileExists(atPath: recordings.directory.path))
        #expect(recordings.url(for: "../history") == nil)
    }

    @Test func aVeryLongDictationKeepsNoRecording() {
        var recording = DictationRecording()
        recording.append(Data(count: Int(DictationRecording.longest) * 32_000))
        #expect(!recording.tooLong && !recording.samples.isEmpty)
        recording.append(Data(count: 2))
        recording.append(Data(count: 2))
        #expect(recording.tooLong && recording.samples.isEmpty)
    }
}
