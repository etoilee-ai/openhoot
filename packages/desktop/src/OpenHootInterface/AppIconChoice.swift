import Foundation

/// The icon the person chose for the Dock and the main window's navigation bar.
/// The default icon comes with the app. An owl has a light or dark tile, and the sound bars have a look of their own.
package enum AppIconChoice: Hashable, Sendable {
    case original
    case owl(Owl, Tile)
    case bars(Bars, Look)

    package enum Owl: String, CaseIterable, Sendable {
        case echo, halo, fold, arc
    }

    package enum Tile: String, CaseIterable, Sendable {
        case light, dark
    }

    /// Five sound bars: centered on a line, standing on it, or fading out to the right.
    package enum Bars: String, CaseIterable, Sendable {
        case wave, rise, fade
    }

    /// Indigo bars on white, white bars on a colored tile, or bars in a gradient on white.
    package enum Look: String, CaseIterable, Sendable {
        case white, cyan, violet, cyanOnWhite, violetOnWhite, aquaOnWhite, sunsetOnWhite
    }

    /// Reads a saved choice. Anything unknown, such as an icon a later version adds, is the default.
    package init(saved: String?) {
        let parts = (saved ?? "").split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2, let owl = Owl(rawValue: parts[0]), let tile = Tile(rawValue: parts[1]) {
            self = .owl(owl, tile)
        } else if parts.count == 2, let bars = Bars(rawValue: parts[0]), let look = Look(rawValue: parts[1]) {
            self = .bars(bars, look)
        } else {
            self = .original
        }
    }

    /// What is saved, which for an owl is also its artwork's file name; nothing for the default icon.
    package var saved: String? {
        switch self {
        case .original: nil
        case .owl(let owl, let tile): "\(owl.rawValue)-\(tile.rawValue)"
        case .bars(let bars, let look): "\(bars.rawValue)-\(look.rawValue)"
        }
    }
}
