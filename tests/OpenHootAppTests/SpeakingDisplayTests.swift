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
        XCTAssertNotEqual(early.offset, later.offset)
        XCTAssertEqual(early.heights, repeatStart.heights)
        let still = SpeakingPreview(time: nil)
        XCTAssertEqual(still.step, full.step)
        XCTAssertEqual(still.offset, .zero)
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
        func press(_ id: String) throws {
            let button = try XCTUnwrap(accessibilityNode("speaking." + id, in: host))
            XCTAssertEqual(button.accessibilityPerformPress?(), true)
        }
        let warning = language == .chinese ? "密码框" : "password fields"
        for choice in [AppPreferences.SpeakingDisplay.bottom, .cursor] {
            try press(choice.rawValue)
            try await waitForLayout(in: host) { accessibilityNode("speaking.confirm", in: host) != nil }
            let confirm = try XCTUnwrap(accessibilityNode("speaking.confirm", in: host))
            XCTAssertEqual(confirm.accessibilityLabel?() ?? confirm.accessibilityTitle?(), choice.title)
            XCTAssertTrue(confirm.accessibilityHelp?()?.contains(warning) == true)
            XCTAssertNil(defaults.string(forKey: key))
            if choice == .bottom {
                try renderPreview("speaking-" + language.rawValue + "-privacy", in: host)
                try press("cancel")
                try await waitForLayout(in: host) { accessibilityNode("speaking.voice", in: host) != nil }
                XCTAssertNil(defaults.string(forKey: key))
            } else {
                try press("confirm")
            }
        }
        for choice in [AppPreferences.SpeakingDisplay.cursor, .bottom, .voice] {
            if choice != .cursor { try press(choice.rawValue) }
            try await waitForLayout(in: host) {
                defaults.string(forKey: key) == choice.rawValue && accessibilityNode("speaking.voice", in: host) != nil
            }
            let button = try XCTUnwrap(accessibilityNode("speaking." + choice.rawValue, in: host))
            XCTAssertEqual(button.accessibilityLabel?() ?? button.accessibilityTitle?(), choice.title)
            XCTAssertNil(accessibilityNode("speaking.close", in: host))
            try renderPreview("speaking-" + language.rawValue + "-" + choice.rawValue, in: host)
        }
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
