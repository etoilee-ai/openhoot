import AppKit
import OpenHootInterface
import SwiftUI
import XCTest

@testable import OpenHootViews

@MainActor
final class SpeakingDisplayTests: XCTestCase {
    func testEnglishChoicesAtMinimumWidth() async throws {
        try await chooseDisplay(in: .english, reduceMotion: false)
    }

    func testChineseChoicesAtMinimumWidth() async throws {
        try await chooseDisplay(in: .chinese, reduceMotion: true)
    }

    func testPreviewsLoopTogetherAndHoldTheFullDraftWithReducedMotion() {
        let early = SpeakingPreview(time: 0)
        let later = SpeakingPreview(time: 1.5)
        let full = SpeakingPreview(time: 3)
        let repeatStart = SpeakingPreview(time: 4.8)
        XCTAssertEqual([early.step, later.step, full.step, repeatStart.step], [0, 1, 2, 0])
        XCTAssertEqual(early.heights.count, WaveformEngine.bars)
        XCTAssertNotEqual(early.heights, later.heights)
        XCTAssertEqual(early.heights, repeatStart.heights)
        let still = SpeakingPreview(time: nil)
        XCTAssertEqual(still.step, full.step)
        XCTAssertEqual(still.heights, SpeakingPreview(time: nil).heights)
    }

    private func chooseDisplay(in language: AppLanguage, reduceMotion: Bool) async throws {
        let domain = UserDefaults.argumentDomain
        let previous = UserDefaults.standard.volatileDomain(forName: domain)
        var arguments = previous
        arguments[AppPreferences.languageKey] = language.rawValue
        UserDefaults.standard.setVolatileDomain(arguments, forName: domain)
        defer { UserDefaults.standard.setVolatileDomain(previous, forName: domain) }
        let name = "OpenHoot.SpeakingDisplayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let host = NSHostingView(
            rootView: SpeakingDisplaySetting()
                .defaultAppStorage(defaults)
                .environment(\.forceReduceMotion, reduceMotion)
                .environment(\.accessibilityEnabled, true)
                .environment(\.colorScheme, .light)
                .padding(16).frame(width: 600, height: 234, alignment: .top)
                .background(MainTheme.panel))
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await waitForLayout(in: host) { accessibilityNode("speaking.voice", in: host) != nil }
        XCTAssertNil(accessibilityNode("speaking.play", in: host))
        let key = AppPreferences.speakingDisplayKey
        XCTAssertNil(defaults.string(forKey: key))
        try renderPreview("speaking-" + language.rawValue + "-default", in: host)
        typealias Display = AppPreferences.SpeakingDisplay
        XCTAssertEqual(Display.cursor.title, language == .chinese ? "光标下方显示文字" : "Text below the cursor")
        for option in [Display.bottom, .cursor, .voice] {
            let button = try XCTUnwrap(accessibilityNode("speaking." + option.rawValue, in: host))
            XCTAssertEqual(button.accessibilityLabel?() ?? button.accessibilityTitle?(), option.title)
            XCTAssertEqual(button.accessibilityPerformPress?(), true)
            try await waitForLayout(in: host) { defaults.string(forKey: key) == option.rawValue }
            XCTAssertNil(accessibilityNode("speaking.confirm", in: host))
            XCTAssertNil(accessibilityNode("speaking.cancel", in: host))
            for choice in Display.allCases {
                let tile = try XCTUnwrap(accessibilityNode("speaking." + choice.rawValue, in: host))
                XCTAssertEqual(tile.isAccessibilitySelected?(), choice == option)
            }
            try renderPreview("speaking-" + language.rawValue + "-" + option.rawValue, in: host)
        }
    }
}
