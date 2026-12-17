import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootDomain
import Synchronization
import XCTest

@testable import OpenHootApplication
@testable import OpenHootKit
@testable import OpenHootLocalSpeech
@testable import OpenHootModelLibrary

private final class CheckpointDecoder: LocalRecognizer {
    let maxChunkSamples = 400_000
    var words = ""
    var decodes = 0

    func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
        decodes += 1
        return words
    }
}

@MainActor
final class DesktopVoiceSchedulingTests: XCTestCase {
    func testSpacingAtScriptBoundariesDoesNotWithdrawAnUnchangedTarget() {
        var projection = SpeechProjection()
        XCTAssertNil(projection.observe("打开 Chrome 浏览器", through: 400, cadence: .desktop))
        XCTAssertEqual(projection.observe("打开Chrome浏览器然后", through: 750, cadence: .desktop), "打开Chrome浏览器")
        XCTAssertTrue(projection.matches("打开 Chrome 浏览器然后去"))
        XCTAssertFalse(projection.matches("打开 Safari 浏览器然后去"))
        var name = SpeechProjection()
        XCTAssertNil(name.observe("打开 App Store", through: 400, cadence: .desktop))
        XCTAssertEqual(name.observe("打开App Store 找", through: 750, cadence: .desktop), "打开App Store")
        XCTAssertFalse(name.matches("打开 AppStore"))
    }

    private func withDesktop(_ check: @MainActor (VoiceSession, () -> [VoiceRequest]) async throws -> Void) async throws
    {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let core = try CoreEngine(
            config: Configuration(environment: ["OPENHOOT_HOME": home.path]),
            allowsLegacyTaskCapture: false, streamFactory: { TestStream() })
        let owner = UUID()
        let requests = Mutex<[VoiceRequest]>([])
        core.subscribe(id: owner) { event in
            if case .voiceRequest(let request) = event { requests.withLock { $0.append(request) } }
        }
        core.send(id: owner, command: .voiceSessionStart(id: "live", captureID: "mic"))
        do {
            let session = try XCTUnwrap(core.voiceSession)
            try await check(session) { requests.withLock { $0 } }
        } catch {
            await core.shutdown()
            throw error
        }
        await core.shutdown()
    }

    private func partial(_ words: String, _ end: Double) -> SpeechToken {
        SpeechToken(text: words, isFinal: false, startMS: 0, endMS: end)
    }

    private func finalWords(_ words: String) -> [SpeechToken] {
        [.init(text: words, isFinal: true), .init(text: "<end>", isFinal: true)]
    }

    func testPacketWithFinalWordsSkipsTheSpeculativeRoundTrip() async throws {
        try await withDesktop { session, requests in
            let previews = [partial("Read this", 560), partial("Read this screen", 1040)]
            session.hear(previews + finalWords("Read this window"))
            try await until(timeout: 0.4) { !requests().isEmpty }
            XCTAssertEqual(requests().first?.command, .input(text: "Read this window", draft: false, utterance: nil))
            XCTAssertEqual(session.state.revision, 1)
            XCTAssertEqual(session.state.pending, 0)
        }
    }

    func testGrowingSpeechCheckpointsReachOneDesktopTurnBeforeAnyPause() async throws {
        try await withDesktop { session, requests in
            let decoder = CheckpointDecoder()
            let transcriber = try AudioStreamTranscriber(
                model: LocalSpeechModel.catalog[0], recognizer: decoder, offlinePartials: true,
                voiceSession: true, anticipateVoicePause: true, detector: VoiceASRPauseTests.Detector())
            var clock = 0
            @MainActor func feed(_ milliseconds: Int, voice: Bool) throws {
                clock += milliseconds
                let pcm = Array(repeating: Float(voice ? 1 : 0), count: milliseconds * 16)
                let events = try transcriber.append(pcm)
                if !events.isEmpty { session.hear(LocalSpeechStream.packet(events, through: Double(clock))) }
                session.activity(transcriber.speaking)
            }
            let prefixes = [
                "Open the browser",
                "Open the browser and find a game",
                "Open the browser and find a game and play through the round",
            ]
            // Two real local decodes can agree verbatim. Keep listening for
            // more evidence while a checkpoint is already in progress.
            var elapsed: [Int] = []
            for (index, prefix) in prefixes.enumerated() {
                decoder.words = prefix
                for _ in 0..<2 {
                    try feed(clock == 0 ? 384 : 320, voice: true)
                }
                try await until(timeout: 0.4) { requests().count == index + 1 }
                let checkpoint = try XCTUnwrap(requests().last)
                XCTAssertEqual(checkpoint.command, .input(text: prefix, draft: true, utterance: 1))
                XCTAssertEqual(checkpoint.address.revision, index + 1)
                session.receive(.init(checkpoint.address, .received))
                try await until(timeout: 0.4) { session.state.preparingRevision == index + 1 }
                XCTAssertTrue(session.state.speaking)
                elapsed.append(clock)
            }
            XCTAssertEqual(elapsed, [704, 1_344, 1_984])
            let task = try XCTUnwrap(session.state.taskID)
            decoder.words = "Find the game, but show me the instructions first."
            try feed(250, voice: false)
            XCTAssertEqual(decoder.decodes, 7)
            XCTAssertEqual(session.state.revision, 3)
            try feed(170, voice: false)
            try await until(timeout: 0.4) { requests().count == 4 }
            let final = try XCTUnwrap(requests().last)
            XCTAssertEqual(final.command, .input(text: decoder.words, draft: false, utterance: 1))
            XCTAssertEqual(decoder.decodes, 7, "Confirmation uses the local pause decode")
            XCTAssertEqual(Set(requests().map(\.address.turn)).count, 1)
            session.receive(.init(final.address, .received))
            try await until(timeout: 0.4) { session.state.pending == 0 }
            XCTAssertNil(session.state.preparingRevision)
            XCTAssertFalse(session.state.speaking)
            XCTAssertEqual(session.state.taskID, task)
        }
    }

