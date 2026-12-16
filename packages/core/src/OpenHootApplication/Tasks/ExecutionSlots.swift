import Foundation

/// FIFO admission for execution only. Speech, cancellation and guidance never wait
/// behind an agent. A reserved slot transfers directly to the oldest waiting job.
@MainActor
final class ExecutionSlots {
    private var available: Int
    private var closed = false
    private var waiting: [(id: String, reply: CheckedContinuation<Bool, Never>)] = []
    var queuedIDs: [String] { waiting.map(\.id) }

    init(limit: Int) { available = max(1, limit) }

    func take(_ id: String) async -> Bool {
        guard !closed else { return false }
        if available > 0 {
            available -= 1
            return true
        }
        return await withCheckedContinuation { waiting.append((id, $0)) }
    }

    func withdraw(_ id: String) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).reply.resume(returning: false)
    }

    func release() {
        if waiting.isEmpty {
            available += 1
        } else {
            waiting.removeFirst().reply.resume(returning: true)
        }
    }

    func close() {
        closed = true
        let pending = waiting
        waiting.removeAll()
        for item in pending { item.reply.resume(returning: false) }
    }
}
