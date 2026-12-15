import Darwin
import Foundation

/// The App and helper share this directory. Lock its stable parent across writes, publication
/// and cleanup so an interrupted download stays resumable until a complete model replaces it.
struct ModelStaging {
    let parent: URL
    let partial: URL

    init(for destination: URL) {
        parent = destination.deletingLastPathComponent()
        partial = parent.appending(path: ".\(destination.lastPathComponent).partial")
    }

    func lock() throws -> Int32 {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        return try SpeechModelLibrary.lockDownload(in: parent)
    }

    func unlock(_ descriptor: Int32) {
        // rmdir removes only an empty stage. Leave any completed files or partial transfers for a retry.
        _ = rmdir(partial.path)
        close(descriptor)
    }

    static func discard(_ stage: URL) throws {
        try recoverPublication(in: stage)
        try FileManager.default.removeItem(at: stage)
    }

    static func hasDownload(in stage: URL) throws -> Bool {
        let entries = try FileManager.default.contentsOfDirectory(atPath: stage.path)
        if let name = markerName(in: entries) {
            return try pendingDirectory(in: stage, name: name) != nil
        }
        return entries.contains { $0 != ModelInstallation.recordName }
    }

    static func swap(_ first: URL, _ second: URL) throws {
        guard renameatx_np(AT_FDCWD, first.path, AT_FDCWD, second.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
    }

    /// Move the incoming directory to the path that will hold the previous installation. Leave
    /// only a link to its fresh receipt in .partial, so the weights never gain an extra link.
    static func reservePrevious(for stage: URL) throws -> URL {
        let fm = FileManager.default
        let name = ".previous-\(UUID())"
        let reserved = stage.deletingLastPathComponent().appending(path: name)
        // Record the reservation before creating it. A quit during setup must not strand a
        // directory that looks like a previous installation.
        let intent = stage.appending(path: name)
        try fm.linkItem(at: stage.appending(path: ModelInstallation.recordName), to: intent)
        do {
            try fm.createDirectory(at: reserved, withIntermediateDirectories: false)
            try fm.linkItem(at: intent, to: reserved.appending(path: name))
            try swap(stage, reserved)
            try fm.removeItem(at: reserved.appending(path: name))
            return reserved
        } catch {
            try recoverPublication(in: stage)
            throw error
        }
    }

    private static func isReservationName(_ name: String) -> Bool {
        name.hasPrefix(".previous-") && UUID(uuidString: String(name.dropFirst(".previous-".count))) != nil
    }

    private static func markerName(in entries: [String]) -> String? {
        let files = entries.filter { $0 != ".DS_Store" }
        guard files.count == 1, let name = files.first, isReservationName(name) else { return nil }
        return name
    }

    private static func info(_ url: URL) throws -> stat? {
        var result = stat()
        if lstat(url.path, &result) == 0 { return result }
        if errno == ENOENT { return nil }
        throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }

    private static func matches(_ marker: stat, in directory: URL, file: String = ModelInstallation.recordName) throws
        -> Bool
    {
        guard let folder = try info(directory), folder.st_mode & S_IFMT == S_IFDIR,
            let receipt = try info(directory.appending(path: file))
        else { return false }
        return marker.st_dev == receipt.st_dev && marker.st_ino == receipt.st_ino
    }

    /// The marker follows the new receipt. Once installed, the old directory may be unreadable.
    /// Before the swap it is the destination that may be unreadable, so still check the reservation.
    private static func pendingDirectory(in stage: URL, name: String) throws -> URL? {
        guard let marker = try info(stage.appending(path: name)), marker.st_mode & S_IFMT == S_IFREG else { return nil }
        let revision = stage.lastPathComponent.dropFirst().dropLast(".partial".count)
        if !revision.isEmpty, revision != ".", revision != ".." {
            let installed = stage.deletingLastPathComponent().appending(path: String(revision))
            if (try? matches(marker, in: installed)) == true { return nil }
        }
        let reserved = stage.deletingLastPathComponent().appending(path: name)
        return try matches(marker, in: reserved) ? reserved : nil
    }

    /// The intent identifies this download even if it stopped before linking the second marker.
    private static func cancelReservation(in stage: URL, name: String) throws {
        let fm = FileManager.default
        let intent = stage.appending(path: name)
        guard let marker = try info(intent), marker.st_mode & S_IFMT == S_IFREG, try matches(marker, in: stage)
        else { return }
        let reserved = stage.deletingLastPathComponent().appending(path: name)
        if try matches(marker, in: reserved, file: name) {
            try fm.removeItem(at: reserved.appending(path: name))
        }
        try removeEmptyReservation(reserved)
        try fm.removeItem(at: intent)
    }

    /// Finder can write metadata at any point, including before the first swap. Never follow a
    /// replacement symlink or remove metadata alongside a real backup.
    private static func removeEmptyReservation(_ reserved: URL) throws {
        guard let folder = try info(reserved), folder.st_mode & S_IFMT == S_IFDIR else { return }
        let metadata = reserved.appending(path: ".DS_Store")
        if let file = try info(metadata), file.st_mode & S_IFMT == S_IFREG,
            try FileManager.default.contentsOfDirectory(atPath: reserved.path) == [".DS_Store"],
            unlink(metadata.path) != 0, errno != ENOENT
        {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        if rmdir(reserved.path) != 0, errno != ENOENT, errno != ENOTEMPTY, errno != ENOTDIR {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
    }

    /// Restore the staged directory under the parent lock before resuming or discarding it.
    static func recoverPublication(in stage: URL) throws {
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(atPath: stage.path)
        if let name = markerName(in: entries) {
            guard let reserved = try pendingDirectory(in: stage, name: name) else { return }
            // Make recovery itself safe to interrupt after swapping the download back.
            let intent = reserved.appending(path: name)
            if try info(intent) == nil { try fm.linkItem(at: stage.appending(path: name), to: intent) }
            try swap(stage, reserved)
            try cancelReservation(in: stage, name: name)
        } else {
            for name in entries where isReservationName(name) {
                try cancelReservation(in: stage, name: name)
            }
        }
    }
}
