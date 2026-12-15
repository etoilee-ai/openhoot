import Darwin
import Foundation

/// Settings and the helper discover identical snapshots. Opening the library never writes to disk.
package struct SpeechModelLibrary: Sendable {
    package struct Location: Equatable, Sendable {
        package enum Source: Sendable { case openhoot, hub }
        package let source: Source
        package let directory: URL
    }

    let root: URL
    private let hubCache: URL
    private let systemLanguages: [String]

    /// `systemLanguages` are macOS's preferred languages, which pick a new library's dictation
    /// language.
    package init(
        home: URL, hubCache: URL = Self.defaultHubCache,
        systemLanguages: [String] = Locale.preferredLanguages
    ) {
        root = home.appending(path: "models", directoryHint: .isDirectory)
        self.hubCache = hubCache.resolvingSymlinksInPath()
        self.systemLanguages = systemLanguages
    }

    package static var defaultHubCache: URL {
        let env = ProcessInfo.processInfo.environment
        if let path = env["HF_HUB_CACHE"], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        if let path = env["HF_HOME"], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath).appending(path: "hub")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cache/huggingface/hub")
    }

    func directory(for model: LocalSpeechModel) -> URL {
        root.appending(path: model.polish == nil ? "transcription" : "polish").appending(path: model.id).appending(
            path: model.revision)
    }

    private func hubRepository(for model: LocalSpeechModel) -> URL {
        let repo = "models--" + model.repository.replacingOccurrences(of: "/", with: "--")
        return hubCache.appending(path: repo)
    }

    /// Other Hub revisions can contain the same weights. Reuse the snapshot listing across variants in one scan.
    private func hubSnapshots(for model: LocalSpeechModel, revisions: inout [URL: [String]]) -> [URL] {
        let snapshots = hubRepository(for: model).appending(path: "snapshots")
        if revisions[snapshots] == nil {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: snapshots.path)) ?? []
            revisions[snapshots] = names.filter { !$0.hasPrefix(".") }.sorted()
        }
        let others = revisions[snapshots, default: []].filter { $0 != model.revision }
        return ([model.revision] + others).map { snapshots.appending(path: $0) }
    }

    func hubFiles(for file: LocalSpeechModel.File, of model: LocalSpeechModel) -> [URL] {
        let blob = hubRepository(for: model).appending(path: "blobs").appending(path: file.sha256)
        var revisions: [URL: [String]] = [:]
        let snapshots = hubSnapshots(for: model, revisions: &revisions).map { $0.appending(path: file.name) }
        return ([blob] + snapshots).compactMap(hubFile)
    }

    /// Hub snapshots usually point to blobs. Follow those links only inside the configured cache.
    private func hubFile(_ url: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let target = url.resolvingSymlinksInPath()
        guard target.pathComponents.starts(with: hubCache.pathComponents) else { return nil }
        return target
    }

    private func available(_ model: LocalSpeechModel, at location: Location) -> Bool {
        switch location.source {
        case .openhoot:
            return hasInstallation(for: model)
        case .hub:
            var volume = stat()
            let hasVolume = stat(root.path, &volume) == 0
            return model.files.allSatisfy { file in
                guard let source = hubFile(location.directory.appending(path: file.name)),
                    let identity = ModelFileIdentity(at: source), identity.bytes == file.bytes
                else { return false }
                return !hasVolume || identity.device == UInt64(UInt32(bitPattern: volume.st_dev))
            }
        }
    }

    private func candidates(for model: LocalSpeechModel, revisions: inout [URL: [String]]) -> [Location] {
        var candidates = [Location(source: .openhoot, directory: directory(for: model))]
        candidates += hubSnapshots(for: model, revisions: &revisions).map { Location(source: .hub, directory: $0) }
        return candidates
    }

    func locations(for model: LocalSpeechModel) -> [Location] {
        var revisions: [URL: [String]] = [:]
        return candidates(for: model, revisions: &revisions).filter {
            available(model, at: $0)
        }
    }

    package func location(for model: LocalSpeechModel) -> Location? { locations(for: model).first }

    package func installedLocations(for models: [LocalSpeechModel]) -> [String: Location] {
        var revisions: [URL: [String]] = [:]
        var installed: [String: Location] = [:]
        for model in models {
            installed[model.id] = candidates(for: model, revisions: &revisions).first {
                available(model, at: $0)
            }
        }
        return installed
    }

    package struct Selection: Equatable, Sendable {
        package static let cloudID = "cloud"
        package var model: LocalSpeechModel?
        package var prefersGPUAcceleration: Bool
        // An absent value identifies a saved transcription selection from before dictation had language settings.
        fileprivate var storedDictationModels: [String: String]? = [:]
        package fileprivate(set) var resetError: String?

        fileprivate func requireResolvedReset() throws {
            if let resetError { throw ModelFileError(resetError) }
        }

        package var dictationModels: [String: String] {
            get { storedDictationModels ?? [:] }
            set { storedDictationModels = newValue }
        }

        fileprivate mutating func restoreDictationModels(_ saved: [String: String]?) {
            storedDictationModels = saved?.filter { entry in LocalSpeechModel.catalog.contains { $0.id == entry.value }
            }
        }

        package init(model: LocalSpeechModel? = nil, prefersGPUAcceleration: Bool = true) {
            self.model = model
            self.prefersGPUAcceleration = prefersGPUAcceleration
        }

        package var id: String { model?.id ?? Self.cloudID }

        package var allowsGPUAcceleration: Bool {
            // Only the arm64 build links the Metal backend.
            #if arch(arm64)
                true
            #else
                false
            #endif
        }

        package var gpuAccelerationEnabled: Bool { allowsGPUAcceleration && prefersGPUAcceleration }

        package func dictationRecognizer(for language: DictationLanguage, installed: (LocalSpeechModel) -> Bool)
            -> LocalSpeechModel?
        {
            guard resetError == nil else { return nil }
            return language.recognizer(
                active: model, preferredID: dictationModels[language.rawValue], installed: installed)
        }

        /// A failed automatic candidate can fall back to another installed recognizer.
        /// Keep explicit picks unavailable until repaired or changed by the user.
        package func dictationRecognizer(
            for language: DictationLanguage, installed: (LocalSpeechModel) -> Bool, rejecting rejected: Set<String>
        ) -> LocalSpeechModel? {
            guard let first = dictationRecognizer(for: language, installed: installed) else { return nil }
            guard rejected.contains(first.id) else { return first }
            guard let code = language.code, dictationModels[code] != first.id else { return nil }
            return dictationRecognizer(for: language) { !rejected.contains($0.id) && installed($0) }
        }
    }

    private struct PendingReset: Codable {
        let id: UUID
        let language: DictationLanguage
    }

    private struct StoredSelection: Codable {
        let model: String
        let language: String?
        let prefersGPUAcceleration: Bool?
        let dictationModels: [String: String]?
        let pendingReset: PendingReset?
    }

    /// Until the matching settings write commits, the previous speech choice still applies.
    /// Any later selection write stores the effective choices without the staging marker.
    private func dictationModels(in stored: StoredSelection) throws -> [String: String]? {
        var models = stored.dictationModels
        if let reset = stored.pendingReset, try storedDictationSettings()?.speechResetID == reset.id {
            models?[reset.language.rawValue] = nil
        }
        return models
    }

    private var selectionURL: URL { root.appending(path: "transcription/selection.json") }

    private func selectionData() throws -> Data? {
        do { return try Data(contentsOf: selectionURL) } catch let error as CocoaError
            where error.code == .fileReadNoSuchFile
        { return nil }
    }

    /// An unavailable model must not discard the user's hardware preference or choices for other languages.
    package func replacementSelection(for model: LocalSpeechModel, fallback: Selection) throws -> Selection {
        struct Preference: Decodable { let prefersGPUAcceleration: Bool? }
        var next = fallback
        next.model = model
        if let data = try selectionData() {
            if let stored = try? JSONDecoder().decode(StoredSelection.self, from: data) {
                next.restoreDictationModels(try dictationModels(in: stored))
                next.resetError = nil
            }
            if let preference = try? JSONDecoder().decode(Preference.self, from: data).prefersGPUAcceleration {
                next.prefersGPUAcceleration = preference
            }
        }
        return next
    }

    package func selection() throws -> Selection {
        guard let data = try selectionData() else { return Selection() }
        let stored = try JSONDecoder().decode(StoredSelection.self, from: data)
        var selection = Selection(prefersGPUAcceleration: stored.prefersGPUAcceleration ?? true)
        do {
            selection.restoreDictationModels(try dictationModels(in: stored))
        } catch {
            // A damaged dictation file cannot tell us whether the reset committed.
            // Keep Voice Assistant available, but never use or save a guessed pin.
            guard let reset = stored.pendingReset else { throw error }
            selection.resetError = error.localizedDescription
            selection.restoreDictationModels(stored.dictationModels?.filter { $0.key != reset.language.rawValue })
        }
        if stored.model != Selection.cloudID {
            guard let model = LocalSpeechModel.catalog.first(where: { $0.id == stored.model }) else {
                throw ModelFileError("Unknown dictation model '\(stored.model)'. Choose a model in Settings.")
            }
            selection.model = try stored.language.map { try model.withLanguage($0) } ?? model
        }
        return selection
    }

    package func save(_ selection: Selection) throws {
        let model = selection.model
        if model?.polish != nil { throw ModelFileError("Choose a dictation model to recognize speech.") }
        if let model, location(for: model) == nil { throw ModelFileError.missing(model) }
        // The first model in use settles the system's dictation language, which a library in use
        // would otherwise read as Chinese.
        if (try? selectionData() == nil) == true,
            !FileManager.default.fileExists(atPath: dictationURL.path)
        {
            try saveDictation(try dictationSettings())
        }
        try write(selection)
    }

    private func write(_ selection: Selection, pendingReset: PendingReset? = nil) throws {
        try selection.requireResolvedReset()
        try FileManager.default.createDirectory(
            at: selectionURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let model = selection.model
        let language = model.flatMap { $0.language != "auto" && $0.languages.count > 1 ? $0.language : nil }
        let stored = StoredSelection(
            model: selection.id, language: language, prefersGPUAcceleration: selection.prefersGPUAcceleration,
            dictationModels: selection.storedDictationModels, pendingReset: pendingReset)
        try JSONEncoder().encode(stored).write(to: selectionURL, options: .atomic)
    }

    /// The download to go on with at the next launch, beside the staged files it resumes.
    private var resumingURL: URL { root.appending(path: "resuming-download") }

    /// The model whose download goes on at the next launch until it arrives, if any.
    package func resumingDownload() -> String? {
        guard let id = try? readResumeMarker(), !id.isEmpty else { return nil }
        return id
    }

    /// An unreadable marker must never be mistaken for an empty slot when writing.
    private func readResumeMarker() throws -> String? {
        do {
            return try String(contentsOf: resumingURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    /// Compare and update under the same lock. An expected nil requires the marker to be absent.
    @discardableResult
    package func saveResumingDownload(_ id: String?, replacing expectedID: String? = nil) throws -> Bool {
        let fm = FileManager.default
        if id != nil {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        } else if !fm.fileExists(atPath: root.path) {
            return expectedID == nil
        }
        // Apps sharing a library can schedule another variant while a download is being discarded.
        let lock = try Self.lockDownload(in: root.resolvingSymlinksInPath(), wait: true)
        defer { close(lock) }
        guard try readResumeMarker() == expectedID else { return false }
        if let id {
            try Data(id.utf8).write(to: resumingURL, options: .atomic)
        } else if expectedID != nil {
            try fm.removeItem(at: resumingURL)
        }
        return true
    }

    package var dictationURL: URL { root.appending(path: "dictation/settings.json") }

    private func storedDictationSettings() throws -> DictationSettings? {
        do { return try JSONDecoder().decode(DictationSettings.self, from: Data(contentsOf: dictationURL)) } catch let
            error as CocoaError where error.code == .fileReadNoSuchFile
        { return nil }
    }

    package func dictationSettings() throws -> DictationSettings {
        if let settings = try storedDictationSettings() { return settings }
        var defaults = DictationSettings()
        let unchosen = (try? selectionData() == nil) ?? false
        guard !unchosen else {
            // No model chosen yet: dictate in the system's language (owner 2026-12-07).
            // A library already in use keeps Chinese, its default before.
            defaults.language = .system(systemLanguages)
            return defaults
        }
        if let previous = try? selection(), previous.storedDictationModels == nil, let model = previous.model,
            model.language != "auto" || !model.supports("zh")
        {
            defaults.language = .model
        }
        return defaults
    }

    /// Once the last copy is gone, the next dictation in an inactive language can use its recommendation again.
    func forgetRemovedModel(_ model: LocalSpeechModel) throws {
        if model.polish == nil {
            var selected = try selection()
            try selected.requireResolvedReset()
            guard selected.dictationModels.values.contains(model.id) else { return }
            selected.dictationModels = selected.dictationModels.filter { $0.value != model.id }
            try write(selected)
        } else {
            var settings = try dictationSettings()
            if settings.forget(model) { try saveDictation(settings) }
        }
    }

    /// A language choice resets only that language's overrides. The Voice Assistant
    /// selection may be offline, so leave it intact without requiring its weights.
    package func selectAutomaticModels(for language: DictationLanguage) throws -> (DictationSettings, Selection) {
        var settings = try dictationSettings()
        settings.language = language
        settings.lastAutomaticLanguage = language
        settings.polish = .recommended
        let previous = try selection()
        try previous.requireResolvedReset()
        var next = previous
        if previous.dictationModels[language.rawValue] != nil {
            // Stage the reset without removing the old pin. A crash before the atomic
            // settings write leaves both old choices visible, even after a prior reset.
            let reset = PendingReset(id: UUID(), language: language)
            try write(previous, pendingReset: reset)
            settings.speechResetID = reset.id
            next.dictationModels[language.rawValue] = nil
        }
        try writeDictation(settings)
        return (settings, next)
    }

    package func saveDictation(_ settings: DictationSettings) throws {
        // An unrelated edit must not undo a committed reset, even from an older snapshot.
        var next = settings
        next.speechResetID = try storedDictationSettings()?.speechResetID
        try writeDictation(next)
    }

    private func writeDictation(_ settings: DictationSettings) throws {
        for (id, prompt) in settings.prompts {
            let model = LocalSpeechModel.polishCatalog.first { $0.id == id }
            if model?.polish?.allowsCustomPrompt == false { continue }
            try prompt.validate()
        }
        try FileManager.default.createDirectory(
            at: dictationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(settings).write(to: dictationURL, options: .atomic)
    }
}
