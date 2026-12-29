import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The icon of an app that dictations went to, or macOS's own for apps when it is no longer here.
struct DictationAppIcon: View {
    let bundleID: String
    var size: CGFloat = 20
    /// Each app is looked up once.
    @MainActor private static var found: [String: NSImage] = [:]

    var body: some View {
        // Icons keep a clear margin around their shape, which here would make them look small.
        Image(nsImage: Self.image(bundleID)).resizable().interpolation(.high)
            .frame(width: size * 1.2, height: size * 1.2).frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @MainActor static func image(_ bundleID: String) -> NSImage {
        if let image = found[bundleID] { return image }
        let workspace = NSWorkspace.shared
        let image =
            workspace.urlForApplication(withBundleIdentifier: bundleID).map { workspace.icon(forFile: $0.path) }
            ?? workspace.icon(for: .applicationBundle)
        found[bundleID] = image
        return image
    }
}
