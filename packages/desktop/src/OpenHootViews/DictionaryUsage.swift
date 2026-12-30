import Foundation
import Observation
import OpenHootDesktop
import OpenHootPresentation

/// A local projection of the same recent, non-private dictations shown in History.
/// Rebuild on revisions and undo. No separate log or counter survives expiry.
@MainActor @Observable
final class DictionaryUsage {
    struct Snapshot: Equatable, Sendable {
        let entries: [ProofreadingDictionary.Entry]
        let history: [OpenHootInputHistory.Item]
    }

    private(set) var counts: [UUID: Int] = [:]

    func refresh(_ snapshot: Snapshot) async {
        guard !snapshot.entries.isEmpty, !snapshot.history.isEmpty else {
            counts = [:]
            return
        }
        let job = Task.detached(priority: .utility) { Self.tally(snapshot) }
        let result = await withTaskCancellationHandler {
            await job.value
        } onCancel: {
            job.cancel()
        }
        if !Task.isCancelled { counts = result }
    }

    /// Index the spellings once. One entry can occur many times in a single dictation.
    private nonisolated static func tally(_ snapshot: Snapshot) -> [UUID: Int] {
        struct Node {
            var next: [Character: Int] = [:]
            var id: UUID?
        }
        func normalized(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var nodes = [Node()]
        for entry in snapshot.entries {
            var node = 0
            for letter in normalized(entry.term) {
                if let next = nodes[node].next[letter] {
                    node = next
                } else {
                    let next = nodes.count
                    nodes[node].next[letter] = next
                    nodes.append(Node())
                    node = next
                }
            }
            nodes[node].id = entry.id
        }
        var counts = [UUID: Int]()
        for item in snapshot.history {
            guard !Task.isCancelled else { return [:] }
            var found = Set<UUID>()
            let text = normalized(item.text)
            for start in text.indices {
                var end = start
                var node = 0
                while end < text.endIndex, let next = nodes[node].next[text[end]] {
                    node = next
                    text.formIndex(after: &end)
                    if let id = nodes[node].id, AstraDictationReview.isWholeSpan(start..<end, in: text) {
                        found.insert(id)
                    }
                }
            }
            for id in found { counts[id, default: 0] += 1 }
        }
        return counts
    }
}
