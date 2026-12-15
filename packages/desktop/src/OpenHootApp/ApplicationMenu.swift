import AppKit
import Carbon.HIToolbox
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import OpenHootViews

/// Builds the menu and delivers its AppKit actions.
extension AppController {

    private var updateCommand: String? {
        guard appUpdates.updates.available, AppPreferences.onboardingCompleted() else { return nil }
        return L10n.text("检查更新…", "Check for Updates…")
    }

    @objc private func checkForUpdates() {
        mainWindow.showUpdates()
        appUpdates.updates.check()
    }

    // MARK: Menus

    /// The menu bar's app menus, which also carry the standard keyboard actions for the key window.
    func installApplicationMenu() {
        menuLanguage = AppPreferences.language()
        let menu = NSMenu()
        func add(_ title: String, items: [(String, Selector, String)]) {
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            for (label, action, key) in items {
                submenu.addItem(NSMenuItem(title: label, action: action, keyEquivalent: key))
            }
            parent.submenu = submenu
            menu.addItem(parent)
        }
        add(
            "OpenHoot",
            items: [
                (
                    L10n.text("退出 OpenHoot", "Quit OpenHoot"),
                    #selector(NSApplication.terminate(_:)),
                    "q"
                )
            ])
        if let updateCommand, let appMenu = menu.items.first?.submenu {
            appMenu.insertItem(
                withTitle: updateCommand, action: #selector(checkForUpdates), keyEquivalent: "", at: 0
            ).target = self
            appMenu.insertItem(.separator(), at: 1)
        }
        add(
            L10n.text("文件", "File"),
            items: [(L10n.text("关闭窗口", "Close Window"), #selector(NSWindow.performClose(_:)), "w")])
        add(L10n.text("编辑", "Edit"), items: MainWindowController.editingCommands)
        add(
            L10n.text("窗口", "Window"),
            items: [(L10n.text("最小化", "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")]
        )
        NSApp.mainMenu = menu
    }

    /// Both menus use the same window entry and capture actions.
    func hiddenMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        add(L10n.text("打开主界面", "Open main window"), #selector(showMainWindow))
        menu.addItem(.separator())
        let active = capturing || model.core.isCapturing
        add(
            active
                ? L10n.text("说完了，交给 OpenHoot", "Done, hand it to OpenHoot")
                : ShortcutPurpose.openHootTask.menuTitle(shortcut: model.captureShortcut),
            #selector(menuToggleCapture))
        if !active {
            let shortcut = hotkey.problem(for: .openHootInput) == nil ? hotkey.gestureTitle(for: .openHootInput) : nil
            add(ShortcutPurpose.openHootInput.menuTitle(shortcut: shortcut), #selector(startDictation))
        }
        // Only builds made on this Mac open the core's diagnostics page (owner 2026-12-04).
        if DesktopRuntime.localBuild {
            menu.addItem(.separator())
            add(L10n.text("打开调试页面", "Open diagnostics"), #selector(menuOpenDebugPage))
        }
        menu.addItem(.separator())
        if let updateCommand { add(updateCommand, #selector(checkForUpdates)) }
        add(L10n.text("退出 OpenHoot", "Quit OpenHoot"), #selector(menuQuit))
        return menu
    }

    @objc private func menuToggleCapture() { toggleCapture(trigger: .menu) }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    @objc func menuOpenDebugPage() {
        if let port = resolvedCorePort, let url = URL(string: "http://127.0.0.1:\(port)/debug") {
            NSWorkspace.shared.open(url)
        }
    }
}
