import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootDomain
import OpenHootModelLibrary
import OpenHootPorts
import XCTest

@testable import OpenHootApplication
@testable import OpenHootLocalSpeech

extension CoreEventLog {
    func meetingUpdates() throws -> [MeetingUpdate] {
        try typed("meeting.update").map { row in
            let message = try JSONDecoder().decode(CoreMessage.self, from: JSONSerialization.data(withJSONObject: row))
            guard case .meeting(let value) = message else { throw CocoaError(.coderInvalidValue) }
            return value
        }
    }
}

final class MeetingProtocolTests: XCTestCase {
    func testLegacyHelperDoesNotAdvertiseMeetingAndUntaggedAudioIsRejected() throws {
        let legacy = #"{"capture":"off","network":"good","lagMs":0,"source":"microphone"}"#
        let state = try JSONDecoder().decode(CoreState.self, from: Data(legacy.utf8))
        XCTAssertNil(state.supportsMeeting)
        for command in ["start", "audio", "stop"] {
            let data = try JSONEncoder().encode(["type": "meeting.\(command)", "pcm": "AAAAAA=="])
            XCTAssertThrowsError(try JSONDecoder().decode(AppMessage.self, from: data))
        }
    }

    func testCommandsRoundTripWithSessionIDAndStereoPCM() throws {
        let id = UUID().uuidString
        for command in ["start", "audio", "stop"] {
            var payload = ["type": "meeting.\(command)", "id": id]
            if command == "audio" { payload["pcm"] = Data([1, 0, 2, 0]).base64EncodedString() }
            let message = try JSONDecoder().decode(AppMessage.self, from: JSONEncoder().encode(payload))
            XCTAssertEqual(
                try JSONDecoder().decode([String: String].self, from: JSONEncoder().encode(message)), payload)
        }
    }
}

