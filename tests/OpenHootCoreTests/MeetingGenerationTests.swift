import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootPorts
import XCTest

@testable import OpenHootApplication

@MainActor
final class MeetingGenerationTests: XCTestCase {
    private let owner = UUID()
    private let peer = UUID()
    private let log = CoreEventLog()
    private let other = CoreEventLog()
    private let request = MeetingGenerationRequest(
        id: UUID(), agent: .codex, transcript: "You: Signed off.", thoughts: "Follow up", title: true, summary: true)

    func testGenerationRequiresExplicitVerifiedSelectionAndNeverFallsBack() {
        var snapshot = ExecutorsSnapshot(
            preferred: .codex,
            executors: [
                .init(id: .codex, state: .ready, saved: true, verifiedAt: 1),
                .init(id: .claude, state: .ready, saved: true, verifiedAt: 1),
            ])
        XCTAssertNil(snapshot.meetingAgent)
        snapshot.hasExplicitPreference = true
        XCTAssertEqual(snapshot.meetingAgent, .codex)
        snapshot.executors[0].state = .unchecked
        XCTAssertEqual(snapshot.meetingAgent, .codex)
        snapshot.executors[0].state = .signedOut
        XCTAssertNil(snapshot.meetingAgent)
        snapshot.executors[0].state = .ready
        snapshot.executors[0].verifiedAt = nil
        XCTAssertNil(snapshot.meetingAgent)
        snapshot.preferred = .claude
        XCTAssertEqual(snapshot.meetingAgent, .claude)
        snapshot.storageError = "Unreadable"
        XCTAssertNil(snapshot.meetingAgent)
    }

    func testGenerationRejectsEmptyAndOversizedInput() {
        XCTAssertTrue(request.isValid)
        for text in ["  …", String(repeating: "四", count: 33_000)] {
            let invalid = MeetingGenerationRequest(
                id: UUID(), agent: .codex, transcript: "", thoughts: text, title: true, summary: false)
            XCTAssertFalse(invalid.isValid)
        }
    }

    private let setup = MeetingSetup()

    private func engine() throws -> CoreEngine {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let core = try CoreEngine(
            config: Configuration(environment: ["OPENHOOT_HOME": home.path]), executorSetup: setup)
        core.connect(id: owner, send: log.append)
        core.connect(id: peer, send: other.append)
        return core
    }

    private func results() throws -> [MeetingGenerationResult] {
        try log.typed("meeting.generated").map { row in
            let data = try JSONSerialization.data(withJSONObject: row)
            guard case .meetingGenerated(let value) = try JSONDecoder().decode(CoreMessage.self, from: data)
            else { throw CocoaError(.coderInvalidValue) }
            return value
        }
    }

    func testWireDeliveryIsPrivateAndDuplicatesDoNotDispatch() async throws {
        let core = try engine()
        XCTAssertNil(core.state.supportsMeetingGeneration)
        let response = MeetingGenerationResult(id: request.id, title: "Review", summary: "Signed off.")
        var calls = 0
        core.generateMeeting = { request in
            XCTAssertEqual(request, self.request)
            calls += 1
            return response
        }
        XCTAssertEqual(core.state.supportsMeetingGeneration, true)
        let command = try JSONEncoder().encode(AppMessage.meetingGenerate(request))
        core.message(id: UUID(), data: command)
        core.message(id: owner, data: command)
        core.message(id: owner, data: command)
        core.message(id: peer, data: try JSONEncoder().encode(AppMessage.meetingCancel(id: request.id)))
        try await until { !self.log.typed("meeting.generated").isEmpty }
        XCTAssertEqual(try results(), [response])
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(core.ledger.tasks.isEmpty)
        XCTAssertNil(core.transcript)
        XCTAssertEqual(other.all.count, 2)
        core.disconnect(id: owner)
        core.connect(id: owner, send: other.append)
        XCTAssertEqual(other.all.count, 4)
        await core.shutdown()
    }

    func testRechecksAgentAndRejectsLiveAndDrainingRequests() async throws {
        let core = try engine()
        core.generateMeeting = { _ in
            XCTFail("Should not infer")
            throw CancellationError()
        }
        setup.report.preferred = .claude
        core.send(id: owner, command: .meetingGenerate(request))
        setup.report.preferred = .codex
        let stream = TestStream()
        stream.holdStop = true
        core.makeMeetingStream = { stream }
        let meeting = UUID()
        core.send(id: peer, command: .meetingStart(id: meeting))
        core.send(id: owner, command: .meetingGenerate(request))
        core.send(id: peer, command: .meetingStop(id: meeting))
        core.send(id: owner, command: .meetingGenerate(request))
        try await until { stream.stopped }
        stream.resumeStop()
        try await until { core.meeting == nil }
        XCTAssertEqual(try results(), Array(repeating: MeetingGenerationResult(id: request.id), count: 3))
        await core.shutdown()
    }

    func testDeadlineAndDisconnectDiscardLateCompletion() async throws {
        let core = try engine()
        var attempts = 0
        var stopped = 0
        core.generateMeeting = { request in
            attempts += 1
            try? await Task.sleep(for: .seconds(5))
            stopped += 1
            return .init(id: request.id, title: "Late", summary: "Discard")
        }
        core.startMeetingGeneration(owner: owner, request: request, limit: .milliseconds(20))
        try await until(timeout: 0.5) { stopped == 1 }
        core.send(id: owner, command: .meetingGenerate(request))
        try await until { attempts == 2 }
        core.disconnect(id: owner)
        core.connect(id: owner, send: log.append)
        try await until(timeout: 0.5) { stopped == 2 }
        XCTAssertEqual(try results(), [.init(id: request.id)])
        await core.shutdown()
    }

    func testRecordingPreemptsTwoRequestsAndRejectsExcessWork() async throws {
        let core = try engine()
        var calls = 0
        var cancelled = 0
        core.generateMeeting = { request in
            calls += 1
            try? await Task.sleep(for: .seconds(5))
            if Task.isCancelled { cancelled += 1 }
            return .init(id: request.id, summary: "Expired")
        }
        let ids = [UUID(), UUID(), UUID()]
        for id in ids {
            core.send(
                id: owner,
                command: .meetingGenerate(
                    .init(id: id, agent: .codex, transcript: "", thoughts: "Budget", title: false, summary: true)))
        }
        try await until { calls == 2 }
        XCTAssertEqual(try results(), [.init(id: ids[2])])
        core.makeMeetingStream = { TestStream() }
        core.send(id: owner, command: .meetingStart(id: UUID()))
        try await until(timeout: 0.5) { cancelled == 2 }
        let replies = try results()
        XCTAssertEqual(Set(replies.map(\.id)), Set(ids))
        XCTAssertTrue(replies.allSatisfy { $0.summary == nil })
        await core.shutdown()
    }
}

@MainActor
private final class MeetingSetup: ExecutorSetting {
    var report = ExecutorReport(
        preferred: .codex, executors: [.init(id: .codex, state: .ready, saved: true, verifiedAt: 1)],
        storageError: nil, hasExplicitPreference: true)
    var onChange: @MainActor (ExecutorReport) -> Void = { _ in }
    func check(_ id: ExecutorID?) {}
    func login(_ id: ExecutorID) {}
    func submitLoginCode(_ id: ExecutorID, code: String) {}
    func select(_ id: ExecutorID, path: String) {}
    func prefer(_ id: ExecutorID) {}
    func setModel(_ model: String?, for id: ExecutorID, tuning: ExecutorTaskTuning?) {}
    func cancel(_ id: ExecutorID) {}
    func shutdown() async {}
}
