import OpenHootDesktop
import OpenHootInterface
import SwiftUI

struct UsageSharingRow: View {
    let sharing: UsageSharing

    static var explanation: String {
        L10n.text(
            "自愿通过 OpenHoot 向 PostHog 发送随机标识、版本、使用情况、处理耗时和崩溃次数。不含录音、文字、截图或日志。随时可在设置中关闭。",
            "Share a random ID, version, usage, timings and crash counts with PostHog through OpenHoot. "
                + "No audio, text, screenshots or logs. You can turn this off anytime in Settings.")
    }

    static var privacyLink: some View {
        Link(L10n.text("隐私政策", "Privacy Policy"), destination: URL(string: "https://openhoot.ai/privacy")!)
            .font(.system(size: 12.5))
    }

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
            Self.privacyLink.padding(.horizontal, 20).padding(.bottom, 16)
        }
    }
}
