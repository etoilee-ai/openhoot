import OpenHootDesktop
import OpenHootInterface
import SwiftUI

struct AppUpdateRow: View {
    @Environment(\.settingsPlain) private var plain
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
                        .font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(MainTheme.accent).padding(.horizontal, 10).frame(height: 26)
                        .background(MainTheme.accentSoft, in: Capsule())
                case .ready:
                    Button(L10n.text("立即重启", "Restart Now")) { updates.restart() }
                        .buttonStyle(MainButtonStyle(primary: true))
                        .accessibilityIdentifier("update-restart")
                case .idle, .latest, .offered, .failed:
                    Button(L10n.text("检查更新", "Check for Updates")) { updates.check() }
                        .buttonStyle(MainButtonStyle())
                        .accessibilityIdentifier("update-check")
                }
            }
            if case .downloading(_, let progress) = updates.phase {
                ProgressView(value: progress).progressViewStyle(.linear).tint(MainTheme.text)
                    .padding(.horizontal, plain ? 0 : MainTheme.cardInset).padding(.bottom, MainTheme.rowInset)
            }
        }
    }
}

/// Under the navigation bar once a version is downloaded: restart now, or later. Later leaves a dot
/// beside Settings.
struct AppUpdateCard: View {
    let updates: AppUpdates

    var body: some View {
        if updates.showCard, let version = updates.readyVersion {
            VStack(alignment: .leading, spacing: 0) {
                Text(L10n.text("新版本已准备好", "A new version is ready"))
                    .font(.system(size: 16, weight: .semibold))
                Text(L10n.text("重启 OpenHoot 后用上 \(version)。", "Restart OpenHoot to use \(version)."))
                    .font(.system(size: 13)).foregroundStyle(MainTheme.muted)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                HStack(spacing: MainTheme.rowInset) {
                    Button(L10n.text("重启以完成更新", "Restart to Update")) { updates.restart() }
                        .buttonStyle(MainButtonStyle(primary: true, large: true)).fixedSize()
                        .accessibilityIdentifier("update-restart-card")
                    Button(L10n.text("稍后再说", "Later")) { updates.dismiss() }
                        .buttonStyle(.plain).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(MainTheme.muted).fixedSize()
                        .accessibilityIdentifier("update-later")
                }
                .padding(.top, MainTheme.rowInset)
            }
            .padding(MainTheme.cardInset).frame(width: 304, alignment: .leading)
            .background(MainTheme.panel, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(MainTheme.line))
            .shadow(color: .black.opacity(0.12), radius: 16, y: 10)
        }
    }
}
