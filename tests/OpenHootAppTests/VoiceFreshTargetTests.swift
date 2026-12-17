import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceFreshTargetTests: XCTestCase {
    private actor Wire: VoiceWire {
        private(set) var requests: [String] = []
        let before = UUID().uuidString
        let after = UUID().uuidString

        nonisolated func ping(_ completion: @escaping @Sendable (Error?) -> Void) { completion(nil) }
        nonisolated func close() {}
        func send(_ payload: String) { requests.append(payload) }

        func receive() throws -> String {
            let line: String
            switch requests.count {
            case 1: line = "inspect {}"
            case 2: line = #"gesture {"view":"\#(before)","action":"click","x":417,"y":21,"summary":"Original"}"#
            case 3: line = #"gesture {"view":"\#(after)","action":"click","x":206,"y":33,"summary":"New"}"#
            case 4: line = #"voice_reply {"kind":"performed","text":"Finished"}"#
            default: throw VoiceServiceError.invalidCall
            }
            let message: [String: Any] = [
                "type": "message", "role": "assistant", "content": [["type": "output_text", "text": line]],
            ]
            let result: [String: Any] = ["id": "r\(requests.count)", "status": "completed", "output": [message]]
            let data = try JSONSerialization.data(withJSONObject: ["type": "response.completed", "response": result])
            return String(decoding: data, as: UTF8.self)
        }
    }

    private final class Device: VoiceComputer, VoiceModel {
        let voiceGeneration: UUID? = UUID()
        let wire: Wire
        let socket: VoiceSocket
        let session = ChatGPTPlan.Session(
            client: "fixture", token: "offline",
            model: .init(
                slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
                supportedReasoningLevels: nil, inputModalities: ["image", "text"]))
        var posted: [String] = []

        init(_ wire: Wire) {
            self.wire = wire
            socket = VoiceSocket { _ in wire }
        }

        func closeVoice() { socket.close() }
        func dismissVoiceReview() {}

        func respond(
            _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
        ) async throws -> VoiceCompletion {
            let result = try await socket.respond(request, session: session, progress: progress)
            return try XCTUnwrap(result)
        }

        func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool)
            async throws -> LocalToolOutput
        {
            let old = name == "inspect"
            if !old {
                XCTAssertEqual(name, "gesture")
                let view = try XCTUnwrap(arguments["view"] as? String)
                if view == wire.after {
                    posted.append(view)
                    return .init(data: Data("Clicked".utf8))
                }
                XCTAssertEqual(view, wire.before)
            }
            let picture = LocalToolPicture(
                data: Data(old ? [1, 2, 3] : [4, 5, 6]), mimeType: "image/jpeg",
                view: .init(id: old ? wire.before : wire.after, app: "Canvas", window: 8))
            return .init(
                data: Data((old ? wire.before : "No gesture sent. " + wire.after).utf8),
                pictures: [picture], outcome: old ? .returned : .refreshed)
        }
    }

    func testRefreshedGestureDropsItsParentAndBindsOneFreshViewThenResumes() async throws {
        let wire = Wire()
        let device = Device(wire)
        var last: VoiceResponse.Event?
        let harness = VoiceHarness(
            model: device, computer: device, send: { last = $0.event }, invalidate: {}, continuous: true)
        harness.begin("test")
        defer { harness.end() }
        harness.receive(
            .init(
                .init(session: "test", turn: UUID(), revision: 1),
                .input(text: "Choose the destination", draft: false, utterance: nil)))
        let end = ContinuousClock.now + .milliseconds(450)
        while last != .completed("Finished"), .now < end {
            if case .failed = last { break }
            await Task.yield()
        }
        XCTAssertEqual(last, .completed("Finished"))
        XCTAssertEqual(device.posted, [wire.after])
        let requests = await wire.requests
        guard requests.count == 4 else { return XCTFail("Expected four turns") }
        let bodies = try requests.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        XCTAssertEqual(bodies[1]["previous_response_id"] as? String, "r1")
        XCTAssertNil(bodies[2]["previous_response_id"])
        XCTAssertEqual(bodies[3]["previous_response_id"] as? String, "r3")
        let items = try XCTUnwrap(bodies[2]["input"] as? [[String: Any]])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?["content"] as? String, "Choose the destination")
        let parts = try XCTUnwrap(items.last?["content"] as? [[String: String]])
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts.first?["text"], "No gesture sent. " + wire.after)
        XCTAssertEqual(parts.last?["image_url"], "data:image/jpeg;base64,BAUG")
        XCTAssertFalse(requests[2].contains(wire.before))
    }

    func testRefreshKeepsCorrectionAndPlanAndLeavesFunctionTransportAlone() throws {
        let fresh = LocalToolPicture(
            data: Data([1]), mimeType: "image/jpeg", view: .init(id: UUID().uuidString, app: "Canvas", window: 2))
        var request = VoiceModelRequest(
            input: [
                .words(role: "user", text: "Save"), .directive(operation: "ask", text: "Where?"),
                .words(role: "user", text: "Drafts"), .directive(operation: "session_plan", text: "Save draft"),
                .directive(operation: "gesture", text: "Old coordinates"),
                .result(call: "new", text: "Not posted", pictures: [fresh]),
            ], draft: nil, canNavigate: false)
        request.resetVisualContext = true
        let direct = try XCTUnwrap(request.payload(from: 0, direct: true) as? [[String: Any]])
        XCTAssertEqual(direct.compactMap { $0["content"] as? String }, ["Save", "Where?", "Drafts", "Save draft"])
        let other = try XCTUnwrap(request.payload(from: 0, direct: false) as? [[String: Any]])
        XCTAssertEqual(other.count, request.input.count)
        XCTAssertEqual(other.last?["call_id"] as? String, "new")
    }
}
