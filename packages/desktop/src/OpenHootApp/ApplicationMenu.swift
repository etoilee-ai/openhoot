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

    // MARK: Menus

    /// The menu bar's app menus, which also carry the standard keyboard actions for the key window.
    func installApplicationMenu() {
        menuLanguage = AppPreferences.language()
        let menu = NSMenu()
        func add(_ title: String, items: [(String, Selector, String)]) {
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            submenu.delegate = self
            for (label, action, key) in items {
                submenu.addItem(NSMenuItem(title: label, action: action, keyEquivalent: key))
            }
            parent.submenu = submenu
            menu.addItem(parent)
        }
        let appMenu = NSMenu(title: "OpenHoot")
        func appItem(_ title: String, _ action: Selector, key: String = "", target: AnyObject? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            appMenu.addItem(item)
        }
        appItem(L10n.text("关于 OpenHoot", "About OpenHoot"), #selector(menuAbout), target: self)
        if let updateCommand { appItem(updateCommand, #selector(menuCheckForUpdates), target: self) }
        appMenu.addItem(.separator())
        appItem(L10n.text("设置…", "Settings…"), #selector(menuSettings), key: ",", target: self)
        appMenu.addItem(.separator())
        appItem(L10n.text("隐藏 OpenHoot", "Hide OpenHoot"), #selector(NSApplication.hide(_:)), key: "h")
        appItem(L10n.text("显示全部", "Show All"), #selector(NSApplication.unhideAllApplications(_:)))
        appMenu.addItem(.separator())
        appItem(L10n.text("退出 OpenHoot", "Quit OpenHoot"), #selector(NSApplication.terminate(_:)), key: "q")
        let appParent = NSMenuItem(title: "OpenHoot", action: nil, keyEquivalent: "")
        appParent.submenu = appMenu
        menu.addItem(appParent)
        add(
            L10n.text("文件", "File"),
            items: [(L10n.text("关闭窗口", "Close Window"), #selector(NSWindow.performClose(_:)), "w")])
        add(L10n.text("编辑", "Edit"), items: MainWindowController.editingCommands)
        add(
            L10n.text("窗口", "Window"),
            items: [(L10n.text("最小化", "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")]
        )
        let openWindow = NSMenuItem(
            title: L10n.text("打开主界面", "Open main window"), action: #selector(showMainWindow), keyEquivalent: "")
        openWindow.target = self
        menu.items.last?.submenu?.addItem(openWindow)
        NSApp.windowsMenu = menu.items.last?.submenu
        NSApp.mainMenu = menu
    }

    /// The island context menu retains capture and diagnostics actions.
    func hiddenMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        add(L10n.text("打开主界面", "Open main window"), #selector(showMainWindow))
        menu.addItem(.separator())
        let active = capturing || model.core.isCapturing
        if voice.open {
            if capturing && dictating {
                add(L10n.text("说完了，交给 OpenHoot", "Done, hand it to OpenHoot"), #selector(menuToggleCapture))
            } else if !voice.lost && !hasActiveDictation {
                if !voice.muted {
                    add(L10n.text("说完了，交给 OpenHoot", "Done, hand it to OpenHoot"), #selector(finishVoiceCapture))
                }
                add(voice.muted ? L10n.text("恢复聆听", "Unmute") : L10n.text("静音", "Mute"), #selector(toggleVoiceMute))
            }
            add(L10n.text("结束语音会话", "End voice session"), #selector(endVoiceFromMenu))
        } else {
            add(
                active
                    ? L10n.text("说完了，交给 OpenHoot", "Done, hand it to OpenHoot")
                    : ShortcutPurpose.openHootTask.menuTitle(shortcut: model.captureShortcut),
                #selector(menuToggleCapture))
        }
        if !active, voice.allowsDictation(alongside: model.core.voiceSession) {
            let shortcut = hotkey.problem(for: .openHootInput) == nil ? hotkey.gestureTitle(for: .openHootInput) : nil
            add(ShortcutPurpose.openHootInput.menuTitle(shortcut: shortcut), #selector(startDictation))
        }
        // Only builds made on this Mac open the core's diagnostics page (owner 2026-12-04).
        if DesktopRuntime.localBuild {
            menu.addItem(.separator())
            add(L10n.text("打开调试页面", "Open diagnostics"), #selector(menuOpenDebugPage))
        }
        menu.addItem(.separator())
        if let updateCommand { add(updateCommand, #selector(menuCheckForUpdates)) }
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

extension AppController: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        sessionMenus.insert(ObjectIdentifier(menu))
        updateDesktopControl()
    }

    func menuDidClose(_ menu: NSMenu) {
        sessionMenus.remove(ObjectIdentifier(menu))
        updateDesktopControl()
    }
}
