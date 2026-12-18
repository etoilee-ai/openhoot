import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

/// Match the learner's keys, not array positions or mutable scores. The salt
/// keeps a selection from an earlier archive from matching a replacement.
package struct SkydiveLearnedRecord: Identifiable, Sendable {
    package enum ID: Hashable, Sendable {
        case route(UUID, SkydiveMemory.Surface, [SkydiveMemory.Step])
        case timing(UUID, SkydiveMemory.Transition)
        case guide(UUID)
    }

    package let id: ID
    package let app: String?
    package let version: String?
    package let surface: SkydiveMemory.Surface
    package let steps: [SkydiveMemory.Step]
    package let support: Int?
    package let timing: SkydiveMemory.Timing?
    package let day: Int
}

/// Serialize reads, writes and deletion across listening sessions. Never learn
/// from a failed read, which could replace a good archive with an empty one.
@MainActor @Observable
package final class SkydiveLearningPreferences {
    package typealias Applications = [UInt64: (name: String, build: UInt64, version: String)]
    private struct Guides: Sendable {
        let read: @Sendable (String) throws -> [SkydiveGuideRecord]
        let save: @Sendable ([SkydiveGuideRecord]) throws -> Void
        let search: @Sendable (String) async throws -> [SkydiveGuideRecord]
        let remove: @Sendable (Set<UUID>) throws -> Void
        let clear: @Sendable () throws -> Void
    }
    private enum Store { case archive, guides }
    package private(set) var enabled = true
    package var failed: Bool { !failures.isEmpty }
    private var failures = Set<Store>()
    package private(set) var cleared = false
    package private(set) var records: [SkydiveLearnedRecord] = []
    package private(set) var guideRecords: [SkydiveGuideRecord] = []
    package private(set) var archiveRevision = 0
    package private(set) var guideRevision = 0
    package var busy: Bool { operations > 0 || refreshID != nil }
    private var operations = 0
    private var refreshID: UUID?
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored private var read: (@Sendable () throws -> Data)?
    @ObservationIgnored private var write: (@Sendable (Data) throws -> Void)?
    @ObservationIgnored private var delete: (@Sendable () throws -> Void)?
    @ObservationIgnored private var resolve: @Sendable (SkydiveMemory) -> Applications = { _ in [:] }
    @ObservationIgnored private var applications: (salt: UUID, names: Applications)?
    @ObservationIgnored private var library: Guides?
    @ObservationIgnored private var loadedScopes = Set<String>()
    @ObservationIgnored private var searchID: UUID?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var writable = false
    @ObservationIgnored private var loadID: UUID?
    @ObservationIgnored private var learningGeneration = UUID()

    func loadPreferences(from defaults: UserDefaults) {
        self.defaults = defaults
        applyEnabled(defaults.object(forKey: AppPreferences.skydiveMemoryKey) as? Bool ?? true)
    }

    package func connect(
        load: @escaping @Sendable () throws -> Data,
        save: @escaping @Sendable (Data) throws -> Void,
        clear: @escaping @Sendable () throws -> Void,
        resolve: @escaping @Sendable (SkydiveMemory) -> Applications = { _ in [:] }
    ) {
        read = load
        write = save
        delete = clear
        self.resolve = resolve
    }

    package func connectGuides(
        read: @escaping @Sendable (String) throws -> [SkydiveGuideRecord],
        save: @escaping @Sendable ([SkydiveGuideRecord]) throws -> Void,
        search: @escaping @Sendable (String) async throws -> [SkydiveGuideRecord],
        remove: @escaping @Sendable (Set<UUID>) throws -> Void,
        clear: @escaping @Sendable () throws -> Void
    ) {
        library = Guides(read: read, save: save, search: search, remove: remove, clear: clear)
    }

    func setEnabled(_ value: Bool) {
        applyEnabled(value)
        defaults?.set(value, forKey: AppPreferences.skydiveMemoryKey)
    }

    private func applyEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        learningGeneration = UUID()
        invalidateWriter()
    }

    package func load() async -> Data? {
        guard enabled, let read, !Task.isCancelled else { return nil }
        invalidateWriter()
        let id = UUID()
        loadID = id
        let data = await enqueue(.archive, read, learning: true).value
        guard loadID == id, enabled, !Task.isCancelled else { return nil }
        writable = data != nil
        return data
    }

    package func save(_ data: Data) {
        guard enabled, writable, let write else { return }
        refreshID = nil
        enqueue(
            .archive, { try write(data) }, learning: true,
            commit: { _ in
                self.cleared = false
                self.archiveRevision += 1
            })
    }

    /// A management query must never authorize learning. Each listening session
    /// can only update scopes it has successfully opened for that session.
    package func guides(for scope: String) async -> [SkydiveGuideRecord] {
        guard enabled, writable, let library, let id = loadID, !Task.isCancelled else { return [] }
        let rows = await enqueue(.guides, { try library.read(scope) }, learning: true).value
        guard id == loadID, !Task.isCancelled else { return [] }
        guard let rows else {
            loadedScopes.remove(scope)
            return []
        }
        loadedScopes.insert(scope)
        return rows
    }

    package func saveGuides(_ records: [SkydiveGuideRecord]) {
        guard enabled, writable, let library, !records.isEmpty,
            records.allSatisfy({ loadedScopes.contains($0.scope) })
        else { return }
        searchID = nil
        enqueue(
            .guides, { try library.save(records) }, learning: true,
            commit: { _ in
                self.cleared = false
                self.guideRevision += 1
            })
    }

    package func searchGuides(_ query: String) async {
        guard let library, !Task.isCancelled else { return }
        let id = UUID()
        searchID = id
        guard let rows = await enqueue(.guides, { try await library.search(query) }).value, id == searchID,
            !Task.isCancelled
        else { return }
        guideRecords = rows
        if !rows.isEmpty { cleared = false }
    }

    /// Application lookup is display-only. Never make listening or disk writes
    /// wait for the local app inventory, even if the user leaves the page.
    package func refresh(query: String = "") async {
        guard let read else { return }
        let id = UUID()
        refreshID = id
        defer { if refreshID == id { refreshID = nil } }
        await searchGuides(query)
        guard refreshID == id, !Task.isCancelled else { return }
        guard let memory = await enqueue(.archive, { try Self.archive(read()) }).value,
            refreshID == id, !Task.isCancelled
        else { return }
        let names: Applications
        if memory.routes.isEmpty && memory.timings?.isEmpty != false {
            names = [:]
        } else {
            names = await Task.detached(priority: .utility) { [resolve] in resolve(memory) }.value
        }
        guard refreshID == id, !Task.isCancelled else { return }
        applications = (memory.salt, names)
        display(memory)
    }

    package func remove(_ ids: Set<SkydiveLearnedRecord.ID>) {
        let selected = ids.intersection(records.map(\.id))
        let guides = Set(guideRecords.lazy.map(\.id).filter { ids.contains(.guide($0)) })
        guard !selected.isEmpty || !guides.isEmpty else { return }
        invalidateWriter()
        if let library, !guides.isEmpty {
            enqueue(
                .guides, { try library.remove(guides) },
                commit: { _ in
                    self.guideRecords.removeAll { guides.contains($0.id) }
                })
        }
        guard !selected.isEmpty, let read, let write else { return }
        enqueue(
            .archive,
            {
                var memory = try Self.archive(read())
                let salt = memory.salt
                let count = memory.routes.count + (memory.timings?.count ?? 0)
                memory.routes.removeAll { selected.contains(.route(salt, $0.surface, $0.steps)) }
                memory.timings?.removeAll { selected.contains(.timing(salt, $0.transition)) }
                if memory.routes.count + (memory.timings?.count ?? 0) < count {
                    if memory.timings?.isEmpty == true { memory.timings = nil }
                    try write(memory.encoded())
                }
                return memory
            }, commit: display)
    }

    package func clear() {
        guard let delete else { return }
        invalidateWriter()
        cleared = false
        if let library {
            enqueue(.guides, library.clear) { _ in self.guideRecords = [] }
        }
        enqueue(.archive, delete) { _ in
            self.applications = nil
            self.records = []
            self.cleared = !self.failed
        }
    }

    private func invalidateWriter() {
        loadID = nil
        writable = false
        loadedScopes.removeAll()
        refreshID = nil
        searchID = nil
    }

    private nonisolated static func archive(_ data: Data) throws -> SkydiveMemory {
        let memory = data.isEmpty ? SkydiveMemory() : try SkydiveMemory.decode(data)
        let ids = memory.routes.map { SkydiveLearnedRecord.ID.route(memory.salt, $0.surface, $0.steps) }
        guard Set(ids).count == ids.count else { throw CocoaError(.fileReadCorruptFile) }
        return memory
    }

    private func display(_ memory: SkydiveMemory) {
        let names = applications?.salt == memory.salt ? applications?.names : nil
        func labels(_ surface: SkydiveMemory.Surface) -> (String?, String?) {
            guard let match = names?[surface.app] else { return (nil, nil) }
            return (match.name, match.build == surface.build ? match.version : nil)
        }
        var rows = memory.routes.reversed().map { route in
            let (name, version) = labels(route.surface)
            return SkydiveLearnedRecord(
                id: .route(memory.salt, route.surface, route.steps), app: name, version: version,
                surface: route.surface, steps: route.steps, support: route.support, timing: nil, day: route.day)
        }
        for timing in (memory.timings ?? []).reversed() {
            let surface = timing.transition.surface
            let (name, version) = labels(surface)
            rows.append(
                .init(
                    id: .timing(memory.salt, timing.transition), app: name, version: version,
                    surface: surface, steps: [], support: nil, timing: timing, day: timing.day))
        }
        records = rows.sorted { $0.day > $1.day }
        if !records.isEmpty { cleared = false }
    }

    @discardableResult
    private func enqueue<Value: Sendable>(
        _ store: Store,
        _ operation: @escaping @Sendable () async throws -> Value,
        learning: Bool = false,
        commit: @escaping @MainActor (Value) -> Void = { _ in }
    ) -> Task<Value?, Never> {
        operations += 1
        // A rapid off/on switch must not revive queued automatic reads or
        // writes. Explicit management and deletion work in either mode.
        let task = Task { [pending, learningGeneration] () -> Value? in
            defer { operations -= 1 }
            await pending?.value
            guard !learning || (enabled && self.learningGeneration == learningGeneration) else { return nil }
            let result = await Task.detached { try? await operation() }.value
            guard !learning || (enabled && self.learningGeneration == learningGeneration) else { return nil }
            if let result {
                failures.remove(store)
                commit(result)
            } else {
                failures.insert(store)
                if store == .guides { loadedScopes.removeAll() }
            }
            return result
        }
        pending = Task { _ = await task.value }
        return task
    }
}
