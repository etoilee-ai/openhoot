import OpenHootDesktop
import OpenHootInterface
import SwiftUI

/// Fits the existing AI subscription card in Settings and in the final setup step.
struct VoiceSubscriptionView: View {
    @Bindable var plan: ChatGPTPlan
    var compact = false

    static var information: String {
        L10n.text(
            "语音助手直接使用你的 ChatGPT 额度。开启后会发送语音转写草稿、确认文字、相关窗口画面和操作结果。首次控制 Mac 会请求你的确认。",
            "Voice Assistant uses your ChatGPT plan. Starting a session sends speech drafts, confirmed text, relevant window images and action results. You approve Mac control before the first action."
        )
    }

    static var signInLabel: String { L10n.text("使用 ChatGPT 继续", "Continue with ChatGPT") }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !compact {
                Text(Self.information).font(.system(size: 13)).foregroundStyle(MainTheme.muted).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ChatGPT").font(.system(size: 14, weight: .medium))
                        Text(
                            plan.connected
                                ? L10n.text("正在使用 ChatGPT 订阅", "Using ChatGPT plan")
                                : L10n.text("尚未连接", "Not connected")
                        )
                        .foregroundStyle(MainTheme.muted).font(.system(size: 12))
                    }
                    Spacer(minLength: 4)
                    if plan.busy {
                        ProgressView().controlSize(.small)
                        if plan.authorizing {
                            Button(L10n.text("取消", "Cancel")) { plan.cancelSignIn() }.buttonStyle(MainButtonStyle())
                        }
                    } else if plan.connected {
                        Button(L10n.text("管理用量", "Manage usage")) { plan.manageUsage() }
                            .buttonStyle(MainButtonStyle())
                    } else if !compact {
                        Button(Self.signInLabel) {
                            plan.signIn(account: plan.selectedAccount ?? plan.accounts.last?.id)
                        }
                        .buttonStyle(MainButtonStyle(primary: true))
                        .accessibilityIdentifier("voice.chatgpt.connect")
                    }
                }
                if !plan.accounts.isEmpty {
                    Divider()
                    HStack {
                        Text(L10n.text("账户", "Account"))
                        Spacer()
                        Menu {
                            ForEach(plan.accounts) { item in
                                Button(item.title) { plan.select(item.id) }.disabled(plan.selectedAccount == item.id)
                            }
                            Divider()
                            Button(L10n.text("添加账户", "Add account")) { plan.signIn() }
                            if plan.connected { Button(L10n.text("退出登录", "Sign out")) { plan.signOut() } }
                        } label: {
                            Text(plan.accountName ?? L10n.text("选择账户", "Choose account")).lineLimit(1)
                        }
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 265)
                    }
                    .disabled(plan.busy)
                }
                if plan.connected {
                    HStack {
                        Text(L10n.text("语音任务模型", "Voice model"))
                        Spacer()
                        Menu {
                            ForEach(plan.models) { item in
                                Button(item.title) { plan.choose(item.id) }
                            }
                        } label: {
                            Text(plan.currentName ?? L10n.text("暂无可用模型", "No models available"))
                        }
                        .disabled(plan.models.isEmpty).frame(maxWidth: 220)
                        Button {
                            plan.refresh()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .help(L10n.text("刷新模型", "Refresh models"))
                        .accessibilityLabel(L10n.text("刷新模型", "Refresh models"))
                    }
                    .disabled(plan.busy)
                }
                if !compact, plan.ready {
                    HStack(alignment: .center, spacing: 12) {
                        Text(
                            plan.confirmedModel == plan.selectedModel
                                ? L10n.text("已收到有效的查看窗口指令，未执行。", "Received a valid observe call. No action was taken.")
                                : L10n.text(
                                    "发送一条示例请求，使用订阅额度。不会读屏、录音或操作电脑。",
                                    "One sample request uses plan quota. No screen, audio or Mac actions.")
                        )
                        .font(.system(size: 12)).foregroundStyle(MainTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(L10n.text("验证工具调用", "Check tool calling")) { plan.checkToolSupport() }
                            .buttonStyle(MainButtonStyle()).disabled(
                                plan.busy || plan.confirmedModel == plan.selectedModel
                            )
                            .accessibilityIdentifier("voice.chatgpt.verify")
                    }
                }
                if let notice = plan.notice {
                    Text(notice).foregroundStyle(MainTheme.danger).font(.system(size: 12.5))
                        .fixedSize(horizontal: false, vertical: true)
                    if plan.connected && !plan.busy {
                        Button(Self.signInLabel) { plan.signIn(account: plan.selectedAccount) }.buttonStyle(
                            MainButtonStyle())
                    }
                }
            }
            .font(.system(size: 13)).foregroundStyle(MainTheme.text)
            .padding(.horizontal, 20).padding(.vertical, 16).mainCard()
        }
        .alert(L10n.text("已连接 ChatGPT", "Connected to ChatGPT"), isPresented: $plan.welcome) {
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
