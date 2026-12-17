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
    package private(set) var enabled = false
    package private(set) var failed = false
    package private(set) var cleared = false
    package private(set) var records: [SkydiveLearnedRecord] = []
    package var busy: Bool { operations > 0 || refreshID != nil }
    private var operations = 0
    private var refreshID: UUID?
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored private var read: (@Sendable () throws -> Data)?
    @ObservationIgnored private var write: (@Sendable (Data) throws -> Void)?
    @ObservationIgnored private var delete: (@Sendable () throws -> Void)?
    @ObservationIgnored private var resolve: @Sendable (SkydiveMemory) -> Applications = { _ in [:] }
    @ObservationIgnored private var applications: (salt: UUID, names: Applications)?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var writable = false
    @ObservationIgnored private var loadID: UUID?

    func loadPreferences(from defaults: UserDefaults) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: AppPreferences.skydiveMemoryKey)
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

    package func setEnabled(_ value: Bool) {
        enabled = value
        invalidateWriter()
        defaults?.set(value, forKey: AppPreferences.skydiveMemoryKey)
    }

    package func load() async -> Data? {
        guard enabled, let read, !Task.isCancelled else { return nil }
        let id = UUID()
        loadID = id
        writable = false
        let data = await enqueue(read).value
        guard loadID == id, enabled, !Task.isCancelled else { return nil }
        writable = data != nil
        return data
    }

    package func save(_ data: Data) {
        guard enabled, writable, let write else { return }
        refreshID = nil
        enqueue({ try write(data) }, commit: { _ in self.cleared = false })
    }

    /// Application lookup is display-only. Never make listening or disk writes
    /// wait for the local app inventory, even if the user leaves the page.
    package func refresh() async {
        guard let read else { return }
        let id = UUID()
        refreshID = id
        defer { if refreshID == id { refreshID = nil } }
        guard let memory = await enqueue({ try Self.archive(read()) }).value,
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
        guard !selected.isEmpty, let read, let write else { return }
        invalidateWriter()
        refreshID = nil
        enqueue(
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
        refreshID = nil
        enqueue(delete) { _ in
            self.applications = nil
            self.records = []
            self.cleared = true
        }
    }

    private func invalidateWriter() {
        loadID = nil
        writable = false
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
        _ operation: @escaping @Sendable () throws -> Value,
        commit: @escaping @MainActor (Value) -> Void = { _ in }
    ) -> Task<Value?, Never> {
        operations += 1
        let task = Task { [pending] () -> Value? in
            await pending?.value
            let result = await Task.detached { try? operation() }.value
            failed = result == nil
            if let result { commit(result) }
            operations -= 1
            return result
        }
        pending = Task { _ = await task.value }
        return task
    }
}
