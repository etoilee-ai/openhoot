import Foundation
import OpenHootContracts
import OpenHootInterface

package struct TaskResultID: Hashable {
    package let revision: Int?
    package let taskID: String
    package let startedAt: Double
    package let finishedAt: Double?

    package init(_ task: TaskSnapshot) {
        revision = task.revision
        taskID = task.id
        startedAt = task.startedAt
        finishedAt = task.finishedAt
    }
}

extension TaskSnapshot {
    /// A local OpenHoot thread has no external app to open. Its saved turns stay in Tasks.
    package var isVoiceConversation: Bool {
        session?.executor == "openhoot" && source == nil && remote == nil
    }

    /// The failure headline already contains a one-line error. Keep longer details and copy text intact.
    package var islandResultDetail: String? {
        guard let detail, !detail.isEmpty else { return nil }
        if status == .failed,
            detail.trimmingCharacters(in: .whitespacesAndNewlines)
                == summaryText()?.trimmingCharacters(in: .whitespacesAndNewlines)
        {
            return nil
        }
        return detail
    }

    /// The executor's answer as the result shows it, and what every copy entry copies. The core keeps
    /// the first line as the summary and the rest as the detail; a one-line answer stays whole in the
    /// detail (TaskLedger.result, cases in tests/task-result-cases.json).
    package var resultText: String? {
        let summary = summary.flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        guard let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return summary
        }
        guard let summary, !Self.isWholeAnswer(detail, summarizedAs: summary) else { return detail }
        return summary + "\n\n" + detail
    }

    /// Whether the core kept the whole answer in the detail: its summary is then exactly the answer's
    /// first 200 characters, or for a one-line `SUMMARY:`/`BLOCKED:` answer those of the line without
    /// the marker. Otherwise the summary is the first line and the detail the lines after it, even
    /// when those happen to start with the summary's words.
    private static func isWholeAnswer(_ detail: String, summarizedAs summary: String) -> Bool {
        if String(detail.prefix(200)) == summary { return true }
        guard !detail.contains(where: \.isNewline),
            let marker = ["SUMMARY:", "BLOCKED:"].first(where: detail.uppercased().hasPrefix)
        else { return false }
        let unmarked = detail.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        return String(unmarked.prefix(200)) == summary
    }
}

/// The first snapshot is history. Later snapshots can contain completions missed during reconnect.
/// A result is consumed once per execution, independently of cues and window lifetime.
package struct TaskResultTracker {
    package init() {}
    private var hasSnapshot = false
    private var presented: Set<TaskResultID> = []
    private var pending: Set<TaskResultID> = []

    package mutating func receive(_ message: CoreMessage) -> [TaskSnapshot] {
        let candidates: [TaskSnapshot]
        switch message {
        case .snapshot(_, _, let tasks):
            if !hasSnapshot {
                hasSnapshot = true
                for task in tasks where task.status == .done {
                    if task.resultMode == .pending {
                        pending.insert(TaskResultID(task))
                    } else {
                        presented.insert(TaskResultID(task))
                    }
                }
                return []
            }
            candidates = tasks.sorted { $0.seq < $1.seq }
        case .task(let task): candidates = [task]
        case .taskArchived(let task):
            // Another device's task never opens a page here; it stays in the Records and Tasks lists.
            guard task.source == nil, task.resultMode == .pending || pending.contains(TaskResultID(task)) else {
                return []
            }
            candidates = [task]
        default: return []
        }
        return candidates.filter { task in
            let id = TaskResultID(task)
            if task.resultMode == .pending {
                pending.insert(id)
                return false
            }
            pending.remove(id)
            return task.status == .done && task.resultMode == .generativeUI
                && task.resultText != nil
                && presented.insert(id).inserted
        }
    }
}
