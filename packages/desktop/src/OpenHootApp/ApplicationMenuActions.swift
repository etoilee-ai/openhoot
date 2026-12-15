import AppKit

extension AppController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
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
        guard appUpdates.updates.available, !mainWindow.showsOnboarding else { return }
        showMainWindow()
        mainWindow.showUpdates()
        appUpdates.updates.check()
    }
}
