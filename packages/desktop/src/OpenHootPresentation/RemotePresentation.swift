import OpenHootContracts
import OpenHootInterface

/// Presentation of status metadata in previously saved task records:
/// the runner has not taken it yet, the runner was lost after taking it, or a cancel is unconfirmed.
package enum RemotePhase: Equatable, Sendable {
    case sending, unknown, cancelling

    /// Nil for `running`, no phase, and values a later core may add.
    package init?(_ task: TaskSnapshot) {
        switch task.remote?.phase {
        case "sending": self = .sending
        case "unknown": self = .unknown
        case "cancelling": self = .cancelling
        default: return nil
        }
    }

    package func word(in language: AppLanguage = AppPreferences.language()) -> String {
        switch self {
        case .sending: L10n.text("正在发送…", "Sending…", language: language)
        case .unknown: L10n.text("状态未知", "Status unknown", language: language)
        case .cancelling: L10n.text("正在取消…", "Cancelling…", language: language)
        }
    }
}

/// Device names and late results in previously saved tasks.
package enum RemoteText {
    package static func machine(_ task: TaskSnapshot) -> String? {
        guard let name = task.remote?.deviceName, !name.isEmpty else { return nil }
        return name
    }

    package static func onMachine(_ machine: String, language: AppLanguage = AppPreferences.language())
        -> String
    {
        L10n.text("在 \(machine) 上", "on \(machine)", language: language)
    }

    package static func phaseLine(
        _ phase: RemotePhase, machine: String?,
        language: AppLanguage = AppPreferences.language()
    ) -> String? {
        func text(_ chinese: String, _ english: String) -> String {
            L10n.text(chinese, english, language: language)
        }
        switch (phase, machine) {
        case (.sending, let machine?): return text("正在发送到 \(machine)…", "Sending to \(machine)…")
        case (.unknown, let machine?):
            return text(
                "\(machine) 已离线，任务可能仍在那里运行。",
                "\(machine) is offline; the task may still be running there.")
        case (.cancelling, _): return phase.word(in: language)
        default: return nil
        }
    }

    /// A result that came after the task ended here: before the cancel reached the machine, or
    /// after `Dismiss`.
    package static func late(cancelled: Bool, language: AppLanguage = AppPreferences.language()) -> String {
        cancelled
            ? L10n.text("取消送达前任务已经完成。", "Finished before the cancel arrived.", language: language)
            : L10n.text("迟到的结果", "Arrived late", language: language)
    }
}
