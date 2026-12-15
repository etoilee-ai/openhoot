import Foundation
import OpenHootContracts

/// One sentence of one capture, by its live number (`TranscriptSentence.n`).
package struct SentenceRef: Hashable, Sendable {
    package init(meetingID: String, n: Int) {
        self.meetingID = meetingID
        self.n = n
    }
    package let meetingID: String
    package let n: Int
}

/// The tasks one capture dispatched or changed, under the sentences that did it.
package struct RecordTasks: Equatable {
    package struct Row: Equatable, Identifiable {
        package let task: TaskSnapshot
        /// A later change to the task rather than the words that dispatched it.
        package let amended: Bool
        package var id: String { task.id }
    }

    /// Every task this capture dispatched or changed, in dispatch order.
    package let tasks: [TaskSnapshot]
    /// Those of `tasks` no sentence can show: their words were never found in the transcript.
    package let unplaced: [TaskSnapshot]
    private let rows: [Int: [Row]]

    package init(meetingID: String?, tasks: [TaskSnapshot]) {
        var rows: [Int: [Row]] = [:]
        // A history card orders only its own tasks, even when years of other tasks are archived.
        let matching =
            meetingID.map { id in
                tasks.filter { task in task.sources?.contains { $0.meetingID == id } == true }
            } ?? []
        self.tasks = matching.sorted { $0.seq < $1.seq }
        for task in self.tasks {
            for (offset, source) in (task.sources ?? []).enumerated() where source.meetingID == meetingID {
                // Words that run over several sentences belong to the one that finished them.
                guard let n = source.sentences.max() else { continue }
                let row = Row(task: task, amended: offset > 0)
                if let index = rows[n]?.firstIndex(where: { $0.task.id == task.id }) {
                    if !row.amended { rows[n]?[index] = row }
                } else {
                    rows[n, default: []].append(row)
                }
            }
        }
        let placed = Set(rows.values.flatMap { $0.map(\.task.id) })
        self.unplaced = self.tasks.filter { !placed.contains($0.id) }
        self.rows = rows
    }

    package func rows(at n: Int?) -> [Row] { n.flatMap { rows[$0] } ?? [] }

    /// Rows whose sentence is not confirmed yet: `through` is the newest confirmed number.
    package func rows(after through: Int) -> [Row] {
        var seen = Set<String>()
        return rows.filter { $0.key > through }.sorted { $0.key < $1.key }.flatMap(\.value)
            .filter { seen.insert($0.task.id).inserted }
    }
}

/// One of a task's original words: what dispatched it, or one later change.
package struct TaskQuote: Equatable, Identifiable {
    package let id: Int
    package let amended: Bool
    package let text: String
    package let at: Double?
    /// The task revision this change created, whose result the core can return; nil on older ones.
    package let revision: Int?
}

extension TaskSnapshot {
    /// Accepted changes after the dispatch; words read again count once with the dispatch.
    package var changeCount: Int { max(0, (sources?.count ?? 0) - 1) }

    /// The sentence that dispatched the task, where the record can show it.
    package var dispatchSentence: SentenceRef? {
        (sources ?? []).lazy.compactMap { source in
            source.meetingID.flatMap { id in
                source.sentences.max().map { SentenceRef(meetingID: id, n: $0) }
            }
        }.first
    }

    /// The original words, oldest first. A change saved before quotes were kept per change shows
    /// the text of its sentences instead; one with neither is left out.
    package func quotes(sentenceText: (SentenceRef) -> String?) -> [TaskQuote] {
        (sources ?? []).enumerated().compactMap { offset, source in
            let quote = source.quote?.trimmingCharacters(in: .whitespacesAndNewlines)
            let text =
                quote.flatMap { $0.isEmpty ? nil : $0 }
                ?? source.meetingID.map { id in
                    source.sentences.compactMap { sentenceText(SentenceRef(meetingID: id, n: $0)) }
                        .joined(separator: " ")
                }
            guard let text, !text.isEmpty else { return nil }
            return TaskQuote(
                id: offset, amended: offset > 0, text: text, at: source.at,
                revision: source.revision)
        }
    }
}
