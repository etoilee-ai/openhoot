import AppKit
import Foundation
import Testing

@testable import OpenHootDesktop
@testable import OpenHootInterface

@MainActor
struct AppIconTests {
    @Test func savedChoiceSurvivesReloadAndUnknownValuesUseTheDefault() throws {
        let suite = "openhoot-icon-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AppPreferences.appIcon(in: defaults) == AppIconChoice(.original))
        for style in AppIconChoice.Style.allCases where style != .original {
            for tile in AppIconChoice.Tile.allCases {
                let choice = AppIconChoice(style, tile: tile)
                defaults.set(choice.saved, forKey: AppPreferences.appIconKey)
                #expect(AppPreferences.appIcon(in: defaults) == choice)
            }
        }
        for unknown in ["", "echo", "echo-blue", "comet-dark", "original-dark", "echo-dark-2"] {
            defaults.set(unknown, forKey: AppPreferences.appIconKey)
            #expect(AppPreferences.appIcon(in: defaults) == AppIconChoice(.original))
        }
        #expect(AppIconChoice(.original, tile: .dark).saved == nil)
    }

    @Test func everyChoiceHasItsArtwork() throws {
        for style in AppIconChoice.Style.allCases where style != .original {
            for tile in AppIconChoice.Tile.allCases {
                let image = try #require(AppIcons.image(for: AppIconChoice(style, tile: tile)))
                #expect(image.representations.first?.pixelsWide == 512)
            }
            #expect(AppIcons.mark(for: AppIconChoice(style)) != nil)
        }
        #expect(AppIcons.mark(for: AppIconChoice(.original)) == nil)
    }
}
