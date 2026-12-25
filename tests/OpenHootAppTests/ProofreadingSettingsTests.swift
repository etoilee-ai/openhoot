import AppKit
import OpenHootContracts
import OpenHootInterface
import SwiftUI
import XCTest

@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
final class ProofreadingSettingsTests: XCTestCase {
    func testDefaultIsIndependentOfConnectionAndOffSurvivesReconnection() throws {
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
        func canReview() -> Bool {
            AppPreferences.mayReviewWithAstra(
                sensitive: false, systemAudio: false, supported: model.codexConnected, defaults: defaults)
        }
        XCTAssertNil(defaults.object(forKey: key))
        AppPreferences.applyProofreadingDefaults(in: defaults)
        XCTAssertTrue(AppPreferences.proofreadingEnabled(in: defaults))
        XCTAssertTrue(AppPreferences.mayReviewOwnDraft(in: defaults))
        XCTAssertTrue(AppPreferences.mayReviewWithLuna(in: defaults))
        XCTAssertTrue(AppPreferences.autoReplaceAstra(in: defaults))
        XCTAssertFalse(canReview())
        model.setConnected(true)
        for state in [ExecutorsSnapshot.Executor.State.signedOut, .unchecked, .checking, .failed] {
            update(state)
            XCTAssertFalse(canReview())
            XCTAssertTrue(AppPreferences.proofreadingEnabled(in: defaults))
        }
        update(.unchecked, verified: 123)
        XCTAssertTrue(canReview())
        update(.ready)
        XCTAssertTrue(canReview())
        model.setConnected(false)
        XCTAssertFalse(canReview())
        XCTAssertTrue(AppPreferences.proofreadingEnabled(in: defaults))
        XCTAssertTrue(AppPreferences.mayReviewOwnDraft(in: defaults))
        AppPreferences.setProofreading(false, in: defaults)
        model.setConnected(true)
        XCTAssertFalse(model.codexConnected)
        update(.unchecked, verified: 123)
        XCTAssertTrue(model.codexConnected)
        XCTAssertFalse(canReview())
        update(.ready)
        XCTAssertFalse(canReview())
        XCTAssertFalse(AppPreferences.mayReviewOwnDraft(in: defaults))
        XCTAssertFalse(AppPreferences.mayReviewWithLuna(in: defaults))
        XCTAssertFalse(AppPreferences.autoReplaceAstra(in: defaults))
    }

    func testUpgradesUseBroadScopeAndKeepSubsequentNarrowingAcrossRelaunch() throws {
        let name = "OpenHoot.ProofreadingSettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let scope = AppPreferences.reviewOwnDraftKey
        AppPreferences.completeOnboarding(in: defaults)
        defaults.set(true, forKey: AppPreferences.astraDictationReviewKey)
        defaults.set(false, forKey: AppPreferences.autoReplaceAstraKey)
        AppPreferences.applyProofreadingDefaults(in: defaults)
        XCTAssertTrue(AppPreferences.proofreadingEnabled(in: defaults))
        XCTAssertTrue(AppPreferences.mayReviewOwnDraft(in: defaults))
        XCTAssertFalse(AppPreferences.autoReplaceAstra(in: defaults))
        defaults.set(false, forKey: scope)
        AppPreferences.setProofreading(false, in: defaults)
        AppPreferences.setProofreading(true, in: defaults)
        let next = try XCTUnwrap(UserDefaults(suiteName: name))
        AppPreferences.applyProofreadingDefaults(in: next)
        XCTAssertTrue(AppPreferences.proofreadingEnabled(in: next))
        XCTAssertFalse(AppPreferences.mayReviewOwnDraft(in: next))
        next.set(true, forKey: scope)
        XCTAssertTrue(AppPreferences.mayReviewOwnDraft(in: next))
        AppPreferences.setProofreading(false, in: next)
        XCTAssertFalse(AppPreferences.mayReviewOwnDraft(in: next))
        XCTAssertFalse(AppPreferences.proofreadingEnabled(in: defaults))
    }

    func testUpgradeEnablesBothChoicesOnceEvenIfPreviouslyOff() throws {
        let name = "OpenHoot.ProofreadingSettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        AppPreferences.completeOnboarding(in: defaults)
        AppPreferences.setProofreading(false, in: defaults)
        defaults.set(false, forKey: AppPreferences.reviewOwnDraftKey)
        defaults.set(false, forKey: AppPreferences.lunaDictationReviewKey)
        AppPreferences.applyProofreadingDefaults(in: defaults)
        XCTAssertTrue(AppPreferences.proofreadingEnabled(in: defaults))
        XCTAssertTrue(AppPreferences.mayReviewOwnDraft(in: defaults))
        XCTAssertTrue(AppPreferences.onboardingCompleted(in: defaults))
        XCTAssertFalse(AppPreferences.mayReviewWithLuna(in: defaults))

        defaults.set(false, forKey: AppPreferences.reviewOwnDraftKey)
        AppPreferences.setProofreading(false, in: defaults)
        let next = try XCTUnwrap(UserDefaults(suiteName: name))
        AppPreferences.applyProofreadingDefaults(in: next)
        XCTAssertFalse(AppPreferences.proofreadingEnabled(in: next))
        AppPreferences.setProofreading(true, in: next)
        XCTAssertFalse(AppPreferences.mayReviewOwnDraft(in: next))
        XCTAssertFalse(AppPreferences.mayReviewWithLuna(in: next))
    }

    func testSwitchRemainsVisibleAndEditableWhileDisconnected() async throws {
        var enabled = true
        let view = ProofreadingSetting(
            enabled: Binding(get: { enabled }, set: { enabled = $0 }), ownDraft: .constant(true),
            connected: false, supported: false, captureBusy: false)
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
        let value: Any? = toggle.accessibilityValue?()
        XCTAssertEqual((value as? NSNumber)?.boolValue, true)
        try renderPreview("proofreading-disconnected", in: host)
        XCTAssertEqual(toggle.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { !enabled }
        let off = try XCTUnwrap(accessibilityNode(id, in: host))
        XCTAssertEqual(off.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { enabled }
    }

    func testSingleProofreadingSwitch() async throws {
        let previous = UserDefaults.standard.string(forKey: AppPreferences.languageKey)
        defer { UserDefaults.standard.set(previous, forKey: AppPreferences.languageKey) }
        for language in [AppLanguage.chinese, .english] {
            UserDefaults.standard.set(language.rawValue, forKey: AppPreferences.languageKey)
            var enabled = true
            let view = ProofreadingSetting(
                enabled: Binding(get: { enabled }, set: { enabled = $0 }), ownDraft: .constant(true),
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
