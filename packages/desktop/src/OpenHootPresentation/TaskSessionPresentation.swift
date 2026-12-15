import Foundation
import OpenHootContracts
import OpenHootInterface

/// Copy for continuing a task's agent conversation in the agent's own app (#272):
/// `TaskSnapshot.session` and `task.openSession`.
package enum TaskSessionText {
    /// The agent's app as people know it.
    package static func agent(_ executor: String) -> String {
        switch executor {
        case "claude": "Claude"
        case "codex": "Codex"
        default: executor
        }
    }

    package static func continueButton(
        _ session: TaskSessionSnapshot, language: AppLanguage = AppPreferences.language()
    ) -> String {
        let agent = agent(session.executor)
        return L10n.text("在 \(agent) 中继续", "Continue in \(agent)", language: language)
    }

    /// Neither the agent's app nor Terminal could be opened.
    package static func openFailed(_ executor: String?) -> AppText {
        let agent = executor.map(agent) ?? "agent"
        return AppText(
            "没能打开 \(agent)，请确认它已安装并登录", "Could not open \(agent). Check that it is installed and signed in.")
    }
}
