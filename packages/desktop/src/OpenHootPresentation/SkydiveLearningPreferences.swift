import Foundation
import Observation
import OpenHootInterface

/// Serialize reads, writes and deletion across listening sessions. Never learn
/// from a failed read, which could replace a good archive with an empty one.
@MainActor @Observable
package final class SkydiveLearningPreferences {
    package private(set) var enabled = false
    package private(set) var failed = false
    package private(set) var cleared = false
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored private var read: (@Sendable () throws -> Data)?
    @ObservationIgnored private var write: (@Sendable (Data) throws -> Void)?
    @ObservationIgnored private var delete: (@Sendable () throws -> Void)?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var writable = false

    func loadPreferences(from defaults: UserDefaults) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: AppPreferences.skydiveMemoryKey)
    }

    package func connect(
        load: @escaping @Sendable () throws -> Data,
        save: @escaping @Sendable (Data) throws -> Void,
        clear: @escaping @Sendable () throws -> Void
    ) {
        read = load
        write = save
        delete = clear
    }

    package func setEnabled(_ value: Bool) {
        enabled = value
        writable = false
        defaults?.set(value, forKey: AppPreferences.skydiveMemoryKey)
    }

    package func load() async -> Data? {
        guard enabled, let read else { return nil }
        await pending?.value
        guard enabled, !Task.isCancelled else { return nil }
        let data = await Task.detached { try? read() }.value
        guard enabled, !Task.isCancelled else { return nil }
        writable = data != nil
        failed = !writable
        return data
    }

    package func save(_ data: Data) {
        guard enabled, writable, let write else { return }
        enqueue { try write(data) }
    }

    package func clear() {
        guard let delete else { return }
        writable = false
        enqueue(clearing: true, delete)
    }

    private func enqueue(clearing: Bool = false, _ operation: @escaping @Sendable () throws -> Void) {
        pending = Task { [pending] in
            await pending?.value
            failed = await Task.detached { (try? operation()) == nil }.value
            cleared = clearing && !failed
        }
    }
}
