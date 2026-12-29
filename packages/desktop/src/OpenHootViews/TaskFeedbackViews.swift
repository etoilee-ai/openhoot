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

/// "Useful" / "Not useful" beside a completed result's actions in the main window, as words: the
/// chosen one is ink and bold. "Not useful" offers an optional reason; either way one choice is
/// sent, and the latest one is shown.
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
        HStack(spacing: 16) {
            let useful = feedback?.rating == .useful
            Button {
                send(TaskFeedbackChoice(rating: .useful))
            } label: {
                StableWord(title: TaskFeedbackText.useful, selected: useful)
            }
            .buttonStyle(PlainWordStyle(color: useful ? MainTheme.text : MainTheme.muted))
            .accessibilityAddTraits(useful ? .isSelected : [])
            let notUseful = feedback?.rating == .notUseful ? feedback : nil
            Menu {
                TaskFeedbackReasons(send: send)
            } label: {
                StableWord(
                    title: notUseful.map(TaskFeedbackText.choice) ?? TaskFeedbackText.notUseful,
                    selected: notUseful != nil)
            }
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(PlainWordStyle(color: notUseful == nil ? MainTheme.muted : MainTheme.text))
            .fixedSize()
            .accessibilityAddTraits(notUseful == nil ? [] : .isSelected)
        }
        .disabled(!enabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("结果反馈", "Result feedback"))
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
