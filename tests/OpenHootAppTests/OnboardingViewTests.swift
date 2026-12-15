import AppKit
import SwiftUI
import XCTest

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootModelLibrary
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
final class OnboardingViewTests: XCTestCase {
    private static let wide = CGSize(width: 1080, height: 740)

    func testWideStepsAndDeferredSetup() async throws {
        try await visitSteps(size: Self.wide)
    }

    func testStackedStepsAndDeferredSetup() async throws {
        try await visitSteps(size: CGSize(width: 800, height: 560))
    }

    func testReadySubscriptionCanFinishWithEveryPermissionSkipped() throws {
        let suite = "openhoot.setup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let flow = OnboardingFlow()
        flow.resume(at: 3)
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        model.setConnected(true)
        model.apply(.executors(.init(preferred: .codex, executors: [.init(id: .codex, state: .ready)])))
        let permissions = SystemPermissions(screenRecordingInNewLaunch: { nil })
        var selected: [ExecutorsSnapshot.ID] = []
        var completed = 0
        let view = OnboardingView(
            flow: flow, model: model, hotkey: HotkeyMonitor(defaults: defaults), meter: LevelMeter(),
            permissions: permissions,
            speechModels: TranscriptionModels(
                library: SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"))),
            agents: InstalledAgents(home: home, application: { _ in nil }),
            send: { _ in XCTFail("The selected agent is already signed in") },
            choose: { selected.append($0) }, finish: { completed += 1 }
        )
        .environment(\.forceReduceMotion, true).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.wide), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        // Stay on the main actor until the button is pressed, before macOS supplies any grants.
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(permissions.statuses.values.allSatisfy { $0 == .notAsked })
        XCTAssertTrue(flow.permissionRows.isEmpty)
        func assertNoPermissionLabels(in node: AnyObject) {
            let label: String? = node.accessibilityLabel?()
            let value: Any? = node.accessibilityValue?()
            for text in [label, value as? String].compactMap({ $0 }) {
                XCTAssertNotEqual(text, L10n.text("权限", "Permissions"))
                XCTAssertFalse(text.contains(L10n.text("还差：", "Still needed: ")))
                XCTAssertFalse(PermissionKind.allCases.contains { $0.title == text })
            }
            for child in node.accessibilityChildren?() ?? [] { assertNoPermissionLabels(in: child as AnyObject) }
        }
        assertNoPermissionLabels(in: host)
        let action = try XCTUnwrap(accessibilityNode("onboarding.next", in: host))
        XCTAssertEqual(action.accessibilityPerformPress?(), true)
        XCTAssertEqual(selected, [.codex])
        XCTAssertEqual(completed, 1)
    }

