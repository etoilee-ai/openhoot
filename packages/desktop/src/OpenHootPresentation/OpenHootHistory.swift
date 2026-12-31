import Foundation
import OpenHootContracts

/// 语音记录 (History): everything the person said, newest first — spoken tasks with the task they
/// became, and dictations with the text typed or copied (owner 2026-12-02).
/// Records of earlier whole-meeting captures are not listed.
package enum OpenHootHistory {
    package enum Kind: Equatable, Sendable {
        case task
        case input
    }

    package struct Entry: Identifiable, Equatable {
        /// For a spoken task, the first task the words became, which the entry opens; for a voice
        /// input, its own id.
        package let id: String
        package let kind: Kind
        package let said: String
        /// Epoch milliseconds.
        package let at: Double
        package let taskIDs: [String]
        /// What History keeps about a dictation.
        package var input: OpenHootInputHistory.Item?
    }

    /// OpenHoot tasks and dictations in one list, newest first.
    package static func entries(_ tasks: [TaskSnapshot], inputs: [OpenHootInputHistory.Item])
        -> [Entry]
    {
        let typed = inputs.map {
            Entry(id: $0.id, kind: .input, said: $0.text, at: $0.at, taskIDs: [], input: $0)
        }
        return (entries(tasks) + typed).sorted { $0.at > $1.at }
    }

    /// One entry per thing said as a spoken task: tasks dispatched from the same words within a
    /// minute share it.
    package static func entries(_ tasks: [TaskSnapshot]) -> [Entry] {
        var entries: [Entry] = []
        let ordered = tasks.filter { $0.source == nil }.sorted { $0.startedAt > $1.startedAt }
        for task in ordered {
            let said = (task.sources?.first?.quote ?? task.dispatchText)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !said.isEmpty else { continue }
            if let index = entries.firstIndex(where: {
                $0.said == said && abs($0.at - task.startedAt) < 60_000
            }) {
                let entry = entries[index]
                entries[index] = Entry(
                    id: task.id, kind: .task, said: said, at: min(entry.at, task.startedAt),
                    taskIDs: [task.id] + entry.taskIDs)
            } else {
                entries.append(
                    Entry(
                        id: task.id, kind: .task, said: said, at: task.startedAt,
                        taskIDs: [task.id]))
            }
        }
        return entries
    }
}
