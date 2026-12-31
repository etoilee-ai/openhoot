import CryptoKit
import Darwin
import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport
import XCTest
import os

@testable import OpenHootApplication
@testable import OpenHootKit
@testable import OpenHootLocalSpeech
@testable import OpenHootModelLibrary

final class LocalTranscriptionTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appending(path: "openhoot-asr-\(UUID())")
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    private var library: SpeechModelLibrary {
        SpeechModelLibrary(
            home: home, hubCache: home.appending(path: "hub"))
    }

    private func fixture(_ bytes: Data, secondPart: Data? = nil, id: String? = nil) -> LocalSpeechModel {
        func file(_ name: String, _ bytes: Data) -> LocalSpeechModel.File {
            .init(
                role: .model, name: name, bytes: Int64(bytes.count),
                sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        }
        var files = [file((id ?? "fixture") + ".gguf", bytes)]
        if let secondPart { files.append(file("part2.gguf", secondPart)) }
        return LocalSpeechModel(
            id: id ?? LocalSpeechModel.catalog[0].id, familyID: "fixture", name: "Fixture", quantization: "Q8_0",
            languages: ["zh"],
            repository: "example/fixture", isDownloadable: true, revision: "012345", engine: .transcribeCpp,
            language: "zh", itn: false, files: files, benchmark: nil)
    }

    private func recordingProvider(_ loads: ProviderCalls) -> LocalTranscriptionProvider {
        final class Weights: TranscriptionWeights {
            let requiresExclusiveSession = false
            func makeRecognizer() throws -> any LocalRecognizer { Recognizer() }
        }
        final class Recognizer: LocalRecognizer {
            let maxChunkSamples = 16_000
            func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String { "" }
        }
        return LocalTranscriptionProvider(library: library) { file, _ in
            loads.record(file.deletingPathExtension().lastPathComponent)
            return Weights()
        }
    }

    private func installSpeechFixture(_ model: LocalSpeechModel, _ data: Data) throws {
        let directory = library.directory(for: model)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: model.files[0].name))
        try ModelInstallation.record(model, in: directory)
    }

    func testWordReviewUsesTheOriginalClipThresholdAndRebasesRepeatedWordsAcrossParagraphs() throws {
        let threshold = 0.6391434499231643
        XCTAssertFalse(DictationRisk(score: threshold.nextDown, suspects: []).shouldReview)
        XCTAssertTrue(DictationRisk(score: threshold, suspects: []).shouldReview)
        let first = LocalRecognitionRisk(
            text: " 说ASR 啊", score: 0.42,
            positions: [.init(bytes: 4..<7, risk: 0.8), .init(bytes: 8..<11, risk: 0.3)])
        let last = LocalRecognitionRisk(
            text: "说 ASR啊", score: 0.9,
            positions: [.init(bytes: 4..<7, risk: 0.9), .init(bytes: 0..<3, risk: 0.8)])
        let result = try XCTUnwrap(DictationRisk(windows: [first, last], delivered: "说 ASR 啊\n\n说 ASR 啊"))
        XCTAssertTrue(result.shouldReview)
        XCTAssertEqual(result.score, 0.9)
        XCTAssertEqual(result.suspects.map(\.startUTF8), [17, 4, 13])
        XCTAssertEqual(result.suspects.map(\.endUTF8), [20, 7, 16])
    }

    func testWordReviewWithholdsUnmappablePositionsAndMissingScores() {
        let window = LocalRecognitionRisk(
            text: "音频", score: 0.95,
            positions: [.init(bytes: 1..<3, risk: 0.7), .init(bytes: 0..<3, risk: 0.9)])
        XCTAssertNil(DictationRisk(windows: [], delivered: "音频"))
        XCTAssertNil(DictationRisk(windows: [window], delivered: ""))
        XCTAssertEqual(DictationRisk(windows: [window], delivered: "音频")?.suspects.count, 1)
        XCTAssertEqual(DictationRisk(windows: [window], delivered: "音轨")?.suspects, [])
        XCTAssertNil(DictationRisk(windows: [window], delivered: "音频结束"))
    }

    func testWordReviewMatchesTheRecognizerAndLanguage() throws {
        let english = try XCTUnwrap(
            LocalSpeechModel.catalog.first { $0.id == DictationLanguage.recommendedASR(for: "en") })
        let unmeasured = try XCTUnwrap(
            LocalSpeechModel.catalog.first { $0.id == "parakeet-unified-en-0.6b-gguf-q8_0" })
        XCTAssertFalse(unmeasured.supportsAstraReview)
        #if arch(arm64)
            XCTAssertEqual(english.reviewProfile?.source, .tokenConfidence)
            XCTAssertEqual(english.reviewProfile?.threshold, 0.132)
        #else
            XCTAssertFalse(english.supportsAstraReview)
        #endif
        for size in ["0.6b", "1.7b"] {
            let model = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == "qwen3-asr-\(size)-gguf-q4_k_m" })
            let other = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == "qwen3-asr-\(size)-gguf-q8_0" })
            let en = try model.withLanguage("en")
            XCTAssertFalse(try model.withLanguage("fr").supportsAstraReview)
            XCTAssertFalse(try other.withLanguage("zh").supportsAstraReview)
            XCTAssertFalse(try other.withLanguage("en").supportsAstraReview)
            #if arch(arm64)
                XCTAssertTrue(model.supportsAstraReview)
                XCTAssertTrue(try model.withLanguage("zh").supportsAstraReview)
                XCTAssertNil(try model.withLanguage("zh").reviewProfile?.threshold)
                XCTAssertNil(model.reviewProfile?.threshold)
                XCTAssertEqual(en.reviewProfile?.source, .qwen)
                XCTAssertEqual(en.reviewProfile?.threshold, size == "0.6b" ? 0.092 : 0.095)
            #else
                XCTAssertFalse(model.supportsAstraReview)
                XCTAssertFalse(en.supportsAstraReview)
                XCTAssertFalse(try model.withLanguage("zh").supportsAstraReview)
            #endif
        }
    }

    private func fallbackModels(_ bytes: Data) throws -> (
        primary: LocalSpeechModel, alternate: LocalSpeechModel, fallback: LocalTranscriptionProvider.Fallback
    ) {
        let primary = fixture(bytes, id: try XCTUnwrap(DictationLanguage.recommendedASR(for: "zh")))
        let alternate = fixture(bytes, id: "alternate")
        try installSpeechFixture(primary, Data("corrupt".utf8))
        try installSpeechFixture(alternate, bytes)
        let selection = SpeechModelLibrary.Selection(model: alternate)
        return (
            primary, alternate,
            { rejected in
                selection.dictationRecognizer(
                    for: .chinese, installed: { $0.id == primary.id || $0.id == alternate.id }, rejecting: rejected)
            }
        )
    }

    func testWarmupReusesVerifiedFallbackUntilRecommendationIsRepaired() async throws {
        let bytes = Data("weights".utf8)
        let (primary, alternate, fallback) = try fallbackModels(bytes)
        let loads = ProviderCalls()
        let provider = recordingProvider(loads)
        let target = LocalModelConfiguration(primary, useGPU: false)
        try await provider.prepare(target, fallback: fallback)
        try await provider.prepare(target, fallback: fallback)
        XCTAssertEqual(loads.snapshot, [alternate.id])
        do {
            _ = try await provider.start(model: primary, useMetal: false)
            XCTFail("Voice Assistant must still use its own selected model.")
        } catch is ModelFileError {}
        try installSpeechFixture(primary, bytes)
        try await provider.prepare(target, fallback: fallback)
        XCTAssertEqual(loads.snapshot, [alternate.id, primary.id])
        try await provider.prepare(nil)
        try await provider.prepare(target, fallback: fallback)
        XCTAssertEqual(loads.snapshot, [alternate.id, primary.id, primary.id])
        await provider.shutdown()
    }

    @MainActor
    func testDictationVerifiesFallbackDuringWarmupAndCaptureUntilRecommendationIsRepaired() async throws {
        let bytes = Data("weights".utf8)
        let (primary, alternate, fallback) = try fallbackModels(bytes)
        let loads = ProviderCalls()
        let provider = recordingProvider(loads)
        try await provider.prepare(.init(primary, useGPU: false), fallback: fallback)
        let stream = LocalSpeechStream(
            model: primary, useMetal: false, provider: provider,
            tracks: .dictation(speed: .finalOnly, systemAudio: false), fallback: fallback)
        stream.start()
        let failure = await stream.stop()
        XCTAssertNil(failure)
        XCTAssertEqual(stream.diagnostics["model"] as? String, alternate.id)
        XCTAssertEqual(loads.snapshot, [alternate.id])
        try installSpeechFixture(primary, bytes)
        let repaired = try await provider.startTracks(
            model: primary, useMetal: false, capture: .dictation(speed: .finalOnly, systemAudio: false),
            fallback: fallback)
        XCTAssertEqual(repaired.model.id, primary.id)
        XCTAssertEqual(loads.snapshot, [alternate.id, primary.id])
        await provider.cancel(repaired.id)
        await provider.shutdown()
    }

    func testProofreadingKeepsAutomaticFallbackAndScoresOnlyTheVerifiedRecognizer() async throws {
        let bytes = Data("weights".utf8)
        let (primary, alternate, fallback) = try fallbackModels(bytes)
        let loads = ProviderCalls()
        let provider = recordingProvider(loads)
        for expected in [alternate, primary] {
            if expected.id == primary.id { try installSpeechFixture(primary, bytes) }
            let capture = try await provider.startTracks(
                model: primary, useMetal: true, capture: .dictation(speed: .finalOnly, systemAudio: false),
                fallback: fallback, scoreWords: true)
            XCTAssertEqual(capture.model.id, expected.id)
            // No audio: an empty window list means scoring was enabled.
            // An unsupported fallback must have no scoring state at all.
            let result = try await provider.finishWithReview(capture.id)
            XCTAssertEqual(result.windows != nil, expected.supportsAstraReview)
        }
        XCTAssertEqual(loads.snapshot, [alternate.id, primary.id])
        await provider.shutdown()
    }

    func testChineseUpgradePublishesOnlyVerifiedWeightsForTheNextRecording() async throws {
        let bytes = Data("weights".utf8)
        let old = fixture(bytes, id: LocalSpeechModel.qwen06Q4)
        let upgrade = fixture(bytes, id: LocalSpeechModel.qwen17Q4)
        try installSpeechFixture(old, bytes)
        let selection = SpeechModelLibrary.Selection(model: old)
        func nextModel() throws -> LocalSpeechModel {
            let available = [old, upgrade].filter { library.hasInstallation(for: $0) }
            let resolved = selection.dictationRecognizer(for: .chinese) { model in
                available.contains { $0.id == model.id }
            }
            return try XCTUnwrap(available.first { $0.id == resolved?.id })
        }
        let loads = ProviderCalls()
        let provider = recordingProvider(loads)
        let recording = try await provider.start(model: nextModel(), useMetal: false, dictationSpeed: .finalOnly)
        let installer = ModelInstaller(library: library, verifier: ModelFileVerifier())
        let corrupt: ModelInstaller.Download = { _, part, _ in try Data("corrupt".utf8).write(to: part) }
        do {
            try await installer.install(upgrade, download: corrupt) { _ in }
            XCTFail("An invalid download must not replace working speech recognition")
        } catch is ModelFileError {}
        XCTAssertEqual(try nextModel().id, old.id)
        let valid: ModelInstaller.Download = { _, part, _ in try bytes.write(to: part) }
        try await installer.install(upgrade, download: valid) { _ in }
        XCTAssertEqual(try nextModel().id, upgrade.id)
        XCTAssertTrue(library.hasInstallation(for: old))
        _ = try await provider.finish(recording)
        XCTAssertEqual(loads.snapshot, [old.id])
        let next = try await provider.start(model: nextModel(), useMetal: false, dictationSpeed: .finalOnly)
        _ = try await provider.finish(next)
        XCTAssertEqual(loads.snapshot, [old.id, upgrade.id])
        await provider.shutdown()
    }

    func testDictationAndGlobalCapturesReuseTheirOwnWeightsAndPromoteAnInstalledModel() async throws {
        let bytes = Data("weights".utf8)
        let dictation = fixture(bytes, id: "dictation")
        let global = fixture(bytes, id: "global")
        let other = fixture(bytes, id: "other")
        for model in [dictation, global, other] {
            let directory = library.directory(for: model)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try bytes.write(to: directory.appending(path: model.files[0].name))
            try ModelInstallation.record(model, in: directory)
        }
        let loads = ProviderCalls()
        let provider = recordingProvider(loads)
        func record(_ model: LocalSpeechModel) async throws {
            let id = try await provider.start(model: model, useMetal: false, dictationSpeed: .finalOnly)
            _ = try await provider.finish(id)
        }
        try await provider.prepare(.init(dictation, useGPU: false))
        for model in [global, dictation, global] { try await record(model) }
        XCTAssertEqual(loads.snapshot, [dictation.id, global.id])

        try await record(other)
        try await record(global)
        XCTAssertEqual(loads.snapshot, [dictation.id, global.id, other.id, global.id])
        try await provider.prepare(.init(global, useGPU: false))
        try await record(global)
        XCTAssertEqual(loads.snapshot, [dictation.id, global.id, other.id, global.id])
        await provider.shutdown()
    }

    @MainActor
    func testWarmupCoalescesRepeatsAndCancelsTheSupersededLoad() async throws {
        let warmup = ModelWarmup<LocalModelConfiguration?>(nil)
        let first = LocalModelConfiguration(LocalSpeechModel.catalog[0], useGPU: false)
        let second = LocalModelConfiguration(LocalSpeechModel.catalog[1], useGPU: false)
        let pending = AsyncStream<Void>.makeStream()
        defer {
            pending.continuation.finish()
            warmup.cancel()
        }
        let calls = ProviderCalls()
        let load: @Sendable (LocalModelConfiguration?) async throws -> Void = { target in
            if target == first {
                calls.record("loading first")
                for await _ in pending.stream {}
                if Task.isCancelled { calls.record("cancelled first") }
            } else {
                calls.record(target == second ? "prepared second" : "released")
            }
        }
        warmup.update(first, load: load)
        try await recoveryUntil { calls.snapshot == ["loading first"] }
        warmup.update(first, load: load)
        warmup.update(second, load: load)
        warmup.update(second, load: load)
        try await recoveryUntil { calls.snapshot.count == 3 }
        XCTAssertEqual(calls.snapshot.sorted(), ["loading first", "cancelled first", "prepared second"].sorted())
        warmup.update(nil, load: load)
        try await recoveryUntil { calls.snapshot.last == "released" }
    }

    @MainActor
    func testWarmupUsesInstalledLanguageDefaultsAndDefersUnknownPolish() async throws {
        let speech = LocalSpeech(library: library)
        let qwen = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first)
        let parakeet = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        let utter = try XCTUnwrap(DictationSettings.rankedPolish(for: "zh").first)
        let s1 = try XCTUnwrap(DictationSettings.rankedPolish(for: "en").first)
        func check(_ language: DictationLanguage, _ polish: PolishChoice, asr: String?, localPolish: String?) throws {
            var settings = DictationSettings()
            settings.language = language
            settings.polish = polish
            try library.saveDictation(settings)
            speech.prepareDictation()
            XCTAssertEqual(speech.transcriptionWarmup.target?.model.id, asr)
            XCTAssertEqual(speech.polishWarmup.target.configuration?.model.id, localPolish)
        }
        try check(.chinese, .local(utter.id), asr: nil, localPolish: nil)
        XCTAssertEqual(speech.polishWarmup.target, .disabled)
        for model in [qwen, parakeet, utter, s1] {
            let directory = library.directory(for: model)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for file in model.files {
                let url = directory.appending(path: file.name)
                try Data().write(to: url)
                let handle = try FileHandle(forWritingTo: url)
                try handle.truncate(atOffset: UInt64(file.bytes))
                try handle.close()
            }
            try ModelInstallation.record(model, in: directory)
        }
        try library.save(.init(model: qwen, prefersGPUAcceleration: false))
        try check(.chinese, .recommended, asr: qwen.id, localPolish: utter.id)
        XCTAssertNotNil(try speech.dictation(sensitive: false).polish)
        XCTAssertNil(try speech.dictation(sensitive: true).polish)
        XCTAssertEqual(speech.transcriptionWarmup.target?.useGPU, false)
        XCTAssertEqual(speech.polishWarmup.target.configuration?.useGPU, false)
        try check(.english, .recommended, asr: parakeet.id, localPolish: s1.id)
        try check(.model, .recommended, asr: qwen.id, localPolish: nil)
        XCTAssertEqual(speech.polishWarmup.target, .onDemand)
        try check(.model, .local(s1.id), asr: qwen.id, localPolish: s1.id)
        XCTAssertNotNil(try speech.dictation(sensitive: false).polish)
        try check(.model, .off, asr: qwen.id, localPolish: nil)
        XCTAssertNil(try speech.dictation(sensitive: false).polish)
        XCTAssertEqual(speech.polishWarmup.target, .disabled)
        await speech.shutdown()
    }

    func testOnlyAutomaticRecognitionFallsBackAfterVerificationFailure() throws {
        let recommended = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        let fallback = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.familyID == "moonshine-tiny-gguf" })
        var selection = SpeechModelLibrary.Selection(model: fallback)
        func resolve(_ language: DictationLanguage, rejecting rejected: Set<String>) -> String? {
            selection.dictationRecognizer(
                for: language, installed: { $0.id == recommended.id || $0.id == fallback.id }, rejecting: rejected
            )?.id
        }

        XCTAssertEqual(resolve(.english, rejecting: [recommended.id]), fallback.id)
        XCTAssertNil(resolve(.english, rejecting: [recommended.id, fallback.id]))
        XCTAssertEqual(resolve(.english, rejecting: []), recommended.id)
        XCTAssertNil(resolve(.model, rejecting: [fallback.id]))
        selection.dictationModels["en"] = fallback.id
        XCTAssertEqual(resolve(.english, rejecting: []), fallback.id)
        XCTAssertNil(resolve(.english, rejecting: [fallback.id]))
    }

    func testAutomaticResetCommitsBothChoicesTogetherAcrossRestarts() throws {
        let assistant = try XCTUnwrap(DictationLanguage.rankedASR(for: "zh").first)
        let english = try XCTUnwrap(DictationLanguage.rankedASR(for: "en").first)
        let polish = try XCTUnwrap(DictationSettings.rankedPolish(for: "en").first)
        let original = ["zh": assistant.id, "en": english.id]
        // A legacy selection may outlive the assistant files.
        let speechURL = library.root.appending(path: "transcription/selection.json")
        let settingsURL = library.root.appending(path: "dictation/settings.json")
        try FileManager.default.createDirectory(
            at: speechURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [
            "model": assistant.id, "prefersGPUAcceleration": false, "dictationModels": original,
        ]).write(to: speechURL)
        var settings = DictationSettings()
        settings.polish = .off
        settings.language = .english
        settings.polish = .local(polish.id)
        try library.saveDictation(settings)

        func resetAfterInterruption(_ language: DictationLanguage, remaining: [String: String]) throws {
            let previous = try library.selection()
            let oldSettings = try library.dictationSettings()
            let before = try Data(contentsOf: settingsURL)
            _ = try library.selectAutomaticModels(for: language)
            // Recreate a process exit after staging the speech change but before
            // committing the settings file. Opening the library does not write.
            try before.write(to: settingsURL, options: .atomic)
            XCTAssertEqual(try library.selection(), previous)
            XCTAssertEqual(try library.dictationSettings(), oldSettings)

            let (updated, selection) = try library.selectAutomaticModels(for: language)
            XCTAssertEqual(updated.language, language)
            XCTAssertEqual(updated.polish, .recommended)
            XCTAssertEqual(selection.dictationModels, remaining)
            XCTAssertEqual(selection.id, assistant.id)
            XCTAssertFalse(selection.prefersGPUAcceleration)
            XCTAssertEqual(try library.selection(), selection)
            XCTAssertEqual(try library.dictationSettings(), updated)
        }

        try resetAfterInterruption(.english, remaining: ["zh": assistant.id])
        var other = try library.dictationSettings()
        other.language = .chinese
        XCTAssertEqual(other.polish, .off)
        try library.saveDictation(other)
        try resetAfterInterruption(.chinese, remaining: [:])

        var replacement = try library.replacementSelection(for: assistant, fallback: .init())
        XCTAssertEqual(replacement.dictationModels, [:])
        XCTAssertFalse(replacement.prefersGPUAcceleration)
        replacement.model = nil
        replacement.dictationModels["zh"] = assistant.id
        try library.save(replacement)
        XCTAssertEqual(try library.selection().dictationModels, ["zh": assistant.id])
    }

    @MainActor
    func testDamagedDictationSettingsAfterResetLeaveVoiceAssistantAvailable() async throws {
        let bytes = Data("weights".utf8)
        let assistant = fixture(bytes)
        try installSpeechFixture(assistant, bytes)
        var selected = SpeechModelLibrary.Selection(model: assistant, prefersGPUAcceleration: false)
        let english = try XCTUnwrap(DictationLanguage.recommendedASR(for: "en"))
        selected.dictationModels = ["zh": assistant.id, "en": english]
        try library.save(selected)
        let (settings, reset) = try library.selectAutomaticModels(for: .english)
        let speechURL = library.root.appending(path: "transcription/selection.json")
        let settingsURL = library.root.appending(path: "dictation/settings.json")
        let speechFile = try Data(contentsOf: speechURL)
        let committed = try Data(contentsOf: settingsURL)
        let damaged = Data("{".utf8)
        try damaged.write(to: settingsURL, options: .atomic)

        let speech = LocalSpeech(library: library)
        XCTAssertNotNil(try speech.stream())
        XCTAssertNotNil(try speech.reviewTranscriber())
        XCTAssertNotNil(try speech.replyTranscription())
        XCTAssertThrowsError(try speech.dictation(sensitive: false)) { error in
            let problem = CoreProblem.of(error)
            XCTAssertEqual(problem?.code, "speech.local_failed")
            XCTAssertTrue(problem?.params["detail"]?.hasPrefix("Could not read dictation settings.") == true)
        }
        var readOnly = try library.selection()
        XCTAssertEqual(readOnly.id, assistant.id)
        XCTAssertFalse(readOnly.prefersGPUAcceleration)
        XCTAssertNil(readOnly.dictationRecognizer(for: .english) { _ in true })
        XCTAssertThrowsError(try library.dictationSettings())
        XCTAssertThrowsError(try library.forgetRemovedModel(assistant))
        XCTAssertThrowsError(try library.replacementSelection(for: assistant, fallback: readOnly))
        readOnly.model = assistant
        readOnly.prefersGPUAcceleration = true
        XCTAssertThrowsError(try library.save(readOnly))
        XCTAssertEqual(try Data(contentsOf: speechURL), speechFile)
        XCTAssertEqual(try Data(contentsOf: settingsURL), damaged)

        try committed.write(to: settingsURL, options: .atomic)
        XCTAssertEqual(try library.dictationSettings(), settings)
        XCTAssertEqual(try library.selection(), reset)
        XCTAssertEqual(reset.dictationModels, ["zh": assistant.id])
        XCTAssertThrowsError(try speech.dictation(sensitive: false)) { error in
            XCTAssertEqual(CoreProblem.of(error)?.params["detail"], "Install a dictation model for en in Settings.")
        }
        await speech.shutdown()
        let recovered = try library.replacementSelection(for: assistant, fallback: readOnly)
        XCTAssertEqual(recovered.dictationModels, reset.dictationModels)
        XCTAssertNoThrow(try library.save(recovered))
    }

    @MainActor
    func testLegacyAgentPolishPreferencesCannotStartAnExternalProcess() async throws {
        let speech = LocalSpeech(library: library)
        for choice in [PolishChoice.codex, .claude] {
            var settings = DictationSettings()
            settings.polish = choice
            try library.saveDictation(settings)
            XCTAssertEqual(try library.dictationSettings().polish, .off)
            speech.prepareDictation()
            XCTAssertEqual(speech.polishWarmup.target, .disabled)
        }
        await speech.shutdown()
    }

    func testAllEnglishOrChineseModelsAndPinnedBenchmarks() throws {
        let all = LocalSpeechModel.catalog
        let groups = LocalModelGroup.grouping(all)
        XCTAssertEqual(groups.count, 61)
        XCTAssertEqual(all.count, 343)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        XCTAssertTrue(all.allSatisfy { $0.supports("en") || $0.supports("zh") })
        XCTAssertTrue(all.allSatisfy { $0.engine == .transcribeCpp })
        let polishGroups = LocalModelGroup.grouping(LocalSpeechModel.polishCatalog)
        XCTAssertEqual(polishGroups.count, 3)
        for group in groups + polishGroups {
            let quants = Set(group.variants.map(\.quantization))
            XCTAssertEqual(quants.count, group.variants.count)
            XCTAssertEqual(group.variants.filter(\.isDefaultVariant).map(\.id), [group.preferred.id])
            XCTAssertEqual(group.preferred.quantization, quants.contains("Q4_K_M") ? "Q4_K_M" : "Q8_0")
            let reference = group.preferred.benchmark
            if group.preferred.polish != nil { XCTAssertNil(reference) }
            for model in group.variants {
                XCTAssertEqual(model.benchmark, reference, model.variantName)
                XCTAssertTrue(
                    model.files.allSatisfy { $0.bytes > 0 && $0.sha256.count == 64 && $0.name.hasSuffix(".gguf") })
            }
        }
        let qwen = try XCTUnwrap(all.first { $0.id == "qwen3-asr-0.6b-gguf-q8_0" })
        XCTAssertEqual(qwen.name, "Qwen3-ASR 0.6B")
        let bench = try XCTUnwrap(qwen.benchmark)
        XCTAssertEqual(bench.englishWER, 4.23)
        XCTAssertEqual(bench.mandarinCER, 7.57)
        XCTAssertEqual(bench.accelerated, 9.705)
        XCTAssertEqual(bench.cpu, 5.295)
        let voxtral = try XCTUnwrap(all.first { $0.familyID == "voxtral-small-24b-2507-gguf" }?.benchmark)
        XCTAssertEqual(voxtral.englishWER, 3.55)
        XCTAssertNil(voxtral.accelerated)
        XCTAssertNil(voxtral.cpu)
        let regional = try XCTUnwrap(all.first { $0.name == "Nemotron Streaming 3.5" })
        XCTAssertTrue(regional.supports("en") && regional.supports("zh"))
    }

    func testCohereTranscribe2UsesTheQ4WeightsWithAutomaticOrExplicitLanguage() throws {
        let model = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == "cohere-transcribe-2.0-gguf-q4_k_m" })
        let nano = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == "cohere-transcribe-2.0-nano-gguf-q4_k_m" })
        XCTAssertEqual(model.files.map(\.name), ["cohere-transcribe-2.0-Q4_K_M.gguf"])
        XCTAssertEqual(model.bytes, 1_404_711_296)
        XCTAssertEqual(nano.files.map(\.name), ["cohere-transcribe-2.0-nano-Q4_K_M.gguf"])
        XCTAssertEqual(nano.bytes, 334_728_224)
        for variant in [model, nano] {
            XCTAssertEqual(variant.language, "auto")
            XCTAssertEqual(variant.languages.count, 14)
            for language in [DictationLanguage.chinese, .english] {
                let selected = language.recognizer(active: variant, preferredID: variant.id, installed: { _ in true })
                XCTAssertEqual(selected?.id, variant.id)
                XCTAssertEqual(selected?.language, language.code)
            }
        }
        XCTAssertEqual(model.benchmark?.englishWER, 3.27)
        XCTAssertEqual(nano.benchmark?.englishWER, 4.05)
        XCTAssertEqual(model.benchmark?.mandarinCER, 7.63)
        XCTAssertEqual(nano.benchmark?.mandarinCER, 10.04)
        let q8 = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == "cohere-transcribe-2.0-gguf-q8_0" })
        XCTAssertEqual(q8.benchmark, model.benchmark)
        XCTAssertNotEqual(q8.bytes, model.bytes)
        let englishOnly = try XCTUnwrap(LocalSpeechModel.catalog.first { !$0.supports("zh") })
        let nanoQ8 = try XCTUnwrap(
            LocalSpeechModel.catalog.first { $0.familyID == nano.familyID && $0.quantization == "Q8_0" })
        let fallback = DictationLanguage.chinese.recognizer(
            active: englishOnly, installed: { [model.id, nanoQ8.id].contains($0.id) })
        XCTAssertEqual(fallback?.id, model.id)
    }

    func testDictationUsesTheModelsLanguageHintAndOpenHootKitStreamingPresets() throws {
        let chinese = DictationLanguage.rankedASR(for: "zh-Hans")
        let english = DictationLanguage.rankedASR(for: "en-US")
        let qwen = try XCTUnwrap(chinese.first)
        let parakeet = try XCTUnwrap(english.first)
        XCTAssertEqual(qwen.id, "qwen3-asr-1.7b-gguf-q4_k_m")
        XCTAssertEqual(parakeet.id, "parakeet-unified-en-0.6b-gguf-q4_k_m")
        let score = try XCTUnwrap(qwen.benchmark)
        XCTAssertEqual(score.accelerated, 4.085)
        XCTAssertEqual(score.englishWER, 3.23)
        XCTAssertEqual(score.mandarinCER, 7.14)
        XCTAssertEqual(
            DictationLanguage.english.recognizer(active: qwen, installed: { $0.id == qwen.id })?.language, "en")
        XCTAssertEqual(
            DictationLanguage.model.recognizer(active: qwen, installed: { $0.id == qwen.id })?.language, "auto")
        XCTAssertEqual(
            DictationLanguage.chinese.recognizer(active: parakeet, installed: { $0.id == qwen.id })?.id, qwen.id)
        XCTAssertNil(DictationLanguage.chinese.recognizer(active: parakeet, installed: { _ in false }))
        XCTAssertEqual(DictationLanguage.english.recognizer(active: qwen, installed: { _ in true })?.id, parakeet.id)
        XCTAssertEqual(
            DictationLanguage.english.recognizer(active: qwen, preferredID: qwen.id, installed: { _ in true })?.id,
            qwen.id)
        let remaining = chinese.dropFirst()
        let measured = remaining.compactMap { $0.benchmark?.mandarinCER }
        XCTAssertEqual(measured, measured.sorted())
        XCTAssertTrue(remaining.dropFirst(measured.count).allSatisfy { $0.benchmark?.mandarinCER == nil })
        let window = try XCTUnwrap(qwen.defaultStreamingPreset?.scaled(by: .double, choices: []))
        XCTAssertEqual(window.firstPreviewSamples, 8_000)
        XCTAssertEqual(window.nextPreview(after: 8_000, decodeMs: 100), 18_000)
        XCTAssertEqual(window.nextPreview(after: 8_000, decodeMs: 500), 24_000)
        let native = parakeet.defaultStreamingPreset?.scaled(by: .double, choices: parakeet.streamingPresets ?? [])
        XCTAssertEqual(native?.chunkMs, 560)
        XCTAssertEqual(native?.lookaheadMs, 560)
    }

    func testQwenMetalStartsEarlierAndKeepsTheSelectedUpdateInterval() throws {
        let standard = GGUFRecognizer.qwenPreset
        XCTAssertEqual(standard.firstPreviewSamples, 10_240)
        XCTAssertEqual(standard.minDecodeIntervalMs, 1_250)
        let fast = try XCTUnwrap(standard.scaled(by: .double, choices: []))
        XCTAssertEqual(fast.firstPreviewSamples, 5_120)
        XCTAssertEqual(fast.minDecodeIntervalMs, 625)
        XCTAssertNil(standard.scaled(by: .finalOnly, choices: []))
    }

    func testQwenPublishesTheFirstDraftAndAgreesOnWholeCharacters() {
        let first = StreamingText.empty.updatingWindow(with: "请 review 👩🏽‍💻 的 PR")
        XCTAssertEqual(first.tentative, first.full)
        XCTAssertTrue(first.committed.isEmpty)
        let revised = first.updatingWindow(with: "请 review 👩🏽‍🚀 的 PR")
        XCTAssertEqual(revised.committed, "请 review ")
        XCTAssertEqual(revised.tentative, "👩🏽‍🚀 的 PR")
        let repeated = revised.updatingWindow(with: revised.full)
        XCTAssertEqual(repeated.committed, revised.full)
        XCTAssertTrue(repeated.tentative.isEmpty)
    }

    func testQwenKeepsNewSpeechVisibleAfterAChangeBeforeTheStablePrefix() {
        let text = "On lance le test."
        let stable = StreamingText.empty.updatingWindow(with: text).updatingWindow(with: text)
        for revision in ["On relance le test.", "On le test."] {
            let next = stable.updatingWindow(with: revision + " 第二步 review")
            XCTAssertEqual(next.committed, text)
            XCTAssertEqual(next.tentative, " 第二步 review")
            XCTAssertEqual(next.full, revision + " 第二步 review")
        }
    }

    func testFinalOnlySkipsSilenceAndReturnsAllWordsOnStop() throws {
        final class Recognizer: LocalRecognizer {
            let maxChunkSamples = 320
            var calls = 0
            func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
                XCTAssertEqual(samples.count, 320)
                calls += 1
                return "word"
            }
        }
        let recognizer = Recognizer()
        let session = FinalOnlyTranscriber(model: LocalSpeechModel.catalog[0], recognizer: recognizer)
        XCTAssertTrue(try session.append(Array(repeating: 0, count: 320)).isEmpty)
        XCTAssertTrue(try session.append(Array(repeating: 0.5, count: 640)).isEmpty)
        XCTAssertEqual(recognizer.calls, 0)
        let finals = try session.finish().map(LocalSpeechStream.token)
        XCTAssertEqual(recognizer.calls, 2)
        XCTAssertEqual(finals.map(\.text).joined(), "word word")
        XCTAssertEqual(finals.map(\.startMS), [20, 40])
    }

    func testFinalOnlyKeepsVoicedTailsOnTheOriginalSampleClock() throws {
        final class Recognizer: LocalRecognizer {
            let minSamplesPerDecode = 320
            let maxChunkSamples = 1_600
            var decoded: [Float] = []
            func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
                XCTAssertTrue((minSamplesPerDecode...maxChunkSamples).contains(samples.count))
                decoded.append(contentsOf: samples)
                return "word"
            }
        }
        let model = LocalSpeechModel.catalog[0]
        // A fading sound puts the quietest cut at the very end of the allowed window.
        let speech = (1...1_600).reversed().map { Float($0) / 1_600 }
        for tail in [1, 160, 319, 320, 321] {
            let recognizer = Recognizer()
            let session = FinalOnlyTranscriber(model: model, recognizer: recognizer)
            let ending = Array(repeating: Float(0.25), count: tail)
            _ = try session.append(Array(repeating: 0, count: 1_600))
            _ = try session.append(speech)
            _ = try session.append(ending)
            let finals = try session.finish().map(LocalSpeechStream.token)
            XCTAssertEqual(recognizer.decoded, speech + ending)
            XCTAssertEqual(finals.map(\.text), ["word", " word"])
            XCTAssertEqual(finals.first?.startMS, 100)
            XCTAssertEqual(finals.first?.endMS, finals.last?.startMS)
            let last = try XCTUnwrap(finals.last)
            XCTAssertEqual(last.endMS, Double(3_200 + tail) / 16)
            XCTAssertGreaterThan(try XCTUnwrap(last.endMS) - XCTUnwrap(last.startMS), 20)
        }
        for (count, expected) in [(319, []), (320, ["word"])] {
            let shortRecording = FinalOnlyTranscriber(model: model, recognizer: Recognizer())
            _ = try shortRecording.append(Array(repeating: 0.25, count: count))
            XCTAssertEqual(try shortRecording.finish().map { LocalSpeechStream.token($0).text }, expected)
        }
    }

    func testFinalOnlyRetriesTheSameAudioInSmallerWindowsWhenOutputIsTruncated() throws {
        final class Recognizer: LocalRecognizer {
            let maxChunkSamples = 64_000
            var decoded: [Float] = []
            func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
                guard samples.count <= 16_000 else { throw OpenHootKitError.outputTruncated("incomplete") }
                decoded.append(contentsOf: samples)
                return "word"
            }
        }
        let recognizer = Recognizer()
        let session = FinalOnlyTranscriber(model: LocalSpeechModel.catalog[0], recognizer: recognizer)
        let audio = (1...64_000).map { 0.1 + Float($0) / 128_000 }
        XCTAssertTrue(try session.append(audio).isEmpty)
        let finals = try session.finish().map(LocalSpeechStream.token)
        XCTAssertEqual(recognizer.decoded, audio)
        XCTAssertEqual(finals.first?.startMS, 0)
        XCTAssertEqual(finals.last?.endMS, 4_000)
        XCTAssertTrue(finals.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces) == "word" })
    }

    @MainActor
    func testStopDeliversWordsAroundAnIrrecoverableTruncationAndReportsTheIncompleteTranscript() async throws {
        final class Weights: TranscriptionWeights {
            let requiresExclusiveSession = false
            func makeRecognizer() throws -> any LocalRecognizer { Recognizer() }
        }
        final class Recognizer: LocalRecognizer {
            let maxChunkSamples = 4_800
            var calls = 0
            func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
                calls += 1
                if calls == 2 { throw OpenHootKitError.outputTruncated("partial") }
                return calls == 1 ? "first" : "last"
            }
        }
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let directory = library.directory(for: model)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: directory.appending(path: model.files[0].name))
        try ModelInstallation.record(model, in: directory)
        let provider = LocalTranscriptionProvider(library: library) { _, _ in Weights() }
        let stream = LocalSpeechStream(
            model: model, useMetal: false, provider: provider, tracks: .dictation(speed: .finalOnly, systemAudio: false)
        )
        var tokens: [SpeechToken] = []
        stream.onTokens = { tokens += $0 }
        stream.start()
        let samples = voicedSyllables()
        stream.push(samples.withUnsafeBytes { Data($0) })
        let failure = await stream.stop()
        XCTAssertGreaterThan(try XCTUnwrap(stream.recognitionTime), .zero)
        let paragraph = try XCTUnwrap(tokens.first)
        XCTAssertTrue(paragraph.isDictationParagraph)
        XCTAssertTrue(paragraph.text.hasPrefix("first partial last"), paragraph.text)
        XCTAssertLessThan(try XCTUnwrap(paragraph.startMS), try XCTUnwrap(paragraph.endMS))
        XCTAssertEqual(failure?.allowsPartialResult, true)
        XCTAssertEqual(failure?.active.params["detail"], IncompleteLocalTranscript.message)
        await provider.shutdown()
    }

    /// Synthetic syllables exercise the real voice detector, without a microphone or loaded speech model.
    private func voicedSyllables() -> [Int16] {
        (0..<24_000).map { i in
            let t = Double(i) / 16_000
            let pitch = 125 * t + 2 * sin(3 * t)
            let syllable = 0.2 + 0.8 * pow(sin(9 * t), 2)
            let first = 560 + 180 * sin(8 * t)
            let second = 1500 + 350 * cos(9 * t)
            var voice = 0.0
            for n in 1...24 {
                let f = Double(n) * 125
                let gain = exp(-pow((f - first) / 110, 2)) + 0.65 * exp(-pow((f - second) / 170, 2)) + 0.2 / Double(n)
                voice += gain * sin(2 * .pi * Double(n) * pitch)
            }
            return Int16(clamping: Int(4_000 * syllable * voice))
        }
    }

    private func latePlayback(at onset: Int) -> (mic: [Float], system: [Float]) {
        let voice = voicedSyllables().map { Float($0) / 32_768 }
        let rate = AudioClip.sampleRate
        var system = [Float](repeating: 0, count: onset + 9 * rate / 2)
        var mic = system
        for i in (rate / 2)..<system.count { system[i] = voice[(i - rate / 2) % voice.count] }
        let paths: [(Int, Float)] = [(73, 0.16), (87, 0.1), (105, 0.067), (151, 0.045), (210, 0.025)]
        var seed: UInt32 = 12
        for i in onset..<mic.count {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Float(seed) / Float(UInt32.max) - 0.5
            mic[i] = noise * sqrt(12) * 14 / 32_768
            for (ms, gain) in paths { mic[i] += gain * system[i - ms * rate / 1_000] }
        }
        return (mic, system)
    }

    func testMeetingLiveEchoAfterSixAndAHalfSeconds() throws {
        try checkMeetingLiveEcho(
            onsetMS: 6_500, micStartMS: 6_496,
            updates: [
                (6_272, "面向新用户。", 7_072, "五虽然。"),
                (7_584, "面向新用户。虽然准备时间。", 7_072, "五虽然。"),
                (7_584, "面向新用户。虽然准备时间。", 8_384, "五虽然准备时间只有两周。"),
                (9_600, "面向新用户。虽然准备时间只有两周，但是大家都没有放。", 10_976, "五虽然准备时间只有两周，但是大家都没有放弃，反而觉得这。"),
            ])
    }

    func testMeetingLiveEchoAfterTenSeconds() throws {
        try checkMeetingLiveEcho(
            onsetMS: 10_000, micStartMS: 10_272,
            updates: [
                (10_016, "但是大家都没有放弃。", 10_880, "反而觉得。"),
                (11_488, "没有放弃，反而觉得这样才更有。", 13_472, "反而觉得这样才更有意思。接下来，我们请设计团队。"),
            ])
    }

    private func checkMeetingLiveEcho(
        onsetMS: Int, micStartMS: Int, updates: [(Int, String, Int, String)]
    ) throws {
        let onset = onsetMS * 16
        let audio = latePlayback(at: onset)
        // Feed only the samples available at each pair of independently revised drafts.
        var echo = DictationEcho(meeting: true)
        var through = 0
        for (systemEnd, systemText, micEnd, micText) in updates {
            let end = max(systemEnd, micEnd) * 16
            echo.append(microphone: Array(audio.mic[through..<end]), system: Array(audio.system[through..<end]))
            through = end
            let remote = DictationTurn(
                source: .system, startSeconds: 0.544, endSeconds: Double(systemEnd) / 1_000, text: systemText)
            let draft = DictationTurn(
                source: .microphone, startSeconds: Double(micStartMS) / 1_000, endSeconds: Double(micEnd) / 1_000,
                text: micText)
            XCTAssertTrue(echo.isPreviewPlayback(draft, system: [remote]), "system \(systemEnd), mic \(micEnd)")
        }

        try checkMeetingLiveEchoEvents(audio, onset: onset)
    }

    // The first native detector registers backends once per process, even for CPU-only
    // Silero. Avoid compiling Metal shaders on a fresh CI runner. Local replay needs Metal.
    private func prepareMeetingDetector() {
        guard ProcessInfo.processInfo.environment["OPENHOOT_TEST_SCOPE"] == "ci",
            getenv("TRANSCRIBE_BACKENDS") == nil
        else { return }
        setenv("TRANSCRIBE_BACKENDS", "cpu", 0)
        addTeardownBlock { unsetenv("TRANSCRIBE_BACKENDS") }
    }

    private func checkMeetingLiveEchoEvents(_ audio: (mic: [Float], system: [Float]), onset: Int) throws {
        final class Recognizer: LocalRecognizer {
            let maxChunkSamples = 16_000 * 20
            let onset: Int
            var decoded: [String] = []
            init(onset: Int) { self.onset = onset }

            func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
                // The short mic draft leads the next system decode and clips the first syllable.
                let text: String
                switch samples.count {
                case ..<32_000: text = "五虽然。"
                case ..<80_000: text = "五虽然准备时间只有两周。"
                case ..<onset: text = "这次活动主要面向新用户。"
                case ..<(onset + 24_000): text = "这次活动主要面向新用户。虽然准备时间。"
                default: text = "这次活动主要面向新用户。虽然准备时间只有两周。"
                }
                decoded.append(text)
                return text
            }
        }
        prepareMeetingDetector()
        let recognizer = Recognizer(onset: onset)
        let stream = try DictationTrackTranscriber(
            model: LocalSpeechModel.catalog[0], recognizer: recognizer, capture: .meeting)
        var events = [LiveSegmentEvent]()
        var start = 0
        // Let the system draft lag the first mic decode, catch up, then lag again.
        for offset in [-3_200, 11_200, 19_200, 32_000, 52_800, 64_000] {
            let end = onset + offset
            var stereo = [Float]()
            for i in start..<end {
                stereo.append(audio.mic[i])
                stereo.append(audio.system[i])
            }
            events += try stream.append(stereo)
            start = end
        }
        events += try stream.finish()
        // Suppression at publication is too late. Neither short echo window should reach ASR.
        XCTAssertFalse(recognizer.decoded.contains("五虽然。"))
        XCTAssertFalse(recognizer.decoded.contains("五虽然准备时间只有两周。"))
        var drafts = [String]()
        var finals = [String]()
        for case .dictationParagraph(_, let source, let text, let final) in events {
            XCTAssertEqual(source, .system, "onset \(onset), final \(final), text \(text)")
            if final { finals.append(text) } else { drafts.append(text) }
        }
        XCTAssertTrue(drafts.contains("这次活动主要面向新用户。"))
        XCTAssertTrue(drafts.contains("这次活动主要面向新用户。虽然准备时间。"))
        XCTAssertEqual(finals, ["这次活动主要面向新用户。虽然准备时间只有两周。"])
    }

    func testMeetingLiveEchoPreservesLocalDrafts() {
        let onset = 104_000
        let (echo, system) = latePlayback(at: onset)
        let remote = DictationTurn(source: .system, startSeconds: 0.544, endSeconds: 6.272, text: "这次活动主要面向新用户。")
        let draft = DictationTurn(source: .microphone, startSeconds: 6.496, endSeconds: 8.384, text: "我想补充一句。")
        let silence = [Float](repeating: 0, count: system.count)
        var voice = silence
        var interruption = echo
        for i in onset..<voice.count {
            // Different pitch and cadence, similar energy to the echo.
            voice[i] = system[8_000 + (i - onset) * 5 / 4] * 0.2
            if i >= 8_200 * 16 { interruption[i] += voice[i] }
        }
        func hidden(_ mic: [Float], _ playback: [Float], meeting: Bool = true) -> Bool {
            var detector = DictationEcho(meeting: meeting)
            let end = 8_400 * 16
            // A packet can split a sample group. Only the recent playback should be needed.
            let split = onset + 3
            detector.append(microphone: Array(mic[..<split]), system: Array(playback[..<split]))
            detector.discard(before: 6_496 * 16)
            detector.append(microphone: Array(mic[split..<end]), system: Array(playback[split..<end]))
            return detector.isPreviewPlayback(draft, system: playback == silence ? [] : [remote])
        }
        XCTAssertFalse(hidden(voice, silence))
        XCTAssertFalse(hidden(voice, system))
        XCTAssertFalse(hidden(interruption, system))
        var stopped = system
        for i in 6_480 * 16..<stopped.count { stopped[i] = 0 }
        XCTAssertFalse(hidden(voice, stopped))
        XCTAssertFalse(hidden(echo, system, meeting: false))
        XCTAssertTrue(hidden(echo, system))
    }

    // Exercise live cancellation without initializing the native speech detector. Both
    // tracks keep playing across packet boundaries, including after the reply ends.
    func testMeetingIsolatesReplyPacketsDuringContinuousPlayback() throws {
        var filter = try MeetingEchoCanceller()
        var seed: UInt32 = 729
        let system = (0..<8_000).map { _ -> Float in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(Int32(bitPattern: seed)) / Float(Int32.max) * 0.2
        }
        let reply = 3_200..<6_400
        for start in stride(from: 0, to: system.count, by: 1_600) {
            let packet = start..<(start + 1_600)
            let voice = packet.map { reply.contains($0) ? 0.08 * sin(Float($0) * 0.13) : 0 }
            let mic = packet.map { i in
                let direct = i >= 985 ? system[i - 985] * 0.36 : 0
                let reflection = i >= 1_153 ? system[i - 1_153] * 0.18 : 0
                return voice[i - start] + direct - reflection
            }
            let blocks = filter.append(microphone: mic, system: Array(system[packet]))
            XCTAssertEqual(blocks.count, 1)
            let output = try XCTUnwrap(blocks.first?.mic)
            XCTAssertEqual(output.count, voice.count)
            let error = zip(output, voice).map { $0 - $1 }
            XCTAssertLessThan(error.reduce(0) { $0 + $1 * $1 } / Float(voice.count), 1e-5, "Packet at \(start)")
        }
    }

    func testMeetingIsolatesLiveReplyInsideContinuousRoomEcho() throws {
        final class Recognizer: LocalRecognizer {
            let maxChunkSamples = 16_000 * 20
            func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
                "Speech."
            }
        }
        let stream = try DictationTrackTranscriber(
            model: LocalSpeechModel.catalog[0], recognizer: Recognizer(), capture: .meeting)
        let voice = voicedSyllables().map { Float($0) / 32_768 }
        let reply = 48_000..<(48_000 + voice.count)
        let system = (0..<112_000).map { voice[($0 * 7 / 6) % voice.count] }
        var stereo = [Float]()
        let paths: [(Int, Float)] = [(985, 0.36), (1_153, -0.18), (1_615, 0.12), (2_543, 0.07), (3_809, -0.06)]
        for i in system.indices {
            var room: Float = 0
            for (delay, gain) in paths where i > delay {
                room += gain * (0.7 * system[i - delay] + 0.3 * system[i - delay - 1])
            }
            let echo = tanh(room * 6) * (0.13 + 0.035 * cos(Float(i) / 4_500))
            let mic = echo + (reply.contains(i) ? voice[i - reply.lowerBound] : 0)
            stereo.append(mic)
            stereo.append(system[i])
        }
        var live = false
        var final = [Range<Int>]()
        func check(_ events: [LiveSegmentEvent], at time: Int) {
            for case .dictationParagraph(let range, .microphone, _, let settled) in events {
                XCTAssertGreaterThanOrEqual(range.lowerBound, reply.lowerBound - 1_600)
                XCTAssertLessThanOrEqual(range.upperBound, reply.upperBound + 2_400)
                if settled { final.append(range) }
                if !settled && time < reply.upperBound { live = true }
            }
        }
        for i in stride(from: 0, to: stereo.count, by: 3_200) {
            check(try stream.append(Array(stereo[i..<(i + 3_200)])), at: i / 2 + 1_600)
        }
        check(try stream.finish(), at: system.count)
        XCTAssertTrue(live)
        XCTAssertEqual(final.count, 1)
        XCTAssertGreaterThan(try XCTUnwrap(final.first).clamped(to: reply).count, voice.count * 4 / 5)
    }

    func testMeetingSeparatesEchoFromAnImmediateReplyBeforeDecoding() throws {
        final class Recognizer: LocalRecognizer {
            let maxChunkSamples = 16_000 * 20
            var decoded: [[Float]] = []
            func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
                decoded.append(Array(samples))
                return "Utterance \(decoded.count)"
            }
        }
        prepareMeetingDetector()
        let recognizer = Recognizer()
        let stream = try DictationTrackTranscriber(
            model: LocalSpeechModel.catalog[0], recognizer: recognizer, capture: .meeting)
        let voice = voicedSyllables().map { Float($0) / 32768 }
        let bleed = voice.map { $0 * 0.22 }
        let reply = voice.map { -$0 }
        let replyStart = 48_000  // 840 ms of silence after the delayed copy.
        var stereo = [Float](repeating: 0, count: 2 * 80_000)
        for i in voice.indices {
            stereo[(8_000 + i) * 2 + 1] = voice[i]
            stereo[(10_560 + i) * 2] = bleed[i]
            stereo[(replyStart + i) * 2] = reply[i]
        }
        var events = [LiveSegmentEvent]()
        for i in stride(from: 0, to: stereo.count, by: 3_206) {
            events += try stream.append(Array(stereo[i..<min(i + 3_206, stereo.count)]))
        }
        events += try stream.finish()
        // Check what an untimed recognizer actually heard, including live previews.
        let replies = recognizer.decoded.filter { $0.contains(reply.prefix(1_600)) }
        XCTAssertTrue(replies.contains { $0.contains(reply) })
        XCTAssertFalse(replies.contains { $0.contains(bleed.suffix(1_600)) })
        var sources = [DictationSource]()
        for case .dictationParagraph(let samples, let source?, _, let final) in events {
            if final { sources.append(source) }
            if source == .microphone { XCTAssertGreaterThanOrEqual(samples.lowerBound, replyStart - 512) }
        }
        XCTAssertEqual(sources, [.system, .microphone])
    }

    func testMeetingCoalescedPacketsReplaceOnlyDraftsIncludingAnEmptyReplacement() throws {
        func paragraph(_ text: String, final: Bool = false) -> LiveSegmentEvent {
            .dictationParagraph(samples: 0..<1600, source: .system, text: text, isFinal: final)
        }
        let batches: [[LiveSegmentEvent]] = [
            [paragraph("A", final: true), paragraph("old")],
            [paragraph("B", final: true), paragraph("new"), paragraph("more")],
            [], [.partial(startSample: 0, text: "")], [paragraph("last")],
        ]
        func push(_ count: Int, meeting: Bool = true) throws -> [String] {
            var index = 0
            let events = try LocalTranscriptionProvider.push(
                Data(count: count * 32_000 * 4), channels: 2, meeting: meeting
            ) { samples in
                XCTAssertEqual(samples.count, 64_000)
                defer { index += 1 }
                return batches[index]
            }
            return events.map { LocalSpeechStream.token($0).text }
        }
        XCTAssertEqual(try push(3), ["A", "B", "new", "more"])
        XCTAssertEqual(try push(4), ["A", "B", ""])
        XCTAssertEqual(try push(5), ["A", "B", "last"])
        XCTAssertEqual(try push(5, meeting: false), ["A", "old", "B", "new", "more", "", "last"])
    }

    @MainActor
    func testMeetingStreamsSpeechThroughBothDetectorsAndDrainsTheTail() async throws {
        final class Weights: TranscriptionWeights {
            let requiresExclusiveSession = false
            func makeRecognizer() throws -> any LocalRecognizer { Recognizer() }
        }
        final class Recognizer: LocalRecognizer {
            let maxChunkSamples = 16_000 * 20
            func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
                "Short phrase."
            }
        }
        prepareMeetingDetector()
        let bytes = Data("synthetic weights".utf8)
        let model = fixture(bytes)
        try installSpeechFixture(model, bytes)
        let provider = LocalTranscriptionProvider(library: library) { _, _ in Weights() }
        let core = try CoreEngine(config: Configuration(environment: ["OPENHOOT_HOME": home.path]))
        core.makeMeetingStream = {
            LocalSpeechStream(model: model, useMetal: false, provider: provider, tracks: .meeting)
        }
        let log = CoreEventLog()
        let owner = UUID()
        let id = UUID()
        core.connect(id: owner, send: log.append)
        func send(_ command: AppMessage) { core.message(id: owner, data: Data(command.json.utf8)) }
        send(.meetingStart(id: id))
        let voice = voicedSyllables()
        var stereo = [Int16](repeating: 0, count: 2 * 128_000)
        for i in voice.indices {
            stereo[(8_000 + i) * 2 + 1] = voice[i]
            stereo[(10_560 + i) * 2] = voice[i] / 5
            stereo[(100_000 + i) * 2] = voice[i]
        }
        for i in stride(from: 0, to: stereo.count, by: 3_200) {
            send(.meetingAudio(id: id, pcm: Array(stereo[i..<(i + 3_200)]).withUnsafeBytes { Data($0) }))
        }
        try await until {
            (try? log.meetingUpdates().flatMap(\.turns).contains { $0.source == .system && !$0.isFinal }) == true
        }
        send(.meetingStop(id: id))
        try await until { (try? log.meetingUpdates().last?.ended) == true }
        let events = try log.meetingUpdates()
        XCTAssertTrue(events.allSatisfy { $0.id == id && $0.problem == nil })
        XCTAssertEqual(events.flatMap(\.turns).filter(\.isFinal).map(\.source), [.system, .microphone])
        XCTAssertEqual(events.filter(\.ended).count, 1)
        await core.shutdown()
        await provider.shutdown()
    }

    func testFinalOnlySplitsAtANaturalPauseNearTheRecordingLimit() throws {
        final class Recognizer: LocalRecognizer {
            let minSamplesPerDecode = 320
            let maxChunkSamples = 120 * AudioClip.sampleRate
            var lengths: [Int] = []
            func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
                lengths.append(samples.count)
                return "word"
            }
        }
        let recognizer = Recognizer()
        let session = FinalOnlyTranscriber(model: LocalSpeechModel.catalog[0], recognizer: recognizer)
        let rate = AudioClip.sampleRate
        let pause = (118 * rate - rate / 10)..<(118 * rate + rate / 10)
        var samples = Array(repeating: Float(0.25), count: recognizer.maxChunkSamples + rate / 10)
        for index in pause { samples[index] = 0.002 }  // Room tone between two voiced stretches.

        _ = try session.append(samples)
        let cut = try XCTUnwrap(recognizer.lengths.first)
        XCTAssertTrue((pause.lowerBound + rate / 50...pause.upperBound).contains(cut), "Cut at sample \(cut)")
        _ = try session.finish()
        XCTAssertEqual(recognizer.lengths, [cut, samples.count - cut])
    }

    func testUpgradeAcceptsOnlyUnchangedExistingInstallationsAndStillVerifiesTheirContents() async throws {
        let fm = FileManager.default
        let data = Data("weights".utf8)
        let old = fixture(data)
        let invalid = fixture(data, id: "invalid")
        let late = fixture(data, id: "late")
        func place(_ model: LocalSpeechModel, _ data: Data) throws -> URL {
            let directory = library.directory(for: model)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appending(path: model.files[0].name)
            try data.write(to: file, options: .atomic)
            return file
        }
        let original = try place(old, data)
        let bad = try place(invalid, Data("corrupt".utf8))
        try library.registerPreviousInstallations(for: [old, invalid, late])
        let other = try place(late, data)
        try library.registerPreviousInstallations(for: [old, invalid, late])
        let verifier = ModelFileVerifier()
        let result = try await library.prepareFiles(for: old, using: verifier)
        XCTAssertEqual(result.location.source, .openhoot)
        do {
            _ = try await library.prepareFiles(for: invalid, using: verifier)
            XCTFail("Pre-existing models must still match the catalog checksum")
        } catch { XCTAssertTrue(error is ModelFileError) }
        XCTAssertNil(library.location(for: late))
        XCTAssertEqual(try Data(contentsOf: original), data)
        XCTAssertEqual(try Data(contentsOf: other), data)
        XCTAssertEqual(try Data(contentsOf: bad), Data("corrupt".utf8))
        _ = try place(old, data)
        XCTAssertNil(library.location(for: old), "Replacing a registered file must not register its replacement")
    }

    func testInterruptedPublicationCanResumeOrDiscardWithoutLeavingWeightLinks() async throws {
        let fm = FileManager.default
        let bytes = Data("incoming weights".utf8)
        let original = Data("original".utf8)
        for action in ["resume", "discard", "supersede"] {
            let model = fixture(bytes, id: action)
            let destination = library.directory(for: model)
            let staging = ModelStaging(for: destination)
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            try original.write(to: destination.appending(path: "original"))
            try fm.createDirectory(at: staging.partial, withIntermediateDirectories: true)
            let name = model.files[0].name
            try bytes.write(to: staging.partial.appending(path: name))
            try ModelInstallation.record(model, in: staging.partial)
            let reserved = try ModelStaging.reservePrevious(for: staging.partial)
            if action == "discard" { try Data().write(to: staging.partial.appending(path: ".DS_Store")) }
            let incoming = reserved.appending(path: name)
            let identity = try XCTUnwrap(ModelFileIdentity(at: incoming))
            XCTAssertEqual(try fm.attributesOfItem(atPath: incoming.path)[.referenceCount] as? Int, 1)
            XCTAssertTrue(library.partialDownloadIDs.contains(model.id))
            let installer = ModelInstaller(library: library, verifier: ModelFileVerifier())
            switch action {
            case "resume":
                try await installer.install(model) { _ in }
                XCTAssertEqual(ModelFileIdentity(at: destination.appending(path: name)), identity)
                let backups = try fm.contentsOfDirectory(atPath: staging.parent.path).filter {
                    $0.hasPrefix(".previous-")
                }
                XCTAssertEqual(backups.count, 1)
                let backup = staging.parent.appending(path: try XCTUnwrap(backups.first))
                XCTAssertEqual(try Data(contentsOf: backup.appending(path: "original")), original)
            case "discard":
                try await library.discardPartialDownload(for: model)
                XCTAssertEqual(try Data(contentsOf: destination.appending(path: "original")), original)
            default:
                let abandoned = staging.parent.appending(path: ".older.partial")
                try fm.moveItem(at: staging.partial, to: abandoned)
                try await installer.install(
                    model, download: { _, part, _ in try bytes.write(to: part) }, progress: { _ in })
                XCTAssertFalse(fm.fileExists(atPath: abandoned.path))
            }
            XCTAssertFalse(fm.fileExists(atPath: reserved.path))
            XCTAssertFalse(library.partialDownloadIDs.contains(model.id))
        }
    }

    func testInterruptedReservationOnlyCleansUpItsOwnMarkerAndFinderMetadata() throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let staging = ModelStaging(for: library.directory(for: model))
        try fm.createDirectory(at: staging.partial, withIntermediateDirectories: true)
        let file = staging.partial.appending(path: model.files[0].name)
        try bytes.write(to: file)
        try ModelInstallation.record(model, in: staging.partial)
        let receipt = staging.partial.appending(path: ModelInstallation.recordName)
        for step in ["intent", "empty", "linked", "finderBeforeLink", "finderAfterLink", "unrelated"] {
            let name = ".previous-\(UUID())"
            let intent = staging.partial.appending(path: name)
            let reserved = staging.parent.appending(path: name)
            let marker = reserved.appending(path: name)
            try fm.linkItem(at: receipt, to: intent)
            if step != "intent" { try fm.createDirectory(at: reserved, withIntermediateDirectories: false) }
            if step == "linked" || step == "finderAfterLink" { try fm.linkItem(at: receipt, to: marker) }
            let metadata = reserved.appending(path: ".DS_Store")
            if step == "finderBeforeLink" || step == "finderAfterLink" || step == "unrelated" {
                try bytes.write(to: metadata)
            }
            if step == "unrelated" { try fm.copyItem(at: receipt, to: marker) }
            try ModelStaging.recoverPublication(in: staging.partial)
            XCTAssertFalse(fm.fileExists(atPath: intent.path))
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            if step == "unrelated" {
                XCTAssertEqual(try Data(contentsOf: marker), try Data(contentsOf: receipt))
                XCTAssertEqual(try Data(contentsOf: metadata), bytes)
            } else {
                XCTAssertFalse(fm.fileExists(atPath: reserved.path), step)
            }
        }
    }

    func testReservationCleanupDoesNotFollowSymlinksOrRemoveDirectoriesNamedLikeFinderMetadata() throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let staging = ModelStaging(for: library.directory(for: model))
        try fm.createDirectory(at: staging.partial, withIntermediateDirectories: true)
        try bytes.write(to: staging.partial.appending(path: model.files[0].name))
        try ModelInstallation.record(model, in: staging.partial)
        func reservation() throws -> URL {
            let name = ".previous-\(UUID())"
            try fm.linkItem(
                at: staging.partial.appending(path: ModelInstallation.recordName),
                to: staging.partial.appending(path: name))
            return staging.parent.appending(path: name)
        }

        let other = home.appending(path: "other")
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let metadata = other.appending(path: ".DS_Store")
        try bytes.write(to: metadata)
        let redirect = try reservation()
        try fm.createSymbolicLink(at: redirect, withDestinationURL: other)
        let directory = try reservation().appending(path: ".DS_Store")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: directory.appending(path: "original"))

        try ModelStaging.recoverPublication(in: staging.partial)
        XCTAssertEqual(try Data(contentsOf: metadata), bytes)
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: "original")), bytes)
    }

    func testFailedPublicationReturnsTheVerifiedDownloadToStaging() throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let missing = library.directory(for: model)
        let staging = ModelStaging(for: missing)
        try fm.createDirectory(at: staging.partial, withIntermediateDirectories: true)
        let file = staging.partial.appending(path: model.files[0].name)
        try bytes.write(to: file)
        try ModelInstallation.record(model, in: staging.partial)
        XCTAssertThrowsError(try ModelInstaller.exchange(staging.partial, with: missing, preservePrevious: true))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: staging.parent.path), [staging.partial.lastPathComponent])
    }

    func testCompletedPublicationCanBeDiscardedWithoutReadingTheProtectedBackup() async throws {
        let fm = FileManager.default
        let bytes = Data("new".utf8)
        let model = fixture(bytes)
        let destination = library.directory(for: model)
        let staging = ModelStaging(for: destination)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let original = Data("previous".utf8)
        try original.write(to: destination.appending(path: "original"))
        try fm.createDirectory(at: staging.partial, withIntermediateDirectories: true)
        try bytes.write(to: staging.partial.appending(path: model.files[0].name))
        try ModelInstallation.record(model, in: staging.partial)
        let backup = try ModelStaging.reservePrevious(for: staging.partial)
        // The parent is writable, but looking up a filename inside the old directory is denied.
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: destination.path)
        var protected = destination
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: protected.path) }
        XCTAssertTrue(try ModelStaging.hasDownload(in: staging.partial))
        try ModelStaging.swap(backup, destination)
        protected = backup
        XCTAssertFalse(try ModelStaging.hasDownload(in: staging.partial))
        XCTAssertFalse(library.partialDownloadIDs.contains(model.id))
        try await library.discardPartialDownload(for: model)
        XCTAssertFalse(fm.fileExists(atPath: staging.partial.path))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backup.path)
        XCTAssertEqual(try Data(contentsOf: backup.appending(path: "original")), original)
        _ = try await library.prepareFiles(for: model, using: ModelFileVerifier())
    }

    func testDiscardAfterInterruptedExchangePreservesTheReplacedDirectory() async throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let destination = library.directory(for: model)
        let staging = ModelStaging(for: destination)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        try bytes.write(to: destination.appending(path: "original"))
        try fm.createDirectory(at: staging.partial, withIntermediateDirectories: true)
        try bytes.write(to: staging.partial.appending(path: model.files[0].name))
        try ModelInstallation.record(model, in: staging.partial)
        // Even an identical receipt in a previous installation is not the freshly linked receipt.
        try fm.copyItem(
            at: staging.partial.appending(path: ModelInstallation.recordName),
            to: destination.appending(path: ModelInstallation.recordName))
        try ModelInstaller.exchange(staging.partial, with: destination, preservePrevious: true)
        XCTAssertFalse(library.partialDownloadIDs.contains(model.id), "A published receipt alone cannot resume")
        // Simulate relaunch and Discard before the publisher has cleaned up its staging folder.
        try await library.discardPartialDownload(for: model)
        let backup = try XCTUnwrap(
            fm.contentsOfDirectory(atPath: staging.parent.path).first { $0.hasPrefix(".previous-") })
        XCTAssertEqual(try Data(contentsOf: staging.parent.appending(path: backup + "/original")), bytes)
        XCTAssertFalse(library.partialDownloadIDs.contains(model.id))
        _ = try await library.prepareFiles(for: model, using: ModelFileVerifier())
    }

    func testOnlyOneWriterCanClaimAnAbsentResumeMarker() async throws {
        let first = library
        let second = library
        try FileManager.default.createDirectory(at: first.root, withIntermediateDirectories: true)
        let expected = first.resumingDownload()
        XCTAssertNil(expected)
        async let speech = first.saveResumingDownload("speech", replacing: expected)
        async let polish = second.saveResumingDownload("polish", replacing: expected)
        let (wonSpeech, wonPolish) = try await (speech, polish)
        XCTAssertNotEqual(wonSpeech, wonPolish)
        let winner = wonSpeech ? "speech" : "polish"
        XCTAssertEqual(library.resumingDownload(), winner)
        XCTAssertFalse(try library.saveResumingDownload("another"))
        XCTAssertFalse(try library.saveResumingDownload(nil, replacing: expected))
        XCTAssertEqual(library.resumingDownload(), winner)
    }

    func testStaleReplacementAndDiscardPreserveTheNewResumeMarker() async throws {
        let model = fixture(Data("weights".utf8))
        XCTAssertFalse(try library.saveResumingDownload(nil, replacing: model.id))
        XCTAssertTrue(try library.saveResumingDownload(model.id))
        XCTAssertTrue(try library.saveResumingDownload("new", replacing: model.id))
        XCTAssertFalse(try library.saveResumingDownload("stale", replacing: model.id))
        try await library.discardPartialDownload(for: model)
        XCTAssertEqual(library.resumingDownload(), "new")
        XCTAssertTrue(try library.saveResumingDownload(nil, replacing: "new"))
        XCTAssertNil(library.resumingDownload())
    }

    func testUnreadableResumeMarkerSurvivesAnAttemptToClaimItAndAnUnrelatedDiscard() async throws {
        try FileManager.default.createDirectory(at: library.root, withIntermediateDirectories: true)
        let marker = library.root.appending(path: "resuming-download")
        let invalid = Data([0xff, 0x80])
        try invalid.write(to: marker)
        XCTAssertNil(library.resumingDownload())
        XCTAssertThrowsError(try library.saveResumingDownload("speech", replacing: nil))
        XCTAssertThrowsError(try library.saveResumingDownload(nil, replacing: "speech"))
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let staging = ModelStaging(for: library.directory(for: model))
        try FileManager.default.createDirectory(at: staging.partial, withIntermediateDirectories: true)
        try bytes.write(to: staging.partial.appending(path: model.files[0].name))
        try ModelInstallation.record(model, in: staging.partial)
        try await library.discardPartialDownload(for: model)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.partial.path))
        XCTAssertEqual(try Data(contentsOf: marker), invalid)
    }

    func testUpgradeReadsExistingModelsAndSelectionThroughASymlinkedRoot() async throws {
        let fm = FileManager.default
        let storage = home.appending(path: "storage")
        try fm.createDirectory(at: storage, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: library.root, withDestinationURL: storage)
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let directory = library.directory(for: model)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: directory.appending(path: model.files[0].name))
        try library.registerPreviousInstallations(for: [model])
        try library.save(.init(model: model))
        try library.saveResumingDownload(model.id)
        try library.registerPreviousInstallations()
        XCTAssertEqual(try library.selection().model?.id, model.id)
        XCTAssertEqual(library.resumingDownload(), model.id)
        _ = try await library.prepareFiles(for: model, using: ModelFileVerifier())
    }

    func testUpgradeVerifiesCompletedStagingFilesAndFullPartsWithoutDownloadingAgain() async throws {
        let bytes = Data("weights".utf8)
        let model = fixture(bytes, secondPart: bytes)
        let invalid = fixture(bytes, id: "invalid")
        let replaced = fixture(bytes, id: "replaced")
        func stage(_ model: LocalSpeechModel, _ data: Data) throws -> URL {
            let directory = ModelStaging(for: library.directory(for: model)).partial
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: model.files[0].name))
            return directory
        }
        let directory = try stage(model, bytes)
        try bytes.write(to: directory.appending(path: model.files[1].name + ".part"))
        _ = try stage(invalid, Data("corrupt".utf8))
        let other = try stage(replaced, bytes)
        try library.registerPreviousInstallations(for: [model, invalid, replaced])
        try bytes.write(to: other.appending(path: replaced.files[0].name), options: .atomic)
        let installer = ModelInstaller(library: library, verifier: ModelFileVerifier())
        try await installer.install(model) { _ in }
        XCTAssertEqual(library.location(for: model)?.source, .openhoot)
        for rejected in [invalid, replaced] {
            do {
                try await installer.install(rejected) { _ in }
                XCTFail("A corrupted or replaced component cannot be published")
            } catch { XCTAssertTrue(error is ModelFileError) }
            XCTAssertNil(library.location(for: rejected))
        }
    }

    func testInterruptedTransferIsRecordedBeforeVerificationAndRename() async throws {
        let bytes = Data("weights".utf8)
        for renamed in [false, true] {
            let model = fixture(bytes, id: renamed ? "renamed" : "verifying")
            let installer = ModelInstaller(library: library, verifier: ModelFileVerifier())
            let interrupted: ModelInstaller.Download = { file, part, _ in
                let stage = part.deletingLastPathComponent()
                let receipt = try XCTUnwrap(ModelInstallation.recorded(in: stage))
                try bytes.write(to: part)
                if renamed {
                    try FileManager.default.moveItem(at: part, to: part.deletingPathExtension())
                    XCTAssertTrue(receipt.contains(file, at: part.deletingPathExtension()))
                }
                throw CancellationError()
            }
            do {
                try await installer.install(model, download: interrupted) { _ in }
                XCTFail("An interrupted transfer cannot publish a model")
            } catch is CancellationError {}
            try await installer.install(model) { _ in }
            XCTAssertEqual(library.location(for: model)?.source, .openhoot)
        }
    }

    func testInterruptedHubLinkCanResumeBeforeItsReceiptWasSaved() async throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let file = model.files[0]
        let blobs = home.appending(path: "hub/models--example--fixture/blobs")
        let source = blobs.appending(path: file.sha256)
        let destination = library.directory(for: model)
        let stage = ModelStaging(for: destination).partial
        try fm.createDirectory(at: blobs, withIntermediateDirectories: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        try bytes.write(to: source)
        try fm.linkItem(at: source, to: stage.appending(path: file.name))
        try await ModelInstaller(library: library, verifier: ModelFileVerifier()).install(model) { _ in }
        XCTAssertEqual(library.location(for: model)?.source, .openhoot)
        XCTAssertEqual(ModelFileIdentity(at: source), ModelFileIdentity(at: destination.appending(path: file.name)))
    }

    func testLooseFilesInStagingDoNotCountAsCompletedDownloads() async throws {
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let destination = library.directory(for: model)
        let stage = ModelStaging(for: destination).partial
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        let installer = ModelInstaller(library: library, verifier: ModelFileVerifier())
        for suffix in ["", ".part"] {
            let file = stage.appending(path: model.files[0].name + suffix)
            try bytes.write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                try await installer.install(
                    model, download: { _, _, _ in XCTFail("Unexpected transfer") }, progress: { _ in })
                XCTFail("Unregistered files cannot be published")
            } catch { XCTAssertTrue(error is ModelFileError) }
            XCTAssertNil(library.location(for: model))
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testInterruptedDownloadAfterLastByteCanVerifyAndResumeOffline() async throws {
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let installer = ModelInstaller(library: library, verifier: ModelFileVerifier())
        let interrupted: ModelInstaller.Download = { _, part, _ in
            try bytes.write(to: part)
            throw CancellationError()
        }
        do {
            try await installer.install(model, download: interrupted) { _ in }
            XCTFail("The interrupted download cannot activate the model")
        } catch is CancellationError {}
        XCTAssertNil(library.location(for: model))
        try await installer.install(model) { _ in }
        XCTAssertEqual(library.location(for: model)?.source, .openhoot)
    }

    func testDownloadReusesVerifiedPartsAndPublishesOnlyTheCompleteModel() async throws {
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        let model = fixture(first, secondPart: second)
        let installer = ModelInstaller(library: library, verifier: ModelFileVerifier())
        let destination = library.directory(for: model)
        let staged = ModelStaging(for: destination).partial
        let corrupt: ModelInstaller.Download = { file, part, report in
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            let bytes = file.name == "fixture.gguf" ? first : Data(repeating: 0, count: second.count)
            try bytes.write(to: part)
            report(Int64(bytes.count))
        }
        do {
            try await installer.install(model, download: corrupt) { _ in }
            XCTFail("A failed checksum must prevent publication")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("failed verification"))
        }
        XCTAssertNil(library.location(for: model))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: staged.path).sorted(),
            [".installation.json", "fixture.gguf"])
        let repair: ModelInstaller.Download = { file, part, report in
            XCTAssertEqual(file.name, "part2.gguf")
            try second.write(to: part)
            report(Int64(second.count))
        }
        try await installer.install(model, download: repair) { _ in }
        XCTAssertEqual(try Data(contentsOf: destination.appending(path: "fixture.gguf")), first)
        XCTAssertEqual(try Data(contentsOf: destination.appending(path: "part2.gguf")), second)
        XCTAssertFalse(library.partialDownloadIDs.contains(model.id))
    }

    func testInstallHardLinksAnOlderHubSnapshotOfflineAndSurvivesCacheEviction() async throws {
        let weights = Data("cached weights".utf8)
        let model = fixture(weights)
        let fm = FileManager.default
        let repository = home.appending(path: "hub/models--example--fixture")
        let blob = repository.appending(path: "blobs/weights")
        let snapshot = repository.appending(path: "snapshots/older")
        try fm.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try weights.write(to: blob)
        try fm.createSymbolicLink(
            atPath: snapshot.appending(path: "fixture.gguf").path, withDestinationPath: "../../blobs/weights")

        let installer = ModelInstaller(library: library, verifier: ModelFileVerifier())
        let progress = ReportedBytes()
        try await installer.install(model) { progress.add($0) }
        XCTAssertEqual(progress.first, model.bytes)
        XCTAssertEqual(library.location(for: model)?.source, .openhoot)
        let installed = library.directory(for: model).appending(path: "fixture.gguf")
        let attrs = try fm.attributesOfItem(atPath: installed.path)
        XCTAssertEqual(attrs[.type] as? FileAttributeType, .typeRegular)
        XCTAssertEqual(try XCTUnwrap(ModelFileIdentity(at: installed)), try XCTUnwrap(ModelFileIdentity(at: blob)))
        try fm.removeItem(at: repository)
        try await installer.install(model) { _ in }
        XCTAssertEqual(try Data(contentsOf: installed), weights)

    }

    func testHubSnapshotCannotLinkAFileFromOutsideTheCache() async throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let snapshot = home.appending(path: "hub/models--example--fixture/snapshots/012345")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        let source = home.appending(path: "hub-other/fixture.gguf")
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: source)
        try fm.createSymbolicLink(at: snapshot.appending(path: model.files[0].name), withDestinationURL: source)
        XCTAssertNil(library.location(for: model))
        XCTAssertTrue(library.installedLocations(for: [model]).isEmpty)
        let installer = ModelInstaller(library: library, verifier: ModelFileVerifier())
        do {
            try await installer.install(model) { _ in }
            XCTFail("Files outside the Hub cache are not installation sources")
        } catch { XCTAssertTrue(error is ModelFileError) }
        XCTAssertFalse(fm.fileExists(atPath: library.directory(for: model).path))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testSelectionCannotReadTheHubDirectlyWhenOpenHootCannotPublishIt() async throws {
        let fm = FileManager.default
        let library = self.library
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let snapshot = home.appending(path: "hub/models--example--fixture/snapshots/012345")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try bytes.write(to: snapshot.appending(path: model.files[0].name))
        let parent = library.directory(for: model).deletingLastPathComponent()
        try fm.createDirectory(at: parent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("occupied".utf8).write(to: parent)

        let verifier = ModelFileVerifier()
        do {
            _ = try await library.prepareFiles(for: model, using: verifier)
            XCTFail("Selection must use a hard link inside the OpenHoot model library")
        } catch { XCTAssertFalse(error is CancellationError) }
        XCTAssertEqual(try Data(contentsOf: snapshot.appending(path: model.files[0].name)), bytes)
        do {
            try await ModelInstaller(library: library, verifier: verifier).install(model) { _ in }
            XCTFail("An explicit install must publish the files")
        } catch { XCTAssertFalse(error is CancellationError) }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.prepareFiles(for: model, using: verifier)
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled imports must stop")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testCorruptSnapshotDoesNotEnableAnUnrelatedLocalFile() async throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let name = model.files[0].name
        let snapshot = home.appending(path: "hub/models--example--fixture/snapshots/012345")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data("corrupt".utf8).write(to: snapshot.appending(path: name))
        try bytes.write(to: home.appending(path: name))
        let installer = ModelInstaller(library: library, verifier: ModelFileVerifier())
        do {
            try await installer.install(model) { _ in }
            XCTFail("Cache-only setup must not use a loose file")
        } catch { XCTAssertTrue(error is ModelFileError) }
        XCTAssertFalse(fm.fileExists(atPath: library.directory(for: model).path))
        XCTAssertFalse(library.partialDownloadIDs.contains(model.id))
    }

    func testInstallPublishesVerifiedFilesFromBlobsAndIncompleteSnapshots() async throws {
        let fm = FileManager.default
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        let model = fixture(first, secondPart: second)
        let hub = home.appending(path: "hub")
        let repo = hub.appending(path: "models--example--fixture")
        let blob = repo.appending(path: "blobs").appending(path: model.files[0].sha256)
        let oldFile = repo.appending(path: "snapshots/older").appending(path: model.files[1].name)
        for dir in [blob.deletingLastPathComponent(), oldFile.deletingLastPathComponent()] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try first.write(to: blob)
        try second.write(to: oldFile)

        var installed = [SpeechModelLibrary]()
        for contended in [false, true] {
            let library = SpeechModelLibrary(
                home: home.appending(path: contended ? "busy" : "free"), hubCache: hub)
            let destination = library.directory(for: model)
            let staging = ModelStaging(for: destination)
            let lock = contended ? try staging.lock() : nil
            defer { if let lock { close(lock) } }
            if contended {
                let pinned = repo.appending(path: "snapshots").appending(path: model.revision)
                try fm.createDirectory(at: pinned, withIntermediateDirectories: true)
                for file in model.files {
                    try Data(repeating: 0, count: Int(file.bytes)).write(to: pinned.appending(path: file.name))
                }
            }
            let installer = ModelInstaller(library: library, verifier: ModelFileVerifier()) { _ in
                let held = try XCTUnwrap(lock, "Only the contended install should wait")
                XCTAssertEqual(flock(held, LOCK_UN), 0)
            }
            try await installer.install(model) { _ in }
            XCTAssertEqual(library.location(for: model)?.source, .openhoot)
            for (file, source) in zip(model.files, [blob, oldFile]) {
                let owned = try XCTUnwrap(ModelFileIdentity(at: destination.appending(path: file.name)))
                XCTAssertEqual(owned, ModelFileIdentity(at: source))
            }
            installed.append(library)
        }
        try fm.removeItem(at: hub)
        for library in installed {
            let usable = try await library.prepareFiles(for: model, using: ModelFileVerifier()).location
            XCTAssertEqual(usable.source, .openhoot)
        }
    }

    func testWaitingInstallCanCancelWhileTheVerifierIsBusyAndThereIsNoFallback() async throws {
        let library = self.library
        let model = fixture(Data("weights".utf8))
        let staging = ModelStaging(for: library.directory(for: model))
        let lock = try staging.lock()
        defer { staging.unlock(lock) }
        let verifier = ModelFileVerifier()
        let busy = expectation(description: "Another model is being verified")
        let release = DispatchSemaphore(value: 0)
        func occupy(_ verifier: isolated ModelFileVerifier) {
            busy.fulfill()
            _ = release.wait(timeout: .now() + 3)
        }
        let other = Task { await occupy(verifier) }
        await fulfillment(of: [busy], timeout: 1)
        let retry = expectation(description: "The installer is waiting for its lock")
        let installer = ModelInstaller(library: library, verifier: verifier) { _ in
            retry.fulfill()
            try await Task.sleep(for: .seconds(10))
        }
        let waiting = Task { try await installer.install(model) { _ in } }
        await fulfillment(of: [retry], timeout: 1)
        waiting.cancel()
        do {
            try await waiting.value
            XCTFail("Waiting for the lock should be cancellable")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        release.signal()
        await other.value
    }

    func testExplicitInstallCanWaitForCachePublicationOrCancelWhileTheImporterHoldsTheLock() async throws {
        let fm = FileManager.default
        let library = self.library
        let bytes = Data("cached weights".utf8)
        let model = fixture(bytes)
        let destination = library.directory(for: model)
        let staging = ModelStaging(for: destination)
        let file = model.files[0]
        let snapshot = home.appending(path: "hub/models--example--fixture/snapshots/012345")
        let source = snapshot.appending(path: file.name)
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try bytes.write(to: source)
        let identity = try XCTUnwrap(ModelFileIdentity(at: source))
        let importLock = try staging.lock()
        defer { close(importLock) }

        func installer(notifying retry: XCTestExpectation) -> ModelInstaller {
            retry.assertForOverFulfill = false
            return ModelInstaller(library: library, verifier: ModelFileVerifier()) { delay in
                retry.fulfill()
                try await Task.sleep(for: delay)
            }
        }
        let waitingRetry = expectation(description: "The install is waiting for the preferred Hub model")
        let cancelRetry = expectation(description: "The install to cancel encountered the held lock")
        let waitingInstaller = installer(notifying: waitingRetry)
        let cancellableInstaller = installer(notifying: cancelRetry)
        let stopped = expectation(description: "The cancelled install finished before publication")
        let waiting = Task {
            try await waitingInstaller.install(model) { _ in }
        }
        let cancelled = Task {
            defer { stopped.fulfill() }
            try await cancellableInstaller.install(model) { _ in }
        }
        let selection = Task {
            return try await library.prepareFiles(for: model, using: ModelFileVerifier()).location
        }
        defer {
            waiting.cancel()
            cancelled.cancel()
            selection.cancel()
        }
        await fulfillment(of: [waitingRetry, cancelRetry], timeout: 1)
        cancelled.cancel()
        await fulfillment(of: [stopped], timeout: 1)

        try fm.createDirectory(at: staging.partial, withIntermediateDirectories: true)
        try fm.linkItem(at: source, to: staging.partial.appending(path: file.name))
        try ModelInstaller.publish(staging.partial, at: destination, for: model)
        try fm.removeItem(at: snapshot)
        XCTAssertEqual(flock(importLock, LOCK_UN), 0)
        let usable = try await selection.value
        XCTAssertEqual(usable.source, .openhoot)
        do {
            try await cancelled.value
            XCTFail("A cancelled install must stop")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        try await waiting.value
        let installed = try XCTUnwrap(ModelFileIdentity(at: destination.appending(path: file.name)))
        XCTAssertEqual(installed.device, identity.device)
        XCTAssertEqual(installed.inode, identity.inode)
    }

    func testHardLinkFailureDoesNotCopyOrReadTheOriginalInPlace() async throws {
        try XCTSkipIf(geteuid() == 0, "The fixture uses a directory without write permission")
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let snapshot = home.appending(path: "hub/models--example--fixture/snapshots/012345")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        let source = snapshot.appending(path: model.files[0].name)
        try bytes.write(to: source)
        let stage = ModelStaging(for: library.directory(for: model)).partial
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stage.path)
        let verifier = ModelFileVerifier()
        do {
            _ = try await library.prepareFiles(for: model, using: verifier)
            XCTFail("The stage is read-only")
        } catch { XCTAssertFalse(error is CancellationError) }
        XCTAssertEqual(verifier.completedChecks, 0)
        XCTAssertFalse(fm.fileExists(atPath: stage.path))
        XCTAssertFalse(fm.fileExists(atPath: library.directory(for: model).path))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testLockedHubFileIsSkippedWithoutHashingAndRetriedAfterUnlock() async throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let snapshot = home.appending(path: "hub/models--example--fixture/snapshots/012345")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        let source = snapshot.appending(path: model.files[0].name)
        try bytes.write(to: source)
        try fm.setAttributes([.immutable: true], ofItemAtPath: source.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: source.path) }
        let verifier = ModelFileVerifier()
        let rejected = try XCTUnwrap(ModelVerificationSources(model, in: library))
        do {
            _ = try await library.prepareFiles(for: model, using: verifier)
            XCTFail("A locked file cannot be hard-linked")
        } catch { XCTAssertTrue(error is ModelFileError) }
        XCTAssertEqual(verifier.completedChecks, 0)
        XCTAssertFalse(rejected.needsRecheck(in: library))

        try fm.setAttributes([.immutable: false], ofItemAtPath: source.path)
        XCTAssertTrue(rejected.needsRecheck(in: library))
        let installed = try await library.prepareFiles(for: model, using: verifier)
        XCTAssertEqual(installed.location.source, .openhoot)
        XCTAssertEqual(installed.identities, [try XCTUnwrap(ModelFileIdentity(at: source))])
        XCTAssertGreaterThan(verifier.completedChecks, 0, "The unlocked file must be verified before use.")
    }

    func testAutomaticRetryDetectsTimestampPreservingRepairAmongManySnapshots() async throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let snapshots = home.appending(path: "hub/models--example--fixture/snapshots")
        let date = Date(timeIntervalSince1970: 1_500_000_000)
        // More distinct corrupt files than the verifier can keep in its checksum cache.
        for number in 10...29 {
            let directory = snapshots.appending(path: String(number))
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("corrupt".utf8).write(to: directory.appending(path: model.files[0].name))
        }
        let last = snapshots.appending(path: "29").appending(path: model.files[0].name)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: last.path)
        let verifier = ModelFileVerifier()
        func reject() async throws {
            do {
                _ = try await library.prepareFiles(for: model, using: verifier)
                XCTFail("All cached copies have the wrong checksum.")
            } catch { XCTAssertTrue(error is ModelFileError) }
        }
        let first = try XCTUnwrap(ModelVerificationSources(model, in: library))
        try await reject()
        XCTAssertFalse(first.needsRecheck(in: library), "A failed import must not schedule itself.")
        try fm.removeItem(at: snapshots.appending(path: "10"))
        XCTAssertTrue(first.needsRecheck(in: library))

        let retry = try XCTUnwrap(ModelVerificationSources(model, in: library))
        try await reject()
        XCTAssertFalse(retry.needsRecheck(in: library))
        // Repair the same inode before the desktop processes the retry's failure.
        let writer = try FileHandle(forWritingTo: last)
        try writer.write(contentsOf: bytes)
        try writer.close()
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: last.path)
        XCTAssertTrue(retry.needsRecheck(in: library))
        let repaired = try await library.prepareFiles(for: model, using: verifier)
        XCTAssertEqual(repaired.identities.first, ModelFileIdentity(at: last))
    }

    func testRejectionRechecksSnapshotsAddedDuringVerification() throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let snapshots = home.appending(path: "hub/models--example--fixture/snapshots")
        let first = snapshots.appending(path: model.revision)
        try fm.createDirectory(at: first, withIntermediateDirectories: true)
        try Data("corrupt".utf8).write(to: first.appending(path: model.files[0].name))
        let attempt = try XCTUnwrap(ModelVerificationSources(model, in: library))
        XCTAssertFalse(attempt.needsRecheck(in: library))

        let later = snapshots.appending(path: "later")
        try fm.createDirectory(at: later, withIntermediateDirectories: true)
        try bytes.write(to: later.appending(path: model.files[0].name))
        XCTAssertTrue(attempt.needsRecheck(in: library))
    }

    func testOfflineRecheckUsesAnIndividualFileFromAnIncompleteSnapshot() async throws {
        let fm = FileManager.default
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        let model = fixture(first, secondPart: second)
        let snapshots = home.appending(path: "hub/models--example--fixture/snapshots")
        let complete = snapshots.appending(path: model.revision)
        let partial = snapshots.appending(path: "partial")
        try fm.createDirectory(at: complete, withIntermediateDirectories: true)
        try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        let correct = partial.appending(path: model.files[1].name)
        try first.write(to: complete.appending(path: model.files[0].name))
        try second.write(to: correct)
        XCTAssertNil(library.location(for: model), "Separate components cannot enable automatic import.")
        XCTAssertNil(ModelVerificationSources(model, in: library))
        try fm.removeItem(at: correct)
        try Data("broken".utf8).write(to: complete.appending(path: model.files[1].name))
        let verifier = ModelFileVerifier()
        let rejected = try XCTUnwrap(ModelVerificationSources(model, in: library))
        do {
            _ = try await library.prepareFiles(for: model, using: verifier)
            XCTFail("The complete snapshot has a corrupt component.")
        } catch { XCTAssertTrue(error is ModelFileError) }
        XCTAssertFalse(rejected.needsRecheck(in: library))
        try second.write(to: correct)
        XCTAssertEqual(library.locations(for: model).count, 1)
        XCTAssertTrue(rejected.needsRecheck(in: library))
        let repaired = try await library.prepareFiles(for: model, using: verifier)
        XCTAssertEqual(repaired.identities[1], ModelFileIdentity(at: correct))

        // Both installed files now share their inodes with the only complete snapshot.
        let shared = complete.appending(path: model.files[1].name)
        try fm.removeItem(at: shared)
        try fm.moveItem(at: correct, to: shared)
        let writer = try FileHandle(forWritingTo: shared)
        try writer.write(contentsOf: Data("broken".utf8))
        try writer.close()
        XCTAssertTrue(library.hasInstallation(for: model))
        try second.write(to: correct)
        let restored = try await library.prepareFiles(for: model, using: verifier)
        XCTAssertEqual(restored.identities[1], ModelFileIdentity(at: correct))
        XCTAssertEqual(try Data(contentsOf: shared), Data("broken".utf8))
    }

    func testRepeatedUseSkipsAnUnchangedCorruptHubFileAndRetriesAfterRepair() async throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let model = fixture(bytes)
        let name = model.files[0].name
        let repo = home.appending(path: "hub/models--example--fixture")
        let blob = repo.appending(path: "blobs/weights")
        let snapshot = repo.appending(path: "snapshots/012345")
        for dir in [blob.deletingLastPathComponent(), snapshot] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("corrupt".utf8).write(to: blob)
        let originalDate = Date(timeIntervalSince1970: 1_500_000_000)
        try fm.setAttributes([.modificationDate: originalDate], ofItemAtPath: blob.path)
        let original = try XCTUnwrap(ModelFileIdentity(at: blob))
        try fm.createSymbolicLink(
            atPath: snapshot.appending(path: name).path, withDestinationPath: "../../blobs/weights")

        let stage = ModelStaging(for: library.directory(for: model)).partial
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        XCTAssertFalse(
            library.partialDownloadIDs.contains(model.id), "An empty stage left by a previous run has nothing to resume"
        )
        let verifier = ModelFileVerifier()
        func rejectCorruptSnapshot() async {
            do {
                _ = try await library.prepareFiles(for: model, using: verifier)
                XCTFail("The cache entry is corrupt")
            } catch { XCTAssertTrue(error is ModelFileError) }
        }
        let rejected = try XCTUnwrap(ModelVerificationSources(model, in: library))
        await rejectCorruptSnapshot()
        XCTAssertFalse(rejected.needsRecheck(in: library))
        XCTAssertFalse(fm.fileExists(atPath: stage.path))
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        let part = stage.appending(path: name + ".part")
        try bytes.prefix(3).write(to: part)
        // Creating and removing even a temporary link would change the directory's timestamp.
        let untouched = Date(timeIntervalSince1970: 1_000_000_000)
        try fm.setAttributes([.modificationDate: untouched], ofItemAtPath: stage.path)
        await rejectCorruptSnapshot()
        XCTAssertEqual(try Data(contentsOf: part), bytes.prefix(3))
        XCTAssertEqual(try fm.attributesOfItem(atPath: stage.path)[.modificationDate] as? Date, untouched)

        let writer = try FileHandle(forWritingTo: blob)
        try writer.write(contentsOf: bytes)
        try writer.close()
        try fm.setAttributes([.modificationDate: originalDate], ofItemAtPath: blob.path)
        XCTAssertEqual(try XCTUnwrap(ModelFileIdentity(at: blob)).inode, original.inode)
        XCTAssertEqual(try fm.attributesOfItem(atPath: blob.path)[.modificationDate] as? Date, originalDate)
        XCTAssertTrue(rejected.needsRecheck(in: library))
        let repaired = try await library.prepareFiles(for: model, using: verifier)
        XCTAssertEqual(repaired.location.source, .openhoot)
        XCTAssertEqual(
            try XCTUnwrap(ModelFileIdentity(at: repaired.location.directory.appending(path: name))),
            ModelFileIdentity(at: blob))
    }

    func testReplacedWeightsCannotInheritReadinessBeforeOrAfterPublicationToSettings() async throws {
        let bytes = Data("weights".utf8)
        let model = fixture(bytes, secondPart: bytes)
        let directory = library.directory(for: model)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in model.files { try bytes.write(to: directory.appending(path: file.name)) }
        try ModelInstallation.record(model, in: directory)
        let prepared = try await library.prepareFiles(for: model, using: ModelFileVerifier())
        let verified = try VerifiedModelFiles(model, in: library, identities: prepared.identities)
        XCTAssertFalse(verified.needsRecheck(in: library))

        // Another installation can have a valid receipt and the same sizes, but different bytes.
        try Data("corrupt".utf8).write(to: directory.appending(path: model.files[1].name), options: .atomic)
        try ModelInstallation.record(model, in: directory)
        XCTAssertTrue(library.hasInstallation(for: model))
        XCTAssertTrue(verified.needsRecheck(in: library))
        XCTAssertThrowsError(try VerifiedModelFiles(model, in: library, identities: prepared.identities))
    }

    func testTimestampPreservingWriteThroughAHardLinkInvalidatesASuccessfulChecksum() async throws {
        let fm = FileManager.default
        let bytes = Data("weights".utf8)
        let corrupt = Data("corrupt".utf8)
        let model = fixture(bytes)
        let directory = library.directory(for: model)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: model.files[0].name)
        let link = home.appending(path: "cached-weights")
        let date = Date(timeIntervalSince1970: 1_500_000_000)
        try bytes.write(to: file)
        try fm.linkItem(at: file, to: link)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let verifier = ModelFileVerifier()
        let before = try await verifier.verify(model, in: directory)

        let writer = try FileHandle(forWritingTo: link)
        try writer.write(contentsOf: corrupt)
        try writer.close()
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: link.path)
        XCTAssertEqual(try XCTUnwrap(ModelFileIdentity(at: file)).inode, before[0].inode)
        do {
            _ = try await verifier.verify(model, in: directory)
            XCTFail("The edited file must be checked again")
        } catch { XCTAssertTrue(error.localizedDescription.contains("verification")) }
        let linkedFile = try XCTUnwrap(ModelFileIdentity(at: link))
        let observed = await verifier.observedDigest(for: linkedFile)
        XCTAssertEqual(observed, fixture(corrupt).files[0].sha256)
    }

    func testRepeatedSelectionsOfMappedModelsVerifyRepairsAndReuseGoodWeights() async throws {
        let fm = FileManager.default
        let good = Data("weights".utf8)
        let bad = Data("corrupt".utf8)
        let model = fixture(good)
        let name = model.files[0].name
        let snapshot = home.appending(path: "hub/models--example--fixture/snapshots/012345").appending(path: name)
        let date = Date(timeIntervalSince1970: 1_500_000_000)
        func mappedFile(_ url: URL, _ data: Data) throws -> UnsafeMutableRawPointer {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            let address = mmap(nil, data.count, PROT_READ | PROT_WRITE, MAP_SHARED, handle.fileDescriptor, 0)
            return try XCTUnwrap(address == MAP_FAILED ? nil : address)
        }
        func rewrite(_ url: URL, with data: Data) throws {
            let writer = try FileHandle(forWritingTo: url)
            try writer.write(contentsOf: data)
            try writer.close()
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }

        let snapshotMap = try mappedFile(snapshot, good)
        defer { munmap(snapshotMap, good.count) }
        let verifier = ModelFileVerifier()
        let imported = try await library.prepareFiles(for: model, using: verifier)
        XCTAssertEqual(imported.location.source, .openhoot)
        let checksAfterImport = verifier.completedChecks
        XCTAssertGreaterThan(checksAfterImport, 0)

        for _ in 0..<3 {
            let found = try await library.prepareFiles(for: model, using: verifier)
            XCTAssertEqual(found.location, imported.location)
        }
        XCTAssertEqual(verifier.completedChecks, checksAfterImport, "Unchanged weights should reuse the checksum.")

        try rewrite(snapshot, with: bad)
        do {
            _ = try await library.prepareFiles(for: model, using: verifier)
            XCTFail("Changed mapped weights must fail verification immediately")
        } catch { XCTAssertTrue(error.localizedDescription.contains("verification")) }
        XCTAssertEqual(verifier.completedChecks, checksAfterImport + 1)

        try rewrite(snapshot, with: good)
        let ready = try await library.prepareFiles(for: model, using: verifier)
        XCTAssertEqual(ready.location, imported.location)
        XCTAssertEqual(verifier.completedChecks, checksAfterImport + 2)
    }

    func testAutomaticHubImportKeepsStagedComponentsAcrossAFailedAttempt() async throws {
        let fm = FileManager.default
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        let model = fixture(first, secondPart: second)
        let destination = library.directory(for: model)
        let stage = ModelStaging(for: destination).partial
        let snapshot = home.appending(path: "hub/models--example--fixture/snapshots/012345")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        let stagedFirst = stage.appending(path: "fixture.gguf")
        try first.write(to: stagedFirst)
        var completed = ModelInstallation()
        try completed.remember(model.files[0], in: stage)
        let original = try XCTUnwrap(ModelFileIdentity(at: stagedFirst))
        try first.write(to: snapshot.appending(path: "fixture.gguf"))
        let cachedSecond = snapshot.appending(path: "part2.gguf")
        try Data("broken".utf8).write(to: cachedSecond)
        let partialSecond = stage.appending(path: "part2.gguf.part")
        try second.prefix(2).write(to: partialSecond)
        try Data("old selection".utf8).write(to: stage.appending(path: "obsolete.gguf.part"))

        let verifier = ModelFileVerifier()
        do {
            _ = try await library.prepareFiles(for: model, using: verifier)
            XCTFail("The corrupt second file must prevent publication")
        } catch { XCTAssertTrue(error.localizedDescription.contains("verification")) }
        XCTAssertFalse(fm.fileExists(atPath: destination.path))
        XCTAssertEqual(ModelFileIdentity(at: stagedFirst), original)
        XCTAssertEqual(try Data(contentsOf: partialSecond), second.prefix(2))
        XCTAssertTrue(library.partialDownloadIDs.contains(model.id))

        try second.write(to: cachedSecond, options: .atomic)
        let ready = try await library.prepareFiles(for: model, using: verifier)
        XCTAssertEqual(ready.location.source, .openhoot)
        XCTAssertEqual(ModelFileIdentity(at: destination.appending(path: "fixture.gguf")), original)
        XCTAssertEqual(
            ModelFileIdentity(at: destination.appending(path: "part2.gguf")), ModelFileIdentity(at: cachedSecond))
        XCTAssertEqual(
            try fm.contentsOfDirectory(atPath: destination.path).sorted(),
            [".installation.json", "fixture.gguf", "part2.gguf"])
        XCTAssertFalse(fm.fileExists(atPath: stage.path))
    }

    func testInterruptedMultiFileDeletionRestoresAlreadyMovedComponents() throws {
        let weights = Data("weights".utf8)
        let secondPart = Data("secondPart".utf8)
        let model = fixture(weights, secondPart: secondPart)
        let dir = library.directory(for: model)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try weights.write(to: dir.appending(path: "fixture.gguf"))
        try secondPart.write(to: dir.appending(path: "part2.gguf"))
        try ModelInstallation.record(model, in: dir)
        let location = try XCTUnwrap(library.location(for: model))
        XCTAssertThrowsError(
            try library.moveToTrash(model, at: location) { file in
                if file.lastPathComponent == "part2.gguf" { throw CocoaError(.fileWriteNoPermission) }
                let moved = home.appending(path: "moved")
                try FileManager.default.moveItem(at: file, to: moved)
                return moved
            })
        XCTAssertEqual(try Data(contentsOf: dir.appending(path: "fixture.gguf")), weights)
        XCTAssertEqual(try Data(contentsOf: dir.appending(path: "part2.gguf")), secondPart)
    }

    func testRollbackAttemptsEveryFileAndReportsTheOriginalDeletionFailure() throws {
        let files = ["encoder", "decoder", "tokens"].map {
            LocalSpeechModel.File(role: .model, name: $0, bytes: 1, sha256: "")
        }
        let model = LocalSpeechModel(
            id: "rollback", familyID: "fixture", name: "Fixture", quantization: "Q8_0", languages: ["en"],
            repository: "example/rollback", isDownloadable: true,
            revision: "test", engine: .transcribeCpp, language: "en", itn: false, files: files, benchmark: nil)
        let dir = library.directory(for: model)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in files { try Data([1]).write(to: dir.appending(path: file.name)) }
        try ModelInstallation.record(model, in: dir)
        let location = try XCTUnwrap(library.location(for: model))
        let decoder = dir.appending(path: "decoder")
        XCTAssertThrowsError(
            try library.moveToTrash(model, at: location) { file in
                if file.lastPathComponent == "tokens" {
                    try Data([2]).write(to: decoder)
                    throw NSError(
                        domain: "Fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Deletion interrupted"])
                }
                let destination = home.appending(path: file.lastPathComponent)
                try fm.moveItem(at: file, to: destination)
                return destination
            }
        ) { error in
            XCTAssertTrue(error.localizedDescription.contains("Deletion interrupted"))
            XCTAssertTrue(error.localizedDescription.contains(decoder.path))
        }
        XCTAssertEqual(try Data(contentsOf: decoder), Data([2]))
        XCTAssertEqual(try Data(contentsOf: home.appending(path: "decoder")), Data([1]))
        XCTAssertEqual(try Data(contentsOf: dir.appending(path: "encoder")), Data([1]))
    }

    func testSharedDiscoveryUseAndDeletionPreserveOtherSnapshotsAndModels() async throws {
        let bytes = Data("shared fixture".utf8)
        let model = fixture(bytes)
        let repo = home.appending(path: "hub/models--example--fixture")
        let blob = repo.appending(path: "blobs/shared-weights")
        let pinned = repo.appending(path: "snapshots/012345/fixture.gguf")
        let older = repo.appending(path: "snapshots/previous/fixture.gguf")
        let fm = FileManager.default
        for file in [blob, pinned, older] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try bytes.write(to: blob)
        for file in [pinned, older] {
            try fm.createSymbolicLink(atPath: file.path, withDestinationPath: "../../blobs/shared-weights")
        }
        let sibling = pinned.deletingLastPathComponent().appending(path: "another-quant.gguf")
        try Data("another quant".utf8).write(to: sibling)
        let location = try XCTUnwrap(library.location(for: model))
        XCTAssertEqual(location.source, .hub)
        XCTAssertFalse(fm.fileExists(atPath: library.directory(for: model).path))
        try library.save(.init(model: model))
        func trash(_ file: URL) throws -> URL? {
            let destination = home.appending(path: UUID().uuidString)
            try fm.moveItem(at: file, to: destination)
            return destination
        }
        XCTAssertThrowsError(try library.moveToTrash(model, at: location, move: trash))
        try library.save(.init())
        try library.moveToTrash(model, at: location, move: trash)
        XCTAssertFalse(fm.fileExists(atPath: pinned.path))
        XCTAssertEqual(try Data(contentsOf: older), bytes)
        XCTAssertTrue(fm.fileExists(atPath: sibling.path))
        let fallback = try XCTUnwrap(library.location(for: model))
        XCTAssertEqual(fallback.directory.lastPathComponent, "previous")
        try library.moveToTrash(model, at: fallback, move: trash)
        XCTAssertFalse(fm.fileExists(atPath: blob.path))
        XCTAssertNil(library.location(for: model))

        let sharedFolder = home.appending(path: "shared")
        try fm.createDirectory(at: sharedFolder, withIntermediateDirectories: true)
        try bytes.write(to: sharedFolder.appending(path: "fixture.gguf"))
        XCTAssertNil(library.location(for: model))
    }

    @MainActor
    func testCorruptPreferenceAndMissingSelectedWeightsNeverChooseCloud() async throws {
        let speech = LocalSpeech(library: library)
        XCTAssertThrowsError(try speech.stream()) { XCTAssertEqual(CoreProblem.of($0)?.code, "speech.local_failed") }
        let folder = home.appending(path: "models/transcription")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let selection = folder.appending(path: "selection.json")
        try Data("{}".utf8).write(to: selection)
        XCTAssertThrowsError(try speech.stream())
        XCTAssertThrowsError(try speech.reviewTranscriber())
        try JSONEncoder().encode(["model": "whisper-small-onnx-int8"]).write(to: selection)
        XCTAssertThrowsError(try speech.stream()) { error in
            XCTAssertTrue(CoreProblem.of(error)?.params["detail"]?.contains("Choose a model in Settings") == true)
        }
        let id = LocalSpeechModel.catalog[0].id
        try JSONEncoder().encode(["model": id]).write(to: selection)
        var settings = DictationSettings()
        settings.language = .model
        try library.saveDictation(settings)
        XCTAssertThrowsError(
            try speech.dictation(sensitive: false)
        ) { error in
            XCTAssertEqual(CoreProblem.of(error)?.params["detail"], "Install a dictation model in Settings.")
        }
        let stream = try XCTUnwrap(speech.stream())
        stream.start()
        stream.push(Data(count: 3200))
        let result = await stream.stop()
        XCTAssertEqual(result?.active.code, "speech.local_failed")
        XCTAssertEqual(result?.allowsPartialResult, false)
        XCTAssertEqual(stream.diagnostics["provider"] as? String, "local")
        XCTAssertEqual(stream.diagnostics["model"] as? String, id)
        XCTAssertEqual(stream.diagnostics["bufferedBytes"] as? Int, 3200)
        let transcribe = try XCTUnwrap(speech.reviewTranscriber())
        do {
            _ = try await transcribe(Data(count: 3200))
            XCTFail("Missing weights")
        } catch {}
    }

    func testDictationParagraphLabelsComeFromTheAudioTrack() {
        let first = 0..<16000
        let second = 16000..<32000
        var dual = TranscriptAssembler(keepsVerbatimText: true)
        dual.accept([
            LocalSpeechStream.token(.dictationParagraph(samples: first, source: .microphone, text: "你好。")),
            LocalSpeechStream.token(.dictationParagraph(samples: second, source: .system, text: "你好。")),
        ])
        XCTAssertEqual(dual.verbatimConfirmed, "You: 你好。\n\nThem: 你好。")

        var mono = TranscriptAssembler(keepsVerbatimText: true)
        mono.accept([LocalSpeechStream.token(.dictationParagraph(samples: first, source: nil, text: "你好。"))])
        XCTAssertEqual(mono.verbatimConfirmed, "你好。")
    }

    func testSystemSpeechAddsLabelsToEarlierMicrophoneParagraphsAndAWithdrawnDraftRemovesThem() {
        func paragraph(_ source: DictationSource, _ text: String, final: Bool) -> SpeechToken {
            LocalSpeechStream.token(
                .dictationParagraph(samples: 0..<16_000, source: source, text: text, isFinal: final))
        }
        var capture = TranscriptAssembler(keepsVerbatimText: true)
        capture.accept([paragraph(.microphone, "Them: 是我念的。", final: true)])
        let mic = paragraph(.microphone, "第二段。", final: false)
        capture.accept([mic, paragraph(.system, "  ", final: false)])
        XCTAssertEqual(capture.verbatimConfirmed, "Them: 是我念的。")
        XCTAssertEqual(capture.verbatimTail, "\n\n第二段。")
        XCTAssertEqual(capture.sentences.first?.speaker, "You")

        capture.accept([mic, paragraph(.system, "收到。", final: false)])
        XCTAssertEqual(capture.verbatimConfirmed, "You: Them: 是我念的。")
        XCTAssertEqual(capture.verbatimTail, "\n\nYou: 第二段。\n\nThem: 收到。")
        capture.accept([mic])
        XCTAssertEqual(capture.verbatimConfirmed, "Them: 是我念的。")
        XCTAssertEqual(capture.verbatimTail, "\n\n第二段。")

        capture.accept([paragraph(.microphone, "第二段。", final: true), paragraph(.system, "收到。", final: true)])
        capture.accept([paragraph(.microphone, "好。", final: false)])
        XCTAssertEqual(capture.verbatimConfirmed, "You: Them: 是我念的。\n\nYou: 第二段。\n\nThem: 收到。")
        XCTAssertEqual(capture.verbatimTail, "\n\nYou: 好。")
    }

    func testPartialRevisionsAndFinalEndpointUseTheInputSampleClock() {
        var assembler = TranscriptAssembler()
        assembler.accept([LocalSpeechStream.token(.partial(startSample: 1600, text: "声应"))])
        XCTAssertEqual(assembler.tail.map(\.text), ["声应"])
        let window = LocalSpeechStream.token(.final(samples: 1600..<19200, text: "声音"))
        XCTAssertEqual(window.startMS, 100)
        XCTAssertEqual(window.endMS, 1200)
        XCTAssertFalse(window.isEndpoint)
        assembler.accept([window])
        XCTAssertEqual(assembler.tail.map(\.text), ["声音"])
        let endpoint = LocalSpeechStream.token(.utteranceEnded(samples: 1600..<19200))
        XCTAssertTrue(endpoint.isEndpoint)
        XCTAssertEqual(endpoint.utteranceRangeMS, 100..<1200)
        assembler.accept([endpoint])
        XCTAssertEqual(assembler.sentences.map(\.text), ["声音"])
        XCTAssertTrue(assembler.tail.isEmpty)
    }

    /// A spoken task's request ends only at a 2-second pause (owner 2026-12-03), however long it is.
    func testAMinimumPauseKeepsAShorterSilenceInsideTheUtterance() {
        // 20 ms frames: 2 s of speech, then 1.2 s of silence, more speech, and 2 s of silence.
        var segmenter = SpeechSegmenter(
            frameSamples: 320, maxSamples: 400_000, minimumPauseMS: 2_000)
        XCTAssertTrue(segmenter.accept(Array(repeating: 1, count: 100), through: 32_000).isEmpty)
        XCTAssertTrue(segmenter.accept(Array(repeating: 0, count: 60), through: 51_200).isEmpty)
        XCTAssertTrue(segmenter.accept(Array(repeating: 1, count: 50), through: 67_200).isEmpty)
        XCTAssertTrue(segmenter.accept(Array(repeating: 0, count: 99), through: 98_880).isEmpty)
        XCTAssertEqual(segmenter.accept([0], through: 99_200).last, .utteranceEnded(0..<99_200))
        // Without it the same speech ends at the first, shorter silence.
        var plain = SpeechSegmenter(frameSamples: 320, maxSamples: 400_000)
        XCTAssertTrue(plain.accept(Array(repeating: 1, count: 100), through: 32_000).isEmpty)
        XCTAssertEqual(
            plain.accept(Array(repeating: 0, count: 60), through: 51_200).last,
            .utteranceEnded(0..<41_600))
    }

    func testQuickTextPauseRequiresSilenceAndAStableDecodeCoveringTheLastVoice() {
        var segmenter = SpeechSegmenter(frameSamples: 320, maxSamples: 400_000, minimumPauseMS: 1_500)
        func feed(_ probability: Float, _ count: Int, through end: Int) {
            XCTAssertTrue(segmenter.accept(Array(repeating: probability, count: count), through: end).isEmpty)
        }
        feed(1, 100, through: 32_000)
        feed(0, 47, through: 47_040)
        XCTAssertFalse(segmenter.quietAfterDraft(decodedThrough: 32_000, unchangedSince: 32_000))
        feed(0, 1, through: 47_360)
        XCTAssertFalse(segmenter.quietAfterDraft(decodedThrough: 31_999, unchangedSince: 31_999))
        XCTAssertFalse(segmenter.quietAfterDraft(decodedThrough: 47_000, unchangedSince: 47_000))
        XCTAssertTrue(segmenter.quietAfterDraft(decodedThrough: 32_000, unchangedSince: 32_000))
        feed(1, 2, through: 48_000)
        XCTAssertFalse(segmenter.quietAfterDraft(decodedThrough: 48_000, unchangedSince: 32_000))
        feed(0, 48, through: 63_360)
        XCTAssertFalse(segmenter.quietAfterDraft(decodedThrough: 32_000, unchangedSince: 32_000))
        XCTAssertTrue(segmenter.quietAfterDraft(decodedThrough: 48_000, unchangedSince: 48_000))
    }

    func testDictationGivesAShortPhraseItsFullPauseAfterAContextBoundary() {
        let frame = 160
        var segmenter = SpeechSegmenter(frameSamples: frame, maxSamples: 32_000, dictation: true)
        let first = segmenter.accept(Array(repeating: 1, count: 224), through: 224 * frame)
        XCTAssertEqual(first, [.window(0..<32_000)])
        XCTAssertTrue(segmenter.accept(Array(repeating: 0, count: 65), through: 289 * frame).isEmpty)
        let final = segmenter.accept(Array(repeating: 0, count: 45), through: 334 * frame)
        XCTAssertEqual(final, [.window(32_000..<(334 * frame)), .utteranceEnded(0..<(334 * frame))])
    }

    func testModelLimitEndsOnlyTheWindowUntilSilenceOrCaptureStop() {
        var segmenter = SpeechSegmenter(frameSamples: 320, maxSamples: 400_000)
        XCTAssertEqual(segmenter.accept(Array(repeating: 1, count: 1250), through: 400_000), [.window(0..<400_000)])
        var atLimit = segmenter
        XCTAssertEqual(atLimit.finish(), [.utteranceEnded(0..<400_000)])
        XCTAssertTrue(atLimit.finish().isEmpty)
        var trailingSilence = segmenter
        XCTAssertEqual(
            trailingSilence.accept(Array(repeating: 0, count: 15), through: 404_800),
            [.utteranceEnded(0..<404_800)])
        XCTAssertTrue(segmenter.accept(Array(repeating: 1, count: 50), through: 416_000).isEmpty)
        XCTAssertEqual(
            segmenter.accept(Array(repeating: 0, count: 15), through: 420_800),
            [.window(400_000..<420_800), .utteranceEnded(0..<420_800)])
        XCTAssertTrue(segmenter.finish().isEmpty)
    }

    @MainActor
    func testReviewNeverApprovesFromTheTailOfAnInvalidClip() async {
        let result = expectation(description: "An incomplete clip supplies no approval")
        let review = ReviewSpeechSession(
            owner: UUID(), id: UUID(),
            card: ReviewSpeechCard(kind: .confirmation, text: "发送"),
            judge: SpokenReplyJudge(
                judge: { _, _ in
                    XCTFail("The tail must never be judged on its own")
                    return .confirm
                }, close: {}),
            transcribe: { _ in
                [
                    LocalSpeechStream.token(.final(samples: 32_000..<40_000, text: "先不要")),
                    LocalSpeechStream.token(.final(samples: 0..<8_000, text: "确认发送。")),
                ]
            },
            reply: { message in
                guard case .reviewSpeechResult(_, let text, _) = message else { return }
                XCTAssertEqual(text, "")
                result.fulfill()
            })
        review.clip(Data(count: 3200))
        await fulfillment(of: [result], timeout: 1)
        review.stop()
    }
}

private final class RequestedRanges: @unchecked Sendable {
    private let lock = NSLock()
    private var ranges: [String?] = []
    func add(_ range: String?) { lock.withLock { ranges.append(range) } }
    var all: [String?] { lock.withLock { ranges } }
}

private final class ReportedBytes: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [Int64] = []
    func add(_ value: Int64) { lock.withLock { bytes.append(value) } }
    var first: Int64? { lock.withLock { bytes.first } }
}

/// Waits up to two seconds for `predicate`, checking it every millisecond.
@MainActor
func recoveryUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<2000 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(1))
    }
    throw CoreFailure("Local transcription did not reach the expected state.")
}
