import AppKit
import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI
import XCTest

@testable import OpenHootDesktop
@testable import OpenHootModelLibrary
@testable import OpenHootViews

@MainActor
final class PolishPriorityViewTests: ModelSettingsTestCase {
    private func button(_ title: String, in node: AnyObject) -> AnyObject? {
        if node.accessibilityRole?() == .button,
            node.accessibilityLabel?() == title || node.accessibilityTitle?() == title
        {
            return node
        }
        for child in node.accessibilityChildren?() ?? [] {
            if let match = button(title, in: child as AnyObject) { return match }
        }
        return nil
    }

    private func host(_ view: some View, width: CGFloat, height: CGFloat) -> NSWindow {
        let host = NSHostingView(
            rootView: view.font(.system(size: 14)).foregroundStyle(MainTheme.text)
                .padding(24).frame(width: width, height: height, alignment: .top).background(MainTheme.panel)
                .environment(\.colorScheme, .light).environment(\.forceReduceMotion, true)
                .environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        return window
    }

    func testHomeAndSettingsSharePolishModeIndependentlyOfProofreading() async throws {
        let name = "OpenHoot.PolishPriority.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let library = SpeechModelLibrary(home: root, hubCache: root.appending(path: "hub"), systemLanguages: ["en"])
        let session = ModelDownloadFixture.session([])
        let domain = UserDefaults.argumentDomain
        let previous = UserDefaults.standard.volatileDomain(forName: domain)
        defer {
            UserDefaults.standard.setVolatileDomain(previous, forName: domain)
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        var arguments = previous
        arguments[AppPreferences.languageKey] = AppLanguage.chinese.rawValue
        UserDefaults.standard.setVolatileDomain(arguments, forName: domain)
        let local = try XCTUnwrap(DictationSettings.rankedPolish(for: "en").first)
        try makeInventory(local, in: library.directory(for: local))
        let models = TranscriptionModels(library: library, session: session)
        models.prepareForLaunch(onboarding: false, defaults: defaults)
        models.setPolishProviders([.codex: "Luna"], preferred: .codex)
        let hotkey = HotkeyMonitor(defaults: defaults)
        let home = host(
            HomeOverview(
                hotkey: hotkey, tally: OpenHootInputTally(defaults: defaults), openHootTasks: 0,
                setup: nil, state: MainWindowState(defaults: defaults), act: { _ in },
                polish: PolishPriorityPicker(models: models, captureBusy: false)),
            width: 992, height: 340)
        var proofreading = true
        let settings = host(
            SettingsSection("采集") {
                PolishPrioritySetting(models: models, captureBusy: false)
                SettingsDivider()
                ProofreadingSetting(
                    enabled: Binding(get: { proofreading }, set: { proofreading = $0 }),
                    connected: true, supported: true, captureBusy: false)
            }, width: 992, height: 210)
        defer {
            home.contentView = nil
            settings.contentView = nil
        }
        let card = try XCTUnwrap(home.contentView)
        let row = try XCTUnwrap(settings.contentView)
        try await waitForLayout(in: card) { button("速度优先", in: card)?.isAccessibilityEnabled?() == true }
        try await waitForLayout(in: row) { button("质量优先", in: row)?.isAccessibilityEnabled?() == true }
        XCTAssertEqual(models.polishPriority, .quality)
        try renderPreview("polish-priority-home", in: card)
        try renderPreview("polish-priority-settings", in: row)
        XCTAssertEqual(button("速度优先", in: card)?.accessibilityPerformPress?(), true)
        try await waitForLayout(in: row) { models.polishPriority == .speed }
        XCTAssertTrue(proofreading)
        XCTAssertEqual(button("质量优先", in: row)?.accessibilityPerformPress?(), true)
        try await waitForLayout(in: card) { models.polishPriority == .quality }
        models.setPolishProviders([:], preferred: nil)
        for view in [card, row] {
            try await waitForLayout(in: view) { button("质量优先", in: view)?.isAccessibilityEnabled?() == false }
            XCTAssertEqual(button("速度优先", in: view)?.isAccessibilityEnabled?(), true)
        }
        XCTAssertEqual(models.polishPriority, .speed)
        XCTAssertTrue(proofreading)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }
}
