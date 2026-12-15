import AppKit
import OpenHootDesktop
import OpenHootInterface

extension AppController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(menuCheckForUpdates) { return !checkingForUpdates }
        if menuItem.action == #selector(menuSettings) { return mainWindow != nil && !mainWindow.showsOnboarding }
        return true
    }

    @objc func menuSettings() {
        guard !mainWindow.showsOnboarding else { return }
        showMainWindow()
        mainWindow.showSettings(.main)
    }

    @objc func menuAbout() {
        NSApp.orderFrontStandardAboutPanel(nil)
        NSApp.activate()
    }

    @objc func menuCheckForUpdates() {
        guard !checkingForUpdates else { return }
        let build = DesktopRuntime.info?.build
        if build?.buildEnvironment == .dev {
            showUpdateMessage(
                L10n.text("本地开发构建", "Local development build"),
                L10n.text("请从最新源码重新构建。", "Rebuild from the latest source to update."))
            return
        }
        if build?.buildEnvironment == .preview, build?.releaseChannel == nil {
            showUpdateMessage(
                L10n.text("测试构建", "Test build"),
                L10n.text(
                    "此构建没有发布渠道。请在 GitHub 的 Checks 中下载对应提交的构建产物。",
                    "This build has no release channel. Download the artifact for the desired commit from Checks on GitHub."
                ))
            return
        }
        guard let build, let channel = build.releaseChannel, let current = build.buildNumber.flatMap(Int.init),
            current > 0, let version = build.version, let arch = DesktopRuntime.info?.arch
        else {
            showUpdateMessage(
                L10n.text("无法检查更新", "Could not check for updates"),
                L10n.text("无法读取此应用的构建信息。", "Could not read this app’s build information."))
            return
        }

        checkingForUpdates = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.checkingForUpdates = false }
            do {
                let update = try await AppUpdate.check(channel: channel, arch: arch)
                if update.build <= current {
                    showUpdateMessage(
                        L10n.text("已是最新版本", "You're up to date"), "OpenHoot \(version) (\(current))")
                } else if let minimum = update.requiredMacOS {
                    showUpdateMessage(
                        L10n.text("需要更高版本的 macOS", "A newer macOS version is required"),
                        L10n.text(
                            "OpenHoot \(update.version) 需要 macOS \(minimum) 或更高版本。",
                            "OpenHoot \(update.version) requires macOS \(minimum) or later."))
                } else {
                    offerDownload(update)
                }
            } catch {
                showUpdateMessage(
                    L10n.text("无法检查更新", "Could not check for updates"),
                    L10n.text(
                        "无法读取此渠道的版本信息。请检查网络连接后重试。",
                        "Could not read this channel's release information. Check your connection and try again."))
            }
        }
    }

    private func showUpdateMessage(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }

    private func offerDownload(_ update: AppUpdate) {
        let alert = NSAlert()
        alert.messageText = L10n.text("发现新版本", "Update available")
        alert.informativeText =
            "OpenHoot \(update.version) (\(update.build))\n"
            + L10n.text(
                "下载后退出 OpenHoot，再替换应用程序中的旧版本。",
                "After downloading, quit OpenHoot and replace the copy in Applications.")
        alert.addButton(withTitle: L10n.text("下载更新", "Download Update"))
        alert.addButton(withTitle: L10n.text("稍后", "Later"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn, !NSWorkspace.shared.open(update.download) {
            showUpdateMessage(
                L10n.text("无法打开下载链接", "Could not open the download link"),
                L10n.text("请在浏览器中打开以下链接。", "Open this link in your browser.") + "\n\(update.download)")
        }
    }
}
