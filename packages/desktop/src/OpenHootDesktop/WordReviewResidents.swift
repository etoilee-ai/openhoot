import Foundation
import Synchronization

/// Only ordinary review and context extraction need standby processes before the first long recording.
package enum WordReviewResidents {
    static let pool = WordReviewPool()
    package static func configure(enabled: Bool) {
        for worker in pool.update(enabled: enabled) { worker.prepare() }
    }
    package static func shutdown() { configure(enabled: false) }
}

final class WordReviewPool: Sendable {
    typealias Role = AstraWordReviewExchange.Role
    private let slots = Mutex<[Role: [WordReviewConnection]]>([:])

    /// Return only new standby connections. Launch and stop workers outside the lock.
    func update(enabled: Bool) -> [WordReviewConnection] {
        let workers = slots.withLock { slots -> [WordReviewConnection] in
            if enabled {
                guard slots.isEmpty else { return [] }
                for role in [Role.astra, .context] {
                    slots[role] = [WordReviewConnection(role: role, resident: true)]
                }
                slots[.segment] = []
                return slots.values.flatMap { $0 }
            }
            defer { slots.removeAll() }
            return slots.values.flatMap { $0 }
        }
        if enabled { return workers }
        for worker in workers { worker.stop() }
        return []
    }

    /// Never queue a new recording behind another or let cancellation interrupt another owner's turn.
    func acquire(_ role: Role, id: UUID, abort: @escaping @Sendable () -> Void) -> WordReviewConnection {
        slots.withLock { slots in
            if slots[role] != nil {
                slots[role]?.removeAll { $0.stopped }
                if let worker = slots[role]?.first(where: { $0.claim(id, abort: abort) }) { return worker }
                // Grow on demand. A long recording reserves its tail before borrowing up to two prefixes.
                let capacity = role == .segment ? 3 : 1
                if let count = slots[role]?.count, count < capacity {
                    let fresh = WordReviewConnection(role: role, resident: true)
                    slots[role]?.append(fresh)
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
