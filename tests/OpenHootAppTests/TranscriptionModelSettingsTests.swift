import AppKit
import CryptoKit
import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI
import Synchronization
import XCTest

@testable import OpenHootDesktop
@testable import OpenHootModelLibrary
@testable import OpenHootViews

@MainActor
final class TranscriptionModelSettingsTests: ModelSettingsTestCase {
    private func withPolishLibrary(
        _ check: @MainActor (SpeechModelLibrary, @MainActor () -> TranscriptionModels) async throws -> Void
    ) async throws {
        let name = "openhoot.polish.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let home = FileManager.default.temporaryDirectory.appending(path: name)
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let session = ModelDownloadFixture.session([.init("", status: 503)])
        defer {
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: home)
        }
        try await check(library) {
            let models = TranscriptionModels(library: library, session: session)
            models.prepareForLaunch(onboarding: false, defaults: defaults)
            return models
        }
    }

    func testPolishAutomaticallyPrefersConnectedModelsAndRemembersExplicitProvider() async throws {
        _ = NSApplication.shared
        try await withPolishLibrary { library, launch in
            let models = launch()
            XCTAssertEqual(models.polishMode, .recommended)
            XCTAssertNil(models.polishProvider)
            let polish = try XCTUnwrap(models.polishPickerModel)
            let speech = try XCTUnwrap(models.speechPickerModel)
            var changes = 0
            models.onPolishChange = { changes += 1 }
            let providers: [PolishProvider: String] = [.codex: "Luna", .claude: "Haiku"]
            models.setPolishProviders(providers, preferred: .claude)
            XCTAssertEqual(models.polishProvider, .claude)
            XCTAssertTrue(models.polishName.contains("Haiku"))
            XCTAssertNil(models.polishPickerModel)
            XCTAssertFalse(models.hasLocalPolishFallback)
            XCTAssertEqual(models.setupDownloadBytes, speech.bytes + polish.bytes)
            let menu = NSHostingMenu(rootView: DictationModelMenu(models: models, kind: .polish))
            menu.update()
            let label = "Luna · \(PolishProvider.codex.title)"
            menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == label }))
            XCTAssertEqual(models.polishMode, .codex)
            XCTAssertEqual(models.polishProvider, .codex)
            XCTAssertEqual(changes, 2)
            XCTAssertEqual(try library.dictationSettings().polish, .recommended)

            let reopened = launch()
            reopened.setPolishProviders([.claude: "Haiku"], preferred: .claude)
            XCTAssertNil(reopened.polishProvider)
            XCTAssertNotNil(reopened.polishPickerModel)
            reopened.setPolishProviders([.codex: "Luna 2", .claude: "Haiku"], preferred: .claude)
            XCTAssertEqual(reopened.polishName, "Luna 2")
            reopened.setPolishMode(.recommended)
            XCTAssertEqual(reopened.polishProvider, .claude)
            reopened.setPolishMode(.off)
            let disabled = launch()
            disabled.setPolishProviders(providers, preferred: nil)
            XCTAssertEqual(disabled.polishMode, .off)
            XCTAssertNil(disabled.polishProvider)
            XCTAssertNil(disabled.polishPickerModel)
            XCTAssertEqual(disabled.setupDownloadBytes, speech.bytes)
            XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
        }
    }

    func testPolishPriorityPreservesFallbackAndProviderAcrossRelaunch() async throws {
        try await withPolishLibrary { library, launch in
            let providers: [PolishProvider: String] = [.codex: "Luna", .claude: "Haiku"]
            let model = try XCTUnwrap(DictationSettings.rankedPolish(for: "en").first)
            try makeInventory(model, in: library.directory(for: model))
            let models = launch()
            XCTAssertEqual(models.polishPriority, .speed)
            XCTAssertFalse(models.canChooseQuality)
            XCTAssertTrue(models.canChooseSpeed)
            models.setPolishProviders(providers, preferred: .claude)
            XCTAssertEqual(models.polishPriority, .quality)
            models.setPolishMode(.codex)
            models.choosePolishPriority(.speed)
            XCTAssertEqual(models.polishMode, .local(model.id))
            XCTAssertNil(models.polishProvider)
            let reopened = launch()
            reopened.setPolishProviders(providers, preferred: .claude)
            XCTAssertEqual(reopened.polishPriority, .speed)
            reopened.choosePolishPriority(.quality)
            XCTAssertEqual(reopened.polishProvider, .codex)
            XCTAssertEqual(try library.dictationSettings().polish, .local(model.id))
            reopened.setPolishProviders([:], preferred: nil)
            XCTAssertEqual(reopened.polishPriority, .speed)
            reopened.setPolishProviders(providers, preferred: .claude)
            XCTAssertEqual(reopened.polishPriority, .quality)
            reopened.setPolishMode(.recommended)
            reopened.setPolishProviders([:], preferred: nil)
            reopened.choosePolishPriority(.speed)
            reopened.setPolishProviders(providers, preferred: .claude)
            XCTAssertEqual(reopened.polishPriority, .speed)
            reopened.choosePolishPriority(.quality)
            XCTAssertEqual(reopened.polishMode, .recommended)
            XCTAssertEqual(reopened.polishProvider, .claude)
            reopened.setPolishMode(.off)
            XCTAssertNil(reopened.polishPriority)
            reopened.choosePolishPriority(.speed)
            XCTAssertEqual(reopened.polishPriority, .speed)
            XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
        }
    }

    func testPriorityCannotStartDownloadsOrSelectUnavailableQuality() async throws {
        try await withPolishLibrary { _, launch in
            let models = launch()
            XCTAssertFalse(models.canChooseSpeed)
            models.setPolishProviders([.codex: "Luna"], preferred: nil)
            models.choosePolishPriority(.speed)
            XCTAssertEqual(models.polishPriority, .quality)
            models.setPolishMode(.off)
            models.setPolishProviders([:], preferred: nil)
            models.choosePolishPriority(.quality)
            XCTAssertNil(models.polishPriority)
            XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
        }
    }

    func testPreviousLocalPinIsFallbackUntilReselected() async throws {
        try await withPolishLibrary { library, launch in
            let model = try XCTUnwrap(DictationSettings.rankedPolish(for: "en").first)
            try makeInventory(model, in: library.directory(for: model))
            var settings = try library.dictationSettings()
            settings.polish = .local(model.id)
            try library.saveDictation(settings)
            let models = launch()
            models.setPolishProviders([.codex: "Luna"], preferred: nil)
            XCTAssertEqual(models.polishMode, .recommended)
            XCTAssertEqual(models.polishProvider, .codex)
            XCTAssertTrue(models.hasLocalPolishFallback)
            XCTAssertEqual(
                models.subscriptionPolishDescription,
                L10n.text(
                    "优先使用 AI 订阅润色，超时保留原文。",
                    "Polish with your AI subscription when available. Keep the original text on timeout."))
            XCTAssertEqual(try library.dictationSettings().polish, .local(model.id))
            models.setPolishProviders([:], preferred: nil)
            XCTAssertEqual(models.polishPickerModel?.id, model.id)
            models.setPolishMode(.local(model.id))
            let reopened = launch()
            reopened.setPolishProviders([.codex: "Luna"], preferred: .codex)
            XCTAssertNil(reopened.polishProvider)
            XCTAssertEqual(reopened.polishMode, .local(model.id))
            reopened.setPolishMode(.off)
            XCTAssertFalse(reopened.hasLocalPolishFallback)
            XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
        }
    }

    func testLegacyProviderChoicesBecomeAutomaticButExplicitOffStaysOff() async throws {
        try await withPolishLibrary { library, launch in
            for previous in [PolishChoice.off, .codex, .claude] {
                var settings = try library.dictationSettings()
                settings.polish = previous
                try library.saveDictation(settings)
                let models = launch()
                models.setPolishProviders([.codex: "Luna"], preferred: nil)
                XCTAssertEqual(models.polishProvider, previous == .off ? nil : .codex)
                XCTAssertEqual(try library.dictationSettings().polish, previous == .off ? .off : .recommended)
            }
        }
    }

    func testConnectedPolishStillPreparesALocalModelAndRespectsCancellation() async throws {
        try await withPolishLibrary { library, launch in
            let speech = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
            try makeInventory(speech, in: library.directory(for: speech))
            try library.save(.init(model: speech))
            let models = launch()
            let polish = try XCTUnwrap(models.setupModel)
            XCTAssertNotNil(polish.polish)
            models.setPolishProviders([.codex: "Luna"], preferred: .codex)
            XCTAssertEqual(models.setupModel?.id, polish.id)
            XCTAssertEqual(models.setupDownloadBytes, polish.bytes)
            models.startSetup()
            XCTAssertEqual(models.busyID, polish.id)
            XCTAssertEqual(models.polishProvider, .codex)
            models.cancel()
            try await waitForIdle(models)
            XCTAssertNil(library.resumingDownload())
            let reopened = launch()
            reopened.setPolishProviders([.codex: "Luna"], preferred: .codex)
            reopened.setPolishProviders([:], preferred: nil)
            XCTAssertNil(reopened.busyID)
            reopened.setPolishMode(.off)
            reopened.setPolishProviders([.codex: "Luna"], preferred: .codex)
            XCTAssertNil(reopened.setupModel)
            XCTAssertNil(reopened.setupDownloadBytes)
        }
    }

    func testSwitchingSubscriptionsDoesNotRedownloadInstalledFallback() async throws {
        try await withPolishLibrary { library, launch in
            let speech = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
            try makeInventory(speech, in: library.directory(for: speech))
            try library.save(.init(model: speech))
            let polish = try XCTUnwrap(launch().setupModel)
            XCTAssertNotNil(polish.polish)
            try makeInventory(polish, in: library.directory(for: polish))
            let models = launch()
            for provider in PolishProvider.allCases {
                models.setPolishProviders([provider: "Fast"], preferred: provider)
                XCTAssertTrue(models.hasLocalPolishFallback)
                XCTAssertNil(models.setupDownloadBytes)
                XCTAssertNil(models.setupModel)
                XCTAssertEqual(models.selectionCheckID.polish, polish.id)
                XCTAssertNil(models.busyID)
            }
            XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
        }
    }

    private func modelMenu(_ models: TranscriptionModels) -> NSMenu {
        let menu = NSHostingMenu(rootView: TranscriptionModelSettings(models: models).modelChoices)
        menu.update()
        return menu
    }

    private func more(_ menu: NSMenu) throws -> NSMenu {
        let submenu = try XCTUnwrap(menu.item(withTitle: L10n.text("显示更多", "Show more"))?.submenu)
        submenu.update()
        return submenu
    }

    private func assertMenuFamilies(
        _ items: [NSMenuItem], including localModels: [LocalSpeechModel] = [],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        var familyByTitle: [String: String] = [:]
        for model in LocalSpeechModel.catalog {
            familyByTitle[model.name] = model.familyID
            familyByTitle[model.variantName] = model.familyID
        }
        // Single variants include the action and size after the variant name.
        let displayed = items.compactMap { familyByTitle[$0.title.components(separatedBy: " · ")[0]] }
        let expected = Set(LocalSpeechModel.catalog.filter(\.isDownloadable).map(\.familyID))
            .union(localModels.map(\.familyID))
        XCTAssertEqual(displayed.sorted(), expected.sorted(), file: file, line: line)
    }

    // Keep the catalog path and size so refresh discovers the installation. Only the
    // checksum changes, allowing a sparse, zero-filled file to stand in for valid weights.
    private func makeCorruptInstallation(
        in library: SpeechModelLibrary, family: String, snapshot: URL? = nil
    ) throws -> LocalSpeechModel {
        let source = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == family })
        let file = try XCTUnwrap(source.files.first)
        let digest = SHA256.hash(data: Data(count: Int(file.bytes))).map { String(format: "%02x", $0) }.joined()
        let model = LocalSpeechModel(
            id: source.id, familyID: source.familyID, name: source.name, quantization: source.quantization,
            languages: source.languages, repository: source.repository, isDownloadable: source.isDownloadable,
            revision: source.revision, engine: source.engine, language: source.language, itn: source.itn,
            files: [.init(role: file.role, name: file.name, bytes: file.bytes, sha256: digest)], benchmark: nil)
        let directory = snapshot ?? library.directory(for: model)
        try makeInventory(model, in: directory, managed: snapshot == nil)
        let writer = try FileHandle(forWritingTo: directory.appending(path: file.name))
        try writer.write(contentsOf: Data("bad".utf8))
        try writer.close()
        try library.save(.init(model: model))
        return model
    }

    func testChineseModelPickerDoesNotStartADownloadOnRender() async throws {
        try await checkSetupDownloads(in: .chinese)
    }

    func testEnglishModelPickerDoesNotStartADownloadOnRender() async throws {
        try await checkSetupDownloads(in: .english)
    }

    private func checkSetupDownloads(in language: AppLanguage) async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"),
            systemLanguages: ["zh-Hans"])
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        let previous = UserDefaults.standard.string(forKey: AppPreferences.languageKey)
        defer { UserDefaults.standard.set(previous, forKey: AppPreferences.languageKey) }
        UserDefaults.standard.set(language.rawValue, forKey: AppPreferences.languageKey)
        let host = NSHostingView(
            rootView: TranscriptionModelSettings(models: models, onboarding: true).font(.system(size: 14))
                .foregroundStyle(MainTheme.text).padding(20).frame(width: 640, height: 500, alignment: .top)
                .background(MainTheme.side)
                .environment(\.colorScheme, .light).environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.contentView = host
        try await waitForLayout(in: host) { accessibilityNode("onboarding.downloadModels", in: host) != nil }
        try renderPreview("model-setup-\(language.rawValue)", in: host)
        try await expandModelControls(in: host)
        try renderPreview("model-advanced-\(language.rawValue)", in: host)
        try checkModelMenus(models)

        let menu = NSHostingMenu(rootView: DictationModelMenu(models: models, kind: .polish))
        menu.update()
        let off = L10n.text("关闭润色", "Turn off polish")
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == off }))
        try await waitForLayout(in: host) {
            accessibilityNode("dictation.restore", in: host)?.isAccessibilityEnabled?() == true
        }
        XCTAssertEqual(models.dictation.polish, .off)
        XCTAssertTrue(models.isCustomSelection)
        let restore = try XCTUnwrap(accessibilityNode("dictation.restore", in: host))
        XCTAssertEqual(restore.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { !models.isCustomSelection }
        XCTAssertEqual(try library.dictationSettings().polish, .recommended)
        let collapse = try XCTUnwrap(accessibilityNode("dictation.advanced", in: host))
        XCTAssertEqual(collapse.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { accessibilityNode("dictation.speechModel", in: host) == nil }
        XCTAssertNil(accessibilityNode("dictation.polishModel", in: host))
        XCTAssertNil(models.busyID)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    private func expandModelControls(in host: NSView) async throws {
        try await waitForLayout(in: host) { accessibilityNode("dictation.language", in: host) != nil }
        let picker = try XCTUnwrap(accessibilityNode("dictation.language", in: host))
        XCTAssertEqual(picker.accessibilityLabel?(), L10n.text("语音输入语言", "Dictation language"))
        XCTAssertNil(accessibilityNode("dictation.speechModel", in: host))
        XCTAssertNil(accessibilityNode("dictation.polishModel", in: host))
        XCTAssertNil(accessibilityNode("dictation.restore", in: host))
        let button = try XCTUnwrap(accessibilityNode("dictation.advanced", in: host))
        XCTAssertEqual(button.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host) { accessibilityNode("dictation.speechModel", in: host) != nil }
        XCTAssertNotNil(accessibilityNode("dictation.polishModel", in: host))
        XCTAssertNotNil(accessibilityNode("dictation.restore", in: host))
    }

    func testDictationLanguageMenuAppliesBothChoicesWithoutDownloads() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        _ = NSApplication.shared
        func menu(advanced: Bool) -> NSMenu {
            let menu = NSHostingMenu(rootView: DictationLanguageRow(models: models, advanced: advanced).choices)
            menu.update()
            return menu
        }
        let english = L10n.text("英文", "English")
        let chinese = L10n.text("中文", "Chinese")
        let choices = menu(advanced: false)
        XCTAssertEqual(choices.items.map(\.title), [chinese, english])
        XCTAssertEqual(choices.item(withTitle: english)?.state, .on)
        choices.performActionForItem(at: 1)
        // Choosing the current system default must still save a preference.
        let reopened = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["zh"])
        XCTAssertEqual(try reopened.dictationSettings().language, .english)
        XCTAssertEqual(models.speechPickerModel?.id, DictationLanguage.recommendedASR(for: "en"))
        XCTAssertEqual(models.polishPickerModel?.id, "s1-mini-q4_k_m")
        choices.performActionForItem(at: 0)
        XCTAssertEqual(try library.dictationSettings().language, .chinese)
        XCTAssertEqual(models.speechPickerModel?.id, DictationLanguage.recommendedASR(for: "zh"))
        XCTAssertEqual(models.polishPickerModel?.id, "utter-polish-0.6b-q8_0")
        XCTAssertEqual(
            menu(advanced: true).items.map(\.title), [chinese, english, L10n.text("跟随语音输入模型", "Model default")])
        XCTAssertNil(models.busyID)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    private func checkModelMenus(_ models: TranscriptionModels) throws {
        let download = L10n.text("下载并使用", "Download & use")
        for kind in [DictationModelMenu.Kind.transcription, .polish] {
            let menu = NSHostingMenu(rootView: DictationModelMenu(models: models, kind: kind))
            menu.update()
            if kind == .polish {
                let auto = L10n.text("自动 · 优先使用 AI 订阅", "Automatic · Prefer AI subscription")
                XCTAssertEqual(menu.item(withTitle: auto)?.state, .on)
            }
            XCTAssertTrue(
                menu.items.contains { item in
                    if item.title == L10n.text("显示更多", "Show more") { return false }
                    item.submenu?.update()
                    return item.title.contains(download)
                        || item.submenu?.items.contains { $0.title.contains(download) } == true
                })
            XCTAssertNil(menu.item(withTitle: L10n.text("从本机导入并使用…", "Import & use…")))
            let extra = try more(menu)
            XCTAssertTrue(
                extra.items.contains { item in
                    item.submenu?.update()
                    return item.title.contains(download)
                        || item.submenu?.items.contains { $0.title.contains(download) } == true
                })
        }
    }

    func testLaunchOverrideKeepsManualDownloadsOutOfSharedPreferences() async throws {
        let name = "openhoot.download.\(UUID().uuidString)"
        let home = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let session = ModelDownloadFixture.session([.init("", status: 503), .init("abc")])
        defer {
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: home)
        }
        let key = "openhoot.onboardingDownload"
        let shared = ["id": "other-speech", "action": "choose", "replacement": "other-choice"]
        defaults.set(shared, forKey: key)
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let models = TranscriptionModels(library: library, session: session)
        let speech = try XCTUnwrap(models.setupModel)
        do {
            // All suites share launch arguments. Restore them before yielding the main actor.
            let domain = UserDefaults.argumentDomain
            let original = defaults.volatileDomain(forName: domain)
            defer { defaults.setVolatileDomain(original, forName: domain) }
            var launch = original
            launch["openhoot.onboardingModelsRequested"] = true
            launch[key] = [String: String]()
            defaults.setVolatileDomain(launch, forName: domain)
            models.prepareForLaunch(onboarding: true, defaults: defaults)
            XCTAssertNil(models.busyID)
            XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
            models.startSetup()
        }
        XCTAssertEqual(library.resumingDownload(), speech.id)
        XCTAssertEqual(defaults.persistentDomain(forName: name)?[key] as? [String: String], shared)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, speech.id)

        // Finish the interrupted transfer with a small, verifiable model of the same ID.
        models.install(fixture(for: speech), use: true)
        try await finish(models)
        XCTAssertEqual(models.selectionID, speech.id)
        XCTAssertNil(library.resumingDownload())
        XCTAssertEqual(defaults.persistentDomain(forName: name)?[key] as? [String: String], shared)
    }

    func testDownloadsAndActivatesSpeechThenPolishOnlyAfterVerification() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"),
            systemLanguages: ["zh-Hans"])
        let session = ModelDownloadFixture.session([.init("abc"), .init("bad"), .init("abc")])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        let pair = try selectedPair(models)
        XCTAssertEqual(pair.speech.id, DictationLanguage.recommendedASR(for: "zh"))
        XCTAssertEqual(pair.polish.id, "utter-polish-0.6b-q8_0")
        let speech = fixture(for: pair.speech)
        let polish = fixture(for: pair.polish)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)

        models.install(speech, use: true) { models.choose(polish) }
        try await waitForIdle(models)
        XCTAssertEqual(models.selectionID, speech.id)
        XCTAssertEqual(library.location(for: speech)?.source, .openhoot)
        XCTAssertEqual(models.failedID, polish.id)
        XCTAssertNil(library.location(for: polish))
        XCTAssertFalse(models.partialDownloadIDs.contains(polish.id))
        XCTAssertEqual(models.dictation.polish, .recommended)
        models.choose(polish)
        try await finish(models)
        XCTAssertEqual(library.location(for: polish)?.source, .openhoot)
        XCTAssertEqual(try library.dictationSettings().polish, .local(polish.id))
        XCTAssertEqual(models.selectionID, speech.id)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 3)
        for (request, model) in zip(ModelDownloadFixture.requests, [speech, polish, polish]) {
            XCTAssertEqual(
                request.url?.absoluteString,
                "https://huggingface.co/buckets/OpenHoot/models/resolve/\(model.familyID)/test/fixture.weights")
            XCTAssertNil(request.value(forHTTPHeaderField: "Range"))
        }
    }

    func testRepairOfDictationFilesKeepsVoiceAssistantAndLanguageSelections() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let english = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        let chinese = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first)
        for model in [english, chinese] { try makeInventory(model, in: library.directory(for: model)) }
        var selection = SpeechModelLibrary.Selection(model: chinese, prefersGPUAcceleration: false)
        selection.dictationModels = ["en": english.id, "zh": chinese.id]
        try library.save(selection)
        let session = ModelDownloadFixture.session([.init("abc")])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.setDictation { $0.polish = .off }
        await models.checkSelection()
        let repair = try XCTUnwrap(models.setupModel)
        XCTAssertEqual(repair.id, english.id)
        XCTAssertEqual(models.failedID, english.id)
        models.installForSetup(fixture(for: repair))
        try await finish(models)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 1)
        XCTAssertEqual(try library.selection(), selection)
        XCTAssertEqual(try library.dictationSettings().language, .english)
        XCTAssertEqual(models.selectionID, chinese.id)
    }

    func testRetryWithAnInstalledFallbackPreservesAssistantUntilAnExplicitChoice() async throws {
        try await checkRetryWithFallback(.repair)
    }

    func testRetryActivatesAnExplicitPickerChoiceEvenWithAPendingRepair() async throws {
        try await checkRetryWithFallback(.choose)
    }

    func testRetryOfADownloadOnlyRequestDoesNotActivateTheModel() async throws {
        try await checkRetryWithFallback(.download)
    }

    func testRelaunchKeepsPickerActivationWhenItTakesOverARepair() async throws {
        try await checkRetryWithFallback(.choose, relaunch: true)
    }

    func testRelaunchKeepsDownloadOnlyWhenItTakesOverARepair() async throws {
        try await checkRetryWithFallback(.download, relaunch: true)
    }

    private enum PendingAction { case repair, choose, download }

    private func checkRetryWithFallback(_ action: PendingAction, relaunch: Bool = false) async throws {
        let name = "openhoot.retry.\(UUID().uuidString)"
        let home = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: home)
        }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let preferred = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        let assistant = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-zh-gguf" })
        let fallback = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        try makeInventory(assistant, in: library.directory(for: assistant))
        var saved = SpeechModelLibrary.Selection(model: assistant)
        saved.dictationModels = ["en": preferred.id, "zh": assistant.id]
        try library.save(saved)
        let failures = (action == .repair ? 2 : 3) + (relaunch ? 1 : 0)
        let session = ModelDownloadFixture.session(
            Array(repeating: .init("", status: 503), count: failures) + [.init("abc")])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.prepareForLaunch(onboarding: false, defaults: defaults)
        models.setDictation { $0.polish = .off }
        await models.checkSelection()
        models.startSetup()
        try await waitForIdle(models)
        XCTAssertEqual(library.resumingDownload(), preferred.id)

        try makeInventory(fallback, in: library.directory(for: fallback))
        let reopened = TranscriptionModels(library: library, session: session)
        reopened.prepareForLaunch(onboarding: true, defaults: defaults)
        try await waitForIdle(reopened)
        XCTAssertEqual(reopened.failedID, preferred.id)
        XCTAssertEqual(reopened.dictationRecognizer?.id, fallback.id)
        XCTAssertNil(reopened.setupModel)
        let repair = fixture(for: preferred)
        switch action {
        case .repair: break
        case .choose: reopened.choose(repair)
        case .download: reopened.install(repair)
        }
        try await waitForIdle(reopened)
        XCTAssertEqual(reopened.failedID, preferred.id)
        reopened.setPolishMode(.off)
        reopened.setPolishMode(.recommended)
        reopened.setPolishMode(.off)
        XCTAssertNotNil(reopened.error)
        XCTAssertEqual(reopened.failedID, preferred.id)
        XCTAssertEqual(library.resumingDownload(), preferred.id)
        let retrying = relaunch ? TranscriptionModels(library: library, session: session) : reopened
        if relaunch {
            retrying.prepareForLaunch(onboarding: false, defaults: defaults)
            XCTAssertEqual(retrying.busyID, preferred.id)
            try await waitForIdle(retrying)
            XCTAssertEqual(retrying.failedID, preferred.id)
        }
        retrying.retry(repair)
        try await finish(retrying)
        XCTAssertEqual(ModelDownloadFixture.requests.count, failures + 1)
        XCTAssertNil(library.resumingDownload())
        XCTAssertNil(defaults.object(forKey: "openhoot.onboardingDownload"))
        if action == .choose {
            XCTAssertEqual(try library.selection().model?.id, preferred.id)
            return
        }
        XCTAssertEqual(try library.selection(), saved)

        retrying.choose(repair)
        try await finish(retrying)
        XCTAssertEqual(try library.selection().model?.id, preferred.id)
    }

    func testRelaunchFinishesAnExplicitPolishChoiceEvenAfterPublication() async throws {
        try await checkPublishedPolish(reselectAuto: false)
    }

    func testReselectingAutoWithdrawsPendingPolishActivation() async throws {
        try await checkPublishedPolish(reselectAuto: true)
    }

    func testSpeechRepairKeepsQueuedPolishActivationThroughAnotherRelaunch() async throws {
        try await checkPublishedPolish(reselectAuto: false, repairSpeech: true)
    }

    func testReselectingAutoDuringSpeechRepairWithdrawsOnlyTheQueuedActivation() async throws {
        try await checkPublishedPolish(reselectAuto: true, repairSpeech: true)
    }

    func testCompatibleSpeechReplacementResumesTheQueuedPolishChoice() async throws {
        try await checkPublishedPolish(reselectAuto: false, repairSpeech: true, recovery: .replace)
    }

    func testRelaunchAfterPublishingTheQueuedMarkerBeforeUpdatingPreferences() async throws {
        try await checkPublishedPolish(reselectAuto: false, repairSpeech: true, recovery: .interrupted)
    }

    func testPolishHandoffFailureCanRetryWithoutRepeatingSpeechRepair() async throws {
        try await checkPublishedPolish(reselectAuto: false, repairSpeech: true, recovery: .retry)
    }

    func testRepairInSettingsResumesTheBlockedPolishChoiceImmediately() async throws {
        try await checkPublishedPolish(reselectAuto: false, recovery: .settings)
    }

    func testRepairInSettingsResumesMissingRecommendedPolishWithoutPinningIt() async throws {
        let name = "openhoot.recommended.\(UUID().uuidString)"
        let home = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: home)
        }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let speech = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        try makeInventory(speech, in: library.directory(for: speech))
        try library.save(.init(model: speech))
        let polish = try XCTUnwrap(DictationSettings.rankedPolish(for: "en").first)
        defaults.set(polish.id, forKey: "openhoot.onboardingDownload")
        try library.saveResumingDownload(polish.id)
        let session = ModelDownloadFixture.session([.init("abc"), .init("", status: 503), .init("abc")])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.prepareForLaunch(onboarding: false, defaults: defaults)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, speech.id)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
        models.install(fixture(for: speech))
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, polish.id)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 2)
        models.retry(fixture(for: polish))
        try await finish(models)
        XCTAssertEqual(models.dictation.polish, .recommended)
        XCTAssertNil(library.resumingDownload())
    }

    func testRepairInSettingsLeavesAnotherAppsPolishMarkerAlone() async throws {
        try await checkPublishedPolish(reselectAuto: false, recovery: .otherApp)
    }

    func testUnrelatedMarkerDoesNotResumeQueuedPolish() async throws {
        try await checkPublishedPolish(reselectAuto: false, repairSpeech: true, recovery: .unrelated)
    }

    func testSupersededPolishHandoffClearsRetryWithoutTouchingTheNewDownload() async throws {
        try await checkPublishedPolish(reselectAuto: false, repairSpeech: true, recovery: .superseded)
    }

    private enum Recovery { case normal, replace, interrupted, retry, unrelated, superseded, settings, otherApp }

    private func checkPublishedPolish(
        reselectAuto: Bool, repairSpeech: Bool = false, recovery: Recovery = .normal
    ) async throws {
        let name = "openhoot.retry.\(UUID().uuidString)"
        let home = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: home)
        }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let speech = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        try makeInventory(speech, in: library.directory(for: speech))
        try library.save(.init(model: speech))
        var replies = Array(repeating: ModelDownloadFixture.Reply("", status: 503), count: 2)
        if recovery == .settings || recovery == .otherApp { replies.append(.init("abc")) }
        if repairSpeech {
            replies.append(.init("", status: 503))
            if recovery != .interrupted { replies += [.init("", status: 503), .init("abc")] }
        }
        if recovery != .retry { replies.append(.init("", status: 503)) }
        replies.append(.init("abc"))
        let session = ModelDownloadFixture.session(replies)
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.prepareForLaunch(onboarding: false, defaults: defaults)
        let polish = try XCTUnwrap(models.setupModel)
        XCTAssertNotNil(polish.polish)
        models.startSetup()
        try await waitForIdle(models)
        models.choose(polish)
        try await waitForIdle(models)
        XCTAssertEqual(library.resumingDownload(), polish.id)

        // A publication is visible, but its checksum must still pass before pinning.
        try makeInventory(polish, in: library.directory(for: polish))
        if reselectAuto && !repairSpeech {
            XCTAssertEqual(models.dictation.polish, .recommended)
            models.setPolishMode(.recommended)
            XCTAssertNil(models.failedID)
            XCTAssertNil(models.error)
            XCTAssertNil(library.resumingDownload())
            XCTAssertNil(defaults.object(forKey: "openhoot.onboardingDownload"))
            let reopened = TranscriptionModels(library: library, session: session)
            reopened.prepareForLaunch(onboarding: false, defaults: defaults)
            XCTAssertNil(reopened.busyID)
            XCTAssertEqual(reopened.dictation.polish, .recommended)
            return
        }
        let checking = TranscriptionModels(library: library, session: session)
        checking.prepareForLaunch(onboarding: false, defaults: defaults)
        XCTAssertEqual(checking.busyID, speech.id)
        try await waitForIdle(checking)
        XCTAssertEqual(checking.failedID, speech.id)
        XCTAssertNotEqual(checking.setupStatus, .ready)
        XCTAssertEqual(library.resumingDownload(), polish.id)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 2)

        if recovery == .settings || recovery == .otherApp {
            checking.install(fixture(for: speech))
            if recovery == .otherApp {
                XCTAssertTrue(try library.saveResumingDownload("other", replacing: polish.id))
                try await finish(checking)
                XCTAssertEqual(library.resumingDownload(), "other")
                XCTAssertEqual(ModelDownloadFixture.requests.count, 3)
                return
            }
            try await waitForIdle(checking)
            XCTAssertEqual(checking.failedID, polish.id)
            XCTAssertEqual(library.resumingDownload(), polish.id)
            XCTAssertEqual(ModelDownloadFixture.requests.count, 4)
            checking.retry(fixture(for: polish))
            try await finish(checking)
            XCTAssertEqual(try library.dictationSettings().polish, .local(polish.id))
            XCTAssertNil(library.resumingDownload())
            return
        }

        if repairSpeech {
            checking.startSetup()
            try await waitForIdle(checking)
            XCTAssertEqual(checking.failedID, speech.id)
            XCTAssertEqual(library.resumingDownload(), speech.id)
            if reselectAuto { checking.setPolishMode(.recommended) }
            if recovery == .unrelated {
                XCTAssertTrue(try library.saveResumingDownload("other", replacing: speech.id))
                let unrelated = TranscriptionModels(library: library, session: session)
                unrelated.prepareForLaunch(onboarding: false, defaults: defaults)
                XCTAssertNil(unrelated.busyID)
                XCTAssertEqual(library.resumingDownload(), "other")
                return
            }
            if recovery == .interrupted {
                XCTAssertTrue(try library.saveResumingDownload(polish.id, replacing: speech.id))
            }
        }
        if !repairSpeech || recovery == .interrupted {
            // With the damaged copy disconnected, there is no installed speech to verify.
            try FileManager.default.moveItem(
                at: library.directory(for: speech), to: home.appending(path: "offline"))
        }
        let reopened = TranscriptionModels(library: library, session: session)
        XCTAssertNil(reopened.setupModel)
        reopened.prepareForLaunch(onboarding: false, defaults: defaults)
        let retrySpeech = repairSpeech && recovery != .interrupted
        XCTAssertEqual(reopened.busyID, retrySpeech ? speech.id : polish.id)
        try await waitForIdle(reopened)
        var expectedSelection = speech.id
        if retrySpeech {
            XCTAssertEqual(reopened.failedID, speech.id)
            let marker = library.root.appending(path: "resuming-download")
            if recovery == .replace {
                let replacement = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
                expectedSelection = replacement.id
                reopened.choose(fixture(for: replacement))
            } else {
                reopened.retry(fixture(for: speech))
            }
            let failedHandoff = recovery == .retry || recovery == .superseded
            if failedHandoff { try Data([0xff]).write(to: marker) }
            try await waitForIdle(reopened)
            if failedHandoff {
                XCTAssertEqual(reopened.failedID, polish.id)
                XCTAssertNotNil(reopened.error)
                XCTAssertNil(library.resumingDownload())
                if recovery == .superseded {
                    try Data("other".utf8).write(to: marker)
                    reopened.retry(fixture(for: polish))
                    XCTAssertNil(reopened.busyID)
                    XCTAssertNil(reopened.failedID)
                    XCTAssertNil(reopened.error)
                    XCTAssertNil(defaults.object(forKey: "openhoot.onboardingDownload"))
                    XCTAssertEqual(library.resumingDownload(), "other")
                    return
                }
                try Data(speech.id.utf8).write(to: marker)
            }
            if reselectAuto {
                XCTAssertNil(reopened.error)
                XCTAssertNil(library.resumingDownload())
                XCTAssertEqual(try library.dictationSettings().polish, .recommended)
                XCTAssertEqual(ModelDownloadFixture.requests.count, 5)
                return
            }
        }
        XCTAssertEqual(library.resumingDownload(), recovery == .retry ? speech.id : polish.id)
        XCTAssertEqual(reopened.failedID, polish.id)
        XCTAssertEqual(try library.dictationSettings().polish, .recommended)
        reopened.retry(fixture(for: polish))
        try await finish(reopened)
        XCTAssertEqual(try library.dictationSettings().polish, .local(polish.id))
        if !repairSpeech { XCTAssertNotEqual(reopened.setupStatus, .ready) }
        XCTAssertEqual(try library.selection().model?.id, expectedSelection)
        XCTAssertNil(library.resumingDownload())
        XCTAssertNil(defaults.object(forKey: "openhoot.onboardingDownload"))
    }

    func testCancelReplacementDoesNotResumePolishWithoutSpeech() async throws {
        try await checkReplacement(.cancel)
    }

    func testRelaunchRetriesTheReplacementBeforeQueuedPolish() async throws {
        try await checkReplacement(.resume)
    }

    func testRelaunchChecksALocalOnlyReplacementWithoutDownloadingIt() async throws {
        try await checkReplacement(.local)
    }

    func testSupersededLocalResumeCannotActivateButAnExplicitChoiceStillCan() async throws {
        let name = "openhoot.local.\(UUID().uuidString)"
        let home = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: home)
        }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let local = fixture(
            for: try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-zh-gguf" }))
        let directory = library.directory(for: local)
        try makeInventory(local, in: directory)
        try Data("abc".utf8).write(to: directory.appending(path: "fixture.weights"))
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.prepareForLaunch(onboarding: false, defaults: defaults)
        let key = "openhoot.onboardingDownload"
        let choice = ["id": local.id, "action": "choose"]
        defaults.set(choice, forKey: key)
        try library.saveResumingDownload("other")
        models.installForSetup(local, resuming: true)
        XCTAssertNil(models.busyID)
        XCTAssertNil(defaults.object(forKey: key))
        defaults.set(choice, forKey: key)
        XCTAssertTrue(try library.saveResumingDownload(local.id, replacing: "other"))
        models.installForSetup(local, resuming: true)
        XCTAssertEqual(models.busyID, local.id)
        XCTAssertTrue(try library.saveResumingDownload("other", replacing: local.id))
        try await finish(models)
        XCTAssertNil(models.selectionID)
        XCTAssertEqual(models.dictation.language, .english)
        XCTAssertNil(defaults.object(forKey: key))
        models.use(local)
        try await finish(models)
        XCTAssertEqual(models.selectionID, local.id)
        XCTAssertEqual(library.resumingDownload(), "other")
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testInterruptedReplacementMarkerResumesOnlyTheChosenSpeechModel() async throws {
        try await checkReplacement(.replacing)
    }

    func testSpeechActivationDropsIncompatibleQueuedPolish() async throws {
        try await checkReplacement(.activated)
    }

    func testInterruptedPolishHandoffPreservesTheNewDictationLanguage() async throws {
        try await checkReplacement(.promoting)
    }

    func testRecoveredPolishHandoffPreservesTheNewDictationLanguage() async throws {
        try await checkReplacement(.promoted)
    }

    func testDirectPolishChoiceCanStillChangeLanguagesAfterRelaunch() async throws {
        let name = "openhoot.direct.\(UUID().uuidString)"
        let home = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: home)
        }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let polish = try XCTUnwrap(DictationSettings.rankedPolish(for: "zh").first)
        let session = ModelDownloadFixture.session([.init("", status: 503), .init("abc")])
        defer { session.invalidateAndCancel() }
        defaults.set(["id": polish.id, "action": "choose"], forKey: "openhoot.onboardingDownload")
        try library.saveResumingDownload(polish.id)
        let models = TranscriptionModels(library: library, session: session)
        models.prepareForLaunch(onboarding: false, defaults: defaults)
        try await waitForIdle(models)
        XCTAssertEqual(models.dictation.language, .english)
        XCTAssertEqual(models.failedID, polish.id)
        models.retry(fixture(for: polish))
        try await finish(models)
        XCTAssertEqual(models.dictation.language, .chinese)
        XCTAssertEqual(models.dictation.polish, .local(polish.id))
    }

    private enum Replacement { case cancel, resume, local, replacing, activated, promoting, promoted }

    private func checkReplacement(_ stage: Replacement) async throws {
        let name = "openhoot.replace.\(UUID().uuidString)"
        let home = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: home)
        }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["zh"])
        let speech = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first { $0.isDownloadable })
        let polish = try XCTUnwrap(DictationSettings.rankedPolish(for: "zh").first)
        let family = stage == .local ? "moonshine-tiny-zh-gguf" : "moonshine-tiny-gguf"
        let replacement = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == family })
        try makeInventory(speech, in: library.directory(for: speech))
        try library.save(.init(model: speech))
        try FileManager.default.moveItem(at: library.directory(for: speech), to: home.appending(path: "offline"))
        let key = "openhoot.onboardingDownload"
        let request = ["id": speech.id, "action": "setup", "polish": polish.id, "polishAction": "choose"]
        defaults.set(request, forKey: key)
        try library.saveResumingDownload(speech.id)
        let failure = ModelDownloadFixture.Reply("", status: 503)
        let session = ModelDownloadFixture.session([failure, stage == .activated ? .init("abc") : failure, failure])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.prepareForLaunch(onboarding: false, defaults: defaults)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, speech.id)
        if stage == .local {
            try makeInventory(replacement, in: library.directory(for: replacement))
            models.refresh()
        }
        models.choose(stage == .local ? replacement : fixture(for: replacement))
        XCTAssertEqual(library.resumingDownload(), replacement.id)
        XCTAssertEqual(defaults.dictionary(forKey: key)?["polish"] as? String, polish.id)
        if stage == .cancel { models.cancel() }
        try await waitForIdle(models)
        switch stage {
        case .activated:
            XCTAssertNil(models.error)
            XCTAssertEqual(models.selectionID, replacement.id)
            XCTAssertEqual(models.dictation.language, .english)
        case .replacing:
            var staged = request
            staged["replacement"] = replacement.id
            defaults.set(staged, forKey: key)
        case .promoting, .promoted:
            var dictation = try library.dictationSettings()
            dictation.language = .english
            try library.saveDictation(dictation)
            XCTAssertTrue(try library.saveResumingDownload(polish.id, replacing: replacement.id))
            if stage == .promoted {
                defaults.set(["id": polish.id, "action": "choose", "followsSpeech": true], forKey: key)
            }
        case .cancel, .resume, .local: break
        }
        let before = ModelDownloadFixture.requests.count
        let reopened = TranscriptionModels(library: library, session: session)
        reopened.prepareForLaunch(onboarding: false, defaults: defaults)
        if stage == .resume || stage == .replacing || stage == .local {
            XCTAssertEqual(reopened.busyID, replacement.id)
            try await waitForIdle(reopened)
            XCTAssertEqual(reopened.failedID, replacement.id)
            XCTAssertEqual(library.resumingDownload(), replacement.id)
            if stage == .local { XCTAssertEqual(ModelDownloadFixture.requests.count, before) }
            XCTAssertEqual(defaults.dictionary(forKey: key)?["polish"] as? String, polish.id)
        } else {
            XCTAssertNil(reopened.busyID)
            XCTAssertNil(library.resumingDownload())
            XCTAssertNil(defaults.object(forKey: key))
            XCTAssertEqual(reopened.dictation.language, stage == .cancel ? .chinese : .english)
            XCTAssertEqual(ModelDownloadFixture.requests.count, before)
        }
    }

    func testInterruptedInstallationResumesAfterRelaunchEvenIfServerResendsTheWholeFile() async throws {
        let session = ModelDownloadFixture.session([
            .init("a"), .init("bc", status: 206, range: "bytes 1-2/3"), .init("x"), .init("abc"),
        ])
        defer { session.invalidateAndCancel() }
        for model in [fixture(for: LocalSpeechModel.catalog[0]), fixture(for: LocalSpeechModel.polishCatalog[0])] {
            let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: home) }
            let library = SpeechModelLibrary(
                home: home, hubCache: home.appending(path: "hub"))
            let models = TranscriptionModels(library: library, session: session)
            models.install(model, use: true) { XCTFail("A partial download must not advance setup") }
            try await waitForIdle(models)
            XCTAssertEqual(models.failedID, model.id)
            XCTAssertNil(library.location(for: model))
            let reopened = TranscriptionModels(library: library, session: session)
            XCTAssertNil(reopened.busyID)
            XCTAssertEqual(reopened.partialDownloadIDs, [model.id])
            reopened.install(model, use: true)
            try await finish(reopened)
            XCTAssertTrue(reopened.partialDownloadIDs.isEmpty)
            let file = library.directory(for: model).appending(path: model.files[0].name)
            XCTAssertEqual(try Data(contentsOf: file), Data("abc".utf8))
        }
        XCTAssertEqual(
            ModelDownloadFixture.requests.map { $0.value(forHTTPHeaderField: "Range") },
            [nil, "bytes=1-", nil, "bytes=1-"])
    }

    func testFailedOrCancelledSpeechDownloadNeverStartsPolishOrChangesPreferences() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"),
            systemLanguages: ["en"])
        let chunk = String(repeating: "a", count: 2 * 1_048_576)
        let session = ModelDownloadFixture.session([.init("", status: 503), .init(chunk, finish: false)])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        let pair = try selectedPair(models)
        XCTAssertEqual(pair.polish.id, "s1-mini-q4_k_m")
        models.startSetup()
        XCTAssertEqual(models.busyID, pair.speech.id)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, pair.speech.id)
        XCTAssertTrue(models.error?.contains("503") == true)
        XCTAssertTrue(models.partialDownloadIDs.isEmpty)
        let file = try XCTUnwrap(pair.speech.files.first)
        XCTAssertEqual(
            ModelDownloadFixture.requests.first?.url?.path,
            "/buckets/OpenHoot/models/resolve/\(pair.speech.familyID)/\(pair.speech.revision)/\(file.name)")
        models.startSetup()
        let stage = ModelStaging(for: library.directory(for: pair.speech)).partial
        let part = stage.appending(path: file.name).appendingPathExtension("part")
        let deadline = ContinuousClock.now + .seconds(2)
        while models.received == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertGreaterThan(models.received ?? 0, 0)
        models.cancel()
        try await finish(models)
        let prefix = try Data(contentsOf: part)
        XCTAssertFalse(prefix.isEmpty)
        XCTAssertTrue(Data(chunk.utf8).starts(with: prefix))
        XCTAssertEqual(models.partialDownloadIDs, [pair.speech.id])
        XCTAssertEqual(ModelDownloadFixture.requests.count, 2)
        XCTAssertNil(models.selectionID)
        XCTAssertEqual(models.dictation.polish, .recommended)
        models.setDictation { $0.polish = .off }
        XCTAssertEqual(models.setupDownloadBytes, pair.speech.bytes)
    }

    func testGPUAccelerationSwitchPersistsAcrossModelChangesAndRelaunch() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"))
        let choices = LocalSpeechModel.catalog.prefix(2).map { fixture(for: $0) }
        for model in choices {
            let directory = library.directory(for: model)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("abc".utf8).write(to: directory.appending(path: model.files[0].name))
            try ModelInstallation.record(model, in: directory)
            // The switch saves the catalog model in use, whose listed weights must also exist.
            let listed = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == model.id })
            try makeInventory(listed, in: library.directory(for: listed))
        }
        let models = TranscriptionModels(library: library)

        let host = NSHostingView(
            rootView: TranscriptionModelSettings(models: models)
                .frame(width: 660, height: 680).environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        let switchID = "transcription.gpuAcceleration"
        XCTAssertNil(accessibilityNode(switchID, in: host))
        try await expandModelControls(in: host)
        func gpuSwitch() throws -> AnyObject {
            host.layoutSubtreeIfNeeded()
            return try XCTUnwrap(accessibilityNode(switchID, in: host))
        }
        XCTAssertEqual(try gpuSwitch().accessibilityRole?(), .checkBox)
        #if arch(arm64)
            XCTAssertTrue(models.gpuAccelerationEnabled)
            for (preferred, model) in zip([false, true], choices) {
                let beforePress: Any? = try gpuSwitch().accessibilityValue?()
                XCTAssertEqual((beforePress as? NSNumber)?.boolValue, !preferred)
                XCTAssertEqual(try gpuSwitch().accessibilityPerformPress?(), true)
                XCTAssertNil(models.error)
                XCTAssertEqual(try library.selection().prefersGPUAcceleration, preferred)
                XCTAssertEqual(models.gpuAccelerationEnabled, preferred)

                models.use(model)
                try await finish(models)
                try await waitForLayout(in: host) {
                    let control = accessibilityNode(switchID, in: host)
                    let value: Any? = control?.accessibilityValue?()
                    return control?.isAccessibilityEnabled?() == true && (value as? NSNumber)?.boolValue == preferred
                }
                XCTAssertEqual(models.gpuAccelerationEnabled, preferred)
                XCTAssertEqual(TranscriptionModels(library: library).gpuAccelerationEnabled, preferred)
            }
        #else
            XCTAssertFalse(models.gpuAccelerationEnabled)
            XCTAssertEqual(try gpuSwitch().isAccessibilityEnabled?(), false)
        #endif
    }

    func testLanguageRanksPolishAndPersistsIndependentChoicesAndPrompts() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"))
        let models = TranscriptionModels(library: library)
        models.setDictation { $0.language = .chinese }
        XCTAssertEqual(
            LocalModelGroup.grouping(models.polishModels).map(\.preferred.id),
            ["utter-polish-0.6b-q8_0", "qwen3.5-4b-q4_k_m", "s1-mini-q4_k_m"])
        let utter = try XCTUnwrap(models.polishModels.first)
        let qwen = try XCTUnwrap(models.polishModels.first { $0.id == "qwen3.5-4b-q4_k_m" })
        let custom = PolishPrompt(system: "只补标点。", prefix: "")
        models.setDictation {
            $0.polish = .local(utter.id)
            $0.prompts[utter.id] = custom  // An older OpenHoot allowed overrides for this model.
            $0.prompts[qwen.id] = custom
            $0.liveTextSpeed = .double
        }
        models.setDictation { $0.language = .english }
        XCTAssertEqual(
            LocalModelGroup.grouping(models.polishModels).map(\.preferred.id),
            ["s1-mini-q4_k_m", "qwen3.5-4b-q4_k_m", "utter-polish-0.6b-q8_0"])
        XCTAssertEqual(models.dictation.polish, .recommended)
        models.setDictation { $0.polish = .claude }
        let reopened = TranscriptionModels(library: library)
        XCTAssertEqual(reopened.dictation.polish, .off)
        reopened.setDictation { $0.language = .chinese }
        XCTAssertEqual(reopened.dictation.polish, .local(utter.id))
        XCTAssertEqual(reopened.dictation.liveTextSpeed, .double)
        XCTAssertEqual(reopened.dictation.prompts[utter.id], custom)
        XCTAssertEqual(reopened.dictation.prompts[qwen.id], custom)
        reopened.setDictation {
            $0.prompts[qwen.id] = PolishPrompt(system: String(repeating: "中", count: 1400), prefix: "")
        }
        XCTAssertNotNil(reopened.error)
        XCTAssertEqual(try library.dictationSettings().prompts[qwen.id], custom)
        reopened.setDictation { $0.prompts[qwen.id] = nil }
        XCTAssertNil(try library.dictationSettings().prompts[qwen.id])
        XCTAssertEqual(try library.dictationSettings().prompts[utter.id], custom)
        XCTAssertNil(reopened.selectionID, "Setting a polish model cannot enable speech capture.")
    }

    func testLanguageSwitchResolvesBothInstalledModelsAndRestoresManualChoices() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["zh-Hans"])
        let qwen = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first)
        let parakeet = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        let other = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == "qwen3-asr-0.6b-gguf-q8_0" })
        for model in [qwen, parakeet, other] + LocalSpeechModel.polishCatalog.filter(\.isDefaultVariant) {
            try makeInventory(model, in: library.directory(for: model))
        }
        // Existing installations have a global selection and no language-specific override.
        try library.save(.init(model: other, prefersGPUAcceleration: true))
        let models = TranscriptionModels(library: library)
        var selections: [(speech: String?, polish: PolishChoice)] = []
        models.onSelectionChanged = { [unowned models] in
            selections.append((models.dictationRecognizer?.id, models.dictation.polish))
        }
        XCTAssertEqual(models.dictationRecognizer?.id, qwen.id)
        XCTAssertEqual(models.polishPickerModel?.id, "utter-polish-0.6b-q8_0")
        models.setDictation { $0.language = .english }
        XCTAssertEqual(selections.map(\.speech), [parakeet.id])
        models.refresh()
        XCTAssertEqual(selections.count, 1)
        XCTAssertEqual(models.dictationRecognizer?.id, parakeet.id)
        XCTAssertEqual(models.polishPickerModel?.id, "s1-mini-q4_k_m")
        #if arch(arm64)
            XCTAssertTrue(models.supportsAstraReview)
            models.setGPUAcceleration(false)
            XCTAssertFalse(models.supportsAstraReview)
            models.setGPUAcceleration(true)
            XCTAssertTrue(models.supportsAstraReview)
        #else
            XCTAssertFalse(models.supportsAstraReview)
        #endif
        let short = fixture(for: other)
        let directory = library.directory(for: short)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: directory.appending(path: short.files[0].name))
        try ModelInstallation.record(short, in: directory)
        models.use(short)
        try await finish(models)
        models.setDictation { $0.polish = .codex }
        XCTAssertEqual(selections.last?.speech, other.id)
        XCTAssertEqual(selections.last?.polish, .off)
        models.setDictation { $0.language = .chinese }
        XCTAssertEqual(selections.last?.speech, qwen.id)
        XCTAssertEqual(selections.last?.polish, .recommended)
        XCTAssertEqual(models.dictationRecognizer?.id, qwen.id)
        XCTAssertEqual(models.polishPickerModel?.id, "utter-polish-0.6b-q8_0")
        let reopened = TranscriptionModels(library: library)
        reopened.setDictation { $0.language = .english }
        XCTAssertEqual(reopened.dictationRecognizer?.id, other.id)
        XCTAssertEqual(reopened.dictationRecognizer?.language, "en")
        XCTAssertFalse(reopened.supportsAstraReview)
        XCTAssertEqual(reopened.dictation.polish, .off)
    }

    func testUpgradingKeepsAnEnglishOnlyModelAndAnExplicitMultilingualHint() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["zh-Hans"])
        let english = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        let multilingual = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first)
        let file = home.appending(path: "models/transcription/selection.json")
        let models = TranscriptionModels(library: library)
        XCTAssertEqual(models.dictation.language, .chinese)
        try makeInventory(english, in: library.directory(for: english))
        try JSONEncoder().encode(["model": english.id]).write(to: file)
        models.refresh()
        XCTAssertEqual(models.dictation.language, .model)
        XCTAssertEqual(models.dictationRecognizer?.id, english.id)
        XCTAssertEqual(models.recommendationLanguage, "en")
        var saved = try library.selection()
        saved.prefersGPUAcceleration = false
        try library.save(saved)
        XCTAssertEqual(try library.dictationSettings().language, .model)
        try makeInventory(multilingual, in: library.directory(for: multilingual))
        try JSONEncoder().encode(["model": multilingual.id, "language": "en"]).write(to: file)
        models.refresh()
        XCTAssertEqual(models.dictationRecognizer?.id, multilingual.id)
        XCTAssertEqual(models.dictationRecognizer?.language, "en")
        XCTAssertEqual(models.polishPickerModel?.id, "s1-mini-q4_k_m")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: home.appending(path: "models/dictation/settings.json").path))
        models.setDictation { $0.language = .chinese }
        XCTAssertEqual(models.dictationRecognizer?.language, "zh")
        XCTAssertEqual(try library.dictationSettings().language, .chinese)
    }

    func testRemovingAnInactiveModelForgetsItsLanguageChoiceOnlyAfterTheLastCopy() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"))
        let chinese = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first)
        let english = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        let s1 = try XCTUnwrap(DictationSettings.rankedPolish(for: "en").first)
        for model in [chinese, english, s1] { try makeInventory(model, in: library.directory(for: model)) }
        let repo = english.repository.replacingOccurrences(of: "/", with: "--")
        try makeInventory(
            english, in: home.appending(path: "hub/models--\(repo)/snapshots/\(english.revision)"), managed: false)
        var saved = SpeechModelLibrary.Selection(model: chinese)
        saved.dictationModels = ["zh": chinese.id, "en": english.id]
        try library.save(saved)
        var settings = DictationSettings()
        settings.language = .english
        settings.polish = .local(s1.id)
        settings.language = .chinese
        try library.saveDictation(settings)
        let models = TranscriptionModels(library: library)
        XCTAssertTrue(models.isPinned(chinese))
        XCTAssertFalse(models.isPinned(english))
        XCTAssertFalse(models.isPinned(s1))
        func remove(_ model: LocalSpeechModel) throws {
            try library.moveToTrash(model, at: XCTUnwrap(library.location(for: model))) { file in
                let moved = home.appending(path: UUID().uuidString)
                try FileManager.default.moveItem(at: file, to: moved)
                return moved
            }
        }
        XCTAssertThrowsError(try remove(chinese))
        try remove(english)
        XCTAssertEqual(try library.selection().dictationModels["en"], english.id)
        try remove(english)
        XCTAssertEqual(try library.selection().dictationModels, ["zh": chinese.id])
        try remove(s1)
        var reopened = try library.dictationSettings()
        reopened.language = .english
        XCTAssertEqual(reopened.polish, .recommended)
    }

    func testTableShowsRealtimeMultiplesDecimalFileSizesAndQuestionMarksForMissingData() {
        typealias Table = TranscriptionModelSettings
        XCTAssertEqual(Table.speedLabel(9.705), "9.7×")
        XCTAssertEqual(Table.speedLabel(nil), "?")
        XCTAssertEqual(Table.errorLabel(nil, supported: true), "?")
        XCTAssertEqual(Table.errorLabel(nil, supported: false), "—")
        XCTAssertEqual(Table.errorLabel(0, supported: true), "0.00%")
        XCTAssertEqual(Table.errorLabel(4.23, supported: true), "4.23%")
        XCTAssertEqual(Table.size(0), "0 KB")
        XCTAssertEqual(Table.size(52_000), "52 KB")
        XCTAssertEqual(Table.size(850_423_456), "850.4 MB")
        XCTAssertEqual(Table.size(2_185_030_624), "2.19 GB")
        XCTAssertEqual(Table.size(5_000_000_000), "5.00 GB")
    }

    func testSpeedShowsThePublishedReferenceAcrossDownloadVersions() throws {
        func detail(_ id: String) throws -> String {
            let model = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == id })
            return TranscriptionModelSettings.speedDetail(model.benchmark)
        }
        XCTAssertEqual(
            try detail("cohere-transcribe-2.0-gguf-q4_k_m"),
            "Q8_0 · AMD Ryzen 7 PRO 4750U · Vulkan 9.41× · CPU 5.085×")
        XCTAssertEqual(
            try detail("cohere-transcribe-2.0-nano-gguf-q4_k_m"),
            "Q8_0 · AMD Ryzen 7 PRO 4750U · Vulkan 31.34× · CPU 18.925×")
        XCTAssertEqual(try detail("qwen3-asr-0.6b-gguf-q4_k_m"), try detail("qwen3-asr-0.6b-gguf-q8_0"))
        XCTAssertEqual(
            try detail("voxtral-small-24b-2507-gguf-q8_0"),
            L10n.text("暂无速度数据", "Speed not measured"))
    }

    func testModelSearchAndDownloadPromptInAnEmptyLibrary() {
        let home = FileManager.default.temporaryDirectory.appending(path: "openhoot-model-settings-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["zh-Hans"])
        let models = TranscriptionModels(library: library)
        // OpenHoot transcribes only on this Mac: nothing is in use until a model is installed.
        XCTAssertNil(models.selectionID)
        XCTAssertEqual(models.selectionName, L10n.text("未安装", "Not installed"))
        for dictation in [true, false] {
            XCTAssertEqual(models.captureNotice(forDictation: dictation)?.action, AppText("安装", "Install"))
        }
        XCTAssertEqual(models.dictation.language, .chinese)
        XCTAssertEqual(models.speechPickerModel?.id, DictationLanguage.recommendedASR(for: "zh"))
        XCTAssertTrue(models.modelGroups(matching: "", filter: .installed).isEmpty)
        let qwen = models.modelGroups(matching: " qwEN  普通话 ", filter: .chinese)
        XCTAssertEqual(qwen.map(\.preferred.name), ["Qwen3-ASR 1.7B", "Qwen3-ASR 0.6B"])
        XCTAssertEqual(qwen.first?.variants.count, 6)
        let q5 = models.modelGroups(matching: "Qwen Q5_K_M", filter: .chinese)
        XCTAssertEqual(q5.count, 2)
        XCTAssertTrue(q5.allSatisfy { $0.variants.map(\.quantization) == ["Q5_K_M"] })
        XCTAssertFalse(models.modelGroups(matching: "中文", filter: .all).isEmpty)
        XCTAssertTrue(models.modelGroups(matching: "Moonshine Streaming", filter: .chinese).isEmpty)
        for filter in [TranscriptionModels.Filter.chinese, .english] {
            XCTAssertEqual(
                models.modelGroups(matching: "Nemotron 3.5", filter: filter).map(\.preferred.name),
                ["Nemotron Streaming 3.5"])
        }
    }

    func testRetiredSelectionPromptsBothCaptureModesToChooseAnInstalledReplacement() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"))
        let selection = home.appending(path: "models/transcription/selection.json")
        try FileManager.default.createDirectory(
            at: selection.deletingLastPathComponent(), withIntermediateDirectories: true)
        let retiredID = "sensevoice-small-onnx-int8"
        let englishID = try XCTUnwrap(DictationLanguage.recommendedASR(for: "en"))
        let oldChoice = try JSONSerialization.data(withJSONObject: [
            "model": retiredID, "prefersGPUAcceleration": false, "dictationModels": ["zh": retiredID, "en": englishID],
        ])
        let oldFolder = selection.deletingLastPathComponent().appending(path: retiredID)
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        let oldWeights = oldFolder.appending(path: "model.int8.onnx")
        try Data("old weights".utf8).write(to: oldWeights)
        let replacement = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first)
        try makeInventory(replacement, in: library.directory(for: replacement))
        try oldChoice.write(to: selection)
        let models = TranscriptionModels(library: library)
        await models.checkSelection()
        models.useInstalledModel()
        XCTAssertNil(models.busyID)
        XCTAssertNil(models.selectionID)
        XCTAssertNil(models.speechPickerModel)
        XCTAssertNotNil(models.installed[replacement.id])
        let choose = AppText("选择模型", "Choose model")
        let message = AppText("所选语音模型不可用，请重新选择", "Your speech model is unavailable. Choose another.")
        for dictation in [true, false] {
            let notice = try XCTUnwrap(models.captureNotice(forDictation: dictation))
            XCTAssertEqual(notice.action, choose)
            XCTAssertEqual(notice.message, message)
        }
        XCTAssertEqual(models.selectionName, choose.text)
        XCTAssertEqual(models.speechPickerDescription, message.text)
        XCTAssertTrue(models.error?.contains(retiredID) == true)
        XCTAssertEqual(try Data(contentsOf: selection), oldChoice)
        XCTAssertTrue(models.modelGroups(matching: "ONNX", filter: .all).isEmpty)
        let gguf = fixture(for: replacement)
        let directory = library.directory(for: gguf)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: directory.appending(path: gguf.files[0].name))
        try ModelInstallation.record(gguf, in: directory)
        models.choose(gguf)
        XCTAssertNil(models.received, "Choosing an installed model only verifies its files.")
        try await finish(models)
        XCTAssertEqual(models.selectionName, gguf.variantName)
        XCTAssertNil(models.captureNotice(forDictation: true))
        XCTAssertNil(models.captureNotice(forDictation: false))
        let recovered = try SpeechModelLibrary(home: home).selection()
        XCTAssertEqual(recovered.model?.id, gguf.id)
        XCTAssertFalse(recovered.prefersGPUAcceleration)
        XCTAssertEqual(recovered.dictationModels, ["zh": gguf.id, "en": englishID])
        XCTAssertEqual(try Data(contentsOf: oldWeights), Data("old weights".utf8))
    }

    func testMissingTaskModelWeightsStillAllowDictationWithItsInstalledModel() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"))
        let chinese = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first)
        let english = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        for model in [chinese, english] { try makeInventory(model, in: library.directory(for: model)) }
        try library.save(.init(model: chinese))
        let models = TranscriptionModels(library: library)
        models.setDictation { $0.language = .english }
        try FileManager.default.removeItem(at: library.directory(for: chinese))
        models.refresh()
        XCTAssertEqual(models.selectionID, chinese.id)
        XCTAssertEqual(models.dictationRecognizer?.id, english.id)
        XCTAssertNil(models.captureNotice(forDictation: true))
        XCTAssertEqual(models.captureNotice(forDictation: false)?.action, AppText("安装", "Install"))
    }

    func testCaptureBlocksOnlyTheModeUsingTheRejectedModel() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["zh-Hans"])
        let chinese = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-zh-gguf" })
        let english = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        let alternative = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-base-zh-gguf" })
        for model in [english, alternative] { try makeInventory(model, in: library.directory(for: model)) }
        let snapshot = home.appending(path: "hub/models--handy-computer--moonshine-tiny-zh-gguf/snapshots/older")
        try makeInventory(chinese, in: snapshot, managed: false)
        var selection = SpeechModelLibrary.Selection(model: english)
        selection.dictationModels = ["zh": chinese.id]
        try library.save(selection)
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        let settings = AppText("模型设置", "Model settings")

        await models.checkSelection()
        XCTAssertEqual(models.failedID, chinese.id)
        XCTAssertEqual(models.installed[chinese.id]?.source, .hub)
        XCTAssertEqual(models.dictationRecognizer?.id, chinese.id)
        let notice = try XCTUnwrap(models.captureNotice(forDictation: true))
        XCTAssertEqual(notice.action, settings)
        XCTAssertEqual(models.speechPickerDescription, notice.message.text)
        XCTAssertNil(models.captureNotice(forDictation: false))
        XCTAssertEqual(try library.selection(), selection)

        models.choose(chinese)
        XCTAssertNil(models.received)
        try await waitForIdle(models)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
        XCTAssertEqual(models.captureNotice(forDictation: true)?.action, settings)
        XCTAssertEqual(try library.selection(), selection)

        try library.save(.init(model: chinese))
        models.setDictation { $0.language = .english }
        models.refresh()
        XCTAssertEqual(models.dictationRecognizer?.id, english.id)
        XCTAssertNil(models.captureNotice(forDictation: true))
        XCTAssertEqual(models.captureNotice(forDictation: false)?.action, settings)
        XCTAssertEqual(try library.selection().id, chinese.id)
        XCTAssertFalse(models.needsDownload(chinese))
    }

    func testModelChoiceRecoversGPUPreferenceAfterReadFailure() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"))
        let file = home.appending(path: "models/transcription/selection.json")
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let models = TranscriptionModels(library: library)
        XCTAssertNil(models.selectionID)
        let gguf = fixture(for: LocalSpeechModel.catalog[0])
        let directory = library.directory(for: gguf)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: directory.appending(path: gguf.files[0].name))
        try ModelInstallation.record(gguf, in: directory)
        models.use(gguf)
        let deadline = ContinuousClock.now + .seconds(3)
        while models.busyID != nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(models.error)
        XCTAssertNil(models.selectionID)

        // The file becomes readable before the user picks a replacement, without a settings refresh.
        try FileManager.default.removeItem(at: file)
        try library.save(.init(prefersGPUAcceleration: false))
        models.use(gguf)
        try await finish(models)
        XCTAssertEqual(models.selectionID, gguf.id)
        XCTAssertFalse(try library.selection().prefersGPUAcceleration)

        // If the entire JSON is later damaged, the last successfully read preference still survives.
        try Data("{".utf8).write(to: file, options: .atomic)
        models.refresh()
        XCTAssertNil(models.selectionID)
        models.use(gguf)
        try await finish(models)
        XCTAssertEqual(models.selectionID, gguf.id)
        XCTAssertFalse(try library.selection().prefersGPUAcceleration)
    }

    func testIncompleteVariantsCanBeDiscardedIndependentlyAfterRelaunch() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"))
        let cohere = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == "cohere-transcribe-2.0-gguf-q4_k_m" })
        let sibling = try XCTUnwrap(
            LocalSpeechModel.catalog.first { $0.familyID == cohere.familyID && $0.quantization == "Q5_K_M" })
        let polish = try XCTUnwrap(LocalSpeechModel.polishCatalog.first)
        func stage(_ model: LocalSpeechModel, revision: String? = nil) throws -> URL {
            let folder = library.directory(for: model).deletingLastPathComponent().appending(
                path: ".\(revision ?? model.revision).partial")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: model.files[0].name + ".part")
            try Data("part".utf8).write(to: file)
            return file
        }
        let staged = try stage(cohere)
        let legacy = try stage(cohere, revision: UUID().uuidString)
        let otherQuant = try stage(sibling)
        let background = try stage(polish)
        let localOnly = try XCTUnwrap(LocalSpeechModel.catalog.first { !$0.isDownloadable })
        let retired = try stage(localOnly)
        try makeInventory(cohere, in: library.directory(for: cohere))
        try library.save(.init(model: cohere))
        try library.saveResumingDownload(polish.id)

        let models = TranscriptionModels(library: library)
        XCTAssertEqual(models.partialDownloadIDs, [cohere.id, sibling.id, polish.id, localOnly.id])
        let host = NSHostingView(
            rootView: ModelInstallationProgress(models: models, catalog: [cohere, sibling, localOnly])
                .frame(width: 600).environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 600, height: 180), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.contentView = host
        try await waitForLayout(in: host) { accessibilityNode("model.discardPartial.\(cohere.id)", in: host) != nil }
        XCTAssertNotNil(accessibilityNode("model.resume.\(cohere.id)", in: host))
        XCTAssertNil(accessibilityNode("model.resume.\(localOnly.id)", in: host))
        XCTAssertNotNil(accessibilityNode("model.discardPartial.\(localOnly.id)", in: host))
        models.discardPartialDownload(localOnly)
        try await finish(models)
        XCTAssertFalse(FileManager.default.fileExists(atPath: retired.path))
        models.discardPartialDownload(cohere)
        try await finish(models)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertEqual(try Data(contentsOf: otherQuant), Data("part".utf8))
        XCTAssertEqual(try Data(contentsOf: background), Data("part".utf8))
        XCTAssertEqual(models.selectionID, cohere.id)
        XCTAssertNotNil(models.installed[cohere.id])
        XCTAssertEqual(library.resumingDownload(), polish.id)

        let reopened = TranscriptionModels(library: library)
        XCTAssertEqual(reopened.partialDownloadIDs, [sibling.id, polish.id])
        reopened.discardPartialDownload(polish)
        try await finish(reopened)
        XCTAssertEqual(reopened.partialDownloadIDs, [sibling.id])
        XCTAssertNil(library.resumingDownload())
    }

    func testLargeSavedVariantKeepsItsLocationAndAppearsOnceInTheInstalledGroup() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"))
        let id = "voxtral-mini-3b-2507-gguf-q8_0"
        let root = home.appending(path: "models/transcription")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(["model": id]).write(to: root.appending(path: "selection.json"))
        let legacySelection = try library.selection()
        XCTAssertTrue(legacySelection.prefersGPUAcceleration)
        let retired = try XCTUnwrap(legacySelection.model)
        let directory = library.directory(for: retired)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in retired.files {
            let url = directory.appending(path: file.name)
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(file.bytes))
            try handle.close()
        }
        let models = TranscriptionModels(library: library)
        XCTAssertNotNil(library.location(for: retired))
        XCTAssertEqual(models.installed[id]?.directory.path, directory.path)
        XCTAssertEqual(models.selectionName, "Voxtral Mini 3B (Q8_0)")
        XCTAssertEqual(try library.selection().id, id)
        let installed = models.modelGroups(matching: "Voxtral", filter: .installed)
        XCTAssertEqual(installed.map(\.preferred.id), [id])
        let family = try XCTUnwrap(models.modelGroups(matching: "Voxtral Mini 3B", filter: .all).first)
        XCTAssertEqual(models.displayedVariant(in: family, browsing: nil).id, id)
        XCTAssertEqual(family.preferred.quantization, "Q4_K_M")
        XCTAssertEqual(models.displayedVariant(in: family, browsing: family.preferred.id).id, family.preferred.id)
        XCTAssertEqual(try library.selection().id, id, "Browsing other weights must not switch the recognizer.")
    }

    func testLocalOnlyModelsAreOfferedOnlyFromAnInstallationOrHubCache() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let hub = home.appending(path: "hub")
        let library = SpeechModelLibrary(home: home, hubCache: hub)
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        let local = LocalSpeechModel.catalog.filter { !$0.isDownloadable }
        XCTAssertEqual(
            Set(local.map(\.familyID)),
            [
                "canary-1b-gguf", "granite-speech-5.0-470m-turboctc-nc-gguf", "medasr-gguf",
                "moonshine-base-zh-gguf", "moonshine-tiny-zh-gguf",
            ])
        XCTAssertTrue(LocalSpeechModel.polishCatalog.allSatisfy(\.isDownloadable))
        XCTAssertTrue(models.rankedSpeechModels.allSatisfy(\.isDownloadable))
        for filter in [TranscriptionModels.Filter.all, .english, .chinese] {
            let variants = models.modelGroups(matching: "", filter: filter).flatMap(\.variants)
            XCTAssertTrue(variants.allSatisfy(\.isDownloadable))
        }

        let cached = try XCTUnwrap(local.first { $0.familyID == "moonshine-tiny-zh-gguf" })
        let installed = try XCTUnwrap(local.first { $0.familyID == "canary-1b-gguf" })
        let snapshot = hub.appending(path: "models--handy-computer--moonshine-tiny-zh-gguf/snapshots/older")
        try makeInventory(cached, in: snapshot, managed: false)
        try makeInventory(installed, in: library.directory(for: installed))
        models.refresh()
        XCTAssertEqual(models.installed[cached.id]?.source, .hub)
        XCTAssertEqual(models.installed[installed.id]?.source, .openhoot)
        XCTAssertEqual(
            Set(models.rankedSpeechModels.filter { !$0.isDownloadable }.map(\.id)), [cached.id, installed.id])
        let menu = modelMenu(models)
        assertMenuFamilies(menu.items + (try more(menu)).items, including: [cached, installed])
        for model in [cached, installed] {
            let matches = models.modelGroups(matching: model.familyID, filter: .all)
            XCTAssertEqual(matches.flatMap(\.variants).map(\.id), [model.id])
            XCTAssertFalse(models.needsDownload(model))
        }

        // Even a stale resume action cannot start a transfer or offer a repair download.
        models.install(fixture(for: cached))
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, cached.id)
        XCTAssertTrue(try XCTUnwrap(models.error).contains("Choose another model"))
        XCTAssertFalse(models.needsDownload(cached))
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testPickerClearsCheckmarkWhenSelectedLocalOnlyModelFailsVerification() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["zh-Hans"])
        let model = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-zh-gguf" })
        // The inventory has the expected file size but the wrong checksum.
        try makeInventory(model, in: library.directory(for: model))
        try library.save(.init(model: model))
        let other = LocalSpeechModel.polishCatalog[0]
        let partial = ModelStaging(for: library.directory(for: other)).partial
        try makeInventory(fixture(for: other), in: partial, managed: false)
        let models = TranscriptionModels(library: library)

        func menuItem() throws -> NSMenuItem {
            let menu = modelMenu(models)
            return try XCTUnwrap(more(menu).items.first { $0.title.hasPrefix(model.variantName) })
        }

        XCTAssertEqual(try menuItem().state, .on)
        await models.checkSelection()
        XCTAssertEqual(models.failedID, model.id)
        XCTAssertEqual(models.selectionID, model.id)
        XCTAssertFalse(models.isInUse(model))

        XCTAssertTrue(models.partialDownloadIDs.contains(other.id))
        models.discardPartialDownload(other)
        XCTAssertFalse(models.isInUse(model))
        try await finish(models)
        XCTAssertFalse(models.partialDownloadIDs.contains(other.id))
        XCTAssertEqual(models.selectionID, model.id)
        XCTAssertEqual(try menuItem().state, .off)
        for dictation in [true, false] {
            XCTAssertEqual(models.captureNotice(forDictation: dictation)?.action, AppText("模型设置", "Model settings"))
        }
    }

    func testReplacedWeightsStayBlockedUntilReverifiedWithOrWithoutAnInventoryGap() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let variants = LocalSpeechModel.catalog.filter { $0.familyID == "moonshine-tiny-gguf" }
        let first = try XCTUnwrap(variants.first)
        let second = try XCTUnwrap(variants.dropFirst().first)
        for model in [first, second] {
            try makeInventory(model, in: library.directory(for: model))
        }
        let models = TranscriptionModels(library: library)
        models.useInstalledModel()
        try await waitForIdle(models)
        XCTAssertEqual(Set(models.installed.keys), [first.id, second.id])
        XCTAssertTrue(models.needsDownload(first))
        XCTAssertTrue(models.needsDownload(second))

        // The replacement has the same model ID and path, with no intermediate refresh.
        let replaced = library.directory(for: first)
        try FileManager.default.removeItem(at: replaced)
        try makeInventory(first, in: replaced)
        models.refresh()
        XCTAssertNotNil(models.installed[first.id])
        XCTAssertEqual(models.busyID, first.id)
        XCTAssertTrue(models.needsDownload(first))
        XCTAssertTrue(models.needsDownload(second))

        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, first.id)
        XCTAssertTrue(models.needsDownload(first))
        XCTAssertNil(models.selectionID)

        let directory = library.directory(for: second)
        try FileManager.default.removeItem(at: directory)
        models.refresh()
        XCTAssertNil(models.installed[second.id])
        try makeInventory(second, in: directory)
        models.refresh()
        XCTAssertEqual(models.busyID, second.id)
        XCTAssertTrue(models.needsDownload(second))
        try await waitForIdle(models)
        XCTAssertTrue(models.needsDownload(second))
        XCTAssertTrue(models.needsDownload(first))
    }

    func testRejectedHubCacheMustVerifyAfterReconnectingAndCanRecoverFromABlob() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let hub = home.appending(path: "hub")
        let library = SpeechModelLibrary(home: home, hubCache: hub, systemLanguages: ["zh-Hans"])
        let repository = hub.appending(path: "models--handy-computer--moonshine-tiny-zh-gguf")
        let snapshot = repository.appending(path: "snapshots/older")
        let model = try makeCorruptInstallation(in: library, family: "moonshine-tiny-zh-gguf", snapshot: snapshot)
        let file = model.files[0]
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.use(model)
        try await waitForIdle(models)
        XCTAssertEqual(models.installed[model.id]?.source, .hub)
        XCTAssertEqual(models.failedID, model.id)
        XCTAssertNotNil(models.captureNotice(forDictation: true))

        let detached = home.appending(path: "detached")
        try fm.moveItem(at: hub, to: detached)
        models.refresh()
        XCTAssertNil(models.installed[model.id])
        XCTAssertNil(models.failedID)
        XCTAssertNil(models.error)
        XCTAssertNil(models.busyID)
        try fm.moveItem(at: detached, to: hub)
        models.refresh()
        XCTAssertEqual(models.busyID, model.id)
        XCTAssertFalse(models.isInUse(model))
        XCTAssertNotNil(models.captureNotice(forDictation: true))
        XCTAssertNotNil(models.captureNotice(forDictation: false))
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, model.id)
        XCTAssertNotNil(models.captureNotice(forDictation: true))
        XCTAssertNotNil(models.captureNotice(forDictation: false))

        let blob = repository.appending(path: "blobs").appending(path: file.sha256)
        try fm.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: Int(file.bytes)).write(to: blob)
        models.refresh()
        XCTAssertEqual(models.busyID, model.id)
        XCTAssertNotNil(models.captureNotice(forDictation: true))
        try await finish(models)
        XCTAssertNil(models.captureNotice(forDictation: true))
        XCTAssertNil(models.captureNotice(forDictation: false))
        XCTAssertEqual(models.installed[model.id]?.source, .openhoot)
        let installed = library.directory(for: model).appending(path: file.name)
        XCTAssertEqual(try XCTUnwrap(ModelFileIdentity(at: installed)), ModelFileIdentity(at: blob))
        XCTAssertEqual(try library.selection().id, model.id)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testRescanRepairsSharedCorruptWeightsOnlyWhenACompleteHubSnapshotExists() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let hub = home.appending(path: "hub")
        let library = SpeechModelLibrary(home: home, hubCache: hub, systemLanguages: ["zh-Hans"])
        let model = try makeCorruptInstallation(in: library, family: "moonshine-tiny-zh-gguf")
        let file = model.files[0]
        let installed = library.directory(for: model).appending(path: file.name)
        let repo = hub.appending(path: "models--handy-computer--moonshine-tiny-zh-gguf")
        let blob = repo.appending(path: "blobs").appending(path: file.sha256)
        try fm.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: Int(file.bytes)).write(to: blob)
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.use(model)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, model.id, "A blob alone must not enable offline import.")

        try fm.removeItem(at: blob)
        let snapshot = repo.appending(path: "snapshots/older")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        let shared = snapshot.appending(path: file.name)
        try fm.linkItem(at: installed, to: shared)
        models.refresh()
        try await waitForIdle(models)
        XCTAssertNotNil(models.captureNotice(forDictation: true))
        XCTAssertEqual(try XCTUnwrap(ModelFileIdentity(at: installed)), ModelFileIdentity(at: shared))

        try Data(count: Int(file.bytes)).write(to: blob)
        models.refresh()
        XCTAssertEqual(models.busyID, model.id)
        XCTAssertNotNil(models.captureNotice(forDictation: false))
        try await finish(models)
        XCTAssertNil(models.captureNotice(forDictation: true))
        XCTAssertNil(models.captureNotice(forDictation: false))
        XCTAssertEqual(try XCTUnwrap(ModelFileIdentity(at: installed)), ModelFileIdentity(at: blob))
        XCTAssertNotEqual(ModelFileIdentity(at: installed), ModelFileIdentity(at: shared))
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testRescanningAfterRemovalDoesNotHideANewDownloadError() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let model = try makeCorruptInstallation(in: library, family: "moonshine-tiny-gguf")
        let session = ModelDownloadFixture.session([.init("", status: 503)])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.use(model)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, model.id)
        try FileManager.default.removeItem(at: library.directory(for: model))
        models.refresh()
        XCTAssertNil(models.error)
        models.choose(model)
        try await waitForIdle(models)
        models.refresh()
        XCTAssertEqual(models.failedID, model.id)
        XCTAssertTrue(models.error?.contains("503") == true)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 1)
    }

    func testRepairReplacesTheRejectedWeightsAtTheOriginalPath() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en"])
        let model = try makeCorruptInstallation(in: library, family: "moonshine-tiny-gguf")
        let directory = library.directory(for: model)
        let file = directory.appending(path: model.files[0].name)
        let original = try XCTUnwrap(ModelFileIdentity(at: file))
        let session = ModelDownloadFixture.session([.init(data: Data(count: Int(model.bytes)))])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        XCTAssertEqual(models.installed[model.id]?.source, .openhoot)
        XCTAssertFalse(models.needsDownload(model))
        models.use(model)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, model.id)
        XCTAssertTrue(models.needsDownload(model))
        XCTAssertNotNil(models.captureNotice(forDictation: true))

        models.choose(model)
        try await finish(models)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 1)
        XCTAssertFalse(models.needsDownload(model))
        XCTAssertNil(models.captureNotice(forDictation: true))
        XCTAssertNotEqual(ModelFileIdentity(at: file), original)
        _ = try await ModelFileVerifier().verify(model, in: directory)
    }

    func testRefreshRechecksNewHubCandidatesWithoutUnblockingCorruptCopies() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let hub = home.appending(path: "hub")
        let library = SpeechModelLibrary(home: home, hubCache: hub, systemLanguages: ["zh-Hans"])
        let model = try makeCorruptInstallation(in: library, family: "moonshine-tiny-zh-gguf")
        let directory = library.directory(for: model)
        let file = directory.appending(path: model.files[0].name)
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.use(model)
        try await waitForIdle(models)
        XCTAssertNotNil(models.captureNotice(forDictation: true))
        let snapshots = hub.appending(path: "models--handy-computer--moonshine-tiny-zh-gguf/snapshots")
        let corrupt = snapshots.appending(path: "a")
        try FileManager.default.createDirectory(at: corrupt, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: corrupt.appending(path: model.files[0].name))
        models.refresh()
        XCTAssertEqual(models.busyID, model.id)
        XCTAssertNotNil(models.captureNotice(forDictation: true))
        try await waitForIdle(models)
        XCTAssertFalse(models.isInUse(model))
        XCTAssertNotNil(models.captureNotice(forDictation: true))
        XCTAssertNotNil(models.error)
        models.refresh()
        XCTAssertNil(models.busyID, "The importer's temporary hard links must not trigger another check.")

        let valid = snapshots.appending(path: "b")
        try makeInventory(model, in: valid, managed: false)
        models.refresh()
        XCTAssertEqual(models.busyID, model.id)
        XCTAssertNotNil(models.captureNotice(forDictation: true))
        try await finish(models)
        XCTAssertTrue(models.isInUse(model))
        XCTAssertNil(models.captureNotice(forDictation: true))
        XCTAssertNil(models.captureNotice(forDictation: false))
        XCTAssertEqual(try library.selection().id, model.id)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
        XCTAssertEqual(ModelFileIdentity(at: file), ModelFileIdentity(at: valid.appending(path: model.files[0].name)))
        _ = try await ModelFileVerifier().verify(model, in: directory)
    }

    func testUsingCachedSpeechAndPolishModelsCreatesOpenHootOwnedHardLinks() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let hub = home.appending(path: "hub")
        let library = SpeechModelLibrary(home: home, hubCache: hub)
        let snapshot = hub.appending(path: "models--example--fixture/snapshots/test")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        let cached = snapshot.appending(path: "fixture.weights")
        try Data("abc".utf8).write(to: cached)

        let models = TranscriptionModels(library: library)
        let localOnly = try XCTUnwrap(LocalSpeechModel.catalog.first { !$0.isDownloadable })
        for model in [LocalSpeechModel.catalog[0], localOnly, LocalSpeechModel.polishCatalog[0]].map(fixture(for:)) {
            models.use(model)
            try await finish(models)
            let installed = library.directory(for: model).appending(path: "fixture.weights")
            XCTAssertEqual(library.location(for: model)?.source, .openhoot)
            XCTAssertEqual(try XCTUnwrap(ModelFileIdentity(at: installed)), ModelFileIdentity(at: cached))
            if model.polish == nil {
                XCTAssertEqual(try library.selection().id, model.id)
            } else {
                XCTAssertEqual(try library.dictationSettings().polish, .local(model.id))
            }
        }
    }

    func testNewLooseFilesAreIgnoredAndExplicitDownloadUsesTheCatalog() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"))
        let session = ModelDownloadFixture.session([.init("abc"), .init("abc")])
        defer { session.invalidateAndCancel() }
        let firstRun = TranscriptionModels(library: library, session: session)
        let pair = try selectedPair(firstRun)
        for model in [pair.speech, pair.polish] {
            let directory = library.directory(for: model)
            try makeInventory(model, in: directory, managed: false)
        }
        let reopened = TranscriptionModels(library: library, session: session)
        XCTAssertEqual(reopened.setupDownloadBytes, pair.speech.bytes + pair.polish.bytes)
        XCTAssertTrue(reopened.installed.isEmpty)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
        for model in [fixture(for: pair.speech), fixture(for: pair.polish)] {
            let directory = library.directory(for: model)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appending(path: model.files[0].name)
            try Data("abc".utf8).write(to: file)
            let original = try XCTUnwrap(ModelFileIdentity(at: file))
            XCTAssertNil(library.location(for: model))
            reopened.choose(model)
            try await finish(reopened)
            XCTAssertEqual(library.location(for: model)?.source, .openhoot)
            let parent = directory.deletingLastPathComponent()
            let backup = try XCTUnwrap(fm.contentsOfDirectory(atPath: parent.path).first { $0.hasPrefix(".previous-") })
            XCTAssertEqual(
                ModelFileIdentity(at: parent.appending(path: backup).appending(path: model.files[0].name)), original)
        }
        XCTAssertEqual(ModelDownloadFixture.requests.count, 2)
    }

    func testFirstInstalledModelIsPutToUseAndLanguageIsSavedWithTheSelection() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let snapshot = home.appending(path: "hub/models--example--fixture/snapshots/test")
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"))
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        let model = fixture(for: LocalSpeechModel.catalog[0])
        try Data("abc".utf8).write(to: snapshot.appending(path: model.files[0].name))
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        // The first model is put to use once it is installed: OpenHoot has nothing else to listen with.
        models.install(model)
        try await finish(models)
        XCTAssertEqual(models.selectionID, model.id)
        XCTAssertEqual(try library.selection().model?.id, model.id)
        var refreshed = false
        models.onSelectionChanged = { refreshed = true }
        models.install(model)
        try await finish(models)
        XCTAssertTrue(refreshed, "Reinstalling at the same location must reverify the warm weights.")
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)

        let cohere = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.name == "Cohere Transcribe" })
        try makeInventory(cohere, in: library.directory(for: cohere))
        try library.save(.init(model: cohere))
        models.refresh()
        models.setGPUAcceleration(false)
        models.setLanguage("en", for: cohere)
        let restored = TranscriptionModels(library: library)
        XCTAssertEqual(restored.selectedLanguage, "en")
        XCTAssertFalse(restored.gpuAccelerationEnabled)
        #if arch(arm64)
            restored.setGPUAcceleration(true)
            XCTAssertNil(restored.error)
            XCTAssertTrue(try library.selection().prefersGPUAcceleration)
        #endif
    }

    func testEverySelectableCatalogDescriptionHasBilingualCopy() {
        for group in LocalModelGroup.grouping(LocalSpeechModel.catalog) {
            let model = group.preferred
            if let summary = model.summary {
                XCTAssertNotNil(
                    TranscriptionModelText.summaries[summary], "Missing subtitle for \(model.name): \(summary)")
            }
        }
    }

    func testModelSubtitlesUseCatalogDescriptionsOrSupportedLanguages() throws {
        let cohere = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.name == "Cohere Transcribe" })
        XCTAssertEqual(
            TranscriptionModelText.subtitle(for: cohere, language: .english), "Especially accurate in Greek and Polish")
        XCTAssertEqual(TranscriptionModelText.subtitle(for: cohere, language: .chinese), "擅长希腊语和波兰语语音输入")
        let canary = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.name == "Canary 1B" })
        XCTAssertNil(canary.summary)
        let subtitle = TranscriptionModelText.subtitle(for: canary, language: .english)
        for name in ["English", "German", "Spanish", "French"] {
            XCTAssertTrue(subtitle.contains(name), subtitle)
        }
        let whisper = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.name == "Whisper Base" })
        XCTAssertEqual(
            TranscriptionModelText.subtitle(for: whisper, language: .english),
            "99 languages including English and Chinese")
    }

    func testModelPickerFitsSettingsAtMinimumWindowWidthInChinese() async throws {
        try await assertModelPickerFitsSettings(in: .chinese)
    }

    func testModelPickerFitsSettingsAtMinimumWindowWidthInEnglish() async throws {
        try await assertModelPickerFitsSettings(in: .english)
    }

    private func assertModelPickerFitsSettings(in language: AppLanguage) async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let hub = home.appending(path: "hub")
        let shared = home.appending(path: "shared")
        let library = SpeechModelLibrary(home: home, hubCache: hub)
        let models = TranscriptionModels(library: library)
        defer { try? FileManager.default.removeItem(at: home) }
        let qwen = LocalSpeechModel.catalog[0]
        let cohere = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.name == "Cohere Transcribe" })
        let whisper = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.name == "Whisper Medium" })
        let repo = "models--" + cohere.repository.replacingOccurrences(of: "/", with: "--")
        let snapshot = hub.appending(path: "\(repo)/snapshots/\(cohere.revision)")
        for (model, directory) in [(qwen, library.directory(for: qwen)), (cohere, snapshot), (whisper, shared)] {
            try makeInventory(model, in: directory, managed: model.id == qwen.id)
        }
        // The offscreen layout only needs the on-disk inventory. Actual weights are verified on use.
        try library.save(.init(model: qwen))
        models.refresh()
        XCTAssertEqual(models.installed[cohere.id]?.source, .hub)
        XCTAssertNil(models.installed[whisper.id])
        let previous = UserDefaults.standard.string(forKey: AppPreferences.languageKey)
        defer { UserDefaults.standard.set(previous, forKey: AppPreferences.languageKey) }
        UserDefaults.standard.set(language.rawValue, forKey: AppPreferences.languageKey)
        XCTAssertEqual(TranscriptionModelSettings.title, language == .chinese ? "语音输入" : "Dictation")
        let view = TranscriptionModelSettings(models: models)
        let menu = modelMenu(models)
        let root = menu.items.filter { !$0.isSeparatorItem }
        let recommended = try XCTUnwrap(models.rankedSpeechModels.first)
        XCTAssertEqual(
            root.map(\.title),
            [L10n.text("推荐", "Recommended"), recommended.name, L10n.text("显示更多", "Show more")])
        let families = root + (try more(menu)).items
        assertMenuFamilies(families)
        for model in [qwen, cohere, whisper] {
            let submenu = try XCTUnwrap(families.first { $0.title == model.name }?.submenu)
            submenu.update()
            XCTAssertTrue(submenu.items[0].title.hasPrefix("Q4_K_M"))
            XCTAssertEqual(submenu.items[0].state == .on, model.id == qwen.id)
            XCTAssertNotNil(submenu.items.first { $0.title.hasPrefix("Q6_K") })
        }
        let page = VStack(alignment: .leading, spacing: 12) {
            view.fixedSize(horizontal: false, vertical: true)
        }
        let host = NSHostingView(
            rootView: page.padding(12).frame(width: 534, height: 680, alignment: .top)
                .foregroundStyle(MainTheme.text).background(MainTheme.panel).environment(\.colorScheme, .light)
                .environment(\.accessibilityEnabled, true))
        host.appearance = NSAppearance(named: .aqua)
        let size = host.fittingSize
        XCTAssertLessThanOrEqual(size.width, 536)
        XCTAssertGreaterThan(size.height, 300)
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        if let dir = ProcessInfo.processInfo.environment["OPENHOOT_SETTINGS_PREVIEW_DIR"],
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)
        {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: dir).appending(path: "transcription-\(language.rawValue).png"))
        }
        try await expandModelControls(in: host)
        XCTAssertLessThanOrEqual(host.fittingSize.width, 536)
        try renderPreview("transcription-advanced-\(language.rawValue)", in: host)
    }
}

/// Intercept every request, including unexpected ones, without touching the network.
final class ModelDownloadFixture: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        let body: Data
        let status: Int
        let range: String?
        let finish: Bool

        init(_ body: String, status: Int = 200, range: String? = nil, finish: Bool = true) {
            self.init(data: Data(body.utf8), status: status, range: range, finish: finish)
        }

        init(data: Data, status: Int = 200, range: String? = nil, finish: Bool = true) {
            self.body = data
            self.status = status
            self.range = range
            self.finish = finish
        }
    }

    private static let state = Mutex<(replies: [Reply], requests: [URLRequest])>(([], []))
    static var requests: [URLRequest] { state.withLock { $0.requests } }

    static func session(_ replies: [Reply]) -> URLSession {
        state.withLock { $0 = (replies, []) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModelDownloadFixture.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let reply = Self.state.withLock { state in
            state.requests.append(request)
            return state.replies.isEmpty ? Reply("", status: 500) : state.replies.removeFirst()
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
            headerFields: reply.range.map { ["Content-Range": $0] })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        if reply.finish { client?.urlProtocolDidFinishLoading(self) }
    }
    override func stopLoading() {}
}
