import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import XCTest

@testable import OpenHootModelLibrary
@testable import OpenHootViews

@MainActor
final class OnboardingModelTests: XCTestCase {
    private struct Fixture {
        let home: URL
        let name: String
        let defaults: UserDefaults
        let library: SpeechModelLibrary
        let session: URLSession

        init(language: String = "zh-Hans", replies: [ModelDownloadFixture.Reply] = []) throws {
            let name = "openhoot.setup.\(UUID().uuidString)"
            self.name = name
            home = FileManager.default.temporaryDirectory.appending(path: name)
            defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: [language])
            session = ModelDownloadFixture.session(replies)
        }

        @MainActor
        func launch(onboarding: Bool = true) -> TranscriptionModels {
            let models = TranscriptionModels(library: library, session: session)
            models.prepareForLaunch(onboarding: onboarding, defaults: defaults)
            return models
        }

        func close() {
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: home)
        }
    }

    private func waitForIdle(_ models: TranscriptionModels) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while models.busyID != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(models.busyID)
    }

    func testOnlyConfirmingADifferentLanguageReplacesTheSystemDownload() async throws {
        let chunk = Data(repeating: 1, count: 1_048_576)
        let fixture = try Fixture(
            language: "en-US", replies: [.init(data: chunk, finish: false), .init("a"), .init("", status: 503)])
        defer { fixture.close() }
        let models = fixture.launch()
        let english = LocalSpeechModel.parakeetEnglishQ4
        let chinese = LocalSpeechModel.qwen17Q4
        let deadline = ContinuousClock.now + .seconds(2)
        while models.received == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(models.received, Int64(chunk.count))
        XCTAssertTrue(models.confirmOnboardingLanguage())
        let changedSystem = SpeechModelLibrary(
            home: fixture.home, hubCache: fixture.home.appending(path: "hub"), systemLanguages: ["zh-Hans"])
        XCTAssertEqual(try changedSystem.dictationSettings().language, .english)
        models.onboardingLanguage = .chinese
        XCTAssertEqual(try fixture.library.dictationSettings().language, .english)
        XCTAssertEqual(fixture.library.resumingDownload(), english)
        models.onboardingLanguage = .english
        XCTAssertTrue(models.confirmOnboardingLanguage())
        XCTAssertEqual(models.busyID, english)
        XCTAssertEqual(models.received, Int64(chunk.count))

        models.onboardingLanguage = .chinese
        XCTAssertTrue(models.confirmOnboardingLanguage())
        XCTAssertNil(models.onboardingLanguage)
        XCTAssertEqual(try fixture.library.dictationSettings().language, .chinese)
        XCTAssertEqual(fixture.library.resumingDownload(), chinese)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, chinese)
        XCTAssertEqual(models.partialDownloadIDs, [english, chinese])
        let reopened = fixture.launch(onboarding: false)
        XCTAssertEqual(reopened.busyID, chinese)
        try await waitForIdle(reopened)
        XCTAssertEqual(
            ModelDownloadFixture.requests.map { $0.value(forHTTPHeaderField: "Range") }, [nil, nil, "bytes=1-"])
    }

    func testUnconfirmedPrefetchFollowsANewSystemLanguageOnRelaunch() async throws {
        let fixture = try Fixture(language: "en", replies: [.init("a"), .init("", status: 503)])
        defer { fixture.close() }
        let models = fixture.launch()
        try await waitForIdle(models)
        XCTAssertEqual(fixture.library.resumingDownload(), LocalSpeechModel.parakeetEnglishQ4)
        let library = SpeechModelLibrary(
            home: fixture.home, hubCache: fixture.home.appending(path: "hub"), systemLanguages: ["zh-Hant"])
        let reopened = TranscriptionModels(library: library, session: fixture.session)
        reopened.prepareForLaunch(onboarding: true, defaults: fixture.defaults)
        XCTAssertEqual(reopened.dictation.language, .chinese)
        XCTAssertEqual(reopened.busyID, LocalSpeechModel.qwen17Q4)
        try await waitForIdle(reopened)
        XCTAssertEqual(library.resumingDownload(), LocalSpeechModel.qwen17Q4)
        XCTAssertEqual(reopened.partialDownloadIDs, [LocalSpeechModel.parakeetEnglishQ4])
    }

    func testUnreadableSettingsDoNotGetReplacedWhenConfirmingALanguage() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let url = fixture.library.dictationURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data("unreadable".utf8)
        try damaged.write(to: url)
        let models = fixture.launch()
        models.onboardingLanguage = .english
        XCTAssertFalse(models.confirmOnboardingLanguage())
        XCTAssertEqual(try Data(contentsOf: url), damaged)
        XCTAssertNotNil(models.dictationSettingsError)
        XCTAssertNil(models.busyID)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testReturningToLanguageStepCanReplaceOrCancelAQueuedSwitch() async throws {
        for cancel in [false, true] {
            let fixture = try Fixture()
            defer { fixture.close() }
            let models = fixture.launch()
            models.onboardingLanguage = .english
            XCTAssertTrue(models.confirmOnboardingLanguage())
            models.onboardingLanguage = .chinese
            XCTAssertTrue(models.confirmOnboardingLanguage())
            if cancel { models.cancel() }
            try await waitForIdle(models)
            XCTAssertEqual(models.dictation.language, .chinese)
            XCTAssertEqual(fixture.library.resumingDownload(), cancel ? nil : LocalSpeechModel.qwen17Q4)
            XCTAssertEqual(ModelDownloadFixture.requests.count, cancel ? 0 : 1)
        }
    }

    func testSwitchToEnglishAfterChineseSpeechStillInstallsAndResumesParakeet() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let qwen = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first)
        try recordInventory(qwen, in: fixture)
        try fixture.library.save(.init(model: qwen))
        let models = fixture.launch(onboarding: false)
        models.startSetup()
        XCTAssertEqual(models.busyID, models.polishPickerModel?.id)
        models.onboardingLanguage = .english
        XCTAssertTrue(models.confirmOnboardingLanguage())
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, LocalSpeechModel.parakeetEnglishQ4)
        XCTAssertEqual(models.selectionID, qwen.id)
        XCTAssertEqual(models.polishPickerModel?.id, "s1-mini-q4_k_m")
        let reopened = fixture.launch()
        XCTAssertEqual(reopened.busyID, LocalSpeechModel.parakeetEnglishQ4)
        try await waitForIdle(reopened)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 2)
    }

    func testLanguageSwitchDoesNotTakeOverAnotherAppsResumeMarker() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let models = fixture.launch()
        let other = LocalSpeechModel.qwen06Q4
        XCTAssertTrue(try fixture.library.saveResumingDownload(other, replacing: LocalSpeechModel.qwen17Q4))
        models.onboardingLanguage = .english
        XCTAssertTrue(models.confirmOnboardingLanguage())
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, LocalSpeechModel.parakeetEnglishQ4)
        XCTAssertEqual(fixture.library.resumingDownload(), other)
        XCTAssertNil(fixture.launch().busyID)
    }

    func testAutomaticSpeechStartsOnceAndResumesAfterLeavingSetup() async throws {
        let fixture = try Fixture(language: "en-US", replies: [.init("a"), .init("", status: 503)])
        defer { fixture.close() }
        let models = fixture.launch()
        let id = try XCTUnwrap(DictationLanguage.recommendedASR(for: "en"))
        XCTAssertEqual(models.busyID, id)
        XCTAssertEqual(models.setupStatus, .downloading(0))
        try await waitForIdle(models)
        XCTAssertEqual(models.setupStatus, .failed)
        XCTAssertEqual(models.partialDownloadIDs, [id])
        XCTAssertNil(models.selectionID)
        XCTAssertEqual(fixture.library.resumingDownload(), id)
        // Earlier first-run downloads store only the model ID.
        fixture.defaults.set(id, forKey: "openhoot.onboardingDownload")
        models.prepareForLaunch(onboarding: true, defaults: fixture.defaults)
        XCTAssertNil(models.busyID)

        let reopened = fixture.launch(onboarding: false)
        XCTAssertEqual(reopened.busyID, id)
        try await waitForIdle(reopened)
        XCTAssertEqual(reopened.setupStatus, .failed)
        XCTAssertEqual(ModelDownloadFixture.requests.map { $0.value(forHTTPHeaderField: "Range") }, [nil, "bytes=1-"])
        reopened.discardPartialDownload(try XCTUnwrap(reopened.setupModel))
        try await waitForIdle(reopened)
        XCTAssertNil(fixture.library.resumingDownload())
        XCTAssertNil(fixture.launch().busyID)
    }

    func testResetWithPartialFilesWaitsForAManualChoice() async throws {
        let fixture = try Fixture(language: "en", replies: [.init("a"), .init("", status: 503)])
        defer { fixture.close() }
        let initial = fixture.launch()
        try await waitForIdle(initial)
        let speech = try XCTUnwrap(initial.setupModel)
        XCTAssertEqual(initial.partialDownloadIDs, [speech.id])

        fixture.defaults.removePersistentDomain(forName: fixture.name)
        XCTAssertTrue(try fixture.library.saveResumingDownload(nil, replacing: speech.id))
        let reset = fixture.launch()
        XCTAssertNil(reset.busyID)
        XCTAssertEqual(reset.partialDownloadIDs, [speech.id])
        XCTAssertNil(fixture.library.resumingDownload())
        reset.install(speech, use: true)
        try await waitForIdle(reset)
        XCTAssertEqual(ModelDownloadFixture.requests.map { $0.value(forHTTPHeaderField: "Range") }, [nil, "bytes=1-"])
    }

    func testCancelSurvivesRelaunchAndExplicitRetryCanRestartImmediately() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let models = fixture.launch()
        let speech = try XCTUnwrap(DictationLanguage.recommendedASR(for: "zh"))
        XCTAssertEqual(models.busyID, speech)
        models.cancel()
        try await waitForIdle(models)
        XCTAssertNil(fixture.library.resumingDownload())
        XCTAssertEqual(models.setupStatus, .missing)
        let reopened = fixture.launch()
        XCTAssertNil(reopened.busyID)
        reopened.startSetup()
        XCTAssertEqual(reopened.busyID, speech)
        try await waitForIdle(reopened)
        XCTAssertEqual(reopened.failedID, speech)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 1)
        XCTAssertNil(reopened.selectionID)
    }

    private func recordInventory(_ speech: LocalSpeechModel, in fixture: Fixture) throws {
        let directory = fixture.library.directory(for: speech)
        // A sparse file has the expected size and installation record but fails verification.
        for file in speech.files {
            let url = directory.appending(path: file.name)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(file.bytes))
            try handle.close()
        }
        try ModelInstallation.record(speech, in: directory)
    }

    func testEnglishSetupPrefersAndResumesParakeetWithAMultilingualCache() async throws {
        let fixture = try Fixture(language: "en-US", replies: [.init("a"), .init("", status: 503)])
        defer { fixture.close() }
        let qwen = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first)
        XCTAssertTrue(qwen.supports("en"))
        try recordInventory(qwen, in: fixture)
        let models = fixture.launch()
        let speech = LocalSpeechModel.parakeetEnglishQ4
        XCTAssertEqual(models.busyID, speech)
        XCTAssertEqual(models.speechPickerModel?.id, speech)
        XCTAssertTrue(models.confirmOnboardingLanguage())
        try await waitForIdle(models)
        XCTAssertEqual(models.setupStatus, .failed)
        XCTAssertEqual(models.setupModel?.id, speech)
        XCTAssertEqual(fixture.library.resumingDownload(), speech)

        let reopened = fixture.launch(onboarding: false)
        XCTAssertEqual(reopened.busyID, speech)
        try await waitForIdle(reopened)
        XCTAssertEqual(ModelDownloadFixture.requests.map { $0.value(forHTTPHeaderField: "Range") }, [nil, "bytes=1-"])
    }

    func testEnglishOnlyCacheDoesNotBlockTheChineseRecommendation() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let english = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        XCTAssertFalse(english.supports("zh"))
        try recordInventory(english, in: fixture)
        let models = fixture.launch()
        let chinese = try XCTUnwrap(DictationLanguage.recommendedASR(for: "zh"))
        XCTAssertNotNil(models.installed[english.id])
        XCTAssertEqual(models.setupModel?.id, chinese)
        XCTAssertEqual(models.busyID, chinese)
        XCTAssertEqual(models.received, 0)
        models.cancel()
        try await waitForIdle(models)
        XCTAssertNil(models.selectionID)
        XCTAssertEqual(models.dictation.language, .chinese)
    }

    func testChineseSetupPrefersQwen17ToCachedModelsOrAnInterruptedQwen06Request() async throws {
        let alternative = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-zh-gguf" })
        for cached in [LocalSpeechModel.qwen06Q4, alternative.id, nil] {
            let fixture = try Fixture(replies: [.init("", status: 503)])
            defer { fixture.close() }
            if let cached {
                let old = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == cached })
                try recordInventory(old, in: fixture)
            } else {
                fixture.defaults.set(LocalSpeechModel.qwen06Q4, forKey: "openhoot.onboardingDownload")
                try fixture.library.saveResumingDownload(LocalSpeechModel.qwen06Q4)
            }
            let models = fixture.launch()
            XCTAssertEqual(models.busyID, LocalSpeechModel.qwen17Q4)
            XCTAssertEqual(models.speechPickerModel?.id, LocalSpeechModel.qwen17Q4)
            XCTAssertEqual(models.polishPickerModel?.id, "utter-polish-0.6b-q8_0")
            try await waitForIdle(models)
            XCTAssertEqual(fixture.library.resumingDownload(), LocalSpeechModel.qwen17Q4)
            XCTAssertEqual(
                ModelDownloadFixture.requests.map { $0.url?.lastPathComponent }, ["Qwen3-ASR-1.7B-Q4_K_M.gguf"])
        }
    }

    func testChineseUpgradeKeepsThePriorDefaultAlongsideAnotherAssistantModel() async throws {
        let fixture = try Fixture(replies: [.init("", status: 503)])
        defer { fixture.close() }
        let old = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == LocalSpeechModel.qwen06Q4 })
        let assistant = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-zh-gguf" })
        for model in [old, assistant] { try recordInventory(model, in: fixture) }
        var selection = SpeechModelLibrary.Selection(model: assistant)
        selection.dictationModels["zh"] = assistant.id
        try fixture.library.save(selection)
        XCTAssertEqual(fixture.launch(onboarding: false).dictationRecognizer?.id, assistant.id)
        _ = try fixture.library.selectAutomaticModels(for: .chinese)
        let models = fixture.launch(onboarding: false)
        XCTAssertEqual(models.busyID, LocalSpeechModel.qwen17Q4)
        XCTAssertEqual(models.dictationRecognizer?.id, old.id)
        try await waitForIdle(models)
        XCTAssertEqual(models.dictationRecognizer?.id, old.id)
        XCTAssertEqual(try fixture.library.selection().model?.id, assistant.id)
        XCTAssertEqual(fixture.launch(onboarding: false).dictationRecognizer?.id, old.id)
    }

    func testChineseUpgradeResumesInterruptedBytesOnlyOnce() async throws {
        let fixture = try Fixture(replies: [.init("a"), .init("b")])
        defer { fixture.close() }
        let old = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == LocalSpeechModel.qwen06Q4 })
        try recordInventory(old, in: fixture)
        try fixture.library.save(.init(model: old))
        for _ in 0..<2 {
            let models = fixture.launch(onboarding: false)
            XCTAssertEqual(models.busyID, LocalSpeechModel.qwen17Q4)
            try await waitForIdle(models)
            XCTAssertEqual(models.partialDownloadIDs, [LocalSpeechModel.qwen17Q4])
            XCTAssertEqual(models.dictationRecognizer?.id, old.id)
        }
        XCTAssertNil(fixture.launch(onboarding: false).busyID)
        XCTAssertEqual(ModelDownloadFixture.requests.map { $0.value(forHTTPHeaderField: "Range") }, [nil, "bytes=1-"])
    }

    func testChineseUpgradeKeepsDictationAvailableAndDoesNotRetryAFailureAtLaunch() async throws {
        let fixture = try Fixture(language: "en-US", replies: [.init("", status: 503)])
        defer { fixture.close() }
        let old = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == LocalSpeechModel.qwen06Q4 })
        try recordInventory(old, in: fixture)
        let selection = SpeechModelLibrary.Selection(model: old, prefersGPUAcceleration: false)
        try fixture.library.save(selection)
        var settings = DictationSettings()
        settings.language = .chinese
        settings.polish = .off
        try fixture.library.saveDictation(settings)
        let models = fixture.launch(onboarding: false)
        XCTAssertEqual(models.busyID, LocalSpeechModel.qwen17Q4)
        XCTAssertEqual(models.dictationRecognizer?.id, old.id)
        XCTAssertNil(models.captureNotice(forDictation: true))
        XCTAssertNil(fixture.library.resumingDownload())
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, LocalSpeechModel.qwen17Q4)
        XCTAssertEqual(models.dictationRecognizer?.id, old.id)
        XCTAssertNil(models.captureNotice(forDictation: true))
        XCTAssertEqual(try fixture.library.selection(), selection)
        XCTAssertEqual(try fixture.library.dictationSettings(), settings)
        XCTAssertNil(fixture.launch(onboarding: false).busyID)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 1)
    }

    func testDiscardingInterruptedChineseUpgradeWithdrawsTheRetry() async throws {
        let fixture = try Fixture(replies: [.init("a")])
        defer { fixture.close() }
        let old = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == LocalSpeechModel.qwen06Q4 })
        try recordInventory(old, in: fixture)
        try fixture.library.save(.init(model: old))
        let models = fixture.launch(onboarding: false)
        try await waitForIdle(models)
        let target = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == LocalSpeechModel.qwen17Q4 })
        XCTAssertTrue(models.partialDownloadIDs.contains(target.id))
        models.discardPartialDownload(target)
        try await waitForIdle(models)
        XCTAssertTrue(models.partialDownloadIDs.isEmpty)
        XCTAssertNil(fixture.launch(onboarding: false).busyID)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 1)
    }

    func testChineseUpgradeIsCancellableAndLeavesAnExplicitChoiceOrAnotherTransferAlone() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let old = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == LocalSpeechModel.qwen06Q4 })
        try recordInventory(old, in: fixture)
        var selection = SpeechModelLibrary.Selection(model: old)
        selection.dictationModels["zh"] = old.id
        try fixture.library.save(selection)
        XCTAssertNil(fixture.launch(onboarding: false).busyID)
        selection.dictationModels = [:]
        try fixture.library.save(selection)
        for language in [DictationLanguage.english, .model] {
            var settings = DictationSettings()
            settings.language = language
            try fixture.library.saveDictation(settings)
            XCTAssertNil(fixture.launch(onboarding: false).busyID)
        }
        try fixture.library.saveDictation(DictationSettings())
        let other = "utter-polish-0.6b-q8_0"
        try fixture.library.saveResumingDownload(other)
        XCTAssertNil(fixture.launch(onboarding: false).busyID)
        XCTAssertTrue(try fixture.library.saveResumingDownload(nil, replacing: other))
        let models = fixture.launch(onboarding: false)
        XCTAssertEqual(models.busyID, LocalSpeechModel.qwen17Q4)
        models.cancel()
        try await waitForIdle(models)
        XCTAssertNil(models.failedID)
        XCTAssertNil(fixture.launch(onboarding: false).busyID)
        XCTAssertEqual(try fixture.library.selection(), selection)
        XCTAssertNil(fixture.library.resumingDownload())
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testCachedEnglishRecommendationIsVerifiedWithoutDownloading() async throws {
        let fixture = try Fixture(language: "en-US")
        defer { fixture.close() }
        let speech = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        try recordInventory(speech, in: fixture)
        let inventory = TranscriptionModels(library: fixture.library, session: fixture.session)
        XCTAssertEqual(inventory.setupStatus, .downloaded)
        inventory.prepareForLaunch(onboarding: true, defaults: fixture.defaults)
        XCTAssertEqual(inventory.busyID, speech.id)
        XCTAssertEqual(inventory.setupStatus, .downloading(nil))
        inventory.cancel()
        try await waitForIdle(inventory)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testSavedSpeechMustVerifyBeforeStartingPolish() async throws {
        let fixture = try Fixture(language: "en-US")
        defer { fixture.close() }
        let speech = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        try recordInventory(speech, in: fixture)
        try fixture.library.save(.init(model: speech, prefersGPUAcceleration: false))
        let models = fixture.launch()
        XCTAssertEqual(models.busyID, speech.id)
        XCTAssertEqual(models.setupStatus, .downloading(nil))
        XCTAssertEqual(models.speechPickerDescription, L10n.text("正在校验语音模型…", "Verifying speech model…"))
        XCTAssertEqual(models.speechPickerDescription, models.dictationStatus)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, speech.id)
        XCTAssertNotEqual(models.setupStatus, .ready)
        XCTAssertFalse(models.isInUse(speech))
        XCTAssertEqual(models.selectionID, speech.id)
        XCTAssertFalse(try fixture.library.selection().prefersGPUAcceleration)
        XCTAssertNil(fixture.library.resumingDownload())
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testInterruptedRepairResumesDespiteTheOldInstallationRecord() async throws {
        let fixture = try Fixture(language: "en", replies: [.init("a"), .init("", status: 503)])
        defer { fixture.close() }
        let speech = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        try recordInventory(speech, in: fixture)
        try fixture.library.save(.init(model: speech))
        let models = fixture.launch()
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, speech.id)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
        models.startSetup()
        try await waitForIdle(models)
        XCTAssertEqual(fixture.library.resumingDownload(), speech.id)
        XCTAssertTrue(models.partialDownloadIDs.contains(speech.id))

        let reopened = fixture.launch(onboarding: false)
        try await waitForIdle(reopened)
        XCTAssertEqual(reopened.failedID, speech.id)
        XCTAssertEqual(reopened.setupStatus, .failed)
        XCTAssertEqual(ModelDownloadFixture.requests.map { $0.value(forHTTPHeaderField: "Range") }, [nil, "bytes=1-"])
        XCTAssertEqual(Set(ModelDownloadFixture.requests.map(\.url)).count, 1)
        XCTAssertEqual(fixture.library.resumingDownload(), speech.id)
    }

    func testMissingSavedModelResumesOnlyUntilSelectionChanges() async throws {
        let fixture = try Fixture(language: "en", replies: [.init("a"), .init("", status: 503)])
        defer { fixture.close() }
        func saveMissing(_ model: LocalSpeechModel) throws {
            try recordInventory(model, in: fixture)
            try fixture.library.save(.init(model: model))
            try FileManager.default.moveItem(
                at: fixture.library.directory(for: model), to: fixture.home.appending(path: model.id))
        }
        let speech = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        try saveMissing(speech)
        let models = fixture.launch(onboarding: false)
        await models.checkSelection()
        XCTAssertNil(models.dictationRecognizer)
        XCTAssertEqual(models.failedID, speech.id)
        models.startSetup()
        try await waitForIdle(models)
        XCTAssertEqual(fixture.library.resumingDownload(), speech.id)
        let reopened = fixture.launch(onboarding: false)
        try await waitForIdle(reopened)
        XCTAssertEqual(reopened.failedID, speech.id)
        XCTAssertEqual(ModelDownloadFixture.requests.map { $0.value(forHTTPHeaderField: "Range") }, [nil, "bytes=1-"])
        XCTAssertEqual(fixture.library.resumingDownload(), speech.id)

        let replacement = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        try saveMissing(replacement)
        let changed = fixture.launch(onboarding: false)
        XCTAssertEqual(changed.selectionID, replacement.id)
        XCTAssertNil(changed.busyID)
        XCTAssertNil(fixture.library.resumingDownload())
        XCTAssertEqual(ModelDownloadFixture.requests.count, 2)
    }

    func testMissingDictationRepairFollowsTheCurrentLanguageChoice() async throws {
        let fixture = try Fixture(language: "en", replies: [.init("a"), .init("", status: 503)])
        defer { fixture.close() }
        let speech = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        let assistant = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-zh-gguf" })
        for model in [speech, assistant] { try recordInventory(model, in: fixture) }
        var saved = SpeechModelLibrary.Selection(model: assistant)
        saved.dictationModels = ["en": speech.id, "zh": assistant.id]
        try fixture.library.save(saved)
        let models = fixture.launch(onboarding: false)
        await models.checkSelection()
        XCTAssertEqual(models.failedID, speech.id)
        models.startSetup()
        try await waitForIdle(models)
        try FileManager.default.moveItem(
            at: fixture.library.directory(for: speech), to: fixture.home.appending(path: "offline"))

        let reopened = fixture.launch(onboarding: false)
        XCTAssertNil(reopened.dictationRecognizer)
        XCTAssertEqual(reopened.busyID, speech.id)
        try await waitForIdle(reopened)
        XCTAssertEqual(ModelDownloadFixture.requests.map { $0.value(forHTTPHeaderField: "Range") }, [nil, "bytes=1-"])
        XCTAssertEqual(try fixture.library.selection(), saved)
        await reopened.checkSelection()
        XCTAssertEqual(reopened.failedID, speech.id)
        XCTAssertEqual(fixture.library.resumingDownload(), speech.id)

        saved.dictationModels["en"] = DictationLanguage.recommendedASR(for: "en")
        try fixture.library.save(saved)
        let changed = fixture.launch(onboarding: false)
        XCTAssertNil(changed.busyID)
        XCTAssertNil(fixture.library.resumingDownload())
        XCTAssertEqual(ModelDownloadFixture.requests.count, 2)
    }

    func testCancellationReportsAnUnreadableMarkerAndWithdrawsTheLocalRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let models = fixture.launch()
        let marker = fixture.library.root.appending(path: "resuming-download")
        let invalid = Data([0xff, 0x80])
        try invalid.write(to: marker)
        models.cancel()
        try await waitForIdle(models)
        XCTAssertNotNil(models.error)
        XCTAssertEqual(try Data(contentsOf: marker), invalid)
        XCTAssertNil(fixture.defaults.object(forKey: "openhoot.onboardingDownload"))
        XCTAssertNil(fixture.launch().busyID)
    }

    func testPolishResumeRechecksSpeechAndAnInstallationRecordAloneIsNotReady() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let speech = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-zh-gguf" })
        try recordInventory(speech, in: fixture)
        try fixture.library.save(.init(model: speech, prefersGPUAcceleration: false))
        let models = fixture.launch(onboarding: false)
        XCTAssertNil(models.busyID)
        models.startSetup()
        let polish = try XCTUnwrap(DictationSettings.rankedPolish(for: "zh").first)
        XCTAssertEqual(models.busyID, polish.id)
        XCTAssertEqual(models.setupStatus, .verificationPending)
        XCTAssertEqual(models.badgeStatus, .verificationPending)
        XCTAssertEqual(models.speechPickerDescription, models.dictationStatus)
        XCTAssertEqual(
            models.dictationStatus, L10n.text("已选择模型，语音识别待校验", "Models selected. Speech verification pending."))
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, polish.id)
        models.setPolishMode(.recommended)
        XCTAssertEqual(models.failedID, polish.id)
        XCTAssertNotNil(models.error)
        XCTAssertEqual(models.setupStatus, .verificationPending)
        XCTAssertEqual(models.badgeStatus, .verificationPending)
        XCTAssertEqual(fixture.library.resumingDownload(), polish.id)
        let next = fixture.launch(onboarding: false)
        XCTAssertEqual(next.busyID, speech.id)
        try await waitForIdle(next)
        XCTAssertEqual(next.failedID, speech.id)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 1)
        let checking = fixture.launch(onboarding: false)
        XCTAssertEqual(checking.busyID, speech.id)
        checking.cancel()
        try await waitForIdle(checking)
        XCTAssertNil(fixture.library.resumingDownload())
        next.setDictation { $0.polish = .off }
        let reopened = fixture.launch(onboarding: false)
        XCTAssertNil(fixture.library.resumingDownload())
        XCTAssertNil(reopened.busyID)
        XCTAssertEqual(reopened.selectionID, speech.id)
        XCTAssertFalse(try fixture.library.selection().prefersGPUAcceleration)
        let other = try XCTUnwrap(reopened.rankedSpeechModels.first { $0.id != speech.id && $0.isDownloadable })
        reopened.choose(other)
        XCTAssertEqual(reopened.badgeStatus, .downloading(0))
        XCTAssertEqual(reopened.setupStatus, .verificationPending)
        reopened.cancel()
        try await waitForIdle(reopened)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 1)
    }

    func testOrdinaryLaunchAndOldResumeMarkersNeverStartDownloads() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        XCTAssertNil(fixture.launch(onboarding: false).busyID)
        let speech = try XCTUnwrap(DictationLanguage.recommendedASR(for: "zh"))
        try fixture.library.saveResumingDownload(speech)
        XCTAssertNil(fixture.launch(onboarding: false).busyID)
        XCTAssertNil(fixture.launch().busyID)
        XCTAssertNil(fixture.launch().busyID)
        XCTAssertEqual(fixture.library.resumingDownload(), speech)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testChangingLanguageOrChoosingAnotherVariantStopsTheOldRetry() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let models = fixture.launch()
        try await waitForIdle(models)
        models.setDictation { $0.language = .english }
        XCTAssertNil(fixture.library.resumingDownload())
        XCTAssertEqual(models.setupStatus, .missing)
        XCTAssertEqual(models.setupModel?.id, DictationLanguage.recommendedASR(for: "en"))
        models.startSetup()
        try await waitForIdle(models)
        let other = try XCTUnwrap(models.rankedSpeechModels.first { $0.id != models.failedID && $0.isDownloadable })
        models.choose(other)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, other.id)
        XCTAssertNil(fixture.library.resumingDownload())
        XCTAssertNil(fixture.launch().busyID)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 3)
    }

    func testUnavailableSelectionRequiresAChoiceInsteadOfAnAutomaticReplacement() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let directory = fixture.home.appending(path: "models/transcription")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let selection = directory.appending(path: "selection.json")
        let original = Data(#"{"model":"retired-model"}"#.utf8)
        try original.write(to: selection)
        let models = fixture.launch()
        XCTAssertNil(models.busyID)
        XCTAssertEqual(models.setupStatus, .unavailable)
        XCTAssertEqual(try Data(contentsOf: selection), original)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }
}
