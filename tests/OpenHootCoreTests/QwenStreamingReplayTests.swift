import Foundation
import OpenHootKit
import OpenHootModelLibrary
import XCTest

/// Opt-in, warm-model Metal replay. The directory contains spoken 16 kHz mono PCM16LE clips.
final class QwenStreamingReplayTests: XCTestCase {
    func testReplayAtMicrophoneSpeed() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let directory = env["OPENHOOT_QWEN_REPLAY_DIR"] else {
            throw XCTSkip("Set OPENHOOT_QWEN_REPLAY_DIR to replay local speech fixtures.")
        }
        let files = try FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: directory),
            includingPropertiesForKeys: nil
        )
        .filter { $0.pathExtension == "pcm" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let warmup = try XCTUnwrap(files.first)
        let modelID = env["OPENHOOT_QWEN_REPLAY_MODEL"] ?? "qwen3-asr-0.6b-gguf-q4_k_m"
        let model = try XCTUnwrap(LocalSpeechModel.catalog.first { $0.id == modelID })
        let library = SpeechModelLibrary(
            home: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let provider = LocalTranscriptionProvider(library: library)
        do {
            try await provider.prepare(.init(model, useGPU: true))
            _ = try await replay(warmup, model: model, provider: provider, paced: false)
            var finals: [String] = []
            for file in files {
                let result = try await replay(file, model: model, provider: provider, paced: true)
                XCTAssertFalse(result.final.isEmpty, file.lastPathComponent)
                finals.append(result.final)
                let bytes = try JSONEncoder().encode(result)
                print("Qwen replay " + String(decoding: bytes, as: UTF8.self))
            }
            // Keep the verification runs outside the timed replay.
            for (file, final) in zip(files, finals) {
                let offline = try await replay(file, model: model, provider: provider, paced: false, partials: false)
                XCTAssertEqual(offline.drafts, 0, file.lastPathComponent)
                XCTAssertEqual(final, offline.final, file.lastPathComponent)
            }
        } catch {
            await provider.shutdown()
            throw error
        }
        await provider.shutdown()
    }

    private struct Measurement: Encodable {
        let clip: String
        var firstTextMS: Double?
        var firstTextAudioMS: Double?
        var processingMS = 0.0
        var stopMS = 0.0
        var drafts = 0
        var final = ""
    }

    private func replay(
        _ url: URL, model: LocalSpeechModel, provider: LocalTranscriptionProvider,
        paced: Bool, partials: Bool = true
    ) async throws -> Measurement {
        let pcm = try Data(contentsOf: url)
        let session = try await provider.start(
            model: model, useMetal: true, partials: partials, dictationSpeed: .standard)
        let clock = ContinuousClock()
        let start = clock.now
        var result = Measurement(clip: url.deletingPathExtension().lastPathComponent)
        func record(_ events: [LiveSegmentEvent], through bytes: Int, since began: ContinuousClock.Instant) {
            let now = clock.now
            result.processingMS += (now - began) / .milliseconds(1)
            for event in events {
                let text: String
                switch event {
                case .speechBegan, .speechPause: continue
                case .partial(_, let value):
                    text = value
                    result.drafts += 1
                case .final(_, let value):
                    text = value
                    result.final += value
                case .dictationParagraph:
                    XCTFail("The native stream returned a meeting turn")
                    continue
                case .utteranceEnded: continue
                }
                if result.firstTextMS == nil && !text.isEmpty {
                    result.firstTextMS = (now - start) / .milliseconds(1)
                    result.firstTextAudioMS = Double(bytes) / 32
                }
            }
        }
        for offset in stride(from: 0, to: pcm.count, by: 3_200) {
            let end = min(offset + 3_200, pcm.count)
            if paced { try await clock.sleep(until: start + .seconds(Double(end) / 32_000)) }
            let began = clock.now
            let events = try await provider.push(pcm[offset..<end], to: session)
            record(events, through: end, since: began)
        }
        let began = clock.now
        let final = try await provider.finish(session)
        record(final, through: pcm.count, since: began)
        result.stopMS = (clock.now - start) / .milliseconds(1) - Double(pcm.count) / 32
        return result
    }
}
