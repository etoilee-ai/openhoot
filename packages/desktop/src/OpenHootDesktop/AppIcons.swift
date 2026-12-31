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
        guard let name = choice.saved else { return original }
        return switch choice {
        case .original: original
        case .owl: artwork(name)
        case .bars(let bars, let look): cached(name) { SoundBarsArt.icon(bars, look) }
        }
    }

    /// The icon without its tile, for the navigation bar; nothing for the default icon.
    package static func mark(for choice: AppIconChoice) -> NSImage? {
        switch choice {
        case .original: nil
        case .owl(let owl, _): artwork("\(owl.rawValue)-mark")
        case .bars(let bars, let look):
            cached("\(bars.rawValue)-\(look.rawValue)-mark") { SoundBarsArt.mark(bars, look) }
        }
    }

    /// Shows the saved choice in the Dock. Without its artwork, the Dock keeps the app's own icon.
    package static func apply(_ choice: AppIconChoice = AppPreferences.appIcon()) {
        NSApplication.shared.applicationIconImage = choice == .original ? nil : image(for: choice)
    }

    private static func artwork(_ name: String) -> NSImage? {
        cached(name) {
            CoreResources.url(forResource: name, withExtension: "png").flatMap(NSImage.init(contentsOf:))
        }
    }

    private static func cached(_ name: String, make: () -> NSImage?) -> NSImage? {
        if let image = loaded[name] { return image }
        let image = make()
        loaded[name] = image
        return image
    }
}
