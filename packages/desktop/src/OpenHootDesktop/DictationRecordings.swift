import AVFoundation
import Foundation

/// The microphone's sound of one dictation, held in memory while the person speaks. It reaches the
/// disk only once the text was delivered outside a private field.
package struct DictationRecording: Sendable {
    /// Longer dictations keep their text but no recording.
    package static let longest: TimeInterval = 30 * 60
    private static let bytesPerSecond = 2 * 16_000

    /// 16 kHz mono 16-bit samples, as the microphone hands them to the helper.
    package private(set) var samples = Data()
    package private(set) var tooLong = false

    package init() {}

    package mutating func append(_ bytes: Data) {
        guard !tooLong else { return }
        guard samples.count + bytes.count <= Int(Self.longest) * Self.bytesPerSecond else {
            tooLong = true
            samples = Data()
            return
        }
        samples.append(bytes)
    }
}

/// Recordings of dictations, kept on this Mac only while Keep recordings is on, for seven days.
package struct DictationRecordings: Sendable {
    package static let keptFor: TimeInterval = 7 * 24 * 60 * 60
    package let directory: URL

    package init(home: URL) {
        directory = home.appendingPathComponent("openhoot-input", isDirectory: true)
            .appendingPathComponent("recordings", isDirectory: true)
    }

    /// The recording of a dictation, or nil without one.
    package func url(for id: String) -> URL? {
        guard let url = file(id), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// The day a recording is deleted.
    package func keptUntil(_ id: String) -> Date? {
        url(for: id).flatMap(Self.modified)?.addingTimeInterval(Self.keptFor)
    }

    package func save(_ recording: DictationRecording, id: String) throws {
        guard !recording.samples.isEmpty, let url = file(id) else { return }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // A backup would keep them longer than seven days.
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        // History finds the recording only once it is complete.
        let partial = directory.appendingPathComponent("\(id).partial.\(Self.pathExtension)")
        do {
            try Self.write(recording.samples, to: partial)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partial.path)
            try FileManager.default.moveItem(at: partial, to: url)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    package func remove(_ id: String) {
        guard let url = url(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Delete recordings past seven days. The ones already kept run out their time after the person
    /// turns Keep recordings off.
    package func expire(at now: Date = Date()) {
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in files where url.pathExtension == Self.pathExtension {
            guard (Self.modified(url) ?? .distantPast) < now.addingTimeInterval(-Self.keptFor) else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static let pathExtension = "m4a"

    /// Ids are UUIDs. Anything else could name a file outside the folder.
    private func file(_ id: String) -> URL? {
        guard UUID(uuidString: id) != nil else { return nil }
        return directory.appendingPathComponent("\(id).\(Self.pathExtension)")
    }

    private static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func write(_ samples: Data, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let block = 16_000
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(block))
        else { throw CocoaError(.fileWriteUnknown) }
        var offset = samples.startIndex
        while offset < samples.endIndex {
            let end = min(samples.endIndex, offset + block * 2)
            let frames = (end - offset) / 2
            guard frames > 0, let channel = buffer.int16ChannelData?[0] else { break }
            samples[offset..<offset + frames * 2].withUnsafeBytes { bytes in
                UnsafeMutableRawPointer(channel).copyMemory(from: bytes.baseAddress!, byteCount: frames * 2)
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            try file.write(from: buffer)
            offset = end
        }
    }
}
