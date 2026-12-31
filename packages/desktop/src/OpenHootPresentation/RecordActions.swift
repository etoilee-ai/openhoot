import Observation
import OpenHootContracts
import OpenHootInterface

@MainActor @Observable
package final class RecordActions {
    package var available = false
    package var dialog: RecordDeletionDialog?
    @ObservationIgnored package var send: ((AppMessage) -> Void)?
    /// Removes a dictation and its recording from this Mac.
    @ObservationIgnored package var deleteDictation: ((String) -> Void)?
    /// How long dictations are kept, as picked in Settings.
    @ObservationIgnored package var chooseRetention: ((RecordingRetention) -> Void)?
    /// The same choice, once its deletions were confirmed.
    @ObservationIgnored package var applyRetention: ((RecordingRetention) -> Void)?
    /// Opens the public bug report form in the browser.
    @ObservationIgnored package var openReport: (() -> Void)?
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
        case .deleteDictation(let id):
            dialog = nil
            deleteDictation?(id)
        case .shortenRetention(let retention):
            dialog = nil
            applyRetention?(retention)
        case .reportProblem:
            dialog = nil
            openReport?()
        case nil: break
        }
    }
}

package enum RecordDeletionDialog: Equatable, Sendable {
    case deleteTask(id: String)
    case deleteDictation(id: String)
    /// The shorter time deletes older dictations at once.
    case shortenRetention(RecordingRetention)
    /// Explains what a public report contains before the browser opens.
    case reportProblem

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
        switch self {
        case .deleteTask:
            return Text(
                title: text("要删除这个任务吗？", "Delete this task?"),
                message: text(
                    "这个任务和它的结果会被删除。保留 Agent 创建的文件。此操作无法撤销。",
                    "The task and its result are deleted. Files created by the agent stay on disk. This cannot be undone."
                ),
                defaultButton: text("取消", "Cancel"), otherButton: text("删除任务", "Delete task"),
                destructive: true)
        case .deleteDictation:
            return Text(
                title: text("要删除这条语音输入吗？", "Delete this dictation?"),
                message: text(
                    "文字和录音会从语音记录中删除。此操作无法撤销。",
                    "Its text and recording are deleted from History. This cannot be undone."),
                defaultButton: text("取消", "Cancel"), otherButton: text("删除", "Delete"), destructive: true)
        case .shortenRetention:
            return Text(
                title: text("录音只保留 7 天？", "Keep recordings for 7 days?"),
                message: text(
                    "超过 7 天的录音和超过 30 天的文字会马上从这台 Mac 删除。此操作无法撤销。",
                    "Recordings older than 7 days and text older than 30 days are deleted from this Mac now. This cannot be undone."
                ),
                defaultButton: text("取消", "Cancel"), otherButton: text("删除旧记录", "Delete older"),
                destructive: true)
        case .reportProblem:
            return Text(
                title: text("报告问题", "Report a problem"),
                message: text(
                    "将在浏览器中打开 GitHub 的公开问题表单，只会填入 OpenHoot 和 macOS 的版本。你的文字和录音不会发送，请用示例文字描述问题。",
                    "This opens a public form on GitHub in your browser, filled in with your OpenHoot and macOS versions only. Your text and recording are not sent. Describe the problem with sample text."
                ),
                defaultButton: text("取消", "Cancel"), otherButton: text("打开 GitHub", "Open GitHub"),
                destructive: false)
        }
    }
}