    func testShortClausesGrowInOneTurnWhileSpeechContinues() async throws {
        try await withDesktop { session, requests in
            let stages = [
                ("看一下", "看一下窗口"), ("看一下窗口", "看一下窗口标题"), ("看一下窗口标题", "看一下窗口标题再"),
            ]
            var clock = 384.0
            for (index, stage) in stages.enumerated() {
                session.hear([partial(stage.0, clock), partial(stage.1, clock + 320)])
                try await until(timeout: 0.4) { requests().count == index + 1 }
                let checkpoint = try XCTUnwrap(requests().last)
                XCTAssertEqual(checkpoint.command, .input(text: stage.0, draft: true, utterance: 1))
                session.receive(.init(checkpoint.address, .received))
                try await until(timeout: 0.4) { session.state.preparingRevision == index + 1 }
                XCTAssertTrue(session.state.speaking)
                clock += 640
            }
            let goal = "看一下窗口标题再告诉我"
            session.hear(finalWords(goal))
            try await until(timeout: 0.4) { requests().count == 4 }
            XCTAssertEqual(requests().last?.command, .input(text: goal, draft: false, utterance: 1))
            XCTAssertEqual(Set(requests().map(\.address.turn)).count, 1)
        }
    }

    func testGrowingIdentifierRevokesTheOldTargetUntilItAgreesAgain() async throws {
        try await withDesktop { session, requests in
            session.hear([partial("打开 X", 384), partial("打开 X", 704)])
            try await until(timeout: 0.4) { requests().count == 1 }
            let first = try XCTUnwrap(requests().first)
            session.receive(.init(first.address, .received))
            XCTAssertEqual(session.state.preparingRevision, 1)
            session.hear([partial("打开 Xcode", 1_024)])
            XCTAssertNil(session.state.preparingRevision)
            session.hear([partial("打开 Xcode 项目", 1_344)])
            try await until(timeout: 0.4) { requests().count == 2 }
            let corrected = try XCTUnwrap(requests().last)
            XCTAssertEqual(corrected.address.turn, first.address.turn)
            XCTAssertEqual(corrected.command, .input(text: "打开Xcode", draft: true, utterance: 1))
            session.receive(.init(corrected.address, .received))
            try await until(timeout: 0.4) { session.state.preparingRevision == 2 }
            session.mute()
            XCTAssertEqual(requests().last, VoiceRequest(corrected.address, .stop))
        }
    }

    func testPartialIdentifierIsNotSuggestedInEitherDirection() {
        for (first, next) in [("Open Chromium", "Open Chro"), ("Open Chro", "Open Chromium")] {
            var projection = SpeechProjection()
            XCTAssertNil(projection.observe(first, through: 384, cadence: .desktop))
            XCTAssertEqual(projection.observe(next, through: 704, cadence: .desktop), "Open")
        }
    }

    func testLateHypothesesCannotRevokeAndAWithdrawnPrefixNeedsFreshAgreement() async throws {
        try await withDesktop { session, requests in
            let phrase = "切换到浏览器"
            session.hear([partial(phrase, 560), partial(phrase, 1_040)])
            try await until(timeout: 0.4) { requests().count == 1 }
            let first = try XCTUnwrap(requests().first)
            session.receive(.init(first.address, .received))
            session.hear([partial("另一个窗口", 900), partial("另一个窗口", .nan)])
            XCTAssertEqual(session.state.preparingRevision, 1)
            session.hear([partial("别打开应用", 1_520)])
            XCTAssertNil(session.state.preparingRevision)
            session.hear([partial(phrase, 2_000)])
            XCTAssertNil(session.state.preparingRevision)
            XCTAssertEqual(session.state.revision, 1)
            session.hear([partial(phrase, 2_480)])
            try await until(timeout: 0.4) { requests().count == 2 }
            let replacement = try XCTUnwrap(requests().last)
            XCTAssertEqual(replacement.command, first.command)
            XCTAssertEqual(replacement.address.revision, 2)
            XCTAssertEqual(replacement.address.turn, first.address.turn)
        }
    }

