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
        func press(_ id: String) throws {
            let button = try XCTUnwrap(accessibilityNode("speaking." + id, in: host))
            XCTAssertEqual(button.accessibilityPerformPress?(), true)
        }
        typealias Display = AppPreferences.SpeakingDisplay
        XCTAssertEqual(Display.cursor.title, language == .chinese ? "光标处输入文字" : "Type at the caret")
        func choose(_ option: Display, from previous: Display?, cancel: Bool = false) async throws {
            try press(option.rawValue)
            if option != .voice {
                try await waitForLayout(in: host) { accessibilityNode("speaking.confirm", in: host) != nil }
                let confirm = try XCTUnwrap(accessibilityNode("speaking.confirm", in: host))
                XCTAssertEqual(confirm.accessibilityLabel?() ?? confirm.accessibilityTitle?(), option.title)
                let warning = try XCTUnwrap(confirm.accessibilityHelp?())
                if option == .cursor {
                    XCTAssertTrue(
                        warning.contains(language == .chinese ? "写入支持的输入框" : "directly into supported fields"))
                    XCTAssertTrue(warning.contains(language == .chinese ? "其他应用可能读到" : "Other apps may read"))
                    XCTAssertTrue(warning.contains(language == .chinese ? "底部仅显示声波" : "only the waveform"))
                } else {
                    XCTAssertTrue(warning.contains(language == .chinese ? "密码框" : "password fields"))
                    XCTAssertTrue(warning.contains(language == .chinese ? "系统音频" : "system audio"))
                }
                XCTAssertEqual(defaults.string(forKey: key), previous?.rawValue)
                if previous == nil {
                    try renderPreview("speaking-" + language.rawValue + "-privacy-" + option.rawValue, in: host)
                }
                try press(cancel ? "cancel" : "confirm")
            }
            let expected = cancel ? previous : option
            try await waitForLayout(in: host) {
                defaults.string(forKey: key) == expected?.rawValue
                    && accessibilityNode("speaking.voice", in: host) != nil
            }
            let button = try XCTUnwrap(accessibilityNode("speaking." + option.rawValue, in: host))
            XCTAssertEqual(button.accessibilityLabel?() ?? button.accessibilityTitle?(), option.title)
            XCTAssertNil(accessibilityNode("speaking.close", in: host))
            if !cancel {
                try renderPreview("speaking-" + language.rawValue + "-" + option.rawValue, in: host)
            }
        }
        try await choose(.cursor, from: nil, cancel: true)
        try await choose(.bottom, from: nil)
        try await choose(.cursor, from: .bottom)
        try await choose(.bottom, from: .cursor, cancel: true)
        try await choose(.voice, from: .cursor)
    }
}
