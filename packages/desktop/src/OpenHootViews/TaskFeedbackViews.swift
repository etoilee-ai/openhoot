import OpenHootContracts
import OpenHootInterface
import SwiftUI

/// Text of the result feedback. There is no free text.
package enum TaskFeedbackText {
    package static var useful: String { L10n.text("有用", "Useful") }
    package static var notUseful: String { L10n.text("没用", "Not useful") }
    package static var noReason: String { L10n.text("不说明原因", "No reason") }

    package static func reason(_ reason: TaskFeedbackChoice.Reason) -> String {
        switch reason {
        case .wrongResult: L10n.text("结果不对", "Wrong result")
        case .incomplete: L10n.text("不完整", "Incomplete")
        case .notRequested: L10n.text("不需要这个任务", "Not requested")
        case .tooSlow: L10n.text("太慢", "Too slow")
        case .other: L10n.text("其他", "Other")
        }
    }

    /// What the saved choice says, such as "没用 · 太慢".
    package static func choice(_ choice: TaskFeedbackChoice) -> String {
        guard choice.rating == .notUseful else { return useful }
        return choice.reason.map { "\(notUseful) · \(reason($0))" } ?? notUseful
    }
}

/// "Useful" / "Not useful" beside a completed result's actions in the main window, as icons whose
/// words are their tooltips. "Not useful" offers an optional reason; either way one choice is
/// sent, and the latest one is shown (a filled icon, and the reason in the tooltip).
package struct TaskFeedbackControl: View {
    package let feedback: TaskFeedbackChoice?
    package let enabled: Bool
    package let send: (TaskFeedbackChoice) -> Void

    package init(
        feedback: TaskFeedbackChoice?, enabled: Bool, send: @escaping (TaskFeedbackChoice) -> Void
    ) {
        self.feedback = feedback
        self.enabled = enabled
        self.send = send
    }

    package var body: some View {
        HStack(spacing: 8) {
            Button {
                send(TaskFeedbackChoice(rating: .useful))
            } label: {
                Label(
                    TaskFeedbackText.useful,
                    systemImage: feedback?.rating == .useful ? "hand.thumbsup.fill" : "hand.thumbsup"
                )
                .labelStyle(.iconOnly)
            }
            .buttonStyle(MainButtonStyle())
            .help(TaskFeedbackText.useful)
            Menu {
                TaskFeedbackReasons(send: send)
            } label: {
                Label(
                    notUsefulText,
                    systemImage: feedback?.rating == .notUseful
                        ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                )
                .labelStyle(.iconOnly)
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(MainButtonStyle()).fixedSize()
            .help(notUsefulText)
        }
        .disabled(!enabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("结果反馈", "Result feedback"))
    }

    /// "Not useful", or the saved choice with its reason.
    private var notUsefulText: String {
        feedback?.rating == .notUseful ? TaskFeedbackText.choice(feedback!) : TaskFeedbackText.notUseful
    }
}

/// The reasons of "Not useful", then sending it without one.
package struct TaskFeedbackReasons: View {
    package let send: (TaskFeedbackChoice) -> Void

    package var body: some View {
        ForEach(TaskFeedbackChoice.Reason.allCases, id: \.self) { reason in
            Button(TaskFeedbackText.reason(reason)) {
                send(TaskFeedbackChoice(rating: .notUseful, reason: reason))
            }
        }
        Divider()
        Button(TaskFeedbackText.noReason) { send(TaskFeedbackChoice(rating: .notUseful)) }
    }
}
