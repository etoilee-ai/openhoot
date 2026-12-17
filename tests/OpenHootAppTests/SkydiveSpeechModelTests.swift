import OpenHootDesktop
import XCTest

@testable import OpenHootModelLibrary

@MainActor
final class SkydiveSpeechModelTests: ModelSettingsTestCase {
    func testSkydiveChecksItsOwnRecognizerAndReusesInstalledWeights() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"))
        let ordinary = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == "qwen3-asr-0.6b-gguf-q4_k_m" })
        try makeInventory(ordinary, in: library.directory(for: ordinary))
        try library.save(.init(model: ordinary))
        let models = TranscriptionModels(library: library)
        XCTAssertEqual(models.selectionID, ordinary.id)
        XCTAssertFalse(models.skydiveSpeechAvailable)

        let speech = LocalSpeechModel.skydiveTranscription
        XCTAssertEqual(speech.id, "qwen3-asr-1.7b-gguf-q4_k_m")
        try makeInventory(speech, in: library.directory(for: speech))
        models.refresh()
        XCTAssertTrue(models.skydiveSpeechAvailable)
        XCTAssertFalse(models.needsDownload(speech))
        XCTAssertEqual(models.selectionID, ordinary.id)
    }

    func testSkydiveCanRetryAnInstallWithoutSelectingARecognizerForDictation() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"))
        let session = ModelDownloadFixture.session([.init("bad"), .init("abc")])
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: home)
        }
        let models = TranscriptionModels(library: library, session: session)
        let initial = try library.dictationSettings()
        let speech = fixture(for: .skydiveTranscription)
        models.prepareSkydiveSpeech(speech, installing: true)
        XCTAssertEqual(models.busyID, speech.id)
        XCTAssertFalse(models.skydiveSpeechAvailable)
        try await finish(models)
        XCTAssertNotNil(models.skydiveSpeechError)
        XCTAssertNil(models.failedID)
        XCTAssertNil(library.resumingDownload())
        models.prepareSkydiveSpeech(speech, installing: true)
        try await finish(models)
        XCTAssertNil(models.skydiveSpeechError)
        XCTAssertNotNil(library.location(for: speech))
        XCTAssertNil(models.selectionID)
        XCTAssertNil(try library.selection().model)
        XCTAssertEqual(try library.dictationSettings(), initial)
    }
}
