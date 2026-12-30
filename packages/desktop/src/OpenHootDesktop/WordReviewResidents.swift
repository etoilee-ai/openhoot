import Foundation
import Synchronization

/// One standby process per parallel reviewer. There is no idle timer or keepalive turn.
package enum WordReviewResidents {
    static let pool = WordReviewPool()
    package static func configure(enabled: Bool) { pool.configure(enabled: enabled) }
    package static func shutdown() { pool.configure(enabled: false) }
}

final class WordReviewPool: Sendable {
    typealias Role = AstraWordReviewExchange.Role
    private let slots = Mutex<[Role: WordReviewConnection]>([:])

    func configure(enabled: Bool) {
        let workers = slots.withLock { slots -> [WordReviewConnection] in
            if enabled {
                guard slots.isEmpty else { return [] }
                for role in [Role.astra, .proofreader] {
                    slots[role] = WordReviewConnection(role: role, resident: true)
                }
                return Array(slots.values)
            }
            defer { slots.removeAll() }
            return Array(slots.values)
        }
        for worker in workers {
            if enabled { worker.prepare() } else { worker.stop() }
        }
    }

    /// Prefix and final review can overlap. Never queue one behind a recording
    /// or let a cancellation interrupt another owner's turn.
    func acquire(_ role: Role, id: UUID, abort: @escaping @Sendable () -> Void) -> WordReviewConnection {
        slots.withLock { slots in
            if let slot = slots[role] {
                if slot.claim(id, abort: abort) { return slot }
                if slot.stopped {
                    let fresh = WordReviewConnection(role: role, resident: true)
                    slots[role] = fresh
                    _ = fresh.claim(id, abort: abort)
                    return fresh
                }
            }
            let standalone = WordReviewConnection(role: role, resident: false)
            _ = standalone.claim(id, abort: abort)
            return standalone
        }
    }
}
