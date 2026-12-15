import Darwin
import Foundation

struct ModelDownloadInUse: LocalizedError {
    var errorDescription: String? { "Another installation is using this model. Try again when it finishes." }
}

extension SpeechModelLibrary {
    /// Find interrupted downloads after a relaunch, including revisions staged by earlier builds.
    package var partialDownloadIDs: Set<String> {
        var ids = Set<String>()
        let fm = FileManager.default
        for kind in ["transcription", "polish"] {
            let parents =
                (try? fm.contentsOfDirectory(
                    at: root.appending(path: kind),
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles))
                ?? []
            for parent in parents where Self.isDownloadDirectory(parent) {
                let stages = (try? Self.downloadStages(in: parent)) ?? []
                let hasFiles = stages.contains { stage in
                    if let hasDownload = try? ModelStaging.hasDownload(in: stage) { return hasDownload }
                    // Keep an unreadable stage available to discard if it still exists.
                    return fm.fileExists(atPath: stage.path)
                }
                if hasFiles { ids.insert(parent.lastPathComponent) }
            }
        }
        return ids
    }

    package func discardPartialDownload(for model: LocalSpeechModel) async throws {
        // An unrelated or unreadable marker does not own these files. If it matches,
        // compare it again under the library lock before removing it.
        func clearMatchingMarker() throws {
            if resumingDownload() == model.id { try saveResumingDownload(nil, replacing: model.id) }
        }
        let parent = directory(for: model).deletingLastPathComponent()
        let fm = FileManager.default
        guard fm.fileExists(atPath: parent.path) else {
            try clearMatchingMarker()
            return
        }
        let lock = try Self.lockDownload(in: parent)
        defer { close(lock) }
        try clearMatchingMarker()
        for stage in try Self.downloadStages(in: parent) {
            try ModelStaging.discard(stage)
        }
    }

    static func downloadStages(in parent: URL) throws -> [URL] {
        let children = try FileManager.default.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return children.filter {
            $0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent.hasSuffix(".partial") && isDownloadDirectory($0)
        }
    }

    private static func isDownloadDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink == false
    }

    /// A variant's parent outlives its staging directory. Only the short, synchronous updates
    /// to the shared resume marker block on the model root.
    static func lockDownload(in parent: URL, wait: Bool = false) throws -> Int32 {
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        while flock(fd, wait ? LOCK_EX : LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            close(fd)
            if code == EWOULDBLOCK { throw ModelDownloadInUse() }
            throw POSIXError(.init(rawValue: code) ?? .EIO)
        }
        return fd
    }
}
