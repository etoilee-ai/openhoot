import OpenHootDesktop
import OpenHootInterface
import SwiftUI

struct UsageSharingRow: View {
    let sharing: UsageSharing

    static var explanation: String {
        L10n.text(
            "只在开启时通过 OpenHoot 向 PostHog 发送随机安装 ID、版本、使用状态、耗时和崩溃次数。不发送录音、说话内容、任务内容或结果、截图和日志。关闭即停报，再开启沿用同一 ID，不补报。",
            "While enabled, OpenHoot sends a random installation ID, version, usage outcomes, timings and crash counts to PostHog. "
                + "This excludes audio, transcripts, task content and results, screenshots and logs. "
                + "Turning sharing off stops reporting. Turning it back on reuses the same ID without sending past activity."
        )
    }

    static var privacyLink: some View {
        Link(L10n.text("隐私政策", "Privacy Policy"), destination: URL(string: "https://openhoot.ai/privacy")!)
            .font(.system(size: 12.5))
    }

    @Environment(\.settingsPlain) private var plain

    var body: some View {
        let title = L10n.text("帮助改进 OpenHoot", "Help improve OpenHoot")
        let description = Self.explanation
        VStack(alignment: .leading, spacing: 0) {
            SettingsControlRow(title, description: description) {
                Toggle(title, isOn: Binding(get: { sharing.enabled }, set: { sharing.setEnabled($0) }))
                    .labelsHidden().toggleStyle(MainSwitchStyle())
                    .accessibilityIdentifier("usage.sharing")
                    .accessibilityHint(description)
            }
            Self.privacyLink.padding(.horizontal, plain ? 0 : MainTheme.cardInset).padding(.bottom, MainTheme.rowInset)
        }
    }
}
