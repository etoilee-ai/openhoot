import Darwin
import Foundation

/// A catalog filename alone does not identify an installation. Bind the record to the actual
/// files, including across a rename from staging or eviction of a linked Hub cache entry.
struct ModelInstallation: Codable, Equatable {
    private struct File: Codable, Equatable {
        let inode: UInt64
        let created: Int
        let nanoseconds: Int

        init?(_ url: URL, bytes: Int64? = nil) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            if let bytes, info.st_size != bytes { return nil }
            inode = info.st_ino
            created = info.st_birthtimespec.tv_sec
            nanoseconds = info.st_birthtimespec.tv_nsec
        }
    }

    private var files: [String: File] = [:]

    init() {}

    init?(_ model: LocalSpeechModel, in directory: URL) {
        for component in model.files {
            guard let file = File(directory.appending(path: component.name), bytes: component.bytes) else { return nil }
            files[component.name] = file
        }
    }

    /// Earlier releases may have stopped before or after renaming a completed .part file.
    init?(previousDownload model: LocalSpeechModel, in directory: URL) {
        for component in model.files {
            let target = directory.appending(path: component.name)
            files[component.name] = File(target, bytes: component.bytes) ?? File(target.appendingPathExtension("part"))
        }
        if files.isEmpty { return nil }
    }

    static let recordName = ".installation.json"
    private static func record(in directory: URL) -> URL { directory.appending(path: recordName) }

    func contains(_ component: LocalSpeechModel.File, at url: URL) -> Bool {
        guard let file = files[component.name] else { return false }
        return file == File(url)
    }

    /// A transfer keeps its identity as it grows and when it is renamed. Publication still requires
    /// a complete, verified component at the catalog path.
    mutating func remember(_ component: LocalSpeechModel.File, in directory: URL, part: URL? = nil) throws {
        guard let file = File(part ?? directory.appending(path: component.name)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard files[component.name] != file else { return }
        files[component.name] = file
        try JSONEncoder().encode(self).write(to: Self.record(in: directory), options: .atomic)
    }

    static func record(_ model: LocalSpeechModel, in directory: URL) throws {
        guard let installation = Self(model, in: directory) else { throw ModelFileError.invalid(model) }
        try JSONEncoder().encode(installation).write(to: record(in: directory), options: .atomic)
    }

    static func recorded(in directory: URL) -> Self? {
        guard let data = try? Data(contentsOf: record(in: directory)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

extension SpeechModelLibrary {
    private var previousInstallations: URL { root.appending(path: ".previous-installations.json") }

    /// Older releases stored no installation records. Remember only the files present at upgrade.
    /// The normal SHA-256 verification still runs before any of them can be used.
    package func registerPreviousInstallations() throws {
        guard !FileManager.default.fileExists(atPath: previousInstallations.path) else { return }
        try registerPreviousInstallations(for: LocalSpeechModel.catalog + LocalSpeechModel.polishCatalog)
    }

    func registerPreviousInstallations(for models: [LocalSpeechModel]) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: previousInstallations.path) else { return }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let lock = try Self.lockDownload(in: root.resolvingSymlinksInPath(), wait: true)
        defer { close(lock) }
        guard !fm.fileExists(atPath: previousInstallations.path) else { return }
        var existing: [String: ModelInstallation] = [:]
        for model in models {
            let directory = directory(for: model)
            let key = model.id + "/" + model.revision
            existing[key] = ModelInstallation(model, in: directory)
            let stage = ModelStaging(for: directory).partial
            if fm.fileExists(atPath: stage.path) {
                existing[key + ".partial"] = ModelInstallation(previousDownload: model, in: stage)
            }
        }
        try JSONEncoder().encode(existing).write(to: previousInstallations, options: .atomic)
    }

    func hasInstallation(for model: LocalSpeechModel) -> Bool {
        let directory = directory(for: model)
        guard let files = ModelInstallation(model, in: directory) else { return false }
        if let installed = ModelInstallation.recorded(in: directory) { return installed == files }
        return previousInstallation(for: model) == files
    }

    func previousInstallation(for model: LocalSpeechModel, partial: Bool = false) -> ModelInstallation? {
        guard let data = try? Data(contentsOf: previousInstallations),
            let previous = try? JSONDecoder().decode([String: ModelInstallation].self, from: data)
        else { return nil }
        return previous[model.id + "/" + model.revision + (partial ? ".partial" : "")]
    }
}
