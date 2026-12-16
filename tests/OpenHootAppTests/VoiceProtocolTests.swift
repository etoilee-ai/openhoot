import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

final class VoiceProtocolTests: XCTestCase {
    func testModelMenuUsesOrderedEligibleCatalogAndRequestExposesOnlyComputerUse() throws {
        let data = Data(
            """
            {"models":[
                {"slug":"hidden","display_name":"Hide","visibility":"hide"},
                {"slug":"chat","display_name":"Chat","visibility":"list","input_modalities":["text"]},
                {"slug":"fast","display_name":"Fast","visibility":"list","input_modalities":["text","image"],
                    "supported_reasoning_levels":["low","high"]},
                {"slug":"fast","display_name":"Duplicate","visibility":"list"},
                {"slug":"incomplete","visibility":"hide"},
                {"slug":"other","display_name":"Other","visibility":"list","supported_reasoning_levels":[{"effort":"low"}]}
            ]}
            """.utf8)
        let models = try ChatGPTPlan.catalog(data)
        XCTAssertEqual(models.map(\.slug), ["fast", "other"])
        XCTAssertEqual(models.last?.supportedReasoningLevels?.first?.effort, "low")
        let request = VoiceModelRequest(
            input: [
                .words(role: "user", text: "Please inspect"),
                .screen(text: "Window", pictures: [Data([0, 1])]),
                .result(call: "c", text: "Observed", pictures: [.init(data: Data([5, 6]), mimeType: "image/png")]),
            ], draft: nil, canNavigate: false)
        let body = try request.body(model: XCTUnwrap(models.first))
        let raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(raw["model"] as? String, "fast")
        XCTAssertEqual(raw["stream"] as? Bool, true)
        XCTAssertEqual(raw["store"] as? Bool, false)
        XCTAssertEqual(raw["parallel_tool_calls"] as? Bool, false)
        XCTAssertEqual(raw["tool_choice"] as? String, "required")
        XCTAssertEqual((raw["reasoning"] as? [String: String])?["effort"], "low")
        let expected: Set<String> = [
            "observe", "find_elements", "inspect", "open", "act", "type_text", "press_key",
            "read_content", "write_content", "wait_for", "preview_commands", "computer_commands",
            "gesture", "confirm", "voice_reply", "session_plan",
        ]
        let tools = try XCTUnwrap(raw["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, expected.count)
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), expected)
        for tool in tools {
            XCTAssertEqual(tool["type"] as? String, "function")
            let parameters = try XCTUnwrap(tool["parameters"] as? [String: Any])
            XCTAssertEqual(parameters["type"] as? String, "object")
            let fields = try XCTUnwrap(parameters["properties"] as? [String: Any])
            XCTAssertNil(fields["draft"])
        }
        let items = try XCTUnwrap(raw["input"] as? [[String: Any]])
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual((items[1]["content"] as? [[String: String]])?.last?["image_url"], "data:image/jpeg;base64,AAE=")
        XCTAssertEqual((items[2]["output"] as? [[String: String]])?.last?["image_url"], "data:image/png;base64,BQY=")
        for navigate in [true, false] {
            let draft = VoiceModelRequest(input: [], draft: 7, canNavigate: navigate)
            let live = draft.declarations
            let names = Set(live.compactMap { $0["name"] as? String })
            XCTAssertEqual(
                names, VoiceModelRequest.draftTools.union(navigate ? ["act", "voice_reply"] : ["voice_reply"]))
            if navigate {
                let act = try XCTUnwrap(live.first { $0["name"] as? String == "act" })
                let params = try XCTUnwrap(act["parameters"] as? [String: Any])
                let fields = try XCTUnwrap(params["properties"] as? [String: [String: Any]])
                XCTAssertEqual(fields["draft"]?["enum"] as? [Int], [7])
                XCTAssertEqual(fields["action"]?["enum"] as? [String], ["scroll_to"])
            }
        }
    }

    func testOnlyOneCompleteFunctionIsAdmitted() throws {
        let function = #"{"type":"function_call","call_id":"c","name":"observe","arguments":"{}","status":"completed"}"#
        func completed(_ output: String) -> String {
            #"data: {"type":"response.completed","response":{"status":"completed","output":[\#(output)]}}"#
        }
        var stream = VoiceEventStream()
        XCTAssertNil(try stream.read("event: response.function_call_arguments.delta"))
        XCTAssertNil(try stream.read(#"data: {"type":"response.output_text.delta","delta":"Checking"}"#))
        XCTAssertEqual(stream.text, "Checking")
        XCTAssertNil(try stream.read(#"data: {"type":"response.function_call_arguments.done","arguments":"{}"}"#))
        let call = try XCTUnwrap(try stream.read(completed(function)))
        XCTAssertEqual(call.name, "observe")
        XCTAssertEqual(call.arguments, "{}")
        XCTAssertEqual(call.callID, "c")
        XCTAssertEqual(call.items.count, 1)
        XCTAssertThrowsError(try stream.read(completed(function)))
        for invalid in [
            completed(""), completed(function + "," + function),
            completed(function.replacingOccurrences(of: "completed", with: "in_progress")),
            completed(#"{"type":"shell_call"}"#),
            #"data: {"type":"response.incomplete"}"#, #"data: {"type":"error"}"#, "data: [DONE]",
        ] {
            var stream = VoiceEventStream()
            XCTAssertThrowsError(try stream.read(invalid))
        }
        var failed = VoiceEventStream()
        XCTAssertThrowsError(
            try failed.read(#"data: {"type":"response.failed","response":{"error":{"code":"rate_limit_exceeded"}}}"#)
        ) {
            XCTAssertEqual($0 as? VoiceServiceError, .limit)
        }
    }

    func testPicturesStayInOneWindowExpireAndDoNotAccumulateInHistory() throws {
        var buffer = VoicePictures()
        var screen = TaskScreen(app: "Viewer", bundleID: "viewer", window: "One", focused: nil, selection: nil)
        let now = Date()
        func image(_ byte: UInt8) -> Data { Data([255, 216, 255, byte, 255, 217]) }
        func pictures(_ draft: Bool, _ later: Double = 0) -> [Data] {
            guard case .screen(_, let pictures) = buffer.item(draft: draft, now: now.addingTimeInterval(later)) else {
                return []
            }
            return pictures
        }
        for byte: UInt8 in [1, 2, 3, 3, 4] { buffer.append(screen, image: image(byte), time: now, now: now) }
        XCTAssertEqual(pictures(false), [image(2), image(3), image(4)])
        XCTAssertEqual(pictures(true), [image(4)])
        XCTAssertNil(buffer.item(draft: false, now: now)?.withoutPictures)
        screen.window = "Two"
        buffer.append(screen, image: image(5), time: now, now: now)
        XCTAssertEqual(pictures(false), [image(5)])
        buffer.append(screen, image: nil, time: now, now: now)
        XCTAssertTrue(pictures(false).isEmpty)
        buffer.append(screen, image: image(6), time: now, now: now)
        XCTAssertTrue(pictures(false, 5).isEmpty)
        buffer.append(screen, image: image(7), time: now.addingTimeInterval(1), now: now)
        XCTAssertNil(buffer.item(draft: false, now: now))
    }
}
