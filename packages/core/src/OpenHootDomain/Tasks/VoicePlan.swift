import Foundation

import struct OpenHootContracts.VoicePlanStep

/// This is a model-owned checklist, never a queue of workers. The input revision retires
/// older decisions. The plan version protects two edits based on the same snapshot.
@MainActor
package final class VoicePlan {
    package enum Receipt: String, Sendable {
        case accepted, duplicate, conflict, superseded, invalid
    }
    package var onChange: () -> Void = {}
    package private(set) var steps: [VoicePlanStep] = []
    package private(set) var version = 0
    package private(set) var inputRevision = 0
    package private(set) var authoredAt: Int?
    private var applied: Set<String> = []
    private var closed = false
    private var accepting = false

    package init() {}

    package func advance(to revision: Int) {
        guard revision > inputRevision, !closed else { return }
        inputRevision = revision
        accepting = true
    }

    @discardableResult
    package func replace(
        _ next: [VoicePlanStep], base: Int, input: Int, updateID: String
    ) -> Receipt {
        guard !closed, accepting, input == inputRevision else { return .superseded }
        if applied.contains(updateID) { return .duplicate }
        guard version == base else { return .conflict }
        guard (1...256).contains(updateID.utf8.count), applied.count < 4096, next.count <= 32,
            next.filter({ $0.status == .inProgress }).count <= 1,
            next.allSatisfy({ !$0.step.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.step.count <= 240 }
            )
        else { return .invalid }
        applied.insert(updateID)
        version += 1
        authoredAt = input
        steps = next
        onChange()
        return .accepted
    }

    package func clear(ending: Bool) {
        closed = closed || ending
        accepting = false
        steps.removeAll()
        version += 1
        authoredAt = nil
        onChange()
    }
}
