import Foundation
import OpenHootConnectors
import XCTest

@testable import OpenHootDesktop

final class VoiceSpeechPrefixTests: XCTestCase {
    private let model = ChatGPTModel(
        slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
        supportedReasoningLevels: nil, inputModalities: nil)

    private func request(_ text: String, open: Bool = false, homepage: Bool = false) -> VoiceModelRequest {
        var request = VoiceModelRequest(
            input: [
                .words(role: "user", text: "Previous request for history.example"),
                .words(role: "assistant", text: "Done"),
                .words(role: "user", text: text),
                .screen(text: "screen.example", pictures: [Data([1, 2, 3])]),
            ], draft: 2, canNavigate: true, browserID: "org.example.Browser")
        request.earlySpeech = true
        request.allowDraftApp = open
        request.allowDraftHomepage = homepage
        return request
    }

    private func read(_ line: String, for request: VoiceModelRequest) throws -> VoiceCompletion {
        let directive = try XCTUnwrap(request.directive(for: model))
        let output: [[String: Any]] = [
            ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": line]]]
        ]
        let (command, progress) = try directive.read(output)
        XCTAssertTrue(command.items.isEmpty && command.following.isEmpty && progress.isEmpty)
        if command.name != "voice_reply" {
            let tool = try XCTUnwrap(ConnectorLibrary.voiceTools.first { $0.name == command.name })
            let args = try JSONDecoder().decode([String: String].self, from: Data(command.arguments.utf8))
            _ = try tool.arguments(args)
        }
        return command
    }

