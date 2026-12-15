import OpenHootDesktop
import XCTest

@testable import OpenHootModelLibrary

@MainActor
class ModelSettingsTestCase: XCTestCase {
    func selectedPair(_ models: TranscriptionModels) throws -> (speech: LocalSpeechModel, polish: LocalSpeechModel) {
        try (XCTUnwrap(models.speechPickerModel), XCTUnwrap(models.polishPickerModel))
    }

    func makeInventory(_ model: LocalSpeechModel, in directory: URL, managed: Bool = true) throws {
        for file in model.files {
            let url = directory.appending(path: file.name)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(file.bytes))
            try handle.close()
        }
        if managed {
            try ModelInstallation.record(model, in: directory)
        }
    }

    func fixture(for model: LocalSpeechModel) -> LocalSpeechModel {
        LocalSpeechModel(
            id: model.id, familyID: model.familyID, name: model.name, quantization: model.quantization,
            languages: model.languages,
            repository: "example/fixture", isDownloadable: model.isDownloadable,
            revision: "test", engine: model.engine, language: model.language, itn: false,
            files: [
                .init(
                    role: .model, name: "fixture.weights", bytes: 3,
                    sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
            ], benchmark: nil, polish: model.polish)
    }

    func waitForIdle(_ models: TranscriptionModels) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while models.busyID != nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(models.busyID)
    }

    func finish(_ models: TranscriptionModels) async throws {
        try await waitForIdle(models)
        XCTAssertNil(models.error)
    }
}
