import AppKit
import Foundation
import Testing

@testable import OpenHootDesktop
@testable import OpenHootInterface

@MainActor
struct AppIconTests {
    private static let owls = AppIconChoice.Owl.allCases.flatMap { owl in
        AppIconChoice.Tile.allCases.map { AppIconChoice.owl(owl, $0) }
    }
    private static let bars = AppIconChoice.Bars.allCases.flatMap { bars in
        AppIconChoice.Look.allCases.map { AppIconChoice.bars(bars, $0) }
    }

    @Test func savedChoiceSurvivesReloadAndUnknownValuesUseTheDefault() throws {
        let suite = "openhoot-icon-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AppPreferences.appIcon(in: defaults) == .original)
        #expect(Set((Self.owls + Self.bars).map(\.saved)).count == 29)
        for choice in Self.owls + Self.bars {
            defaults.set(choice.saved, forKey: AppPreferences.appIconKey)
            #expect(AppPreferences.appIcon(in: defaults) == choice)
        }
        // Earlier versions saved this.
        #expect(AppIconChoice(saved: "echo-dark") == .owl(.echo, .dark))
        for unknown in [
            "", "echo", "echo-blue", "echo-cyan", "wave-dark", "comet-dark", "original-dark", "echo-dark-2",
        ] {
            defaults.set(unknown, forKey: AppPreferences.appIconKey)
            #expect(AppPreferences.appIcon(in: defaults) == .original)
        }
        #expect(AppIconChoice.original.saved == nil)
    }

    @Test func everyChoiceHasItsArtwork() throws {
        for choice in Self.owls {
            let image = try #require(AppIcons.image(for: choice))
            #expect(image.representations.first?.pixelsWide == 512)
            #expect(AppIcons.mark(for: choice) != nil)
        }
        #expect(AppIcons.mark(for: .original) == nil)
    }

    /// The tile keeps the standard margin of a Mac icon, and the mark in the navigation bar has no tile.
    @Test func soundBarsDrawTheirTileAndMark() throws {
        for choice in Self.bars {
            let icon = try drawn(#require(AppIcons.image(for: choice)))
            #expect(icon.colorAt(x: 4, y: 64)?.alphaComponent == 0)
            #expect(icon.colorAt(x: 64, y: 20)?.alphaComponent == 1)
            let mark = try drawn(#require(AppIcons.mark(for: choice)))
            #expect(mark.colorAt(x: 64, y: 2)?.alphaComponent == 0)
            #expect(mark.colorAt(x: choice.saved?.hasPrefix("fade") == true ? 36 : 64, y: 64)?.alphaComponent == 1)
        }
    }

    private func drawn(_ image: NSImage) throws -> NSBitmapImageRep {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: CGRect(x: 0, y: 0, width: 128, height: 128))
        return bitmap
    }
}
