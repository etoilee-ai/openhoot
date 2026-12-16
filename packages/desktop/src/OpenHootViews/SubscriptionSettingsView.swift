import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Settings › AI 模型 › 「AI 订阅」 (owner 2026-12-07), in place of the sidebar's Agent page: the
/// same Claude and ChatGPT rows as onboarding's last step. The selected local agent says so, another
/// that works offers 「改用」, and one not connected offers 「连接」, which opens the connect dialog.
struct SubscriptionSettingsView: View {
    /// Nil until the core reports its agents.
    let snapshot: ExecutorsSnapshot?
    let traces: [ExecutorsSnapshot.ID: (folder: String?, app: String?, lastUsed: Date?)]
    /// The subscription selected for legacy tasks.
    let inUse: ExecutorsSnapshot.ID?
    let use: (ExecutorsSnapshot.ID) -> Void
    let connect: (ExecutorsSnapshot.ID) -> Void

    nonisolated static var title: String { L10n.text("AI 订阅", "AI subscription") }

    /// The line under 「AI 订阅」 on Settings: as Home's 「完成设置」 says it.
    static func summary(_ snapshot: ExecutorsSnapshot?, inUse: ExecutorsSnapshot.ID?) -> String {
        guard let snapshot else { return L10n.text("正在检查", "Checking") }
        guard let current = snapshot.executors.first(where: { $0.id == inUse }),
            current.state == .ready || (current.state == .unchecked && current.saved)
        else { return L10n.text("未连接", "Not connected") }
        return current.id == .codex ? "ChatGPT (Codex)" : "Claude (Claude Code)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                L10n.text(
                    "本地 Agent 用于其他任务，可联网、读写文件和运行命令。语音助手使用上面的 ChatGPT 连接。",
                    "Local agents for other tasks can use the network, edit files and run commands. Voice Assistant uses the ChatGPT connection above."
                )
            ).font(.system(size: 13))
                .foregroundStyle(MainTheme.muted).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if let error = snapshot?.storageErrorText() {
                Text(error).font(.system(size: 12.5)).foregroundStyle(MainTheme.danger)
                    .textSelection(.enabled)
            }
            VStack(spacing: 0) {
                ForEach(AgentSubscription.all(snapshot, traces: traces)) { row in
                    if row.id != .claude { Divider().padding(.leading, 72) }
                    HStack(spacing: 16) {
                        SubscriptionRowLabel(row: row)
                        offer(row)
                    }
                    .padding(.horizontal, 20).frame(minHeight: 64).padding(.vertical, 6)
                }
            }
            .mainCard()
        }
        .padding(.top, 10)
    }

    @ViewBuilder private func offer(_ row: AgentSubscription) -> some View {
        switch row.offer(inUse: inUse) {
        case .inUse:
            Label(L10n.text("正在使用", "In use"), systemImage: "checkmark")
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(MainTheme.text)
        case .use:
            Button(L10n.text("改用", "Use this")) { use(row.id) }
                .buttonStyle(MainButtonStyle())
        case .connect:
            // Nothing to connect to before the core reports its agents.
            Button(L10n.text("连接", "Connect")) { connect(row.id) }
                .buttonStyle(MainButtonStyle(primary: true)).disabled(snapshot == nil)
        }
    }
}
