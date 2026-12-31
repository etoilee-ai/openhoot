import AppKit
import OpenHootInterface
import SwiftUI
import XCTest

@testable import OpenHootViews

@MainActor
final class SpeakingDisplayTests: XCTestCase {
    func testPlaySwitchReplayAndCloseWithoutStartingDictation() async throws {
        let name = "OpenHoot.SpeakingDisplayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let host = NSHostingView(
            rootView: SpeakingDisplaySetting()
                .defaultAppStorage(defaults)
                .environment(\.settingsPlain, true)
                .environment(\.accessibilityEnabled, true)
                .environment(\.colorScheme, .light)
                .padding(16).frame(width: 600, height: 490, alignment: .top)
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
            try renderPreview("speaking-" + choice.rawValue, in: host)
        }
        try press("play")
        try press("close")
        try await waitForLayout(in: host) { !playing() }
        XCTAssertEqual(defaults.string(forKey: key), "cursor")
    }
}