@MainActor
final class MeetingSpeechTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let owner = UUID(), id = UUID()
    private let log = CoreEventLog()
    private let stream = TestStream()

    private func engine() throws -> CoreEngine {
        let directory = home
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let core = try CoreEngine(config: Configuration(environment: ["OPENHOOT_HOME": home.path]))
        core.makeMeetingStream = { [stream] in stream }
        core.connect(id: owner, send: log.append)
        return core
    }

    private func updates() throws -> [MeetingUpdate] { try log.meetingUpdates() }

    func testOwnerReceivesDraftReplacementAndFinalTurnsWhileDraining() async throws {
        let core = try engine()
        let other = UUID()
        let otherLog = CoreEventLog()
        core.connect(id: other, send: otherLog.append)
        XCTAssertEqual(core.state.supportsMeeting, true)
        core.send(id: owner, command: .meetingStart(id: id))
        core.send(id: owner, command: .meetingStart(id: id))
        core.send(id: owner, command: .dictationStart(id: "blocked"))
        XCTAssertNil(core.pendingStart)
        XCTAssertEqual(try updates(), [.init(id: id)])
        guard stream.started else { return XCTFail("Meeting stream did not start") }
        let packet = Data([1, 0, 2, 0])
        core.send(id: other, command: .meetingAudio(id: id, pcm: packet))
        core.send(id: other, command: .meetingStop(id: id))
        core.send(id: owner, command: .meetingAudio(id: UUID(), pcm: packet))
        core.send(id: owner, command: .meetingAudio(id: id, pcm: packet))
        XCTAssertEqual(stream.bytes, 4)
        let local = SpeechToken(text: "First", isFinal: true, speaker: "You", startMS: 40, endMS: 800)
        let draft = SpeechToken(text: "Second", isFinal: false, speaker: "Them", startMS: 500, endMS: 1200)
        stream.onTokens([local, draft])
        stream.onTokens([SpeechToken(text: "", isFinal: false)])
        stream.holdStop = true
        core.send(id: owner, command: .meetingStop(id: id))
        core.send(id: owner, command: .meetingStop(id: id))
        try await until { self.stream.stopped }
        core.send(id: owner, command: .meetingAudio(id: id, pcm: packet))
        XCTAssertEqual(stream.bytes, 4)
        stream.onTokens([SpeechToken(text: "Second.", isFinal: true, speaker: "Them", startMS: 500, endMS: 1250)])
        stream.resumeStop()
        try await until { (try? self.updates().last?.ended) == true }
        stream.onTokens([local])
        XCTAssertEqual(
            try updates(),
            [
                .init(id: id),
                .init(
                    id: id,
                    turns: [
                        .init(source: .microphone, startMS: 40, endMS: 800, text: "First"),
                        .init(source: .system, startMS: 500, endMS: 1200, text: "Second", isFinal: false),
                    ]),
                .init(id: id),
                .init(id: id, turns: [.init(source: .system, startMS: 500, endMS: 1250, text: "Second.")]),
                .init(id: id, ended: true),
            ])
        XCTAssertEqual(otherLog.all.count, 1)
        XCTAssertEqual(log.all.count, try updates().count + 1)
        XCTAssertNil(core.active)
        XCTAssertNil(core.transcript)
        XCTAssertEqual(stream.wordReviewPreparations, 0)
        await core.shutdown()
    }

    func testMissingLocalModelRefusesStartBeforeAcknowledgingTheMeeting() async throws {
        let core = try engine()
        let local = LocalSpeech(library: SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub")))
        core.makeMeetingStream = { try local.meeting() }
        core.send(id: owner, command: .meetingStart(id: id))
        let results = try updates()
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.ended, true)
        XCTAssertEqual(results.first?.problem?.code, "speech.local_failed")
        await core.shutdown()
        await local.shutdown()
    }

    func testDisconnectCancelsAndDoesNotReplayPrivateTurns() async throws {
        let core = try engine()
        core.send(id: owner, command: .meetingStart(id: id))
        core.disconnect(id: owner)
        XCTAssertTrue(stream.closed)
        let reconnected = CoreEventLog()
        core.connect(id: owner, send: reconnected.append)
        stream.onTokens([SpeechToken(text: "Private", isFinal: true, speaker: "You", startMS: 1, endMS: 100)])
        XCTAssertEqual(reconnected.all.count, 1)
        await core.shutdown()
    }

    func testMalformedStereoAndUnavailableModelEndOnlyTheirSession() async throws {
        let core = try engine()
        core.send(id: owner, command: .meetingStart(id: id))
        core.send(id: owner, command: .meetingAudio(id: id, pcm: Data([0, 0])))
        XCTAssertTrue(stream.closed)
        XCTAssertEqual(try updates().last?.problem?.code, "speech.audio_unreadable")
        core.makeMeetingStream = { throw CocoaError(.fileNoSuchFile) }
        let next = UUID()
        core.send(id: owner, command: .meetingStart(id: next))
        let failure = try XCTUnwrap(updates().last)
        XCTAssertEqual(failure.id, next)
        XCTAssertTrue(failure.ended)
        XCTAssertEqual(failure.problem?.code, "speech.local_failed")
        await core.shutdown()
    }

    func testStreamFailureDuringStopEndsOnceAndShutdownClosesNextSession() async throws {
        let core = try engine()
        core.send(id: owner, command: .meetingStart(id: id))
        stream.stopFailure = CaptureProblem(active: CoreProblem("speech.local_failed", text: ""))
        core.send(id: owner, command: .meetingStop(id: id))
        guard stream.started else { return XCTFail("Meeting stream did not start") }
        try await until { self.stream.closed }
        XCTAssertEqual(try updates().filter(\.ended).count, 1)
        XCTAssertEqual(try updates().last?.problem?.code, "speech.local_failed")
        let next = TestStream()
        core.makeMeetingStream = { next }
        core.send(id: owner, command: .meetingStart(id: UUID()))
        await core.shutdown()
        XCTAssertTrue(next.closed)
    }

    func testHungStopReleasesMeetingAndIgnoresLateCallbacks() async throws {
        let core = try engine()
        stream.holdStop = true
        core.send(id: owner, command: .meetingStart(id: id))
        core.stopMeeting(owner: owner, id: id, drainLimit: .milliseconds(20))
        try await until(timeout: 0.5) { self.stream.closed }
        XCTAssertTrue(stream.stopped)
        XCTAssertNil(core.meeting)
        XCTAssertEqual(try updates().last?.problem?.code, "speech.final_timeout")

        core.send(id: owner, command: .dictationStart(id: "next"))
        XCTAssertEqual(core.pendingStart?.client, owner)
        core.send(id: owner, command: .dictationDiscard)
        core.makeReviewTranscriber = { { _ in [] } }
        let card = ReviewSpeechCard(kind: .question, text: "When?")
        core.send(id: owner, command: .reviewSpeechStart(id: UUID(), capturing: false, card: card))
        XCTAssertEqual(core.speechReview?.owner, owner)

        let next = TestStream()
        let nextID = UUID()
        core.makeMeetingStream = { next }
        core.send(id: owner, command: .meetingStart(id: nextID))
        XCTAssertTrue(next.started)
        stream.onTokens([SpeechToken(text: "Late", isFinal: true, speaker: "You", startMS: 0, endMS: 100)])
        stream.onFailure(CaptureProblem(active: CoreProblem("speech.local_failed", text: "")))
        await Task.yield()
        XCTAssertEqual(core.meeting?.id, nextID)
        XCTAssertEqual(try updates().filter(\.ended).map(\.id), [id])
        XCTAssertEqual(try updates().last, .init(id: nextID))
        await core.shutdown()
    }
}
