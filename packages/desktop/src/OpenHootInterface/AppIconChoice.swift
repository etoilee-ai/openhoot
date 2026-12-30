import Foundation

/// The icon the person chose for the Dock and the main window's sidebar, on a light or dark tile.
/// The default icon comes with the app and has no tile to choose.
package struct AppIconChoice: Equatable, Sendable {
    package enum Style: String, CaseIterable, Sendable {
        case original, echo, halo, fold, arc
    }

    package enum Tile: String, CaseIterable, Sendable {
        case light, dark
    }

    package let style: Style
    package let tile: Tile

    package init(_ style: Style, tile: Tile = .light) {
        self.style = style
        self.tile = tile
    }

    /// Reads a saved choice. Anything unknown, such as an icon a later version adds, is the default.
    package init(saved: String?) {
        let parts = (saved ?? "").split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, let style = Style(rawValue: parts[0]), style != .original,
            let tile = Tile(rawValue: parts[1])
        else {
            self.init(.original)
            return
        }
        self.init(style, tile: tile)
    }

    /// What is saved, which is also the artwork's file name; nothing for the default icon.
    package var saved: String? { style == .original ? nil : "\(style.rawValue)-\(tile.rawValue)" }

    /// The file name of the artwork without its tile; nothing for the default icon.
    package var mark: String? { style == .original ? nil : "\(style.rawValue)-mark" }
}
