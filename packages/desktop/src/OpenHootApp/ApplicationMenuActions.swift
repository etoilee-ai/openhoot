import AppKit

extension AppController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let ready = mainWindow != nil && !mainWindow.showsOnboarding
        switch menuItem.action {
        case #selector(menuSettings), #selector(menuSkydiveSettings): return ready
        case #selector(menuSkydiveStatus):
            menuItem.title = model.skydive.status
            return false
        case #selector(menuSkydiveToggle):
            menuItem.title = model.skydive.toggleTitle
            return ready && model.skydive.enabled && (model.skydive.active || !hotkey.recording)
        case #selector(menuSkydiveCancel): return ready && model.skydive.canCancel
        default: return true
        }
    }

    @objc func menuSkydiveStatus() {}
    @objc func menuSkydiveToggle() {
        guard !mainWindow.showsOnboarding, model.skydive.enabled, model.skydive.active || !hotkey.recording else {
            return
        }
        toggleSkydive()
    }
    @objc func menuSkydiveCancel() {
        if model.skydive.canCancel { cancelSkydiveCommand() }
    }
    @objc func menuSkydiveSettings() {
        guard !mainWindow.showsOnboarding else { return }
        endLaunch(ready: false)
        mainWindow.showExperiment(.skydive)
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
        guard appUpdates.updates.available, !mainWindow.showsOnboarding else { return }
        showMainWindow()
        mainWindow.showUpdates()
        appUpdates.updates.check()
    }
}