    func testSlowDesktopReceivesFinalInsteadOfUnsentGrowth() async throws {
        try await withDesktop { session, requests in
            let short = "Inspect this"
            let longer = short + " window"
            let longest = longer + " and explain the chart"
            session.hear([partial(short, 560), partial(longer, 1_040)])
            try await until(timeout: 0.4) { requests().count == 1 }
            let first = try XCTUnwrap(requests().first)
            session.hear([partial(longest, 2_960), partial(longest + " please", 4_880)])
            XCTAssertEqual(session.state.pending, 1)
            XCTAssertEqual(session.state.revision, 3)
            session.hear(finalWords("Read only the title"))
            session.receive(.init(first.address, .received))
            try await until(timeout: 0.4) { requests().count == 2 }
            let settled = try XCTUnwrap(requests().last)
            XCTAssertEqual(settled.address.revision, 4)
            XCTAssertEqual(settled.command, .input(text: "Read only the title", draft: false, utterance: 1))
            XCTAssertEqual(settled.address.turn, first.address.turn)
        }
    }

    func testOnePreparationPerStablePrefixAndRewriteBeforeFinal() async throws {
        try await withDesktop { session, requests in
            session.hear([partial("Read this", 560), partial("Read this screen", 1040)])
            try await until(timeout: 0.4) { !requests().isEmpty }
            let initial = try XCTUnwrap(requests().first)
            XCTAssertEqual(initial.command, .input(text: "Read this", draft: true, utterance: 1))
            session.receive(.init(initial.address, .received))
            session.hear([partial("Read this screen and explain", 1520)])
            XCTAssertEqual(session.state.revision, 1)
            session.hear([partial("Find another", 3000)])
            XCTAssertNil(session.state.preparingRevision)
            session.hear([partial("Find another window", 3500)])
            try await until(timeout: 0.4) { requests().count == 2 }
            let rewrite = try XCTUnwrap(requests().last)
            XCTAssertEqual(rewrite.command, .input(text: "Find another", draft: true, utterance: 1))
            session.hear(finalWords("Find the left window"))
            session.receive(.init(rewrite.address, .received))
            try await until(timeout: 0.4) { requests().count == 3 }
            let final = try XCTUnwrap(requests().last)
            XCTAssertEqual(final.command, .input(text: "Find the left window", draft: false, utterance: 1))
            XCTAssertEqual(final.address.turn, initial.address.turn)
        }
    }

    func testEmptySpeechAndMutePreserveConfirmedWorkWhileARealCorrectionSteersIt() async throws {
        try await withDesktop { session, requests in
            session.hear(finalWords("Read this window"))
            try await until(timeout: 0.4) { !requests().isEmpty }
            let initial = try XCTUnwrap(requests().first)
            let card = try XCTUnwrap(session.state.taskID)
            session.receive(.init(initial.address, .received))
            session.receive(.init(initial.address, .waitingForIdle(true)))
            session.receive(.init(initial.address, .progress("Waiting for input")))
            let noise = [partial("Some words", 560), partial("Some words nearby", 1040)]
            session.hear(noise)
            XCTAssertTrue(session.state.speaking)
            session.hear([.init(text: "<end>", isFinal: true)])
            XCTAssertFalse(session.state.speaking)
            XCTAssertEqual(session.state.revision, 1)
            XCTAssertTrue(session.state.working)
            session.hear(noise)
            session.hear(finalWords("Read the other window"))
            try await until(timeout: 0.4) { requests().count == 2 }
            let correction = try XCTUnwrap(requests().last)
            XCTAssertEqual(correction.address.turn, initial.address.turn)
            XCTAssertEqual(correction.address.revision, 2)
            XCTAssertEqual(correction.command, .input(text: "Read the other window", draft: false, utterance: nil))
            session.receive(.init(correction.address, .received))
            try await until(timeout: 0.4) { session.state.pending == 0 }
            session.receive(.init(initial.address, .cancelled))
            session.hear(noise)
            session.mute()
            XCTAssertTrue(session.state.working)
            XCTAssertEqual(session.state.taskID, card)
            XCTAssertEqual(requests().count, 2)
            session.receive(.init(correction.address, .completed("Done")))
            try await until(timeout: 0.4) { !session.state.working }
        }
    }

    func testTypedInstructionOutlivesWithdrawnSpeechAndExplicitStopStillWins() async throws {
        try await withDesktop { session, requests in
            session.hear([partial("Read this", 560), partial("Read this screen", 1040)])
            try await until(timeout: 0.4) { !requests().isEmpty }
            let preview = try XCTUnwrap(requests().first)
            session.receive(.init(preview.address, .received))
            session.type("Find the window", requestID: UUID())
            session.hear([.init(text: "<end>", isFinal: true)])
            try await until(timeout: 0.4) { requests().count == 2 }
            let typed = try XCTUnwrap(requests().last)
            XCTAssertEqual(typed.command, .input(text: "Find the window", draft: false, utterance: nil))
            session.receive(.init(typed.address, .received))
            try await until(timeout: 0.4) { session.state.pending == 0 }
            session.stopTurn()
            XCTAssertEqual(requests().last, VoiceRequest(typed.address, .stop))
            XCTAssertFalse(session.state.working)
        }
    }
}
