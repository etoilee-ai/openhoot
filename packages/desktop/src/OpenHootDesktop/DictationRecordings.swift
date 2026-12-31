import AVFoundation
import Carbon.HIToolbox
import Foundation

/// The microphone recordings behind History: one compressed file per dictation in OPENHOOT_HOME,
/// readable only by this user and removed with its dictation or once its time is up.
/// Nothing reaches the disk until its dictation enters History.
@MainActor
package final class DictationRecordings {
    /// A finished capture's samples, held in memory until its dictation is saved or dropped.
    package struct Clip: Sendable {
        package let id: String
        fileprivate var frames: [Data] = []
        fileprivate var bytes = 0
    }

    package let directory: URL
    private let secure: () -> Bool
    private var clip: Clip?
    private nonisolated static let rate = 16_000.0

    package convenience init(home: URL) {
        self.init(home: home, secure: { IsSecureEventInputEnabled() })
    }

    init(home: URL, secure: @escaping () -> Bool) {
        directory = home.appendingPathComponent("openhoot-input/recordings", isDirectory: true)
        self.secure = secure
    }

    /// `eligible` is false for private fields, system audio and practice.
    package func begin(id: String, eligible: Bool) {
        cancel()
        guard eligible, !secure(), UUID(uuidString: id) != nil else { return }
        clip = Clip(id: id)
    }

    package func append(_ pcm: Data, id: String) {
        guard clip?.id == id, !pcm.isEmpty else { return }
        guard !secure(), pcm.count.isMultiple(of: 2) else { return cancel() }
        clip?.frames.append(pcm)
        clip?.bytes += pcm.count
    }

    package func cancel() { clip = nil }

    /// The complete recording of a finished dictation. Another capture can begin at once.
    package func finish(id: String) -> Clip? {
        guard let clip, clip.id == id else { return nil }
        self.clip = nil
        return clip.bytes > 0 && !secure() ? clip : nil
    }

    package func save(_ clip: Clip) -> Task<Bool, Never> {
        Task.detached(priority: .utility) { [directory] in
            do {
                try Self.write(clip, in: directory)
                return true
            } catch {
                return false
            }
        }
    }

    package func url(id: String) -> URL? {
        UUID(uuidString: id).map { _ in directory.appendingPathComponent("\(id).m4a") }
    }

    /// A recording that is already gone counts as removed.
    package func remove(id: String) throws {
        guard let url = url(id: id), FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    /// Goes by the file's own date, so an unreadable History never takes its recordings with it.
    /// Without a time nothing expires.
    package func expire(keptFor: TimeInterval?, at now: Date = Date()) {
        guard let keptFor else { return }
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "m4a" || file.pathExtension == "part" {
            guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                date < now.addingTimeInterval(-keptFor)
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private nonisolated static func write(_ clip: Clip, in directory: URL) throws {
        let files = FileManager.default
        // Never follow a redirected folder out of the app's own data.
        for folder in [directory, directory.deletingLastPathComponent()] {
            guard (try? files.destinationOfSymbolicLink(atPath: folder.path)) == nil else {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        try files.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let part = directory.appendingPathComponent("\(clip.id).part")
        try? files.removeItem(at: part)
        defer { try? files.removeItem(at: part) }
        try encode(clip, to: part)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: part.path)
        try files.moveItem(at: part, to: directory.appendingPathComponent("\(clip.id).m4a"))
    }

    private nonisolated static func encode(_ clip: Clip, to url: URL) throws {
        // The type hint names the container; the extension says the file is unfinished.
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVAudioFileTypeKey: kAudioFileM4AType, AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
            ], commonFormat: .pcmFormatInt16, interleaved: true)
        for frame in clip.frames {
            let count = AVAudioFrameCount(frame.count / 2)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count),
                let samples = buffer.int16ChannelData
            else { throw CocoaError(.fileWriteUnknown) }
            frame.withUnsafeBytes { bytes in
                UnsafeMutableRawPointer(samples[0]).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
            }
            buffer.frameLength = count
            try file.write(from: buffer)
        }
    }

    package struct Shape: Sendable {
        /// Loudness from the start, 0 to 1.
        package let levels: [Double]
        package let seconds: Double
    }

    /// Nil when the recording cannot be played.
    package nonisolated static func shape(of url: URL, count: Int = 160) async -> Shape? {
        await Task.detached(priority: .userInitiated) {
            guard let file = try? AVAudioFile(forReading: url), file.length > 0,
                let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192)
            else { return nil }
            var sums = [Double](repeating: 0, count: count)
            var sizes = [Double](repeating: 0, count: count)
            var position = 0
            while file.framePosition < file.length {
                guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0,
                    let samples = buffer.floatChannelData?[0]
                else { break }
                for index in 0..<Int(buffer.frameLength) {
                    let bucket = min(count - 1, position * count / Int(file.length))
                    sums[bucket] += Double(samples[index] * samples[index])
                    sizes[bucket] += 1
                    position += 1
                }
            }
            let loudness = zip(sums, sizes).map { $1 > 0 ? ($0 / $1).squareRoot() : 0 }
            // A quiet voice still fills the bars. Near silence stays flat.
            let peak = max(loudness.max() ?? 0, 0.01)
            return Shape(
                levels: loudness.map { $0 / peak },
                seconds: Double(file.length) / file.processingFormat.sampleRate)
        }.value
    }
}
