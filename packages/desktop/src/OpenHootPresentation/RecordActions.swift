import Observation
import OpenHootContracts
import OpenHootInterface

@MainActor @Observable
package final class RecordActions {
    package var available = false
    package var dialog: RecordDeletionDialog?
    @ObservationIgnored package var send: ((AppMessage) -> Void)?
    package init() {}

    package func canDelete(_ task: TaskSnapshot) -> Bool {
        available && task.source == nil && task.status != .running && !task.deferred
    }

    package func requestDelete(_ task: TaskSnapshot) {
        guard canDelete(task) else { return }
        dialog = .deleteTask(id: task.id)
    }

    /// The lists change only when the core answers with `record.removed`.
    private func confirmDelete(id: String) {
        dialog = nil
        guard available else { return }
        send?(.recordDelete(id: id))
    }

    package func confirmDialog() {
        switch dialog {
        case .deleteTask(let id): confirmDelete(id: id)
        case nil: break
        }
    }
}

package enum RecordDeletionDialog: Equatable, Sendable {
    case deleteTask(id: String)

    package struct Text: Equatable, Sendable {
        package let title: String
        package let message: String
        /// The button Return presses; also the safe choice.
        package let defaultButton: String
        package let otherButton: String
        /// The other button deletes or turns something off.
        package let destructive: Bool
    }

    package func text(in language: AppLanguage = AppPreferences.language()) -> Text {
        func text(_ chinese: String, _ english: String) -> String {
            L10n.text(chinese, english, language: language)
        }
        return Text(
            title: text("要删除这个任务吗？", "Delete this task?"),
            message: text(
                "这个任务和它的结果会被删除。保留 Agent 创建的文件。此操作无法撤销。",
                "The task and its result are deleted. Files created by the agent stay on disk. This cannot be undone."
            ),
            defaultButton: text("取消", "Cancel"), otherButton: text("删除任务", "Delete task"),
            destructive: true)
    }
}
