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
        AppPreferences.setProofreading(false, in: defaults)
        model.setConnected(true)
        XCTAssertFalse(model.codexConnected)
        update(.unchecked, verified: 123)
        XCTAssertTrue(model.codexConnected)
        XCTAssertFalse(canReview())
        update(.ready)
        XCTAssertFalse(canReview())
        XCTAssertFalse(AppPreferences.mayReviewWithLuna(in: defaults))
        XCTAssertFalse(AppPreferences.autoReplaceAstra(in: defaults))
    }

    func testLegacyReadbackRestrictionDoesNotDisableProofreading() throws {
        let name = "OpenHoot.ProofreadingSettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        AppPreferences.completeOnboarding(in: defaults)
        defaults.set(true, forKey: AppPreferences.astraDictationReviewKey)
        defaults.set(false, forKey: AppPreferences.autoReplaceAstraKey)
        defaults.set(false, forKey: "openhoot.reviewOwnDraft")
        AppPreferences.applyProofreadingDefaults(in: defaults)
        func canReview() -> Bool {
            AppPreferences.mayReviewWithAstra(
                sensitive: false, systemAudio: false, supported: true, defaults: defaults)
        }
        XCTAssertTrue(canReview())
        XCTAssertFalse(AppPreferences.autoReplaceAstra(in: defaults))
        // Even a stale preference left after migration cannot override the single switch.
        defaults.set(false, forKey: "openhoot.reviewOwnDraft")
        AppPreferences.setProofreading(false, in: defaults)
        XCTAssertFalse(canReview())
        AppPreferences.setProofreading(true, in: defaults)
        XCTAssertTrue(canReview())
        XCTAssertFalse(AppPreferences.autoReplaceAstra(in: defaults))
    }

    func testUpgradeEnablesProofreadingOnceAndKeepsSubsequentChoices() throws {
        let name = "OpenHoot.ProofreadingSettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        AppPreferences.completeOnboarding(in: defaults)
        defaults.set(false, forKey: AppPreferences.astraDictationReviewKey)
        defaults.set(false, forKey: AppPreferences.lunaDictationReviewKey)
        AppPreferences.applyProofreadingDefaults(in: defaults)
        XCTAssertTrue(AppPreferences.proofreadingEnabled(in: defaults))
        XCTAssertTrue(AppPreferences.onboardingCompleted(in: defaults))
        XCTAssertFalse(AppPreferences.mayReviewWithLuna(in: defaults))

        AppPreferences.setProofreading(false, in: defaults)
        let next = try XCTUnwrap(UserDefaults(suiteName: name))
        AppPreferences.applyProofreadingDefaults(in: next)
        XCTAssertFalse(AppPreferences.proofreadingEnabled(in: next))
        AppPreferences.setProofreading(true, in: next)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: name))
        AppPreferences.applyProofreadingDefaults(in: reopened)
        XCTAssertTrue(AppPreferences.proofreadingEnabled(in: reopened))
        XCTAssertFalse(AppPreferences.mayReviewWithLuna(in: reopened))
    }

    func testSwitchRemainsVisibleAndEditableWhileDisconnected() async throws {
        try await checkSwitch(connected: false, preview: "proofreading-disconnected")
    }

    func testSingleProofreadingSwitch() async throws {
        let previous = UserDefaults.standard.string(forKey: AppPreferences.languageKey)
        defer { UserDefaults.standard.set(previous, forKey: AppPreferences.languageKey) }
        for language in [AppLanguage.chinese, .english] {
            UserDefaults.standard.set(language.rawValue, forKey: AppPreferences.languageKey)
            try await checkSwitch(connected: true, preview: "proofreading-\(language.rawValue)")
        }
    }

    private func checkSwitch(connected: Bool, preview: String) async throws {
        var enabled = true
        let view = ProofreadingSetting(
            enabled: Binding(get: { enabled }, set: { enabled = $0 }),
            connected: connected, supported: connected, captureBusy: false)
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
        XCTAssertEqual(toggle.accessibilityRole?(), .checkBox)
        let value: Any? = toggle.accessibilityValue?()
        XCTAssertEqual((value as? NSNumber)?.boolValue, true)
        XCTAssertNil(accessibilityNode("dictation.proofreading.scope", in: host))
        // Native menu cells can omit a SwiftUI identifier. Check the rendered controls too.
        func controls(in node: AnyObject) -> [NSAccessibility.Role] {
            let role: NSAccessibility.Role? = node.accessibilityRole?()
            if let role, [.checkBox, .button, .menuButton, .popUpButton].contains(role) { return [role] }
            return (node.accessibilityChildren?() ?? []).flatMap { controls(in: $0 as AnyObject) }
        }
        XCTAssertEqual(controls(in: host), [.checkBox])
        func visibleLabels(_ node: AnyObject) -> [String] {
            if node.accessibilityRole?() == .staticText, let value: String = node.accessibilityValue?() {
                return [value]
            }
            return (node.accessibilityChildren?() ?? []).flatMap { visibleLabels($0 as AnyObject) }
        }
        XCTAssertEqual(
            visibleLabels(host),
            [
                L10n.text("开启校对", "Enable proofreading"),
                L10n.text(
                    "帮你纠正人名、产品名等专有名词，可能消耗 AI 订阅额度。",
                    "Corrects names of people, products and other proper nouns. May use your AI subscription quota."),
            ])
        try renderPreview(preview, in: host)
        XCTAssertEqual(toggle.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { !enabled }
        let off = try XCTUnwrap(accessibilityNode(id, in: host))
        XCTAssertEqual(off.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { enabled }
    }
}
