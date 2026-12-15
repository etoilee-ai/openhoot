import CryptoKit
import Darwin
import Foundation
import Synchronization

/// Identifies the regular file behind a model path, including a Hub snapshot's symlink.
package struct ModelFileIdentity: Hashable, Sendable {
    private struct Timestamp: Hashable, Sendable {
        let seconds: Int
        let nanoseconds: Int

        init(_ time: timespec) {
            seconds = time.tv_sec
            nanoseconds = time.tv_nsec
        }
    }

    let device: UInt64
    let inode: UInt64
    let bytes: Int64
    let writeGeneration: UInt32?
    private let modified: Timestamp
    private let statusChanged: Timestamp?

    fileprivate var objectKey: NSString { "\(device):\(inode)" as NSString }

    /// Removing another hard link changes ctime without touching the file data.
    fileprivate func hasSameDataAttributes(as other: Self) -> Bool {
        device == other.device && inode == other.inode && bytes == other.bytes
            && modified == other.modified && writeGeneration == other.writeGeneration
    }

    fileprivate func matches(_ descriptor: Int32) -> Bool {
        var info = stat()
        return fstat(descriptor, &info) == 0 && matches(info)
    }

    fileprivate func matches(_ info: stat) -> Bool {
        UInt64(UInt32(bitPattern: info.st_dev)) == device && info.st_ino == inode
    }

    init?(at url: URL, asLinkSourceFor file: LocalSpeechModel.File? = nil) {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        if let file {
            // Immutable and append-only files remain readable but Darwin forbids new hard links to them.
            let blocked = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
            guard info.st_size == file.bytes, info.st_flags & blocked == 0 else { return nil }
        }
        device = UInt64(UInt32(bitPattern: info.st_dev))
        inode = info.st_ino
        bytes = info.st_size
        modified = Timestamp(info.st_mtimespec)
        writeGeneration = Self.writeGeneration(at: url)
        statusChanged = writeGeneration == nil ? Timestamp(info.st_ctimespec) : nil
    }

    /// The filesystem increments this counter for data writes, including ones that restore the
    /// modification time. Creating or removing a hard link leaves it unchanged.
    private static func writeGeneration(at url: URL) -> UInt32? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_GEN_COUNT)
        var result: (length: UInt32, generation: UInt32) = (0, 0)
        let size = MemoryLayout.size(ofValue: result)
        guard getattrlist(url.path, &attributes, &result, size, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0,
            result.length == size, result.generation != 0
        else { return nil }
        return result.generation
    }
}

/// Bind readiness to the published files that passed verification. A replacement
/// between hashing and updating Settings must not inherit the previous files' result.
package struct VerifiedModelFiles: Sendable {
    private let model: LocalSpeechModel
    private let identities: [ModelFileIdentity]

    package init(_ model: LocalSpeechModel, in library: SpeechModelLibrary, identities: [ModelFileIdentity]) throws {
        self.model = model
        self.identities = identities
        guard !needsRecheck(in: library) else { throw ModelFileError.invalid(model) }
    }

    package func needsRecheck(in library: SpeechModelLibrary) -> Bool {
        guard model.files.count == identities.count, library.hasInstallation(for: model) else { return true }
        let directory = library.directory(for: model)
        return zip(model.files, identities).contains { file, identity in
            ModelFileIdentity(at: directory.appending(path: file.name)) != identity
        }
    }
}

/// Remember the files that were available when local verification started. A scan
/// needs only their identities. The verifier monitors files while reading their data.
package struct ModelVerificationSources: Sendable {
    package let model: LocalSpeechModel
    private var copies: [[ModelFileIdentity]]

    package init?(_ model: LocalSpeechModel, in library: SpeechModelLibrary) {
        func candidate(_ url: URL, for file: LocalSpeechModel.File) -> ModelFileIdentity? {
            guard let identity = ModelFileIdentity(at: url), identity.bytes == file.bytes else { return nil }
            return identity
        }

        let locations = library.locations(for: model)
        self.model = model
        copies = locations.compactMap { location in
            let files = model.files.compactMap { candidate(location.directory.appending(path: $0.name), for: $0) }
            return files.count == model.files.count ? files : nil
        }
        guard !copies.isEmpty else { return nil }
        // Offline preparation requires a complete snapshot before the installer can
        // reuse individual files from blobs and other, incomplete snapshots.
        if locations.contains(where: { $0.source == .hub }) {
            for file in model.files {
                // Unlocking a source can make it usable without changing its write generation.
                let sources = library.hubFiles(for: file, of: model)
                copies.append(sources.compactMap { ModelFileIdentity(at: $0, asLinkSourceFor: file) })
            }
        }
    }

    package mutating func markUnavailable() {
        copies.removeAll()
    }

    package func needsRecheck(in library: SpeechModelLibrary) -> Bool {
        guard let current = Self(model, in: library) else { return false }
        return current.copies != copies
    }
}

/// Tracks local files whose filesystem cannot supply a content generation. Arm the kernel
/// notification before hashing, then poll it synchronously before trusting the checksum.
private final class ModelFileChangeMonitor {
    private let events: FileHandle
    private let lifetime: any DispatchSourceFileSystemObject

