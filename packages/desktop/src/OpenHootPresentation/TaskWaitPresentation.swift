import Foundation
import OpenHootContracts
import OpenHootInterface

/// Copy for tasks whose agent continues later (`waiting`) or waits for the person's answer
/// (`asking`): `TaskSnapshot.wait` and `ask`.
package enum TaskWaitText {
    /// `TaskAskSnapshot.by` when OpenHoot itself asks whether a waiting task should keep waiting.
    package static let openhoot = "openhoot"
    /// OpenHoot's own options. `task.reply` sends them back as these tokens; only their labels are
    /// shown.
    package static let keepWaiting = "keep-waiting"
    package static let stopWaiting = "stop-waiting"

    /// What an option's button says: OpenHoot's own options in the interface language, an agent's as
    /// the agent wrote them.
    package static func option(
        _ option: String, of ask: TaskAskSnapshot,
        language: AppLanguage = AppPreferences.language()
    ) -> String {
        guard ask.by == openhoot else { return option }
        switch option {
        case keepWaiting: return L10n.text("继续等待", "Keep waiting", language: language)
        case stopWaiting: return L10n.text("取消任务", "Cancel task", language: language)
        default: return option
        }
    }

    /// The button that wakes a waiting task now instead of at its condition.
    package static func runNow(language: AppLanguage = AppPreferences.language()) -> String {
        L10n.text("现在执行", "Run now", language: language)
    }

    package static func wakeLines(
        _ wait: TaskWaitSnapshot, language: AppLanguage = AppPreferences.language(),
        timeZone: TimeZone = .current
    ) -> [String] {
        var lines: [String] = []
        if let wakeAt = wait.wakeAt {
            var style = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
                .locale(language.locale)
            style.timeZone = timeZone
            let time = Date(timeIntervalSince1970: wakeAt / 1000).formatted(style)
            lines.append(L10n.text("\(time) 继续", "Continues \(time)", language: language))
        }
        if wait.listens == true {
            lines.append(
                L10n.text(
                    "听到相关的话时继续", "Continues when someone mentions it", language: language))
        }
        if let question = wait.checkpointQuestion, !question.isEmpty {
            lines.append(
                L10n.text(
                    "下次你回到 Mac 时会问：\(question)", "Will ask when you're back: \(question)",
                    language: language))
        }
        return lines
    }

    /// The task's wake lines. While it asks its checkpoint question, that question is the one on
    /// show, so it is not announced as still to come.
    @MainActor package static func wakeLines(
        of task: TaskSnapshot, language: AppLanguage = AppPreferences.language(),
        timeZone: TimeZone = .current
    ) -> [String] {
        guard var wait = task.wait else { return [] }
        if task.status == .asking, task.ask?.by != openhoot { wait.checkpointQuestion = nil }
        let lines = wakeLines(wait, language: language, timeZone: timeZone)
        // A saved task may have waited only for an event the app no longer emits.
        if lines.isEmpty, task.status == .waiting, ActivityOverlayModel.canReply(task) {
            let action = runNow(language: language)
            return [
                L10n.text(
                    "此任务不会自动继续。选择“\(action)”即可继续。",
                    "This task won’t resume automatically. Choose “\(action)” to continue.", language: language)
            ]
        }
        return lines
    }

    /// Whether the task's options already offer cancelling it: OpenHoot's own question does.
    package static func optionsCancel(_ task: TaskSnapshot) -> Bool {
        task.status == .asking && task.ask?.by == openhoot
            && task.ask?.options.contains(stopWaiting) == true
    }
}

extension TaskSnapshot {
    /// Not finished and not running: the agent continues later, or waits for the person's answer.
    package var deferred: Bool { status == .waiting || status == .asking }

    /// The question an asking task puts. OpenHoot's own question arrives coded in the summary; an
    /// agent's is shown as the agent wrote it.
    package func questionText(in language: AppLanguage = AppPreferences.language()) -> String? {
        guard status == .asking, let ask else { return nil }
        guard ask.by == TaskWaitText.openhoot else { return ask.question }
        return summaryText(in: language) ?? ask.question
    }
}
