import Foundation
import OpenHootContracts

/// Owns per-connection delivery.
@MainActor
final class CoreSubscriptions {
    typealias CoreSender = @Sendable (CoreMessage) -> Void

    private var local: [UUID: CoreSender] = [:]

    var count: Int { local.count }
    subscript(_ id: UUID) -> CoreSender? { local[id] }

    func register(_ id: UUID, _ send: @escaping CoreSender) { local[id] = send }
    func broadcast(_ event: CoreMessage) {
        for send in local.values { send(event) }
    }

    /// The client capture ID belongs only to the app that started this request.
    func wake(id: String, pending: [String], owner: UUID, captureID: String?) {
        for (client, send) in local {
            send(.wake(id: id, pendingWakeIDs: pending, captureID: client == owner ? captureID : nil))
        }
    }

    func disconnect(_ id: UUID) {
        local.removeValue(forKey: id)
    }

    func close() {
        local.removeAll()
    }
}
