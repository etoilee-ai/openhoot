import AppKit

/// An app's name and icon on this Mac.
@MainActor
package struct InstalledApp {
    package let name: String
    package let icon: NSImage

    /// An app that was removed since keeps the last part of its identifier as its name.
    package init(bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            name = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
            icon = NSWorkspace.shared.icon(for: .applicationBundle)
            return
        }
        let shown = FileManager.default.displayName(atPath: url.path)
        name = shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
        icon = NSWorkspace.shared.icon(forFile: url.path)
    }
}
