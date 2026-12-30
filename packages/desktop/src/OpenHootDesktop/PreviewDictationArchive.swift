import Carbon.HIToolbox
import Darwin
import Foundation

/// Local replay files for one explicitly requested Preview launch. Never stage audio
/// on disk while the user can still discard a dictation or turn it into a task.
@MainActor
package final class PreviewDictationArchive {
    private let home: URL
    private let enabled: Bool
    private let secure: () -> Bool
    private var recording: String?
    private var frames = [Data]()
    private var byteCount = 0

    package convenience init(home: URL) {
        let key = "openhoot.keepDictationAudio"
        self.init(
            home: home,
            enabled: Self.permitsArchive(
                bundleID: Bundle.main.bundleIdentifier,
                environment: Bundle.main.object(forInfoDictionaryKey: "OpenHootEnvironment") as? String,
                requested: CommandLine.arguments.contains("-" + key) && UserDefaults.standard.bool(forKey: key)),
            secure: { IsSecureEventInputEnabled() })
    }

    static func permitsArchive(bundleID: String?, environment: String?, requested: Bool) -> Bool {
        requested && environment == "preview" && bundleID == DesktopLaunch.previewBundleID
    }

    init(home: URL, enabled: Bool, secure: @escaping () -> Bool) {
        self.home = home
        self.enabled = enabled
        self.secure = secure
    }

    package func begin(id: String, privacy: FieldPrivacy, microphone: Bool, systemAudio: Bool, practice: Bool) {
        cancel()
        guard enabled, !id.isEmpty, microphone, !systemAudio, !practice, privacy != .sensitive, !secure() else {
            return
        }
        recording = id
    }

    package func append(_ pcm: Data, id: String) {
        guard recording == id, !pcm.isEmpty else { return }
        // Keep the original immutable frame storage. Never concatenate a second
        // recording or silently save a truncated or misaligned RIFF file.
        guard !secure(), pcm.count.isMultiple(of: 2), pcm.count <= Int(UInt32.max) - 36 - byteCount else {
            return cancel()
        }
        frames.append(pcm)
        byteCount += pcm.count
    }

    package func cancel() {
        recording = nil
        frames = []
        byteCount = 0
    }

    /// Only a matching, completed dictation is committed. Starting another
    /// recording does not wait for this write or inherit any of its frames.
    @discardableResult
    package func finish(id: String) -> Task<Bool, Never>? {
        guard recording == id else { return nil }
        defer { cancel() }
        guard byteCount > 0, !secure() else { return nil }
        return Task.detached(priority: .utility) { [home, frames, byteCount] in
            do {
                try Self.write(home: home, frames: frames, byteCount: byteCount)
                return true
            } catch {
                InputDiagnostics.record("replay", "writeFailed")
                return false
            }
        }
    }

    private nonisolated static func directory(in parent: Int32, name: String, privateOnly: Bool) throws -> Int32 {
        guard mkdirat(parent, name, 0o700) == 0 || errno == EEXIST else { throw CocoaError(.fileWriteNoPermission) }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & (privateOnly ? 0o077 : 0o022) == 0
        else {
            close(fd)
            throw CocoaError(.fileWriteNoPermission)
        }
        return fd
    }

    private nonisolated static func write(home: URL, frames: [Data], byteCount: Int) throws {
        let root = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(root) }
        let input = try directory(in: root, name: "openhoot-input", privateOnly: false)
        defer { close(input) }
        let folder = try directory(in: input, name: "replay-audio", privateOnly: true)
        defer { close(folder) }

        let name = UUID().uuidString.lowercased()
        let part = ".\(name).partial"
        let fd = openat(folder, part, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var published = false
        defer { if !published { unlinkat(folder, part, 0) } }

        // The reviewer uses the same signed 16-bit, 16 kHz mono PCM. Fill in
        // only the two length fields of its empty WAV header and stream the rest.
        var header = AstraWordReviewExchange.wav(Data())
        withUnsafeBytes(of: UInt32(36 + byteCount).littleEndian) { header.replaceSubrange(4..<8, with: $0) }
        withUnsafeBytes(of: UInt32(byteCount).littleEndian) { header.replaceSubrange(40..<44, with: $0) }
        try handle.write(contentsOf: header)
        for frame in frames { try handle.write(contentsOf: frame) }
        try handle.synchronize()
        try handle.close()
        guard renameatx_np(folder, part, folder, "\(name).wav", UInt32(RENAME_EXCL)) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        published = true
    }
}
