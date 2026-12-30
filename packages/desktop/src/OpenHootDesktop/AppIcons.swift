import AppKit
import OpenHootConfiguration
import OpenHootInterface

/// The app's icons and the one the Dock shows. The choice lasts while the app runs: the app bundle
/// keeps its own icon, since changing it would break the signature and app updates.
@MainActor package enum AppIcons {
    private static var loaded: [String: NSImage] = [:]

    /// The icon the app ships with, whichever one the Dock shows now.
    private static let original: NSImage =
        Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        ?? NSApplication.shared.applicationIconImage

    package static func image(for choice: AppIconChoice) -> NSImage? {
        choice.style == .original ? original : choice.saved.flatMap(artwork)
    }

    /// The owl alone, for the sidebar.
    package static func mark(for choice: AppIconChoice) -> NSImage? {
        choice.mark.flatMap(artwork)
    }

    /// Shows the saved choice in the Dock. Without its artwork, the Dock keeps the app's own icon.
    package static func apply(_ choice: AppIconChoice = AppPreferences.appIcon()) {
        NSApplication.shared.applicationIconImage = choice.saved.flatMap(artwork)
    }

    private static func artwork(_ name: String) -> NSImage? {
        if let image = loaded[name] { return image }
        let image = CoreResources.url(forResource: name, withExtension: "png").flatMap(NSImage.init(contentsOf:))
        loaded[name] = image
        return image
    }
}
