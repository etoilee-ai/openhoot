import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI
import XCTest

@testable import OpenHootViews

@MainActor
final class SpeakingDisplayTests: XCTestCase {
    func testPlaySwitchReplayAndCloseWithoutStartingDictation() async throws {
        try await playExample(in: .english)
    }

    func testChineseChoicesAtMinimumWidth() async throws {
        try await playExample(in: .chinese)
    }

    private func playExample(in language: AppLanguage) async throws {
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
                .environment(\.settingsPlain, true)
                .environment(\.accessibilityEnabled, true)
                .environment(\.colorScheme, .light)
                .padding(16).frame(width: 600, height: 390, alignment: .top)
                .background(MainTheme.panel))
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func press(_ id: String) throws {
            let button = try XCTUnwrap(accessibilityNode("speaking." + id, in: host))
            XCTAssertEqual(button.accessibilityPerformPress?(), true)
        }
        func playing() -> Bool { accessibilityNode("speaking.close", in: host) != nil }
        try await waitForLayout(in: host) { accessibilityNode("speaking.play", in: host) != nil }
        try press("play")
        try await waitForLayout(in: host) { playing() }
        let key = AppPreferences.speakingDisplayKey
        XCTAssertNil(defaults.string(forKey: key))
        for choice in AppPreferences.SpeakingDisplay.allCases {
            try press(choice.rawValue)
            try await waitForLayout(in: host) { defaults.string(forKey: key) == choice.rawValue && playing() }
            try renderPreview("speaking-" + language.rawValue + "-" + choice.rawValue, in: host)
        }
        try press("play")
        try press("close")
        try await waitForLayout(in: host) { !playing() }
        XCTAssertEqual(defaults.string(forKey: key), "cursor")
    }

    func testOnlyLiveDictationGoesToThePointerAndSwitchingHidesIt() async throws {
        let name = "OpenHoot.SpeakingDisplayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = AppPreferences.speakingDisplayKey
        defaults.set("cursor", forKey: key)
        let model = DictationModel()
        model.begin()
        var preview: String?
        let view = DictationBarView(model: model, meter: LevelMeter(), showByPointer: { preview = $0 })
            .defaultAppStorage(defaults)
            .frame(width: 332, height: 64)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(preview)
        model.heard(.init(text: "Move it ", unconfirmed: "to Friday", id: model.id))
        try await waitForLayout(in: host) { preview == "Move it to Friday" }
        for other in ["voice", "bottom"] {
            defaults.set(other, forKey: key)
            try await waitForLayout(in: host) { preview == nil }
            defaults.set("cursor", forKey: key)
            try await waitForLayout(in: host) { preview == "Move it to Friday" }
        }
        model.heard(.init(text: "Move it to Monday", id: model.id))
        try await waitForLayout(in: host) { preview == "Move it to Monday" }
        model.finishing(reviewing: true)
        try await waitForLayout(in: host) { preview == nil }
        model.begin(.task)
        model.heardTaskDraft(.init(text: "Start a list", id: model.id))
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(preview)
    }
}
