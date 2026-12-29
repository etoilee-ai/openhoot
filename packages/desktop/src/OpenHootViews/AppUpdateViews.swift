import OpenHootDesktop
import OpenHootInterface
import SwiftUI

struct AppUpdateRow: View {
    let updates: AppUpdates

    private var status: String? {
        switch updates.phase {
        case .unavailable(let message), .failed(let message): message.text
        case .idle: nil
        case .checking: L10n.text("正在检查更新…", "Checking for updates…")
        case .latest: L10n.text("已是最新版本", "You’re up to date")
        case .offered(let version):
            L10n.text("可更新到 \(version)，点击检查更新以继续", "\(version) is available. Check for updates to continue.")
        case .downloading(let version, _):
            L10n.text("正在后台下载 \(version)…", "Downloading \(version) in the background…")
        case .ready(let version):
            L10n.text("\(version) 已下载好，重启后生效", "\(version) is ready. Restart to update.")
        case .restarting: L10n.text("正在重启…", "Restarting…")
        }
    }

    private var failed: Bool {
        if case .failed = updates.phase { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsControlRow(
                L10n.text("版本", "Version"),
                description: [updates.currentVersion, status].compactMap { $0 }.joined(separator: " · "),
                warning: failed
            ) {
                switch updates.phase {
                case .unavailable:
                    EmptyView()
                case .checking, .restarting:
                    ProgressView().controlSize(.small)
                case .downloading(_, let progress):
                    Text(progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "…")
                        .font(.system(size: 14)).monospacedDigit().foregroundStyle(MainTheme.muted)
                case .ready:
                    Button(L10n.text("立即重启", "Restart Now")) { updates.restart() }
                        .buttonStyle(PageButtonStyle(primary: true))
                        .accessibilityIdentifier("update-restart")
                case .idle, .latest, .offered, .failed:
                    Button(L10n.text("检查更新", "Check for Updates")) { updates.check() }
                        .buttonStyle(PageButtonStyle())
                        .accessibilityIdentifier("update-check")
                }
            }
            if case .downloading(_, let progress) = updates.phase {
                ProgressView(value: progress).progressViewStyle(.linear).tint(MainTheme.text)
                    .padding(.bottom, 14)
            }
        }
    }
}

/// The bar at the foot of the window while a downloaded version waits for a restart.
struct AppUpdateCard: View {
    let updates: AppUpdates

    var body: some View {
        if updates.showCard, let version = updates.readyVersion {
            VStack(spacing: 0) {
                PageRule()
                HStack(spacing: 16) {
                    Image(systemName: "arrow.down.circle").font(.system(size: 14)).accessibilityHidden(true)
                    Text(
                        L10n.text(
                            "新版本已准备好。重启 OpenHoot 后用上 \(version)。",
                            "A new version is ready. Restart OpenHoot to use \(version).")
                    )
                    .font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button(L10n.text("稍后再说", "Later")) { updates.dismiss() }
                        .buttonStyle(PlainWordStyle()).fixedSize()
                        .accessibilityIdentifier("update-later")
                    Button(L10n.text("重启以完成更新", "Restart to Update")) { updates.restart() }
                        .buttonStyle(PageButtonStyle(primary: true, small: true)).fixedSize()
                        .accessibilityIdentifier("update-restart-card")
                }
                .padding(.horizontal, MainTheme.pageInset).frame(height: 51)
            }
            .background(MainTheme.panel)
        }
    }
}