    private func visitSteps(size: CGSize) async throws {
        let suite = "openhoot.setup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: home) }
        let models = TranscriptionModels(
            library: SpeechModelLibrary(home: home, hubCache: home.appending(path: "cache")))
        let permissions = SystemPermissions(screenRecordingInNewLaunch: { nil })
        await permissions.refresh(checkForReopen: false).value
        let flow = OnboardingFlow()
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        let sharing = try UsageSharingTests.previewSharing(defaults: defaults)
        var checks = 0
        let unchecked = ExecutorsSnapshot(preferred: .codex, executors: [.init(id: .codex, state: .unchecked)])
        if size == Self.wide {
            model.setConnected(true)
            model.apply(.executors(unchecked))
        }
        var completed = 0
        let view = OnboardingView(
            flow: flow, model: model, hotkey: HotkeyMonitor(defaults: defaults), meter: LevelMeter(),
            permissions: permissions, speechModels: models,
            agents: InstalledAgents(home: home, application: { _ in nil }),
            send: { message in
                guard case .executorsCheck(nil) = message, flow.isLastStep else {
                    return XCTFail("Only the final step can check for installed agents")
                }
                checks += 1
            },
            choose: { _ in XCTFail("Deferring setup must keep the current agent") }, finish: { completed += 1 }
        )
        .font(.system(size: 14)).foregroundStyle(MainTheme.text).background(MainTheme.side)
        .environment(sharing)
        .environment(\.colorScheme, .dark).environment(\.forceReduceMotion, true).environment(
            \.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        for step in 1...3 {
            try await waitForLayout(in: host) {
                flow.step == step && accessibilityNode("onboarding.models", in: host) != nil
                    && (accessibilityNode("onboarding.later", in: host) != nil) == (step == 3)
            }
            XCTAssertEqual(accessibilityNode("onboarding.back", in: host) != nil, step > 1)
            // AppKit omits the contents of an offscreen scroll view from the accessibility tree.
            // Check the shared subscription text in the wide layout, where it sits outside the scroll view.
            if step == 3, size == Self.wide {
                let note = try XCTUnwrap(accessibilityNode("onboarding.subscriptionNote", in: host))
                let value: Any? = note.accessibilityValue?()
                let text: String? = value as? String ?? note.accessibilityLabel?()
                XCTAssertTrue(text?.contains(OnboardingText.subscriptionNote) == true)
            }
            XCTAssertNil(models.busyID)
            XCTAssertEqual(models.setupStatus, .missing)
            XCTAssertEqual(completed, 0)
            if ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil {
                try renderPreview("setup-\(Int(size.width))-\(step)", in: host)
            }
            if step == 3 {
                XCTAssertFalse(sharing.enabled)
                if size != Self.wide {
                    // A helper snapshot can arrive after setup is already on the final step.
                    XCTAssertEqual(checks, 0)
                    model.setConnected(true)
                    model.apply(.executors(unchecked))
                }
                try await waitForLayout(in: host) { checks == 1 }
                if size == Self.wide {
                    let toggle = try XCTUnwrap(accessibilityNode("usage.sharing", in: host))
                    XCTAssertEqual(toggle.accessibilityPerformPress?(), true)
                    try await waitForLayout(in: host) { flow.sharingChoice == true }
                    let back = try XCTUnwrap(accessibilityNode("onboarding.back", in: host))
                    XCTAssertEqual(back.accessibilityPerformPress?(), true)
                    try await waitForLayout(in: host) { accessibilityNode("usage.sharing", in: host) == nil }
                    XCTAssertFalse(sharing.enabled)
                    let next = try XCTUnwrap(accessibilityNode("onboarding.next", in: host))
                    XCTAssertEqual(next.accessibilityPerformPress?(), true)
                    try await waitForLayout(in: host) { accessibilityNode("usage.sharing", in: host) != nil }
                    XCTAssertEqual(flow.sharingChoice, true)
                } else {
                    // Don't check the previous snapshot or interrupt a sign-in on reconnect.
                    flow.picked = .claude
                    model.setConnected(false)
                    model.setConnected(true)
                    host.layoutSubtreeIfNeeded()
                    model.apply(.executors(.init(preferred: .codex, executors: [.init(id: .codex, state: .signingIn)])))
                    host.layoutSubtreeIfNeeded()
                    XCTAssertEqual(checks, 1)
                    // A restarted helper needs one fresh check, even if SwiftUI missed the disconnect.
                    model.setConnected(false)
                    model.setConnected(true)
                    model.apply(.executors(unchecked))
                    try await waitForLayout(in: host) { checks == 2 }
                    model.apply(.executors(unchecked))
                    host.layoutSubtreeIfNeeded()
                    XCTAssertEqual(flow.picked, .claude)
                }
            }
            let action = try XCTUnwrap(accessibilityNode(step == 3 ? "onboarding.later" : "onboarding.next", in: host))
            XCTAssertEqual(action.accessibilityPerformPress?(), true)
        }
        try await waitForLayout(in: host) { completed == 1 }
        XCTAssertEqual(checks, size == Self.wide ? 1 : 2)
        XCTAssertEqual(sharing.enabled, size == Self.wide)
    }

    func testHomeActionsAndDismissal() async throws {
        let suite = "openhoot.setup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = MainWindowState()
        let hotkey = HotkeyMonitor(defaults: defaults)
        let tally = OpenHootInputTally(defaults: defaults)
        var requests: [HomeSetup.Action] = []
        func home(ready: Bool) -> some View {
            let setup = HomeSetup(
                model: ready ? .ready : .missing, taskModelReady: ready,
                missing: ready ? [] : [PermissionKind.microphone.title], screenRecordingMissing: !ready,
                snapshot: .init(preferred: .codex, executors: [.init(id: .codex, state: ready ? .ready : .missing)]),
                intent: .codex)
            return HomeOverview(
                hotkey: hotkey, tally: tally, openHootTasks: 0, setup: setup, state: state,
                act: { requests.append($0) }
            )
            .padding(24).frame(width: 730, height: 600, alignment: .top)
            .background(MainTheme.panel).environment(\.colorScheme, .dark)
            .environment(\.accessibilityEnabled, true)
        }
        let host = NSHostingView(rootView: home(ready: false))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await waitForLayout(in: host) { state.setupCardOpen }
        XCTAssertNil(accessibilityNode("home.setup.dismiss", in: host))
        try renderPreview("setup-home", in: host)
        for id in ["models", "chooseModel", "permissions", "subscription"] {
            let action = try XCTUnwrap(accessibilityNode("home.setup.\(id)", in: host))
            XCTAssertEqual(action.accessibilityPerformPress?(), true)
        }
        XCTAssertEqual(requests, [.startModel, .chooseModel, .allowPermissions, .connect])
        host.rootView = home(ready: true)
        try await waitForLayout(in: host) { accessibilityNode("home.setup.dismiss", in: host) != nil }
        let dismiss = try XCTUnwrap(accessibilityNode("home.setup.dismiss", in: host))
        XCTAssertEqual(dismiss.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { !state.setupCardOpen }
        host.rootView = home(ready: false)
        try await waitForLayout(in: host) { state.setupCardOpen }
    }

    func testEachScriptedDemoFitsTheAvailableHeight() throws {
        let size = CGSize(width: 440, height: 418)
        for (index, segment) in ([nil] + OnboardingDemo.Segment.allCases.map(Optional.some)).enumerated() {
            let kind: OnboardingDemo.Kind = segment == nil ? .openHootInput : .openHootTask
            XCTAssertLessThanOrEqual(OnboardingDemo.height(kind, in: size), size.height + 0.01)
            let demo = OnboardingDemo(kind: kind, key: "⌥", time: segment == .sheet ? 12.5 : 5.45, segment: segment)
            let host = NSHostingView(rootView: demo.frame(width: size.width, height: size.height))
            host.frame.size = size
            host.layoutSubtreeIfNeeded()
            try renderPreview("setup-demo-\(index)", in: host)
        }
    }
}