    func testOnlyTheLatestWordsReachEitherTransport() throws {
        let words = "Open my browser and"
        var turn = request(words, open: true)
        turn.structuredDirective = true
        for mode in [VoiceModelRequest.Transport.http, .socket(previous: nil, start: 0)] {
            let data = try turn.body(model: model, transport: mode)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["input"] as? [[String: String]], [["role": "user", "content": words]])
            XCTAssertEqual(body["reasoning"] as? [String: String], ["effort": "none"])
            XCTAssertEqual((body["tools"] as? [Any])?.count, 0)
            XCTAssertNil(body["previous_response_id"])
            XCTAssertNil(body["text"])
            let hints = try XCTUnwrap(body["instructions"] as? String)
            XCTAssertTrue(hints.contains("org.example.Browser"))
            XCTAssertFalse(hints.contains("visit_homepage"))
            switch mode {
            case .http: XCTAssertEqual(body["stream"] as? Bool, true)
            case .socket: XCTAssertEqual(body["type"] as? String, "response.create")
            }
        }
        XCTAssertThrowsError(try turn.body(model: model, transport: .socket(previous: "prior", start: 2)))
        XCTAssertThrowsError(try turn.body(model: model, transport: .socket(previous: nil, start: 1)))
        turn.input = [.screen(text: "open org.example.Browser", pictures: [])]
        XCTAssertThrowsError(try turn.body(model: model))
        var confirmed = VoiceModelRequest(input: [.words(role: "user", text: words)], draft: nil, canNavigate: false)
        confirmed.earlySpeech = true
        XCTAssertThrowsError(try confirmed.body(model: model))
    }

    func testOnlyOneExplicitPreviewAndTheSpokenWordsReachEitherTransport() throws {
        let words = "Open my browser and"
        let jpeg = Data([0xFF, 0xD8, 0xFF, 1, 0xFF, 0xD9])
        var turn = request(words, open: true)
        turn.input.append(.screen(text: "Private window title", pictures: [Data([0xFF, 0xD8, 0xFF, 2, 0xFF, 0xD9])]))
        turn.speechPreviewJPEG = jpeg
        for mode in [VoiceModelRequest.Transport.http, .socket(previous: nil, start: 0)] {
            let data = try turn.body(model: model, transport: mode)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let input = try XCTUnwrap(body["input"] as? [[String: Any]])
            XCTAssertEqual(input.count, 1)
            XCTAssertEqual(input.first?["role"] as? String, "user")
            XCTAssertEqual(
                input.first?["content"] as? [[String: String]],
                [
                    ["type": "input_text", "text": words],
                    ["type": "input_image", "image_url": "data:image/jpeg;base64," + jpeg.base64EncodedString()],
                ])
            XCTAssertTrue(try XCTUnwrap(body["instructions"] as? String).contains("read-only"))
            XCTAssertEqual((body["tools"] as? [Any])?.count, 0)
            XCTAssertNil(body["previous_response_id"])
        }
        XCTAssertThrowsError(try turn.body(model: model, transport: .socket(previous: "prior", start: 1)))
        turn.speechPreviewJPEG = Data([1, 2, 3])
        let fallback = try XCTUnwrap(JSONSerialization.jsonObject(with: turn.body(model: model)) as? [String: Any])
        XCTAssertEqual(fallback["input"] as? [[String: String]], [["role": "user", "content": words]])
    }

    func testPreviewCannotSupplyADestinationOrGrantControlOfTheScreen() throws {
        var turn = request("Visit example.org", homepage: true)
        turn.speechPreviewJPEG = Data([0xFF, 0xD8, 0xFF, 1, 0xFF, 0xD9])
        turn.voiceControlIDs = ["e1"]
        let directive = try XCTUnwrap(turn.directive(for: model))
        XCTAssertNil(directive.clickSurface)
        XCTAssertTrue(directive.voiceControlIDs.isEmpty)
        XCTAssertFalse(directive.allowsMultiple)
        XCTAssertEqual(try read("visit_homepage example.org", for: turn).name, "visit_homepage")
        XCTAssertEqual(try read("wait", for: turn).name, "voice_reply")
        for invalid in [
            "visit_homepage screen.example", "open org.example.Browser", "click 1,2", "click #1",
            "focus #1", "select #1", "press return", "text hello", "inspect",
        ] {
            XCTAssertThrowsError(try read(invalid, for: turn))
        }
    }

    func testOneLaunchOrSilentWaitOnly() throws {
        let turn = request("打开浏览器，然后", open: true)
        let open = try read("open org.example.Browser", for: turn)
        XCTAssertEqual(open.name, "open")
        XCTAssertEqual(open.arguments, #"{"target":"org.example.Browser"}"#)
        let wait = try read("wait", for: turn)
        XCTAssertEqual(wait.name, "voice_reply")
        XCTAssertEqual(wait.arguments, #"{"kind":"answer","text":"wait"}"#)
        XCTAssertThrowsError(try read("open org.example.Browser", for: request("Please open")))
        for invalid in [
            "open /tmp/app", "open https://example.org", "open org.example.Browser\npress enter",
            "open Chrome", "inspect", "finish Done", #"{"op":"open","value":"org.example.Browser"}"#,
        ] {
            XCTAssertThrowsError(try read(invalid, for: turn))
        }
    }

    func testBlankTabRequiresTheExplicitHostnameInCurrentSpeech() throws {
        let visit = "visit_homepage example.org"
        let words = "打开Example.ORG然后"
        let turn = request(words, homepage: true)
        let command = try read(visit, for: turn)
        XCTAssertEqual(command.name, "visit_homepage")
        XCTAssertEqual(command.arguments, #"{"host":"example.org"}"#)
        XCTAssertThrowsError(try read("open com.google.Chrome", for: turn))
        XCTAssertThrowsError(try read(visit, for: request(words, open: true)))
        for text in ["Visit Example", "name@example.org", "a.example.org", "example.org.uk", "example.org/cart"] {
            XCTAssertThrowsError(try read(visit, for: request(text, homepage: true)))
        }
        for host in ["history.example", "screen.example", "localhost", "127.0.0.1", "example.org/path"] {
            XCTAssertThrowsError(try read("visit_homepage " + host, for: turn))
        }
    }

    func testNoActionsFromIncompleteStreamOrMultipleCommands() throws {
        let turn = request("Open my browser", open: true)
        var events = VoiceEventStream(directive: turn.directive(for: model))
        let delta = #"{"type":"response.output_text.delta","delta":"open org.example.Browser\n"}"#
        XCTAssertNil(try events.read(delta, socket: true))
        XCTAssertTrue(events.text.isEmpty)
        XCTAssertThrowsError(try events.read(#"{"type":"response.incomplete"}"#, socket: true))
        XCTAssertThrowsError(try read("wait\nopen org.example.Browser", for: turn))
    }
}
