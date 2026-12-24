import AppKit
import OpenHootContracts
import OpenHootInterface
import SwiftUI
import XCTest

@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
final class ProofreadingSettingsTests: XCTestCase {
    func testOnlyAnExplicitCodexConnectionSetsTheDefaultAndOffSurvivesReconnection() throws {
        let name = "OpenHoot.ProofreadingSettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        let key = AppPreferences.astraDictationReviewKey
        func update(_ state: ExecutorsSnapshot.Executor.State, verified: Double? = nil) {
            model.apply(
                .executors(
                    .init(
                        preferred: .claude,
                        executors: [
                            .init(id: .claude, state: .ready),
                            .init(id: .codex, state: state, saved: true, verifiedAt: verified),
                        ])))
        }
        model.setConnected(true)
        for state in [ExecutorsSnapshot.Executor.State.signedOut, .unchecked, .checking, .failed] {
            update(state)
            XCTAssertFalse(model.codexConnected)
            model.didChooseSubscription(.codex, action: .connect, defaults: defaults)
            XCTAssertNil(defaults.object(forKey: key))
        }
        update(.unchecked, verified: 123)
        XCTAssertTrue(model.codexConnected)
        model.didChooseSubscription(.codex, action: .use, defaults: defaults)
        model.didChooseSubscription(.codex, action: .connect, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: key))
        update(.ready)
        XCTAssertTrue(model.codexConnected)
        model.didChooseSubscription(.codex, action: .use, defaults: defaults)
        model.didChooseSubscription(.claude, action: .connect, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertNil(defaults.object(forKey: AppPreferences.lunaDictationReviewKey))
        model.didChooseSubscription(.codex, action: .connect, defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: key))
        XCTAssertFalse(AppPreferences.mayReviewOwnDraft(in: defaults))
        XCTAssertTrue(AppPreferences.mayReviewWithLuna(in: defaults))
        XCTAssertTrue(AppPreferences.autoReplaceAstra(in: defaults))
        AppPreferences.setProofreading(false, in: defaults)
        model.setConnected(false)
        XCTAssertFalse(model.codexConnected)
        model.setConnected(true)
        XCTAssertFalse(model.codexConnected)
        update(.unchecked, verified: 123)
        XCTAssertTrue(model.codexConnected)
        update(.ready)
        model.didChooseSubscription(.codex, action: .use, defaults: defaults)
        model.didChooseSubscription(.codex, action: .connect, defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: key))
        XCTAssertFalse(AppPreferences.mayReviewWithLuna(in: defaults))
        XCTAssertFalse(AppPreferences.autoReplaceAstra(in: defaults))
    }

    func testReviewOwnDraftRequiresExplicitScopeRegardlessOfAutomaticReplacement() throws {
        let name = "OpenHoot.ProofreadingSettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let scope = AppPreferences.reviewOwnDraftKey
        // A previous release may already have enabled proofreading and automatic replacement.
        defaults.set(true, forKey: AppPreferences.astraDictationReviewKey)
        defaults.set(true, forKey: AppPreferences.autoReplaceAstraKey)
        XCTAssertFalse(AppPreferences.mayReviewOwnDraft(in: defaults))
        defaults.set(true, forKey: scope)
        XCTAssertTrue(AppPreferences.mayReviewOwnDraft(in: defaults))
        defaults.set(false, forKey: AppPreferences.autoReplaceAstraKey)
        XCTAssertTrue(AppPreferences.mayReviewOwnDraft(in: defaults))
        defaults.removeObject(forKey: AppPreferences.autoReplaceAstraKey)
        XCTAssertTrue(AppPreferences.mayReviewOwnDraft(in: defaults))
        AppPreferences.setProofreading(false, in: defaults)
        XCTAssertNil(defaults.object(forKey: scope))
        AppPreferences.setProofreading(true, in: defaults)
        XCTAssertFalse(AppPreferences.mayReviewOwnDraft(in: defaults))
        defaults.set(false, forKey: AppPreferences.astraDictationReviewKey)
        defaults.set(true, forKey: scope)
        XCTAssertFalse(AppPreferences.mayReviewOwnDraft(in: defaults))
    }

    func testSingleProofreadingSwitch() async throws {
        let previous = UserDefaults.standard.string(forKey: AppPreferences.languageKey)
        defer { UserDefaults.standard.set(previous, forKey: AppPreferences.languageKey) }
        for language in [AppLanguage.chinese, .english] {
            UserDefaults.standard.set(language.rawValue, forKey: AppPreferences.languageKey)
            var enabled = true
            let view = ProofreadingSetting(
                enabled: Binding(get: { enabled }, set: { enabled = $0 }), ownDraft: .constant(false),
                connected: true, supported: true, captureBusy: false)
            let host = NSHostingView(
                rootView: view.foregroundStyle(MainTheme.text).mainCard().padding(16)
                    .frame(width: 760).background(MainTheme.side)
                    .environment(\.colorScheme, .light).environment(\.accessibilityEnabled, true))
            let window = NSWindow(
                contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.contentView = host
            let id = "dictation.proofreading"
            try await waitForLayout(in: host) { accessibilityNode(id, in: host) != nil }
            let toggle = try XCTUnwrap(accessibilityNode(id, in: host))
            XCTAssertEqual(toggle.accessibilityLabel?(), L10n.text("开启校对", "Enable proofreading"))
            // AppKit's native menu cell exposes the localized label but can omit the SwiftUI identifier.
            func menuLabels(in node: AnyObject) -> [String] {
                if node.accessibilityRole?() == .menuButton || node.accessibilityRole?() == .popUpButton {
                    return [node.accessibilityLabel?() ?? node.accessibilityTitle?() ?? ""]
                }
                return (node.accessibilityChildren?() ?? []).flatMap { menuLabels(in: $0 as AnyObject) }
            }
            XCTAssertEqual(menuLabels(in: host), [L10n.text("校对范围", "Proofreading scope")])
            try renderPreview("proofreading-\(language.rawValue)", in: host)
            XCTAssertEqual(toggle.accessibilityPerformPress?(), true)
            try await waitForLayout(in: host) { !enabled }
        }
    }
}
