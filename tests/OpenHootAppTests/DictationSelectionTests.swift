import CryptoKit
import OpenHootInterface
import XCTest

@testable import OpenHootDesktop
@testable import OpenHootModelLibrary
@testable import OpenHootViews

@MainActor
final class DictationSelectionTests: ModelSettingsTestCase {
    private let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var library: SpeechModelLibrary {
        SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"), systemLanguages: ["en-US"])
    }

    override func tearDown() async throws {
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    func testFirstChoiceAndSwitchSelectBothModelsWithoutDownloading() async throws {
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        XCTAssertEqual(models.dictation.language, .english)
        for (language, speech, polish) in [
            (DictationLanguage.chinese, "qwen3-asr-1.7b-gguf-q4_k_m", "utter-polish-0.6b-q8_0"),
            (.english, "parakeet-unified-en-0.6b-gguf-q4_k_m", "s1-mini-q4_k_m"),
        ] {
            models.selectDictationLanguage(language)
            await models.checkSelection()
            XCTAssertNil(models.error)
            XCTAssertFalse(models.isCustomSelection)
            let pair = try selectedPair(models)
            XCTAssertEqual(pair.speech.id, speech)
            XCTAssertEqual(pair.polish.id, polish)
            XCTAssertEqual(models.setupDownloadBytes, pair.speech.bytes + pair.polish.bytes)
            XCTAssertEqual(models.setupModel?.id, speech)
            XCTAssertNil(models.dictationRecognizer)
            XCTAssertNotNil(models.captureNotice(forDictation: true))
            XCTAssertEqual(
                models.dictationStatus, L10n.text("已选择模型，下载后即可开始语音输入", "Models selected. Download to start dictating."))
            let reopened = TranscriptionModels(library: library, session: session)
            XCTAssertEqual(reopened.dictation.language, language)
            XCTAssertEqual(reopened.speechPickerModel?.id, speech)
            XCTAssertEqual(reopened.polishPickerModel?.id, polish)
            XCTAssertNil(reopened.selectionID)
        }
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testManualPairPersistsUntilRestoreOrReturningToTheLanguage() async throws {
        let recommended = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        let alternate = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        let polish = try XCTUnwrap(LocalSpeechModel.polishCatalog.first { $0.id == "qwen3.5-4b-q4_k_m" })
        let preferredPolish = try XCTUnwrap(DictationSettings.rankedPolish(for: "en").first)
        for model in [recommended, preferredPolish, alternate, polish] {
            try makeInventory(model, in: library.directory(for: model))
        }
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.setGPUAcceleration(false)
        let prompt = PolishPrompt(system: "Keep the language.", prefix: "")
        models.setDictation { $0.prompts[polish.id] = prompt }
        for changeLanguage in [false, true] {
            for model in [alternate, polish] {
                let local = fixture(for: model)
                let directory = library.directory(for: local)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data("abc".utf8).write(to: directory.appending(path: local.files[0].name))
                try ModelInstallation.record(local, in: directory)
                models.choose(local)
                try await finish(models)
                XCTAssertTrue(models.isCustomSelection)
            }
            let reopened = TranscriptionModels(library: library)
            XCTAssertTrue(reopened.isCustomSelection)
            XCTAssertEqual(reopened.dictationRecognizer?.id, alternate.id)
            XCTAssertEqual(reopened.polishPickerModel?.id, polish.id)
            if changeLanguage {
                reopened.selectDictationLanguage(.chinese)
                XCTAssertEqual(reopened.speechPickerModel?.id, DictationLanguage.recommendedASR(for: "zh"))
                XCTAssertEqual(reopened.polishPickerModel?.id, polish.id, "Reuse compatible installed polish.")
                XCTAssertEqual(reopened.setupDownloadBytes, reopened.speechPickerModel?.bytes)
                reopened.selectDictationLanguage(.english)
            } else {
                reopened.restoreAutomaticSelection()
            }
            XCTAssertNil(reopened.error)
            XCTAssertFalse(reopened.isCustomSelection)
            XCTAssertEqual(reopened.dictationRecognizer?.id, recommended.id)
            XCTAssertEqual(reopened.polishPickerModel?.id, preferredPolish.id)
            XCTAssertEqual(reopened.dictation.polish, .recommended)
            XCTAssertNil(reopened.setupDownloadBytes)
            let saved = try library.selection()
            XCTAssertNil(saved.dictationModels["en"])
            XCTAssertEqual(saved.model?.id, alternate.id, "Do not replace the Voice Assistant model.")
            XCTAssertFalse(saved.prefersGPUAcceleration)
            XCTAssertEqual(try library.dictationSettings().prompts[polish.id], prompt)
            XCTAssertFalse(TranscriptionModels(library: library).isCustomSelection)
            models.refresh()
        }
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testModelDefaultReturnsToLastChosenLanguageOnRestore() throws {
        let models = TranscriptionModels(library: library)
        models.selectDictationLanguage(.english)
        models.selectDictationLanguage(.model)
        XCTAssertTrue(models.isCustomSelection)
        let reopened = TranscriptionModels(library: library)
        reopened.restoreAutomaticSelection()
        XCTAssertEqual(reopened.dictation.language, .english)
        XCTAssertEqual(reopened.polishPickerModel?.id, "s1-mini-q4_k_m")
        XCTAssertFalse(reopened.isCustomSelection)
    }

    func testIncompatibleAssistantDoesNotBlockTheNewPairOrStartAnOldRetry() async throws {
        let english = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        try makeInventory(english, in: library.directory(for: english))
        try library.save(.init(model: english))
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let session = ModelDownloadFixture.session([.init("", status: 503)])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.prepareForLaunch(onboarding: false, defaults: defaults)
        models.selectDictationLanguage(.chinese)
        await models.checkSelection()
        XCTAssertNil(models.error)
        let pair = try selectedPair(models)
        XCTAssertEqual(models.setupDownloadBytes, pair.speech.bytes + pair.polish.bytes)
        models.startSetup()
        XCTAssertEqual(models.busyID, pair.speech.id)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, pair.speech.id)
        XCTAssertEqual(library.resumingDownload(), pair.speech.id)
        models.selectDictationLanguage(.english)
        XCTAssertNil(models.failedID)
        XCTAssertNil(library.resumingDownload())
        XCTAssertEqual(models.dictationRecognizer?.id, english.id)
        XCTAssertEqual(models.setupDownloadBytes, models.polishPickerModel?.bytes)
        XCTAssertEqual(ModelDownloadFixture.requests.count, 1)
    }

    func testAutomaticSetupDoesNotPinSpeechAndUnverifiedOrRejectedFilesAreNotReady() async throws {
        let speech = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        let session = ModelDownloadFixture.session([.init("abc")])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.setPolishMode(.off)
        models.installForSetup(fixture(for: speech))
        try await finish(models)
        XCTAssertNil(try library.selection().dictationModels["en"])
        try makeInventory(speech, in: library.directory(for: speech))
        models.refresh()
        models.restoreAutomaticSelection()
        XCTAssertFalse(models.isCustomSelection)
        XCTAssertEqual(models.dictationRecognizer?.id, speech.id)
        XCTAssertEqual(
            models.dictationStatus, L10n.text("已选择模型，语音识别待校验", "Models selected. Speech verification pending."))
        XCTAssertEqual(models.speechPickerDescription, models.dictationStatus)
        await models.checkSelection()
        XCTAssertEqual(models.failedID, speech.id)
        XCTAssertNotNil(models.captureNotice(forDictation: true))
        XCTAssertEqual(models.dictationStatus, models.speechPickerDescription)
    }

    func testUnreadableResetOffersSettingsRecoveryAndKeepsAssistantAvailable() async throws {
        try await checkSettingsRecovery(reset: true)
    }

    func testUnreadableSettingsWithoutResetDoNotOfferAnUnrelatedLanguageDownload() async throws {
        try await checkSettingsRecovery(reset: false)
    }

    private func checkSettingsRecovery(reset: Bool) async throws {
        let assistant = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        XCTAssertFalse(assistant.supports("zh"))
        try makeInventory(assistant, in: library.directory(for: assistant))
        var selected = SpeechModelLibrary.Selection(model: assistant)
        if reset { selected.dictationModels["en"] = assistant.id }
        try library.save(selected)
        _ = try library.selectAutomaticModels(for: .english)
        let settings = try Data(contentsOf: library.dictationURL)
        let damaged = Data("{".utf8)
        try damaged.write(to: library.dictationURL, options: .atomic)
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        models.prepareForLaunch(onboarding: true, defaults: defaults)
        XCTAssertNil(models.busyID)
        XCTAssertEqual(try library.selection().resetError != nil, reset)
        XCTAssertNotNil(models.dictationSettingsError)
        await models.checkSelection()
        let notice = try XCTUnwrap(models.captureNotice(forDictation: true))
        XCTAssertEqual(notice.action, AppText("查看设置", "View settings"))
        XCTAssertEqual(models.dictationSettingsToRecover, library.dictationURL)
        XCTAssertEqual(models.dictationSummary, notice.message.text)
        XCTAssertEqual(models.speechPickerDescription, notice.message.text)
        XCTAssertEqual(models.setupStatus, .settingsUnavailable)
        XCTAssertEqual(models.badgeStatus, .settingsUnavailable)
        XCTAssertNil(models.setupDownloadBytes)
        XCTAssertNil(models.speechPickerModel)
        XCTAssertNil(models.polishPickerModel)
        XCTAssertNil(models.captureNotice(forDictation: false))
        models.startSetup()
        XCTAssertNil(models.busyID)
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
        XCTAssertEqual(try Data(contentsOf: library.dictationURL), damaged)

        try settings.write(to: library.dictationURL, options: .atomic)
        models.refresh()
        XCTAssertNil(models.error)
        XCTAssertNil(models.dictationSettingsToRecover)
        XCTAssertNil(models.dictationSettingsError)
        XCTAssertEqual(models.dictation.language, .english)
        XCTAssertNil(models.captureNotice(forDictation: false))
        XCTAssertEqual(models.dictationRecognizer?.id, assistant.id)
        XCTAssertEqual(models.setupStatus, .verificationPending)
    }

    func testSettingsFailureKeepsVerifiedRawSpeechAvailableUntilReload() async throws {
        let speech = try verifiedFixture(
            XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-zh-gguf" }))
        let models = TranscriptionModels(library: library)
        models.use(speech)
        try await finish(models)
        let original = try Data(contentsOf: library.dictationURL)
        try Data("{".utf8).write(to: library.dictationURL, options: .atomic)
        models.selectDictationLanguage(.english)
        XCTAssertNotNil(models.dictationSettingsError)
        XCTAssertNil(models.setupDownloadBytes)
        XCTAssertNil(models.captureNotice(forDictation: true))
        XCTAssertNil(models.captureNotice(forDictation: false))
        XCTAssertEqual(models.setupStatus, .ready)
        XCTAssertEqual(models.badgeStatus, .ready)
        try original.write(to: library.dictationURL, options: .atomic)
        models.refresh()
        XCTAssertNil(models.dictationSettingsError)
        XCTAssertNil(models.error)
        XCTAssertEqual(models.dictation.language, .chinese)
        XCTAssertTrue(models.isCustomSelection)
    }

    func testRestoreClearsOnlyCurrentOverridesWhileAssistantFilesAreOffline() async throws {
        let model = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first)
        let directory = library.directory(for: model)
        try makeInventory(model, in: directory)
        var selection = SpeechModelLibrary.Selection(model: model)
        selection.dictationModels = ["en": model.id, "zh": model.id]
        try library.save(selection)
        try FileManager.default.moveItem(at: directory, to: home.appending(path: "offline"))
        let models = TranscriptionModels(library: library)
        models.setPolishMode(.off)
        models.restoreAutomaticSelection()
        XCTAssertFalse(models.isCustomSelection)
        XCTAssertEqual(try library.selection().dictationModels, ["zh": model.id])
        XCTAssertEqual(try library.dictationSettings().polish, .recommended)
        XCTAssertEqual(models.speechPickerModel?.id, DictationLanguage.recommendedASR(for: "en"))
        let reopened = TranscriptionModels(library: library)
        await reopened.checkSelection()
        XCTAssertNil(reopened.error)
        XCTAssertEqual(reopened.setupModel?.id, reopened.speechPickerModel?.id)
        XCTAssertEqual(reopened.setupModel?.id, DictationLanguage.recommendedASR(for: "en"))
    }

    func testFailedManualChoiceCannotHijackAutomaticDownload() async throws {
        let session = ModelDownloadFixture.session([.init("", status: 503)])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.selectDictationLanguage(.chinese)
        let pair = try selectedPair(models)
        let other = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        models.choose(other)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, other.id)
        XCTAssertEqual(models.setupDownloadBytes, pair.speech.bytes + pair.polish.bytes)
        models.startSetup()
        XCTAssertEqual(models.busyID, pair.speech.id)
        models.cancel()
        try await waitForIdle(models)
        XCTAssertFalse(models.isCustomSelection)
        XCTAssertEqual(models.dictation.language, .chinese)
    }

    // Keep catalog paths and sizes so the real inventory discovers the two
    // sparse files. Only these fixtures accept the checksum of zeroes.
    private func verifiedFixture(_ source: LocalSpeechModel) throws -> LocalSpeechModel {
        let file = try XCTUnwrap(source.files.first)
        var digest = SHA256()
        let block = Data(count: 1024 * 1024)
        var remaining = Int(file.bytes)
        while remaining > 0 {
            digest.update(data: block.prefix(remaining))
            remaining -= block.count
        }
        let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
        let model = LocalSpeechModel(
            id: source.id, familyID: source.familyID, name: source.name, quantization: source.quantization,
            languages: source.languages, repository: source.repository, isDownloadable: source.isDownloadable,
            revision: source.revision, engine: source.engine, language: source.language, itn: source.itn,
            files: [.init(role: file.role, name: file.name, bytes: file.bytes, sha256: hash)], benchmark: nil,
            polish: source.polish)
        try makeInventory(model, in: library.directory(for: model))
        return model
    }

    func testRelaunchChecksTheUncachedFallbackBeforeReportingReadiness() async throws {
        let recommended = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        let alternate = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        // Both receipts are valid but both checksums are wrong. The alternate is
        // also the assistant model, so its rejection is observable independently.
        for model in [recommended, alternate] { try makeInventory(model, in: library.directory(for: model)) }
        var saved = SpeechModelLibrary.Selection(model: alternate)
        saved.dictationModels["en"] = alternate.id
        try library.save(saved)
        let models = TranscriptionModels(library: library)
        models.restoreAutomaticSelection()
        let reopened = TranscriptionModels(library: library)
        XCTAssertEqual(reopened.setupStatus, .verificationPending)
        XCTAssertNil(reopened.captureNotice(forDictation: false))
        await reopened.checkSelection()
        XCTAssertEqual(reopened.failedID, recommended.id)
        XCTAssertEqual(reopened.setupStatus, .failed)
        XCTAssertNotNil(reopened.captureNotice(forDictation: true))
        XCTAssertNotNil(reopened.captureNotice(forDictation: false))
        XCTAssertEqual(try library.selection().id, alternate.id)
    }

    func testRestoreReusesAVerifiedFallbackWhenTheRecommendationIsCorrupt() async throws {
        let recommended = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        let alternate = try verifiedFixture(
            XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" }))
        try makeInventory(recommended, in: library.directory(for: recommended))
        let session = ModelDownloadFixture.session([])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.use(alternate)
        try await finish(models)
        XCTAssertTrue(models.isCustomSelection)
        models.restoreAutomaticSelection()
        XCTAssertEqual(models.speechPickerModel?.id, recommended.id)
        XCTAssertEqual(models.badgeStatus, .verificationPending)
        XCTAssertEqual(models.setupStatus, .verificationPending)
        await models.checkSelection()
        XCTAssertNil(models.error)
        XCTAssertTrue(models.needsDownload(recommended))
        XCTAssertEqual(models.speechPickerModel?.id, alternate.id)
        XCTAssertEqual(models.dictationRecognizer?.id, alternate.id)
        XCTAssertNil(models.captureNotice(forDictation: true))
        XCTAssertEqual(models.badgeStatus, .ready)
        XCTAssertEqual(models.setupStatus, .ready)
        XCTAssertFalse(models.isCustomSelection)
        XCTAssertNil(try library.selection().dictationModels["en"])
        XCTAssertTrue(ModelDownloadFixture.requests.isEmpty)
    }

    func testVerifiedSpeechIsReadyBeforeOptionalPolishAndChangedWeightsLoseReadiness() async throws {
        let speech = try verifiedFixture(
            XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" }))
        let session = ModelDownloadFixture.session([.init("", status: 503)])
        defer { session.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: session)
        models.use(speech)
        try await finish(models)
        XCTAssertNil(models.captureNotice(forDictation: true))
        models.startSetup()
        XCTAssertEqual(models.busyID, models.polishPickerModel?.id)
        XCTAssertEqual(models.badgeStatus, .ready)
        XCTAssertEqual(models.setupStatus, .ready)
        try await waitForIdle(models)
        XCTAssertEqual(models.failedID, models.polishPickerModel?.id)
        XCTAssertEqual(models.badgeStatus, .ready)
        XCTAssertEqual(models.setupStatus, .ready)
        XCTAssertEqual(
            models.dictationStatus,
            L10n.text("语音输入已就绪，润色就绪前保留原文", "Dictation ready. You'll get the original text until polish is ready."))
        let polish = try verifiedFixture(XCTUnwrap(models.polishPickerModel))
        XCTAssertEqual(models.setupDownloadBytes, polish.bytes)
        models.use(polish)
        try await finish(models)
        models.restoreAutomaticSelection()
        XCTAssertEqual(models.dictationStatus, L10n.text("语音输入和润色已就绪", "Dictation and polish ready"))
        XCTAssertNil(models.setupDownloadBytes)
        let previous = models.selectionCheckID
        let writer = try FileHandle(forWritingTo: library.directory(for: polish).appending(path: polish.files[0].name))
        try writer.write(contentsOf: Data("bad".utf8))
        try writer.close()
        models.refresh()
        XCTAssertNotEqual(models.selectionCheckID, previous)
        XCTAssertNotEqual(models.dictationStatus, L10n.text("语音输入和润色已就绪", "Dictation and polish ready"))
    }
}
