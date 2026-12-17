import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceMultipleCommandTests: XCTestCase {
    private static let navigation =
        #"{"commands":[{"op":"open","value":"com.google.Chrome"},{"op":"press_key","value":"cmd+t"},"#
        + #"{"op":"type_text","value":"https://example.org"},{"op":"press_key","value":"return"}]}"#

    private static func parse(_ text: String, for request: VoiceModelRequest) throws -> VoiceCompletion {
        let model = ChatGPTModel(
            slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
            supportedReasoningLevels: nil, inputModalities: ["image", "text"])
        let parser = try XCTUnwrap(request.directive(for: model))
        let message: [String: Any] = [
            "type": "message", "role": "assistant", "content": [["type": "output_text", "text": text]],
        ]
        return try parser.read([message]).0
    }

    func testDecodesDistinctNativeCallsAndBindsKeysAndTextToTheOpenedApp() throws {
        let request = VoiceModelRequest(input: [], draft: nil, canNavigate: false, continuous: true)
        let first = try Self.parse(Self.navigation, for: request)
        let commands = [first] + first.following
        XCTAssertEqual(commands.map(\.name), ["open", "press_key", "type_text", "press_key"])
        XCTAssertEqual(Set(commands.map(\.callID)).count, 4)
        XCTAssertTrue(first.following.allSatisfy { $0.following.isEmpty })
        let arguments = try commands.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.arguments.utf8)) as? [String: String])
        }
        XCTAssertEqual(
            arguments,
            [
                ["target": "com.google.Chrome"], ["app": "com.google.Chrome", "key": "cmd+t"],
                ["app": "com.google.Chrome", "text": "https://example.org"],
                ["app": "com.google.Chrome", "key": "return"],
            ])
    }

    func testMalformedOrUnavailableSuffixRejectsTheEntireProposal() throws {
        let request = VoiceModelRequest(input: [], draft: nil, canNavigate: false, continuous: true)
        for suffix in [
            #"{"op":"press_key","value":"cmd+not-a-key"}"#,
            #"{"op":"type_text","value":""}"#,
            #"{"op":"shell","value":"whoami"}"#,
            #"{"op":"press_key","value":"{\"key\":\"return\",\"approval\":\"stale\"}"}"#,
        ] {
            let proposal = #"{"commands":[{"op":"open","value":"Calculator"},"# + suffix + "]}"
            XCTAssertThrowsError(try Self.parse(proposal, for: request))
        }
        XCTAssertThrowsError(try Self.parse(#"{"commands":[]}"#, for: request))
        let draft = VoiceModelRequest(input: [], draft: 1, canNavigate: false)
        XCTAssertThrowsError(try Self.parse(#"{"commands":[{"op":"inspect","value":""}]}"#, for: draft))
        var directional = request
        directional.step = .init(last: "U", excluded: [])
        let arrows = #"{"commands":[{"op":"R","value":""},{"op":"L","value":""}]}"#
        XCTAssertThrowsError(try Self.parse(arrows, for: directional))
    }

    @MainActor
    private final class Device: VoiceModel, VoiceComputer {
        enum SecondCall { case success, interrupted, rejected, newPicture }

        let voiceGeneration: UUID? = UUID()
        let second: SecondCall
        var trace: [String] = []
        var requests: [VoiceModelRequest] = []
        var pictureRequests: [Bool] = []
        let picture = LocalToolPicture(
            data: Data([3, 2, 1]), mimeType: "image/jpeg",
            view: .init(id: UUID().uuidString, app: "com.google.Chrome", window: 42))

        init(_ second: SecondCall) { self.second = second }
        func dismissVoiceReview() {}

        func respond(
            _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
        ) async throws -> VoiceCompletion {
            trace.append("model")
            requests.append(request)
            switch requests.count {
            case 1: return try VoiceMultipleCommandTests.parse(VoiceMultipleCommandTests.navigation, for: request)
            case 2:
                let kind = second == .success ? "performed" : "blocked"
                return .init(
                    items: [], callID: UUID().uuidString, name: "voice_reply",
                    arguments: #"{"kind":"\#(kind)","text":"Checked"}"#)
            default: throw VoiceServiceError.invalidCall
            }
        }

        func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool)
            async throws -> LocalToolOutput
        {
            XCTAssertEqual(connection, voiceGeneration)
            trace.append(name)
            if name != "open" { XCTAssertEqual(arguments["app"] as? String, "com.google.Chrome") }
            let capture = arguments["picture"] as? Bool == true || name == "inspect"
            pictureRequests.append(capture)
            if pictureRequests.count == 2 {
                switch second {
                case .interrupted: return .init(data: Data(), outcome: .interrupted)
                case .rejected: throw LocalToolError("Control unavailable")
                case .newPicture: return .init(data: Data("New view".utf8), pictures: [picture])
                case .success: break
                }
            }
            return .init(data: Data(name.utf8), pictures: capture ? [picture] : [])
        }
    }

    private func run(_ scenario: Device.SecondCall) async -> Device {
        let device = Device(scenario)
        var terminal: VoiceResponse.Event?
        let harness = VoiceHarness(
            model: device, computer: device,
            send: { response in
                switch response.event {
                case .completed, .failed, .cancelled: terminal = response.event
                default: break
                }
            }, invalidate: {}, continuous: true)
        harness.begin("live")
        defer { harness.end() }
        harness.receive(
            .init(
                .init(session: "live", turn: UUID(), revision: 1),
                .input(text: "Open example.org in a new Chrome tab", draft: false, utterance: nil)))
        let deadline = ContinuousClock.now + .milliseconds(400)
        while terminal == nil && .now < deadline { await Task.yield() }
        XCTAssertEqual(terminal, scenario == .success ? .completed("Checked") : .failed("Checked"))
        XCTAssertEqual(device.requests.count, 2)
        XCTAssertNotEqual(device.requests.first?.chain, device.requests.last?.chain)
        return device
    }

    func testOneDecisionRunsInOrderUntilTheNextPicture() async {
        let device = await run(.success)
        XCTAssertEqual(device.trace, ["model", "open", "press_key", "type_text", "press_key", "model"])
        XCTAssertEqual(device.pictureRequests, [false, false, false, true])
        XCTAssertEqual(device.requests.last?.surface?.view?.id, device.picture.view?.id)
    }

    func testInterruptionRejectionOrEarlierPictureDropsEveryUnissuedCommand() async {
        for scenario in [Device.SecondCall.interrupted, .rejected, .newPicture] {
            let device = await run(scenario)
            let recovery = scenario == .newPicture ? [] : ["inspect"]
            XCTAssertEqual(device.trace, ["model", "open", "press_key"] + recovery + ["model"])
            XCTAssertEqual(device.requests.last?.surface?.view?.id, device.picture.view?.id)
            let executed = device.requests.last?.input.compactMap { item -> String? in
                if case .directive(let operation, _) = item { return operation }
                return nil
            }
            XCTAssertEqual(executed, ["open", "press_key"])
        }
    }
}
