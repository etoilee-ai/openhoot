import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The original two provider rows. Voice sign-in is independent of installed CLI state.
struct SubscriptionSettingsView: View {
    @Bindable private var plan = ChatGPTPlan.shared

    /// Nil until the core reports its agents.
    let snapshot: ExecutorsSnapshot?
    let traces: [ExecutorsSnapshot.ID: (folder: String?, app: String?, lastUsed: Date?)]
    /// Selection for earlier agent tasks only.
    let inUse: ExecutorsSnapshot.ID?
    let use: (ExecutorsSnapshot.ID) -> Void
    let connect: (ExecutorsSnapshot.ID) -> Void

    nonisolated static var title: String { L10n.text("AI 订阅", "AI subscription") }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !plan.connected {
                Text(OnboardingText.voicePrivacy).font(.system(size: 13))
                    .foregroundStyle(MainTheme.muted).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = plan.notice {
                Text(notice).font(.system(size: 12.5)).foregroundStyle(MainTheme.danger)
            }
            if let error = snapshot?.storageErrorText() {
                Text(error).font(.system(size: 12.5)).foregroundStyle(MainTheme.danger)
                    .textSelection(.enabled)
            }
            VStack(spacing: 0) {
                ForEach(AgentSubscription.all(snapshot, traces: traces, chatGPTConnected: plan.connected)) { row in
                    if row.id != .claude { Divider().padding(.leading, 72) }
                    HStack(spacing: 16) {
                        SubscriptionRowLabel(row: row)
                        if row.id == .codex {
                            chatGPTAction
                        } else if !plan.connected || (!row.ready && !row.unverified) {
                            offer(row)
                        }
                    }
                    .padding(.horizontal, 20).frame(minHeight: 64).padding(.vertical, 6)
                }
            }
            .mainCard()
        }
        .padding(.top, 10)
        .chatGPTWelcome(plan)
    }

    @ViewBuilder private var chatGPTAction: some View {
        if plan.busy {
            if plan.authorizing {
                Button(L10n.text("取消", "Cancel")) { plan.cancelSignIn() }.buttonStyle(MainButtonStyle())
            } else {
                ProgressView().controlSize(.small)
            }
        } else if plan.connected {
            if plan.ready {
                Label(L10n.text("正在使用", "In use"), systemImage: "checkmark")
                    .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(MainTheme.text)
            } else {
                Button(L10n.text("重试", "Retry")) { plan.connect() }.buttonStyle(MainButtonStyle())
            }
            Button(L10n.text("退出登录", "Sign out")) { plan.signOut() }
                .buttonStyle(MainButtonStyle())
        } else {
            Button(L10n.text("连接", "Connect")) { plan.connect() }
                .buttonStyle(MainButtonStyle(primary: true))
                .accessibilityIdentifier("voice.chatgpt.connect")
        }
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

extension View {
    func chatGPTWelcome(_ plan: ChatGPTPlan) -> some View {
        self
            .alert(L10n.text("已连接 ChatGPT", "Connected to ChatGPT"), isPresented: Bindable(plan).welcome) {
                Button(L10n.text("继续", "Continue")) {}
                Button(L10n.text("管理用量", "Manage usage")) { plan.manageUsage() }
            } message: {
                Text(
                    L10n.text(
                        "语音助手会使用你的 ChatGPT 订阅额度。你可以在 ChatGPT 设置中管理用量。",
                        "Eligible voice requests use your ChatGPT plan. Manage usage in ChatGPT settings."))
            }
    }
}
