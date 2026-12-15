import Darwin
import Foundation

extension SpeechModelLibrary {
    /// A Hub snapshot is an installation source. Inference always opens the verified OpenHoot files.
    package func prepareFiles(for model: LocalSpeechModel, using verifier: ModelFileVerifier) async throws
        -> (location: Location, identities: [ModelFileIdentity])
    {
        try Task.checkCancellation()
        let candidates = locations(for: model)
        if let installed = candidates.first, installed.source == .openhoot {
            do {
                return try await (installed, verifier.verify(model, in: installed.directory))
            } catch {
                try Task.checkCancellation()
                // A complete snapshot permits offline import. A distinct replacement can
                // come from a blob or a different, incomplete revision of that repository.
                guard candidates.contains(where: { $0.source == .hub }) else { throw error }
                let alternative = model.files.contains { file in
                    let original = ModelFileIdentity(at: installed.directory.appending(path: file.name))
                    return hubFiles(for: file, of: model).contains { source in
                        guard let cached = ModelFileIdentity(at: source, asLinkSourceFor: file) else { return false }
                        guard let original else { return true }
                        return cached.device == original.device && cached.inode != original.inode
                    }
                }
                guard alternative else { throw error }
            }
        }
        guard !candidates.isEmpty else { throw ModelFileError.missing(model) }
        try await ModelInstaller(library: self, verifier: verifier).install(model) { _ in }
        let installed = Location(source: .openhoot, directory: directory(for: model))
        return try await (installed, verifier.verify(model, in: installed.directory))
    }
}

extension ModelFileVerifier {
    /// Retain a partial download until a staged component or a Hub hard link verifies.
    func stageFile(
        _ file: LocalSpeechModel.File, of model: LocalSpeechModel, from candidates: [URL],
        at target: URL
    ) throws -> ModelFileIdentity? {
        let fm = FileManager.default
        let part = target.appendingPathExtension("part")
        let identity: ModelFileIdentity
        if let staged = try? verify(file, of: model, at: target) {
            identity = staged
        } else {
            try Task.checkCancellation()
            try? fm.removeItem(at: target)
            guard let staged = try linkCandidate(file, of: model, from: candidates, at: target) else { return nil }
            identity = staged
        }
        if fm.fileExists(atPath: part.path) { try fm.removeItem(at: part) }
        return identity
    }

    /// Check the destination once, and only when we would have to hash before linking.
    private static func hardLinkDevice(at target: URL) -> UInt64? {
        let directory = target.deletingLastPathComponent()
        var info = stat()
        guard lstat(target.path, &info) != 0, errno == ENOENT,
            stat(directory.path, &info) == 0, access(directory.path, W_OK | X_OK) == 0
        else { return nil }
        // A writable volume such as exFAT can still lack hard links. If the capability
        // is unknown, let link(2) decide.
        let volume = try? directory.resourceValues(forKeys: [.volumeSupportsHardLinksKey])
        guard volume?.volumeSupportsHardLinks != false else { return nil }
        return UInt64(UInt32(bitPattern: info.st_dev))
    }

    private func linkCandidate(
        _ file: LocalSpeechModel.File, of model: LocalSpeechModel, from candidates: [URL], at target: URL
    ) throws -> ModelFileIdentity? {
        lazy var stagingDevice = Self.hardLinkDevice(at: target)
        var seen = Set<URL>()
        for source in candidates {
            try Task.checkCancellation()
            guard seen.insert(source).inserted, let identity = ModelFileIdentity(at: source, asLinkSourceFor: file)
            else { continue }
            if identity.writeGeneration == nil {
                // Unversioned files rely on ctime to detect repairs that restore mtime.
                // Reject bad data before a temporary link can change that same timestamp.
                guard let stagingDevice else { return nil }
                guard identity.device == stagingDevice, (try? verify(file, of: model, at: source)) != nil else {
                    continue
                }
            } else if let observed = observedDigest(for: identity), observed != file.sha256 {
                continue
            }
            guard link(source.path, target.path) == 0 else { continue }
            do {
                // Always check the staged file before publishing, even after a successful source check.
                return try verify(file, of: model, at: target)
            } catch {
                try FileManager.default.removeItem(at: target)
                try Task.checkCancellation()
            }
        }
        try Task.checkCancellation()
        return nil
    }
}
