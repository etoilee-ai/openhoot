import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootDomain
import OpenHootSupport
import XCTest

@testable import OpenHootApplication

@MainActor
final class DesktopVoiceChannelTests: XCTestCase {
    @MainActor
    private final class Conversation {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let stream = TestStream()
        let owner = UUID()
        let other = UUID()
        let events = CoreEventLog()
        let mirror = CoreEventLog()
        let core: CoreEngine

        init() throws {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            core = try CoreEngine(
                config: Configuration(environment: ["OPENHOOT_HOME": home.path]),
                detection: { _ in
                    XCTFail("No external router")
                    return []
                },
                execution: { _, _, _ in
                    XCTFail("No agent task")
                    return ("failed", "")
                },
                allowsLegacyTaskCapture: false, streamFactory: { [stream] in stream })
            core.connect(id: owner, send: events.append)
            core.connect(id: other, send: mirror.append)
        }

        func send(_ command: AppMessage, client: UUID? = nil) {
            core.message(id: client ?? owner, data: Data(command.json.utf8))
        }

        func say(_ text: String) {
            stream.emit(text)
            stream.emit("<end>")
        }

        var requests: [VoiceRequest] {
            events.typed("voice.session.request").compactMap { object in
                guard let data = try? JSONSerialization.data(withJSONObject: object),
                    case .voiceRequest(let next) = try? JSONDecoder().decode(CoreMessage.self, from: data)
                else { return nil }
                return next
            }
        }

        func request(_ index: Int) async throws -> VoiceRequest {
            try await until("Received desktop request \(index)", timeout: 0.4) { self.requests.count > index }
            return try XCTUnwrap(requests.dropFirst(index).first)
        }

        func close() async throws {
            await core.shutdown()
            try FileManager.default.removeItem(at: home)
        }
    }

    func testOwnerCanSteerApproveAndContinueOnTheSameCardWithoutAnAgent() async throws {
        let s = try Conversation()
        XCTAssertEqual(s.core.state.supportsDesktopVoice, true)
        s.send(.openHootTaskStart(id: "legacy"))
        XCTAssertEqual(s.core.capture, "off")
        s.send(.voiceSessionStart(id: "talk", captureID: "mic"))
        s.say("Open the first window")
        let first = try await s.request(0)
        XCTAssertEqual(first.address.session, "talk")
        XCTAssertEqual(first.address.revision, 1)
        if case .input(let text, false, _) = first.command {
            XCTAssertEqual(text, "Open the first window")
        } else {
            XCTFail("No settled input")
        }
        s.send(.voiceResponse(.init(first.address, .received)), client: s.other)
        s.send(.voiceResponse(.init(first.address, .completed("Too early"))))
        s.say("Actually, show the second window")
        XCTAssertEqual(s.requests.count, 1)
        s.send(.voiceResponse(.init(first.address, .received)))
        let next = try await s.request(1)
        XCTAssertEqual(next.address.revision, 2)
        XCTAssertEqual(next.address.turn, first.address.turn)
        s.send(.voiceResponse(.init(next.address, .received)))
        try await until { s.core.state.voiceSession?.pending == 0 }
        s.send(.voiceResponse(.init(first.address, .completed("Out of date"))))
        s.send(.voiceResponse(.init(next.address, .completed("Other owner"))), client: s.other)
        let wrong = VoiceTurnAddress(session: "talk", turn: UUID(), revision: 2)
        s.send(.voiceResponse(.init(wrong, .completed("Wrong turn"))))
        XCTAssertTrue(s.core.state.voiceSession?.working == true)
        let step = VoicePlanStep(step: "Show window", status: .inProgress)
        s.send(.voiceResponse(.init(next.address, .plan([step]))))
        s.send(.voiceResponse(.init(next.address, .progress("Opening window"))))
        XCTAssertEqual(s.core.state.voiceSession?.plan, [step])
        let request = UUID()
        s.send(
            .voiceResponse(
                .init(next.address, .authorize(request: request, tool: "open", connection: UUID(), draft: nil))))
        try await until { s.core.state.voiceSession?.controlRequest != nil }
        let confirmation = try XCTUnwrap(s.core.state.voiceSession?.controlRequest)
        let allow = AppMessage.voiceSessionControl(id: "talk", requestID: confirmation.id, allow: true)
        s.send(allow, client: s.other)
        XCTAssertEqual(s.core.state.voiceSession?.controlAllowed, false)
        s.send(allow)
        let granted = try await s.request(2)
        XCTAssertEqual(granted, VoiceRequest(next.address, .authorization(request: request, allowed: true)))
        s.send(.voiceResponse(.init(next.address, .completed("Second window opened"))))
        try await until { s.core.ledger.tasks.first?.status == "done" }
        let task = try XCTUnwrap(s.core.ledger.tasks.first)
        XCTAssertEqual(task.session?.executor, "openhoot")
        XCTAssertEqual(s.core.capture, "on")
        s.say("Tell me about the window")
        let followUp = try await s.request(3)
        XCTAssertNotEqual(followUp.address.turn, next.address.turn)
        XCTAssertEqual(followUp.address.session, "talk")
        XCTAssertEqual(s.core.ledger.tasks.count, 1)
        XCTAssertEqual(s.core.ledger.tasks.first?.id, task.id)
        s.send(.voiceResponse(.init(followUp.address, .received)))
        s.send(.voiceResponse(.init(followUp.address, .failed("No window"))))
        try await until { s.core.state.voiceSession?.working == false }
        XCTAssertEqual(s.core.ledger.tasks.first?.status, "failed")
        s.send(.voiceSessionEnd(id: "talk"))
        XCTAssertNil(s.core.state.voiceSession)
        XCTAssertTrue(s.mirror.typed("voice.session.request").isEmpty)
        try await s.close()
    }

    func testStopAndDisconnectRevokeTheOnlyPendingCall() async throws {
        let s = try Conversation()
        s.send(.voiceSessionStart(id: "talk", captureID: "mic"))
        s.say("Open")
        let first = try await s.request(0)
        s.send(.voiceResponse(.init(first.address, .received)))
        let id = try XCTUnwrap(s.core.state.voiceSession?.taskID)
        s.send(.taskCancel(id: id), client: s.other)
        XCTAssertEqual(s.requests.count, 1)
        s.send(.taskCancel(id: id))
        let stop = try await s.request(1)
        XCTAssertEqual(stop, VoiceRequest(first.address, .stop))
        s.send(.voiceResponse(.init(first.address, .completed("Late success"))))
        try await until { s.core.state.voiceSession?.working == false }
        XCTAssertNotEqual(s.core.ledger.tasks.first?.status, "done")
        s.core.disconnect(id: s.owner)
        XCTAssertNil(s.core.state.voiceSession)
        XCTAssertTrue(s.stream.closed)
        try await s.close()
    }
}
