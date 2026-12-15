import Foundation

extension SpeechModelLibrary {
    /// All files named by the confirmation are moved to Trash. Other quants and revisions can
    /// reference the same Hub blob, so keep it until its last snapshot link is gone.
    package func remove(_ model: LocalSpeechModel, at location: Location, verifier: ModelFileVerifier) async throws {
        if location.source != .openhoot { _ = try await verifier.verify(model, in: location.directory) }
        try moveToTrash(model, at: location) { file in
            var result: NSURL?
            try FileManager.default.trashItem(at: file, resultingItemURL: &result)
            return result as URL?
        }
    }

    func moveToTrash(_ model: LocalSpeechModel, at location: Location, move: (URL) throws -> URL?) throws {
        let inUse: Bool
        if model.polish == nil {
            let selection = try selection()
            let language = try dictationSettings().language
            let active = selection.dictationRecognizer(for: language, installed: { self.location(for: $0) != nil })
            inUse = selection.id == model.id || active?.id == model.id
        } else {
            inUse = try dictationSettings().polish == .local(model.id)
        }
        guard !inUse else { throw ModelFileError("Choose another active model before deleting this one.") }
        guard locations(for: model).contains(location) else { throw ModelFileError.missing(model) }

        let fm = FileManager.default
        let files = model.files.map { location.directory.appending(path: $0.name) }
        var blobs = Set<URL>()
        if location.source == .hub {
            let blobDirectory = location.directory.deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "blobs").resolvingSymlinksInPath()
            for file in files {
                let target = file.resolvingSymlinksInPath()
                if target.deletingLastPathComponent().path == blobDirectory.path { blobs.insert(target) }
            }
        }

        var moved: [(source: URL, trash: URL)] = []
        func trash(_ file: URL) throws {
            if let destination = try move(file) { moved.append((source: file, trash: destination)) }
        }
        do {
            for file in files { try trash(file) }
            if !blobs.isEmpty {
                let snapshots = location.directory.deletingLastPathComponent()
                for entry in try fm.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: nil) {
                    // Hub snapshots can include subdirectories. An unreadable subtree must retain its blobs.
                    var unreadable = false
                    guard
                        let contents = fm.enumerator(
                            at: entry, includingPropertiesForKeys: nil,
                            errorHandler: { _, _ in
                                unreadable = true
                                return false
                            })
                    else {
                        blobs.removeAll()
                        break
                    }
                    for case let link as URL in contents { blobs.remove(link.resolvingSymlinksInPath()) }
                    if unreadable || blobs.isEmpty {
                        blobs.removeAll()
                        break
                    }
                }
                for blob in blobs { try trash(blob) }
            }
            if self.location(for: model) == nil { try forgetRemovedModel(model) }
        } catch let deletionError {
            var unrestored: [String] = []
            for item in moved.reversed() {
                do { try fm.moveItem(at: item.trash, to: item.source) } catch {
                    unrestored.append("\(item.source.path) (\(error.localizedDescription))")
                }
            }
            if unrestored.isEmpty { throw deletionError }
            let files = unrestored.joined(separator: "\n")
            throw ModelFileError(
                "\(deletionError.localizedDescription)\nCould not restore these files from the Trash:\n\(files)")
        }
    }
}
