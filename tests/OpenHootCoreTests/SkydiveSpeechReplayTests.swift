import AVFAudio
import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootLocalSpeech
import OpenHootModelLibrary
import OpenHootPorts
import XCTest

@testable import OpenHootApplication

/// Synthetic voice and real local ASR. A fixed offline planner measures the handoff to a simulated MCP call.
@MainActor
final class SkydiveSpeechReplayTests: XCTestCase {
    private struct Clip {
        let phrase: String
        let pcm: Data
        let voiceEnd: Duration
    }

    @MainActor
    private final class Probe {
        weak var session: SkydiveSession?
        var ready = false
        var stopped = false
        var result = false
        var transcript = ""
        var interimUpdates = 0
        var onset: (time: ContinuousClock.Instant, ms: Double)?
        var heardAt: ContinuousClock.Instant?
        var firstDraft: ContinuousClock.Instant?
        var lastDraft: (text: String, time: ContinuousClock.Instant)?
        var pauseDraft: (text: String, time: ContinuousClock.Instant)?
        var recognized: [String] = []
        var endpoint: ContinuousClock.Instant?
        var plannerInput = ""
        var calls: [(SkydiveAction, ContinuousClock.Instant)] = []

        func receive(_ event: SkydiveEvent) {
            switch event {
            case .listening: ready = true
            case .stopped: stopped = true
            case .speechBegan: heardAt = .now
            case .transcribing(_, _, let text) where !text.isEmpty:
                if endpoint == nil {
                    if firstDraft == nil { firstDraft = .now }
                    lastDraft = (text, .now)
                    interimUpdates += 1
                }
            case .recognized(_, _, let text): recognized.append(text)
            case .result: result = true
            case .perform(let id, let turn, let call, let action):
                calls.append((action, .now))
                session?.receive(.reply(id, command: turn, call: call, result: .verified("@s1:e1 button Sample")))
            default: break
            }
        }

        func reset() {
            plannerInput = ""
            result = false
            transcript = ""
            interimUpdates = 0
            onset = nil
            heardAt = nil
            firstDraft = nil
            lastDraft = nil
            pauseDraft = nil
            recognized = []
            endpoint = nil
            calls = []
        }
    }

    func testLocalSyntheticSpeechToAction() async throws {
        guard ProcessInfo.processInfo.environment["OPENHOOT_SKYDIVE_SPEECH_REPLAY"] == "1" else {
            throw XCTSkip("Set OPENHOOT_SKYDIVE_SPEECH_REPLAY=1 to run the offline ASR replay.")
        }
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        let library = SpeechModelLibrary(home: home)
        let model = LocalSpeechModel.skydiveTranscription
        let cache = fm.homeDirectoryForCurrentUser.appending(path: ".cache/huggingface/hub")
        guard SpeechModelLibrary.defaultHubCache.standardizedFileURL.path == cache.standardizedFileURL.path,
            library.location(for: model)?.source == .hub
        else { throw XCTSkip("The Skydive ASR model must already be in the default local Hub cache.") }
        try library.save(.init(model: model, prefersGPUAcceleration: true))
        let clips = try [
            synthesize("Open Safari", voice: "Samantha", home: home),
            synthesize("Click the Save button", voice: "Samantha", home: home),
            synthesize("打开备忘录", voice: "Tingting", home: home),
            synthesize("点击搜索按钮", voice: "Tingting", home: home),
            synthesize("打开微信", voice: "Tingting", home: home),
            synthesize("输入示例", voice: "Tingting", home: home),
            synthesize("打开浏览器", voice: "Tingting", home: home),
        ]
        let speech = LocalSpeech(home: home)
        do {
            try await replay(clips, speech: speech)
        } catch {
            await speech.shutdown()
            throw error
        }
        await speech.shutdown()
    }

