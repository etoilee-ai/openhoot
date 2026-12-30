import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import SwiftUI
import Synchronization
import XCTest

@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
final class IntentModelSettingsTests: XCTestCase {
    func testInitializedCatalogIsUsableWhileSettingsArePendingAndAfterFailure() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let models = IntentModels(home: home)
        models.select(.claude)
        let saved = models.options
        let initial = [IntentModelOption(id: "sonnet", name: "Sonnet")]
        let enriched = [IntentModelOption(id: "default", name: "Default", resolvedModel: "sonnet")] + initial
        var saves = 0
        models.onChange = { saves += 1 }
        models.fetchCatalog = { _, initialized in
            initialized(initial)
            await Task.yield()
            XCTAssertEqual(models.catalog, .ready(initial), "Choices must be usable before settings return")
            return enriched
        }
        await models.loadCatalog()
        XCTAssertEqual(models.catalog, .ready(enriched))
        XCTAssertEqual(models.options, saved)
        XCTAssertEqual(saves, 0)

        models.fetchCatalog = { _, initialized in
            initialized(initial)
            throw URLError(.timedOut)
        }
        await models.loadCatalog()
        XCTAssertEqual(models.catalog, .ready(initial), "Optional metadata failure must preserve choices")
        XCTAssertEqual(models.options, saved)
        XCTAssertEqual(saves, 0)
    }

    func testSourceMenuAndIndependentPreferencesSurviveReopening() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let models = IntentModels(home: home)
        models.fetchCatalog = { agent, _ in
            switch agent {
            case .codex: [.init(id: "gpt-6-luna", name: "Luna"), .init(id: "catalog-codex", name: "Account model")]
            case .claude:
                [
                    .init(
                        id: "sonnet[1m]", name: "Sonnet (1M context)", efforts: ["low", "high"], supportsFast: false),
                    .init(id: "default", name: "Default"),
                ]
            }
        }
        func modelMenu() throws -> NSMenu {
            let picker = try XCTUnwrap(AgentModelControls(models: models).rows).modelPicker
            let menu = NSHostingMenu(rootView: picker.modelChoices)
            menu.update()
            return menu
        }
        var saves = 0
        models.onChange = { saves += 1 }
        _ = NSApplication.shared
        let menu = NSHostingMenu(rootView: IntentModelSettingsView(models: models).card.sourceChoices)
        menu.update()
        XCTAssertEqual(menu.items.map(\.title), ["Codex", "Claude Code"])
        XCTAssertEqual(models.source, .codex)
        XCTAssertEqual(menu.item(withTitle: models.sourceName)?.state, .on)
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == "Codex" }))
        XCTAssertEqual(models.source, .codex)
        XCTAssertEqual(models.options?.model, "default")
        XCTAssertEqual(models.options?.effort, "low")
        XCTAssertEqual(models.options?.fast, true)
        await models.loadCatalog()
        let codex = try modelMenu()
        let codexDefault = L10n.text("Codex 默认", "Codex default")
        XCTAssertEqual(models.summary, codexDefault)
        XCTAssertEqual(codex.items.map(\.title), [codexDefault, "Luna", "Account model"])
        XCTAssertEqual(codex.items[0].state, .on)
        codex.performActionForItem(at: 2)
        XCTAssertEqual(models.options?.model, "catalog-codex")
        models.setFast(false)
        models.setEffort("high")
        models.select(.claude)
        XCTAssertEqual(models.options?.model, "default")
        XCTAssertEqual(models.options?.effort, "low")
        XCTAssertEqual(models.options?.fast, true)
        await models.loadCatalog()
        let claude = try modelMenu()
        let claudeDefault = L10n.text("Claude Code 默认", "Claude Code default")
        XCTAssertEqual(models.summary, claudeDefault)
        XCTAssertEqual(claude.items.map(\.title), [claudeDefault, "Sonnet (1M context)"])
        XCTAssertEqual(claude.items[0].state, .on)
        claude.performActionForItem(at: 1)
        models.setEffort("max")
        models.setFast(true)
        XCTAssertEqual(models.options?.effort, "low")
        XCTAssertEqual(models.options?.fast, false)
        models.setEffort("high")
        XCTAssertFalse(models.setModel("unlisted-model"))
        XCTAssertNotNil(models.error)
        // Codex was already the default, so choosing it saved nothing.
        XCTAssertEqual(saves, 6)
        let reopened = IntentModels(home: home)
        XCTAssertEqual(reopened.source, .claude)
        XCTAssertEqual(reopened.options?.model, "sonnet[1m]")
        XCTAssertEqual(reopened.options?.effort, "high")
        reopened.select(.codex)
        XCTAssertEqual(reopened.options?.model, "catalog-codex")
        XCTAssertEqual(reopened.options?.fast, false)
        XCTAssertEqual(reopened.options?.effort, "high")
    }

    func testChoosingTheResolvedDefaultKeepsFollowingWhenItChanges() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let models = IntentModels(home: home)
        let resolved = Mutex("first-model")
        models.fetchCatalog = { _, _ in
            [
                .init(id: "default", name: "Default", resolvedModel: resolved.withLock { $0 }),
                .init(id: "first-model", name: "First model"),
            ]
        }
        func menu() throws -> NSMenu {
            let picker = try XCTUnwrap(AgentModelControls(models: models).rows).modelPicker
            let menu = NSHostingMenu(rootView: picker.modelChoices)
            menu.update()
            return menu
        }
        _ = NSApplication.shared
        await models.loadCatalog()
        let first = try menu()
        XCTAssertEqual(first.items[0].title, L10n.text("First model（跟随默认）", "First model (follow default)"))
        XCTAssertEqual(first.items.map(\.state), [.on, .off])
        first.performActionForItem(at: 1)
        XCTAssertEqual(models.options?.model, "first-model")
        let pinned = try menu()
        XCTAssertEqual(pinned.items.map(\.state), [.off, .on])
        pinned.performActionForItem(at: 0)
        resolved.withLock { $0 = "new-model" }
        await models.loadCatalog()
        XCTAssertEqual(models.options?.model, "default")
        let refreshed = try menu()
        XCTAssertEqual(refreshed.items[0].title, L10n.text("new-model（跟随默认）", "new-model (follow default)"))
        XCTAssertEqual(refreshed.items.map(\.state), [.on, .off])
    }

    func testLoadingCatalogPreservesIndependentTuningAcrossDefaultChanges() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let models = IntentModels(home: home)
        models.select(.claude)
        let preset = try XCTUnwrap(models.options)
        XCTAssertTrue(preset.fast)
        XCTAssertEqual(preset.effort, "low")
        var changes = 0
        models.onChange = { changes += 1 }
        models.fetchCatalog = { _, _ in [.init(id: preset.model, name: "Opus")] }
        await models.loadCatalog()
        XCTAssertEqual(models.options, preset)
        XCTAssertEqual(changes, 0)

        models.fetchCatalog = { _, _ in [.init(id: preset.model, name: "Opus", efforts: [], supportsFast: false)] }
        await models.loadCatalog()
        let saved = try XCTUnwrap(IntentModels(home: home).options)
        XCTAssertEqual(saved.model, preset.model)
        XCTAssertTrue(saved.fast)
        XCTAssertEqual(saved.effort, "low")
        XCTAssertEqual(models.options, saved)
        await models.loadCatalog()
        XCTAssertEqual(changes, 0)
        XCTAssertTrue(models.setModel("default"))
        XCTAssertEqual(IntentModels(home: home).options, preset)
        models.fetchCatalog = { _, _ in
            [.init(id: "default", name: "New default", efforts: ["low"], supportsFast: true)]
        }
        await models.loadCatalog()
        XCTAssertEqual(models.options, preset)
        XCTAssertEqual(changes, 0)

        models.select(.codex)
        models.fetchCatalog = { _, _ in
            [.init(id: "gpt-6-luna", name: "Luna", efforts: ["medium"], defaultEffort: "medium", supportsFast: true)]
        }
        await models.loadCatalog()
        XCTAssertTrue(models.setModel("gpt-6-luna"))
        XCTAssertEqual(models.options?.effort, "medium")
        XCTAssertEqual(models.options?.fast, true)
    }

    func testRefreshRejectsStaleCatalogsAndPreservesSavedModelsOnFailureOrEmptyList() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let models = IntentModels(home: home)
        var old: CheckedContinuation<[IntentModelOption], Never>?
        var oldInitialized: (@MainActor ([IntentModelOption]) -> Void)?
        let started = expectation(description: "Codex catalog request")
        models.fetchCatalog = { agent, initialized in
            if agent == .codex {
                oldInitialized = initialized
                return await withCheckedContinuation {
                    old = $0
                    started.fulfill()
                }
            }
            return [.init(id: "account-model", name: "Account model", efforts: [], supportsFast: false)]
        }
        models.select(.codex)
        let pending = Task { await models.loadCatalog() }
        await fulfillment(of: [started], timeout: 1)
        models.select(.claude)
        await models.loadCatalog()
        oldInitialized?([.init(id: "stale-initial", name: "Stale initial")])
        XCTAssertEqual(models.choices.map(\.id), ["account-model"])
        old?.resume(returning: [.init(id: "late", name: "Late")])
        await pending.value
        XCTAssertEqual(models.choices.map(\.id), ["account-model"])
        XCTAssertTrue(models.setModel("account-model"))
        XCTAssertEqual(models.options?.effort, "default")
        XCTAssertFalse(models.options?.fast ?? true)
        let saved = try XCTUnwrap(models.options)
        models.fetchCatalog = { _, _ in throw URLError(.cannotConnectToHost) }
        await models.loadCatalog()
        guard case .failed = models.catalog else { return XCTFail("The error must be visible.") }
        XCTAssertTrue(models.choices.isEmpty)
        models.fetchCatalog = { _, _ in [] }
        await models.loadCatalog()
        XCTAssertEqual(models.catalog, .ready([]))
        XCTAssertEqual(IntentModels(home: home).options, saved)
        models.fetchCatalog = { _, _ in [.init(id: "new-login", name: "New login")] }
        await models.loadCatalog()
        XCTAssertEqual(models.choices.map(\.id), ["new-login"])
        XCTAssertNil(models.selectedChoice)
        XCTAssertEqual(IntentModels(home: home).options, saved)

        models.fetchCatalog = { _, _ in throw URLError(.cannotConnectToHost) }
        await models.loadCatalog()
        XCTAssertEqual(models.catalog.selectableModels.map(\.id), ["default"])
        XCTAssertTrue(models.setModel("default"))
        models.setEffort("low")
        XCTAssertEqual(IntentModels(home: home).options?.model, "default")
        XCTAssertEqual(IntentModels(home: home).options?.effort, "low")
        models.setEffort("default")
        XCTAssertEqual(IntentModels(home: home).options?.effort, "default")
    }

    func testAnEarlierOpenHootCloudChoiceReadsAsCodexWithTheSavedPreferences() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appending(path: "models/intent/selection.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(
            #"{"source":"cloud","codex":{"model":"saved-codex","effort":"high","fast":false},"claude":{"model":"opus","effort":"low","fast":true}}"#
                .utf8
        ).write(to: file)
        let models = IntentModels(home: home)
        XCTAssertNil(models.error)
        XCTAssertEqual(models.source, .codex)
        XCTAssertEqual(models.options?.model, "saved-codex")
        XCTAssertEqual(models.options?.effort, "high")
        try Data(
            #"{"source":"gemini","codex":{"model":"m","effort":"low","fast":true},"claude":{"model":"opus","effort":"low","fast":true}}"#
                .utf8
        )
        .write(to: file)
        models.refresh()
        XCTAssertNil(models.source)
        XCTAssertNotNil(models.error)
    }

    func testUnreadableSelectionIsVisibleAndCanBeReplacedExplicitly() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let models = IntentModels(home: home)
        models.select(.claude)
        try Data("invalid".utf8).write(to: home.appending(path: "models/intent/selection.json"))
        models.refresh()
        XCTAssertNil(models.source)
        XCTAssertNotNil(models.error)
        models.select(.codex)
        XCTAssertNil(models.error)
        XCTAssertEqual(IntentModels(home: home).source, .codex)
    }

    private func connectedOverlay(_ snapshot: ExecutorsSnapshot) -> ActivityOverlayModel {
        let overlay = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        overlay.setConnected(true)
        overlay.apply(.executors(snapshot))
        return overlay
    }

    func testDeferredTaskAgentCanExplicitlySelectCodex() throws {
        _ = NSApplication.shared
        var choices: [ExecutorsSnapshot.ID] = []
        func select(_ id: ExecutorsSnapshot.ID) { choices.append(id) }
        let card = AgentModelSettingsCard(
            agent: .codex, hasExplicitPreference: false, description: "", select: select
        ) { EmptyView() }
        let menu = NSHostingMenu(rootView: card.sourceChoices)
        menu.update()
        XCTAssertTrue(choices.isEmpty)
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == "Codex" }))
        XCTAssertEqual(choices, [.codex])
    }

    func testTaskSettingsShowTheExecutingAgentsModelAndCanRestoreItsDefault() async throws {
        var snapshot = ExecutorsSnapshot(
            preferred: .codex,
            executors: [
                .init(id: .codex, state: .ready, taskModel: .init(defaultModel: "default")),
                .init(
                    id: .claude, state: .ready,
                    taskModel: .init(
                        defaultModel: "sonnet", selected: "opus",
                        defaultEffort: "default", tuning: .init(effort: "high"))),
            ])
        XCTAssertEqual(TaskModelSettingsView.summary(snapshot), ExecutorsSnapshot.ID.codex.defaultModelTitle)
        snapshot.preferred = .claude
        XCTAssertEqual(TaskModelSettingsView.summary(snapshot), "Claude Code · opus")
        var commands: [AppMessage] = []
        let overlay = connectedOverlay(snapshot)
        let page = TaskModelSettingsView(
            overlay: overlay,
            fetchCatalog: { agent, _ in
                if agent == .codex { return [.init(id: "default", name: "Default")] }
                XCTAssertEqual(agent, .claude)
                return [.init(id: "opus", name: "Opus")]
            }, send: { commands.append($0) })
        let host = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 12) {
                page
            }.padding(12).frame(width: 534).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(MainTheme.text).background(MainTheme.side)
                .environment(\.colorScheme, .light).environment(\.accessibilityEnabled, true))
        host.appearance = NSAppearance(named: .aqua)
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        try await waitForLayout(in: host) {
            let value: String? = accessibilityNode("agentModel.model", in: host)?.accessibilityValue?()
            return value == "Opus"
        }
        let source: String? = accessibilityNode("agentModel.source", in: host)?.accessibilityValue?()
        XCTAssertEqual(source, "Claude Code")
        let effort: String? = accessibilityNode("agentModel.effort", in: host)?.accessibilityValue?()
        XCTAssertEqual(effort, "high")
        XCTAssertLessThanOrEqual(host.fittingSize.width, 536)
        try renderPreview("task-model-options", in: host)
        let fast = try XCTUnwrap(accessibilityNode("agentModel.fast", in: host))
        XCTAssertEqual(fast.accessibilityPerformPress?(), true)
        guard case .executorSetModel(.claude, nil, .some(.init(fast: true)))? = commands.last else {
            return XCTFail("Fast should change only the Claude task setting.")
        }
        let reset = try XCTUnwrap(accessibilityNode("taskModel.restore", in: host))
        XCTAssertEqual(reset.accessibilityPerformPress?(), true)
        guard case .executorSetModel(.claude, nil, nil)? = commands.last else {
            return XCTFail("Restoring defaults should clear Claude's task options.")
        }

        // The old agent must not remain editable between reconnect and the first fresh snapshot.
        let commandCount = commands.count
        overlay.setConnected(false)
        overlay.setConnected(true)
        try await waitForLayout(in: host) { accessibilityNode("agentModel.source", in: host) == nil }
        XCTAssertNil(overlay.currentExecutors)
        XCTAssertEqual(TaskModelSettingsView.summary(overlay.currentExecutors), TaskModelSettingsView.summary(nil))
        snapshot.preferred = .codex
        overlay.apply(.executors(snapshot))
        try await waitForLayout(in: host) {
            let source: String? = accessibilityNode("agentModel.source", in: host)?.accessibilityValue?()
            return source == AgentSetup.name(.codex)
        }
        XCTAssertEqual(commands.count, commandCount)
    }

    func testFollowingTaskDefaultShowsRequestedTuningAndAllowsTurningFastOff() async throws {
        func texts(_ node: AnyObject) -> [String] {
            let label: String? = node.accessibilityLabel?()
            let role: NSAccessibility.Role? = node.accessibilityRole?()
            let value: String? = role == .staticText ? node.accessibilityValue?() : nil
            return [label, value].compactMap { $0 }
                + (node.accessibilityChildren?() ?? []).flatMap { texts($0 as AnyObject) }
        }
        let model = ExecutorTaskModel(
            defaultModel: "default", defaultEffort: "low", defaultServiceTier: "fast",
            tuning: .init(effort: "low", fast: true))
        let snapshot = ExecutorsSnapshot(
            preferred: .codex, executors: [.init(id: .codex, state: .ready, taskModel: model)])
        var commands: [AppMessage] = []
        let page = TaskModelSettingsView(
            overlay: connectedOverlay(snapshot),
            fetchCatalog: { _, _ in
                [
                    .init(
                        id: "default", name: "Default", efforts: ["medium"], defaultEffort: "medium",
                        supportsFast: false)
                ]
            }, send: { commands.append($0) })
        let host = NSHostingView(rootView: page.frame(width: 534).environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        try await waitForLayout(in: host) {
            let effort: String? = accessibilityNode("agentModel.effort", in: host)?.accessibilityValue?()
            return effort == "low"
                && texts(host).contains(
                    L10n.text(
                        "当前模型不支持所选强度", "The current model does not support the selected effort"))
        }
        XCTAssertTrue(
            texts(host).contains(
                L10n.text(
                    "当前模型不支持 Fast，可在此关闭", "The current model does not support Fast. You can turn it off here.")))
        XCTAssertTrue(commands.isEmpty, "Refreshing the CLI default must not overwrite saved tuning")
        let fast = try XCTUnwrap(accessibilityNode("agentModel.fast", in: host))
        let fastValue: NSNumber? = fast.accessibilityValue?()
        XCTAssertEqual(fastValue, NSNumber(value: 1))
        XCTAssertEqual(fast.accessibilityPerformPress?(), true)
        guard case .executorSetModel(.codex, nil, .some(.init(fast: false)))? = commands.last else {
            return XCTFail("Unsupported Fast must remain visible and switchable off.")
        }
    }

    func testFollowingIntentDefaultKeepsPreferencesAndOffersSupportedEffort() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let models = IntentModels(home: home)
        var saves = 0
        models.onChange = { saves += 1 }
        models.fetchCatalog = { _, _ in
            [.init(id: "default", name: "Default", efforts: ["medium"], defaultEffort: "medium", supportsFast: false)]
        }
        await models.loadCatalog()
        await models.loadCatalog()
        XCTAssertEqual(saves, 0)
        XCTAssertEqual(models.options?.effort, "low")
        XCTAssertEqual(models.options?.fast, true)
        let rows = try XCTUnwrap(AgentModelControls(models: models).rows)
        let picker = rows.effortPicker("low")
        XCTAssertEqual(picker.selection, "low")
        XCTAssertEqual(picker.options.first { $0.value == "low" }?.enabled, false)
        XCTAssertEqual(picker.options.first { $0.value == "medium" }?.enabled, true)
        picker.selection = "medium"
        XCTAssertEqual(models.options?.effort, "medium")
        models.setFast(false)
        XCTAssertEqual(models.options?.fast, false)
        let supported = try XCTUnwrap(AgentModelControls(models: models).rows).effortPicker("medium")
        XCTAssertEqual(supported.options.first { $0.value == "medium" }?.title, "medium")
    }

    func testTaskCatalogAdjustsUnsupportedSavedOptionsWithoutChangingTheModel() async throws {
        let model = ExecutorTaskModel(
            defaultModel: "terra", defaultEffort: "low", defaultServiceTier: "fast",
            tuning: .init(effort: "max", fast: true))
        let snapshot = ExecutorsSnapshot(
            preferred: .codex, executors: [.init(id: .codex, state: .ready, taskModel: model)])
        var commands: [AppMessage] = []
        let page = TaskModelSettingsView(
            overlay: connectedOverlay(snapshot),
            fetchCatalog: { _, _ in
                [.init(id: "terra", name: "Terra", efforts: ["medium"], defaultEffort: "medium", supportsFast: false)]
            }, send: { commands.append($0) })
        let host = NSHostingView(rootView: page.frame(width: 534).environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        try await waitForLayout(in: host) { !commands.isEmpty }
        guard case .executorSetModel(.codex, nil, let tuning)? = commands.last else {
            return XCTFail("A catalog change must adjust only this executor's options.")
        }
        XCTAssertEqual(tuning, .init(effort: "medium", fast: false))
        XCTAssertNotNil(accessibilityNode("taskModel.restore", in: host))
    }

    func testModelControlsFitAtMinimumWidthInBothLanguages() {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let previous = UserDefaults.standard.string(forKey: AppPreferences.languageKey)
        defer { UserDefaults.standard.set(previous, forKey: AppPreferences.languageKey) }
        let models = IntentModels(home: home)
        for language in AppLanguage.allCases {
            UserDefaults.standard.set(language.rawValue, forKey: AppPreferences.languageKey)
            for source in IntentModels.Source.allCases {
                models.select(source)
                let page = VStack(alignment: .leading, spacing: 12) {
                    IntentModelSettingsView(models: models)
                }.padding(12).frame(width: 534).fixedSize(horizontal: false, vertical: true)
                let host = NSHostingView(rootView: page)
                XCTAssertLessThanOrEqual(host.fittingSize.width, 536)
                XCTAssertGreaterThan(host.fittingSize.height, 300)
            }
        }
    }
}
