import CryptoKit
import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

/// Saved proofreading names. No imports from old installations or dictation history.
@MainActor
@Observable
package final class ProofreadingDictionary {
    package enum Source: String, Codable, Sendable {
        case manual, automatic
    }

    package struct Entry: Codable, Identifiable, Equatable, Sendable {
        package let id: UUID
        package let source: Source
        package let addedAt: Date?
        package var term: String
        package var alias: String
        package var enabled: Bool

        package init(
            id: UUID = UUID(), term: String, alias: String = "", enabled: Bool, source: Source = .manual,
            addedAt: Date? = Date()
        ) {
            self.id = id
            self.source = source
            self.addedAt = addedAt
            self.term = term
            self.alias = alias
            self.enabled = enabled
        }

        package init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(UUID.self, forKey: .id)
            // Historical dictionaries have insertion order, but no trustworthy dates.
            addedAt = try values.decodeIfPresent(Date.self, forKey: .addedAt)
            term = try values.decode(String.self, forKey: .term)
            alias = try values.decode(String.self, forKey: .alias)
            enabled = try values.decode(Bool.self, forKey: .enabled)
            // Before automatic learning, every dictionary entry was added by hand.
            source = values.contains(.source) ? try values.decode(Source.self, forKey: .source) : .manual
        }

        package var key: String {
            term.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        package func validated() throws(Failure) -> Entry {
            var item = self
            item.term = term.trimmingCharacters(in: .whitespacesAndNewlines)
            item.alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.term.isEmpty else { throw .empty }
            for value in [item.term, item.alias] {
                guard value.utf16.count <= 64 else { throw .tooLong }
                for scalar in value.unicodeScalars {
                    switch scalar.properties.generalCategory {
                    case .control, .format, .lineSeparator, .paragraphSeparator: throw .invalid
                    default: continue
                    }
                }
            }
            return item
        }
    }

    package enum Failure: AppTextError, Equatable {
        case empty, invalid, tooLong, duplicate, unreadable, changed, unwritable

        package var message: AppText {
            switch self {
            case .empty: AppText("请输入词条。", "Enter a term.")
            case .invalid: AppText("请勿输入换行或控制字符。", "Remove line breaks and control characters.")
            case .tooLong: AppText("词条最多 64 个字符。", "Keep the term to 64 characters or fewer.")
            case .duplicate: AppText("词典里已有这个词。", "This term is already in your dictionary.")
            case .unreadable:
                AppText("无法读取词典，已暂停使用。", "The dictionary couldn’t be read. Its entries are paused.")
            case .changed:
                AppText("词典文件已更改，请重新加载。", "The dictionary changed on disk. Reload to continue.")
            case .unwritable:
                AppText("词典未保存，请检查可用空间和写入权限。", "Couldn’t save. Check disk space and write access.")
            }
        }
    }

    private struct Saved: Codable {
        var version = 1
        let entries: [Entry]
        let removed: Removed?
    }

    /// Respect deletions across launches without retaining the removed spelling in the file.
    private struct Removed: Codable {
        var salt = UUID()
        var fingerprints = Set<Data>()

        func fingerprint(_ spelling: String) -> Data {
            let key = ProofreadingDictionary.normalized(spelling)
            return Data(SHA256.hash(data: Data((salt.uuidString + key).utf8)))
        }
    }

    private let file: URL?
    @ObservationIgnored private var lastRead: Data?
    @ObservationIgnored private var removed = Removed()
    @ObservationIgnored private var manual = ProofreadingTermIndex()
    @ObservationIgnored private var automatic = TemporaryTerms(learned: [])
    @ObservationIgnored private var savedKeys = Set<String>()
    // Only untouched entries first learned in this process can participate in a dictation undo.
    @ObservationIgnored private var undoable = Set<UUID>()
    package private(set) var entries: [Entry] = [] {
        didSet {
            savedKeys = Set(entries.map { Self.normalized($0.term) })
            let active = entries.filter(\.enabled)
            manual = ProofreadingTermIndex(active.filter { $0.source == .manual }.map { ($0.term, $0.alias) })
            automatic = TemporaryTerms(learned: active.filter { $0.source == .automatic }.map(\.term))
        }
    }
    package private(set) var loadError: Failure?

    struct Matches {
        var spellings = [String]()
        var dictionaryMatches = [String]()
        var nearby = [String]()
        var hasManual = false
    }

    /// Let Luna compare across languages. Aliases and disabled entries stay local.
    var manualSpellings: [String] {
        guard loadError == nil else { return [] }
        return entries.compactMap { entry in
            guard entry.enabled, entry.source == .manual, AstraWordReviewExchange.validSpelling(entry.term)
            else { return nil }
            return entry.term
        }
    }

    /// Already-correct spellings are evidence too. The fuzzy indexes intentionally
    /// skip them, and a screen spelling alone does not establish dictionary membership.
    private func exactDraftSpellings(_ draft: String) -> [String] {
        guard loadError == nil, !draft.isEmpty else { return [] }
        let hits = entries.compactMap { entry -> String? in
            guard entry.enabled, AstraWordReviewExchange.validSpelling(entry.term),
                AstraDictationReview.matchesWholeSpan(entry.term, in: draft, requireUnique: false)
            else { return nil }
            return entry.term
        }
        return Array(allowedTemporaryHints(hits).prefix(20))
    }

    func learnedHints(raw: String, draft: String) -> [String] {
        guard loadError == nil else { return [] }
        let exact = exactDraftSpellings(draft).filter { !manual.containsPronunciation(of: $0) }
        return exact
            + allowedTemporaryHints(automatic.hints(raw: raw, draft: draft)).filter {
                !manual.containsPronunciation(of: $0)
            }
    }

    /// Luna selects additional manual hints. Recompute draft matches after the wait,
    /// including when Luna referred the audio without returning any candidates.
    /// Only the separate polish experiment still looks up manual aliases locally.
    func matches(
        raw: String, draft: String, nearby: [String] = [], selectedManual: [String]? = nil
    ) -> Matches {
        guard loadError == nil else { return Matches() }
        let explicit: [String]
        if let selectedManual {
            let active = Set(manualSpellings.map { Data($0.utf8) })
            explicit = selectedManual.filter { active.contains(Data($0.utf8)) }
        } else {
            explicit = manual.hints(raw: raw, draft: draft)
        }
        let matched = selectedManual == nil ? [] : exactDraftSpellings(draft)
        let limit = nearby.isEmpty && selectedManual == nil ? 8 : 20
        var seen = Set(matched.map(Self.normalized))
        let additional = explicit.filter { seen.insert(Self.normalized($0)).inserted }.prefix(limit - matched.count)
        var result = Matches(
            spellings: matched + additional, dictionaryMatches: matched, hasManual: !explicit.isEmpty)
        guard result.spellings.count < limit else { return result }
        func append(_ candidates: [String], local: Bool) {
            for spelling in allowedTemporaryHints(candidates) {
                guard result.spellings.count < limit else { return }
                let key = Self.normalized(spelling)
                // A matching saved name is still useful when the draft missed it completely.
                // Keep blocking competing pronunciations and aliases.
                if manual.containsPronunciation(of: spelling) {
                    guard local, entries.contains(where: { $0.enabled && $0.source == .manual && $0.term == spelling })
                    else { continue }
                }
                guard seen.insert(key).inserted else { continue }
                result.spellings.append(spelling)
                if local, !savedKeys.contains(key) { result.nearby.append(spelling) }
            }
        }
        append(nearby, local: true)
        if result.spellings.count < limit {
            append(automatic.hints(raw: raw, draft: draft), local: false)
        }
        return result
    }

    /// A concurrent audio request cannot wait for Luna's selection. Keep exact saved
    /// names as evidence and use the existing local index for likely spellings.
    func concurrentMatches(raw: String, draft: String, nearby: [String]) -> Matches {
        matches(raw: raw, draft: draft, nearby: nearby, selectedManual: manual.hints(raw: raw, draft: draft))
    }

    package func hints(raw: String, draft: String) -> [String] {
        matches(raw: raw, draft: draft).spellings
    }

    private nonisolated static func folded(_ spelling: String) -> String {
        spelling.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
    }

    nonisolated static func normalized(_ spelling: String) -> String {
        folded(spelling).filter { $0.isLetter || $0.isNumber }
    }

    /// Compare compact keys but check the boundaries in the spelling before
    /// removing separators. A disabled alias can be part of a longer phrase.
    private static func containsExcludedName(_ spelling: String, keys: [String]) -> Bool {
        let text = folded(spelling)
        let positions = text.indices.filter { text[$0].isLetter || text[$0].isNumber }
        let letters = positions.map { text[$0] }
        for key in keys where !key.isEmpty && key.count <= letters.count {
            for start in positions.indices where letters[start...].starts(with: key) {
                let end = text.index(after: positions[start + key.count - 1])
                if AstraDictationReview.isWholeSpan(positions[start]..<end, in: text) { return true }
            }
        }
        return false
    }

    /// Opt-outs apply to candidate spellings and learning, never to whole lines of visible text.
    func allowedTemporaryHints(_ suggestions: [String]) -> [String] {
        guard loadError == nil, !suggestions.isEmpty else { return [] }
        let excluded = entries.filter { !$0.enabled }.flatMap { [$0.term, $0.alias] }.map(Self.normalized)
        return suggestions.filter { suggestion in
            let key = Self.normalized(suggestion)
            return !key.isEmpty && (excluded.isEmpty || !Self.containsExcludedName(suggestion, keys: excluded))
                && (removed.fingerprints.isEmpty || !removed.fingerprints.contains(removed.fingerprint(suggestion)))
        }
    }

    package var hasEnabledTerms: Bool { loadError == nil && entries.contains(where: \.enabled) }

    /// With no visible context, only compare the original field and privacy attributes.
    /// Do not read the editor value, run OCR, or start either reviewer.
    package func localSpellings(at origin: CaptureOrigin, deliver: @escaping @MainActor ([String]) -> Void) {
        verifyLocalTarget(check: { await origin.permitsSavedSpellings() }, deliver: deliver)
    }

    func verifyLocalTarget(
        check: @escaping @Sendable () async -> Bool, deliver: @escaping @MainActor ([String]) -> Void
    ) {
        var completion: (@MainActor ([String]) -> Void)? = deliver
        let verification = Task {
            let verified = await check()
            guard let finish = completion else { return }
            completion = nil
            finish(verified ? localVocabulary([]).saved : [])
        }
        Task {
            try? await Task.sleep(for: .milliseconds(40))
            guard let finish = completion else { return }
            completion = nil
            verification.cancel()
            finish([])
        }
    }

    /// The helper checks separate permissions for screen and saved names before
    /// supplying the recognizer with one ordered vocabulary.
    func localVocabulary(_ names: [String], includeSaved: Bool = true) -> (context: [String], saved: [String]) {
        guard loadError == nil else { return ([], []) }
        var seen = Set<String>()
        func include(_ word: String) -> Bool {
            let key = Self.normalized(word)
            return !key.isEmpty && AppMessage.validDictationTerm(word) && seen.insert(key).inserted
        }
        let context = Array(allowedTemporaryHints(names).filter(include).prefix(20))
        guard includeSaved else { return (context, []) }
        var saved: [String] = []
        for source in [Source.manual, .automatic] {
            for entry in entries where entry.enabled && entry.source == source {
                if context.count + saved.count >= 20 { return (context, saved) }
                if include(entry.term) { saved.append(entry.term) }
            }
        }
        return (context, saved)
    }

    package init(home: URL? = nil) {
        file = home?.appendingPathComponent("openhoot-input", isDirectory: true)
            .appendingPathComponent("dictionary.json")
        reload()
    }

    package func reload() {
        guard let file else { return }
        do {
            let data = try Self.read(file)
            var next: [Entry] = []
            var deletions = Removed()
            if let data {
                let saved = try JSONDecoder().decode(Saved.self, from: data)
                guard saved.version == 1 else { throw Failure.unreadable }
                if let removed = saved.removed {
                    guard removed.fingerprints.allSatisfy({ $0.count == SHA256.Digest.byteCount }) else {
                        throw Failure.unreadable
                    }
                    deletions = removed
                }
                var ids = Set<UUID>()
                var terms = Set<String>()
                for entry in saved.entries {
                    let item = try entry.validated()
                    guard ids.insert(item.id).inserted, terms.insert(item.key).inserted else {
                        throw Failure.unreadable
                    }
                    next.append(item)
                }
            }
            removed = deletions
            if data != lastRead { undoable.removeAll() }
            entries = next
            lastRead = data
            loadError = nil
        } catch {
            loadError = .unreadable
        }
    }

    package func save(_ entry: Entry) throws(Failure) {
        let item = try entry.validated()
        let key = item.key
        guard !entries.contains(where: { $0.id != item.id && $0.key == key }) else { throw .duplicate }
        var next = entries
        var deletions = removed
        if let index = next.firstIndex(where: { $0.id == item.id }) {
            let previous = next[index].term
            if Self.normalized(previous) != Self.normalized(item.term) {
                deletions.fingerprints.insert(deletions.fingerprint(previous))
            }
            next[index] = item
        } else {
            next.insert(item, at: 0)
        }
        // Undo and an explicit re-add both take priority over a prior deletion.
        deletions.fingerprints.remove(deletions.fingerprint(item.term))
        try commit(next, deletions: deletions)
        undoable.remove(item.id)
    }

    /// Recheck exclusions at save time, including names already correct in the draft.
    @discardableResult
    package func learn(_ terms: [String]) throws(Failure) -> Set<UUID> {
        if let loadError { throw loadError }
        guard !terms.isEmpty else { return [] }
        var known = savedKeys
        var reused = Set<String>()
        var additions: [Entry] = []
        for term in allowedTemporaryHints(terms) {
            guard let item = try? Entry(term: term, enabled: true, source: .automatic).validated(),
                !manual.containsPronunciation(of: item.term)
            else { continue }
            let key = Self.normalized(item.term)
            if savedKeys.contains(key) { reused.insert(key) }
            if known.insert(key).inserted { additions.append(item) }
        }
        if !reused.isEmpty {
            for entry in entries where undoable.contains(entry.id) && reused.contains(Self.normalized(entry.term)) {
                undoable.remove(entry.id)
            }
        }
        guard !additions.isEmpty else { return [] }
        try commit(additions + entries, deletions: removed)
        let inserted = Set(additions.map(\.id))
        undoable.formUnion(inserted)
        return inserted
    }

    /// Undoing a dictation is not a user request to permanently forget that spelling.
    func undoLearning(_ ids: Set<UUID>) throws(Failure) -> Int {
        let eligible = undoable.intersection(ids)
        guard !eligible.isEmpty else { return 0 }
        let next = entries.filter { !eligible.contains($0.id) }
        try commit(next, deletions: removed)
        undoable.subtract(eligible)
        return eligible.count
    }

    package func remove(_ id: UUID) throws(Failure) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        var deletions = removed
        deletions.fingerprints.insert(deletions.fingerprint(entry.term))
        try commit(entries.filter { $0.id != id }, deletions: deletions)
        undoable.remove(id)
    }

    private func commit(_ next: [Entry], deletions: Removed) throws(Failure) {
        if let loadError { throw loadError }
        guard next != entries else { return }
        if let file {
            do {
                guard try Self.read(file) == lastRead else { throw Failure.changed }
                let saved = Saved(entries: next, removed: deletions.fingerprints.isEmpty ? nil : deletions)
                let data = try JSONEncoder().encode(saved)
                try Self.write(data, to: file)
                lastRead = data
            } catch {
                // A failed edit may have been a request to stop sharing a spelling.
                let failure = (error as? Failure) ?? .unwritable
                loadError = failure
                throw failure
            }
        }
        removed = deletions
        entries = next
    }

    private static func read(_ file: URL) throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    /// Write privately before renaming, so a failed save leaves the last good file intact.
    private static func write(_ data: Data, to file: URL) throws {
        let files = FileManager.default
        let directory = file.deletingLastPathComponent()
        try files.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staged = directory.appendingPathComponent(".dictionary-\(UUID().uuidString).json")
        defer { try? files.removeItem(at: staged) }
        guard files.createFile(atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600]),
            rename(staged.path, file.path) == 0
        else { throw Failure.unwritable }
    }
}