    private func replay(_ clips: [Clip], speech: LocalSpeech) async throws {
        let probe = Probe()
        let stream = try speech.skydiveStream()
        let catalog = Data(
            #"[{"name":"desktop_snapshot","description":"Inspect","inputSchema":{"type":"object","properties":{}}}]"#
                .utf8)
        let services = SkydiveServices(
            speech: { stream }, release: {}, beginCodex: { _, _ in },
            codexPlan: { prompt, _, _, host, _, _ in
                probe.plannerInput = try prompt(true)
                let receipt = try await host("replay-" + UUID().uuidString, "desktop_snapshot", Data("{}".utf8), .none)
                XCTAssertFalse(receipt.failed)
                return .answer("Observed")
            })
        let session = try SkydiveSession(
            id: UUID(), owner: UUID(), services: services, catalog: catalog,
            send: probe.receive, ended: {})
        defer { session.close(nil) }
        probe.session = session
        session.start()
        let forward = stream.onTokens
        stream.onTokens = { tokens in
            for token in tokens {
                if token.isSpeechBegan, let ms = token.startMS {
                    XCTAssertNil(probe.onset)
                    probe.onset = (.now, ms)
                }
                if token.isSpeechPause, let latest = probe.lastDraft, probe.pauseDraft == nil {
                    probe.pauseDraft = (latest.text, .now)
                }
                guard token.isFinal else { continue }
                if token.isEndpoint { probe.endpoint = .now } else { probe.transcript += token.text }
            }
            forward(tokens)
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        while !probe.ready && !probe.stopped && clock.now < deadline {
            try await clock.sleep(for: .milliseconds(10))
        }
        guard probe.ready else { return XCTFail("The local speech recognizer did not become ready.") }
        // Measure recognition separately. A working handoff can still carry the wrong words.
        func normalized(_ text: String) -> String {
            text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
        }
        var matches = 0
        var timings = [Double]()
        var draftLeads = [Double]()
        var matchedLeads = [Double]()
        var pauseLeads = [Double]()
        var onsetDelays = [Double]()
        var submittedBytes = 0
        for clip in clips {
            probe.reset()
            let startOffsetMS = Double(submittedBytes) / 32
            let start = clock.now
            let lastVoice = start + clip.voiceEnd
            // Skydive sends 640 bytes every 20 ms, including the trailing silence.
            for begin in stride(from: 0, through: clip.pcm.count - 640, by: 640) {
                let end = begin + 640
                try await clock.sleep(until: start + .milliseconds(end / 32))
                if probe.stopped || probe.result { break }
                submittedBytes += 640
                session.receive(.audio(session.id, epoch: 0, pcm: clip.pcm.subdata(in: begin..<end)))
            }
            let deadline = clock.now + .seconds(8)
            while !probe.stopped, !probe.result, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let finalMS = probe.endpoint.map { ($0 - lastVoice) / .milliseconds(1) } ?? -1
            if let onset = probe.onset, let heard = probe.heardAt {
                XCTAssertGreaterThanOrEqual(heard, onset.time)
                XCTAssertLessThanOrEqual(heard, probe.firstDraft ?? probe.endpoint ?? start)
                onsetDelays.append((heard - start) / .milliseconds(1) - (onset.ms - startOffsetMS))
            }
            // No interim text means no opportunity to overlap a read with recognition.
            let lead = probe.firstDraft.flatMap { start in probe.endpoint.map { ($0 - start) / .milliseconds(1) } }
            draftLeads.append(lead ?? 0)
            let first = probe.calls.first
            let actionMS = first.map { ($0.1 - lastVoice) / .milliseconds(1) } ?? -1
            print(
                "Skydive speech prompt=\(clip.phrase) asr=\(probe.transcript) endpoint_ms=\(finalMS) "
                    + "simulated_tool_ms=\(actionMS) interim_updates=\(probe.interimUpdates) draft_lead_ms=\(lead ?? 0)"
            )
            let recognized = probe.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if let end = probe.endpoint {
                if let draft = probe.lastDraft, draft.text.utf8.elementsEqual(recognized.utf8) {
                    matchedLeads.append((end - draft.time) / .milliseconds(1))
                }
                if let pause = probe.pauseDraft, pause.text.utf8.elementsEqual(recognized.utf8) {
                    pauseLeads.append((end - pause.time) / .milliseconds(1))
                }
            }
            if normalized(recognized) == normalized(clip.phrase) { matches += 1 }
            XCTAssertFalse(recognized.isEmpty)
            XCTAssertEqual(probe.recognized, [recognized])
            XCTAssertTrue(probe.plannerInput.contains(recognized))
            XCTAssertFalse(probe.stopped)
            XCTAssertEqual(probe.calls.map { $0.0.target }, ["desktop_snapshot"])
            XCTAssertGreaterThanOrEqual(finalMS, 0)
            XCTAssertGreaterThanOrEqual(actionMS, finalMS)
            if first != nil { timings.append(actionMS) }
            guard probe.result else {
                XCTFail("No result after the silence tail for \(clip.phrase)")
                break
            }
        }
        XCTAssertTrue(draftLeads.contains { $0 > 0 }, "No speech preview reached live chat before the endpoint")
        XCTAssertEqual(onsetDelays.count, clips.count)
        if !onsetDelays.isEmpty {
            print("Skydive speech onset_from_voice_frame p50_ms=\(onsetDelays.sorted()[onsetDelays.count / 2])")
        }
        if !draftLeads.isEmpty {
            print("Skydive speech draft_lead p50_ms=\(draftLeads.sorted()[draftLeads.count / 2])")
        }
        print("Skydive speech normalized_exact_matches=\(matches) total=\(clips.count)")
        for (stage, leads) in [("last_draft", matchedLeads), ("pause", pauseLeads)] {
            let median = leads.isEmpty ? 0 : leads.sorted()[leads.count / 2]
            print("Skydive speech \(stage) matches=\(leads.count)/\(clips.count) lead_p50_ms=\(median)")
        }
        let sorted = timings.sorted()
        if !sorted.isEmpty {
            print(
                "Skydive speech simulated_tool "
                    + "mean_ms=\(sorted.reduce(0, +) / Double(sorted.count)) p50_ms=\(sorted[(sorted.count - 1) / 2]) p95_ms=\(sorted[sorted.count - 1])"
            )
        }
        XCTAssertEqual(timings.count, clips.count)
    }

    private func synthesize(_ phrase: String, voice: String, home: URL) throws -> Clip {
        let file = home.appending(path: UUID().uuidString + ".wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", voice, "-o", file.path, "--file-format=WAVE", "--data-format=LEI16@16000", phrase]
        try say.run()
        say.waitUntilExit()
        guard say.terminationStatus == 0 else { throw XCTSkip("The local \(voice) voice is unavailable.") }
        let audio = try AVAudioFile(forReading: file, commonFormat: .pcmFormatInt16, interleaved: false)
        let format = audio.processingFormat
        guard format.sampleRate == 16_000, format.channelCount == 1, audio.length > 0, audio.length < 160_000
        else { throw CocoaError(.fileReadCorruptFile) }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: buffer)
        let samples = UnsafeBufferPointer(
            start: try XCTUnwrap(buffer.int16ChannelData?[0]), count: Int(buffer.frameLength))
        // Use the last sample at or above roughly -46 dBFS. Never count the synthesizer's silence as speech.
        let last = try XCTUnwrap(samples.lastIndex { abs(Int($0)) >= 164 })
        var pcm = Data(count: 6400)
        pcm.append(Data(buffer: samples))
        pcm.append(Data(count: 128_000))
        let voiceEnd = Duration.seconds(Double(3200 + last + 1) / 16_000)
        return Clip(phrase: phrase, pcm: pcm, voiceEnd: voiceEnd)
    }
}