    init?(at url: URL, for identity: ModelFileIdentity) {
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let watched = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var volume = statfs()
        guard identity.matches(fd), fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else {
            return nil
        }
        let queue = kqueue()
        guard queue >= 0 else { return nil }
        events = FileHandle(fileDescriptor: queue, closeOnDealloc: true)
        let supportsLinks =
            (try? url.resourceValues(forKeys: [.volumeSupportsHardLinksKey]).volumeSupportsHardLinks) == true
        var change = kevent()
        change.ident = UInt(fd)
        change.filter = Int16(EVFILT_VNODE)
        change.flags = UInt16(EV_ADD | EV_ONESHOT)
        change.fflags = UInt32(NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB | NOTE_REVOKE)
        if !supportsLinks { change.fflags |= UInt32(NOTE_DELETE | NOTE_RENAME) }
        guard kevent(queue, &change, 1, nil, 0, nil) == 0 else { return nil }

        // Darwin reports a deletion for every unlinked name. Keep watching writes through the
        // surviving names, and release the inode promptly after the last one disappears.
        let lifetime = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.delete, .revoke],
            queue: .global(qos: .utility))
        self.lifetime = lifetime
        let releaseIfUnlinked = {
            var info = stat()
            // Volumes without hard links can still report a link count of one after deletion.
            let status = supportsLinks ? fstat(fd, &info) : stat(url.path, &info)
            if status != 0 || info.st_nlink == 0 || !identity.matches(info) { lifetime.cancel() }
        }
        lifetime.setRegistrationHandler(handler: releaseIfUnlinked)
        lifetime.setEventHandler {
            if !supportsLinks || lifetime.data.contains(.revoke) { lifetime.cancel() } else { releaseIfUnlinked() }
        }
        lifetime.setCancelHandler { try? watched.close() }
        lifetime.activate()
    }

    var unchanged: Bool {
        var queue = pollfd(fd: events.fileDescriptor, events: Int16(POLLIN), revents: 0)
        return poll(&queue, 1, 0) == 0 && !lifetime.isCancelled
    }

    deinit { lifetime.cancel() }
}

package actor ModelFileVerifier {
    private final class Checksum {
        let file: ModelFileIdentity
        let digest: String
        let monitor: ModelFileChangeMonitor?
        let number: UInt64

        init(file: ModelFileIdentity, digest: String, monitor: ModelFileChangeMonitor?, number: UInt64) {
            self.file = file
            self.digest = digest
            self.monitor = monitor
            self.number = number
        }
    }

    private let checksums = NSCache<NSString, Checksum>()
    // An installer waiting for a lock can take a checkpoint even while this actor hashes another model.
    private nonisolated let checkCount = Atomic<UInt64>(0)
    nonisolated var completedChecks: UInt64 { checkCount.load(ordering: .relaxed) }

    package init() {
        // Each monitored file uses two descriptors. Eviction only costs a fresh verification.
        checksums.countLimit = 16
    }

    package func verify(
        _ model: LocalSpeechModel, in directory: URL,
        reusingRejectionsAfter checkpoint: UInt64? = nil
    ) throws -> [ModelFileIdentity] {
        try model.files.map { file in
            try verify(file, of: model, at: directory.appending(path: file.name), reusingRejectionsAfter: checkpoint)
        }
    }

    private func checksum(for file: ModelFileIdentity) -> Checksum? {
        guard let result = checksums.object(forKey: file.objectKey), result.file.hasSameDataAttributes(as: file) else {
            return nil
        }
        return result
    }

    func observedDigest(for file: ModelFileIdentity) -> String? {
        checksum(for: file)?.digest
    }

    func verify(
        _ file: LocalSpeechModel.File, of model: LocalSpeechModel, at url: URL,
        reusingRejectionsAfter checkpoint: UInt64? = nil
    ) throws -> ModelFileIdentity {
        try Task.checkCancellation()
        guard let identity = ModelFileIdentity(at: url) else { throw ModelFileError.missing(model) }
        guard identity.bytes == file.bytes else { throw ModelFileError.invalid(model) }
        if let cached = checksum(for: identity),
            identity.writeGeneration != nil || cached.monitor?.unchanged == true
        {
            if cached.digest == file.sha256 { return identity }
            if identity.writeGeneration != nil { throw ModelFileError.invalid(model) }
            // Reuse this unversioned rejection only while the source is still unchanged within
            // the same import. A repaired source is verified again before direct use.
            if let checkpoint, cached.number > checkpoint { throw ModelFileError.invalid(model) }
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard identity.matches(handle.fileDescriptor) else { throw ModelFileError.invalid(model) }
        let monitor = identity.writeGeneration == nil ? ModelFileChangeMonitor(at: url, for: identity) : nil
        var sha = SHA256()
        while let block = try handle.read(upToCount: 4 * 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            sha.update(data: block)
        }
        let digest = sha.finalize().map { String(format: "%02x", $0) }.joined()
        // A read error or a replacement during the read says nothing about the next attempt.
        guard ModelFileIdentity(at: url) == identity, monitor?.unchanged != false else {
            throw ModelFileError.invalid(model)
        }
        let number = checkCount.wrappingAdd(1, ordering: .relaxed).newValue
        let checksum = Checksum(file: identity, digest: digest, monitor: monitor, number: number)
        checksums.setObject(checksum, forKey: identity.objectKey)
        guard digest == file.sha256 else { throw ModelFileError.invalid(model) }
        return identity
    }
}

struct ModelFileError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
    static func missing(_ model: LocalSpeechModel) -> Self {
        guard model.isDownloadable else {
            return Self("No local copy of \(model.variantName) is available. Choose another model in Settings.")
        }
        return Self("Install \(model.variantName) in Settings.")
    }

    static func unrecognizedDownload(_ model: LocalSpeechModel) -> Self {
        let action = model.isDownloadable ? "Discard it in Settings and download again." : "Discard it in Settings."
        return Self("Unrecognized files in the unfinished installation of \(model.variantName). \(action)")
    }

    static func invalid(_ model: LocalSpeechModel) -> Self {
        let action = model.isDownloadable ? "Reinstall it in Settings." : "Choose another model in Settings."
        return Self("\(model.variantName) failed verification. \(action)")
    }
}
