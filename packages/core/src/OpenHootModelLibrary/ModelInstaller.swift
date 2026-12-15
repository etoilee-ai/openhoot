import Darwin
import Foundation

package struct ModelInstaller: Sendable {
    /// Only an explicit desktop download supplies a transfer. Cache reuse stays offline.
    package typealias Download =
        @Sendable (
            LocalSpeechModel.File, URL, @escaping @Sendable (Int64) -> Void
        ) async throws -> Void

    private let library: SpeechModelLibrary
    private let verifier: ModelFileVerifier
    private let sleepBeforeLockRetry: @Sendable (Duration) async throws -> Void

    package init(
        library: SpeechModelLibrary, verifier: ModelFileVerifier,
        sleepBeforeLockRetry: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.library = library
        self.verifier = verifier
        self.sleepBeforeLockRetry = sleepBeforeLockRetry
    }

    package func install(
        _ model: LocalSpeechModel, download: Download? = nil,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try Task.checkCancellation()
        let checkpoint = verifier.completedChecks
        do {
            try await installFiles(
                for: model, download: download, since: checkpoint, progress: progress)
        } catch {
            try Task.checkCancellation()
            guard try await installationIsReady(for: model, since: checkpoint) else { throw error }
            progress(model.bytes)
        }
    }

    private func installationIsReady(for model: LocalSpeechModel, since checkpoint: UInt64) async throws -> Bool {
        try Task.checkCancellation()
        let destination = library.directory(for: model)
        guard library.hasInstallation(for: model) else { return false }
        let valid = try? await verifier.verify(model, in: destination, reusingRejectionsAfter: checkpoint)
        try Task.checkCancellation()
        return valid != nil
    }

    private func installationLock(
        for model: LocalSpeechModel, staging: ModelStaging,
        since checkpoint: UInt64
    ) async throws -> Int32? {
        if try await installationIsReady(for: model, since: checkpoint) { return nil }
        while true {
            try Task.checkCancellation()
            do { return try staging.lock() } catch is ModelDownloadInUse {
                if try await installationIsReady(for: model, since: checkpoint) { return nil }
                try await sleepBeforeLockRetry(.milliseconds(100))
            }
        }
    }

    private func installFiles(
        for model: LocalSpeechModel, download: Download?, since checkpoint: UInt64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let destination = library.directory(for: model)
        let staging = ModelStaging(for: destination)
        guard let lock = try await installationLock(for: model, staging: staging, since: checkpoint) else {
            progress(model.bytes)
            return
        }
        defer { staging.unlock(lock) }
        // Another process may have published the model before we acquired the lock.
        if try await installationIsReady(for: model, since: checkpoint) {
            progress(model.bytes)
            return
        }
        let staged = staging.partial
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        try ModelStaging.recoverPublication(in: staged)
        if download != nil { Self.removeAbandonedStaging(in: staging.parent, keeping: staged) }
        var receipt =
            ModelInstallation.recorded(in: staged)
            ?? library.previousInstallation(for: model, partial: true) ?? ModelInstallation()
        var completed: Int64 = 0
        for file in model.files {
            let target = staged.appending(path: file.name)
            let candidates = library.hubFiles(for: file, of: model)
            if FileManager.default.fileExists(atPath: target.path), !receipt.contains(file, at: target) {
                // The process may have stopped immediately after linking a Hub file.
                guard let identity = ModelFileIdentity(at: target),
                    candidates.contains(where: { ModelFileIdentity(at: $0) == identity })
                else { throw ModelFileError.unrecognizedDownload(model) }
            }
            if try await verifier.stageFile(file, of: model, from: candidates, at: target) == nil {
                let part = target.appendingPathExtension("part")
                let size = ModelFileIdentity(at: part)?.bytes
                if size != file.bytes {
                    guard let download else { throw ModelFileError.invalid(model) }
                    if let size, size > 0, !receipt.contains(file, at: part) {
                        throw ModelFileError.unrecognizedDownload(model)
                    }
                    if size == nil {
                        let fd = open(part.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                        close(fd)
                    }
                    // Record the file before the first byte, covering interruption during both
                    // verification and the rename. A replaced file cannot resume this transfer.
                    try receipt.remember(file, in: staged, part: part)
                    let offset = completed
                    try await download(file, part) { progress(offset + min($0, file.bytes)) }
                }
                guard receipt.contains(file, at: part) else { throw ModelFileError.unrecognizedDownload(model) }
                do {
                    _ = try await verifier.verify(file, of: model, at: part)
                } catch {
                    if !(error is CancellationError) { try? FileManager.default.removeItem(at: part) }
                    throw error
                }
                try FileManager.default.moveItem(at: part, to: target)
            }
            try receipt.remember(file, in: staged)
            completed += file.bytes
            progress(completed)
        }
        let preserve = FileManager.default.fileExists(atPath: destination.path) && !library.hasInstallation(for: model)
        try Self.publish(staged, at: destination, for: model, preservePrevious: preserve)
    }

    /// Atomically publish all components. A repair exchanges the old snapshot with the staged one.
    static func publish(_ staged: URL, at destination: URL, for model: LocalSpeechModel, preservePrevious: Bool = false)
        throws
    {
        try Task.checkCancellation()
        // A revision's staging folder can outlive a change to the files selected from that revision.
        let names = model.files.map(\.name)
        let fm = FileManager.default
        for entry in try fm.contentsOfDirectory(atPath: staged.path)
        where entry != ModelInstallation.recordName && !names.contains(entry)
            && !names.contains(where: { $0.hasPrefix(entry + "/") })
        {
            try fm.removeItem(at: staged.appending(path: entry))
        }
        try ModelInstallation.record(model, in: staged)
        if rename(staged.path, destination.path) != 0 {
            guard errno == ENOTEMPTY || errno == EEXIST else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            try exchange(staged, with: destination, preservePrevious: preservePrevious)
        }
        // Empty, or the snapshot a repair replaced.
        try? fm.removeItem(at: staged)
    }

    /// When replacing unregistered files, swap from a non-discardable sibling. At every interruption
    /// point the old directory is either still installed or already safe from staging cleanup.
    static func exchange(_ staged: URL, with destination: URL, preservePrevious: Bool) throws {
        let source = preservePrevious ? try ModelStaging.reservePrevious(for: staged) : staged
        do {
            try ModelStaging.swap(source, destination)
        } catch {
            if preservePrevious { try ModelStaging.recoverPublication(in: staged) }
            throw error
        }
    }

    /// Earlier builds staged each attempt under a new `.<UUID>.partial` name that a quit never
    /// removed, and other revisions' downloads can no longer finish.
    private static func removeAbandonedStaging(in parent: URL, keeping staged: URL) {
        for directory in (try? SpeechModelLibrary.downloadStages(in: parent)) ?? []
        where directory.lastPathComponent != staged.lastPathComponent {
            try? ModelStaging.discard(directory)
        }
    }
}
