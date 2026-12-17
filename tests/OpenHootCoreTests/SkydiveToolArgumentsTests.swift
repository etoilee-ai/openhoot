import Foundation
import OpenHootContracts
import XCTest

final class SkydiveToolArgumentsTests: XCTestCase {
    private func preview(_ fields: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: fields)
        let text = try XCTUnwrap(SkydiveToolArguments.preview(data))
        XCTAssertLessThanOrEqual(text.utf8.count, 4096)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        return text
    }

    func testEmptyAndInvalidArguments() throws {
        XCTAssertEqual(try preview([:]), "{}")
        for input in ["[1,2]", "broken", String(repeating: " ", count: 65_536) + "{}"] {
            XCTAssertNil(SkydiveToolArguments.preview(Data(input.utf8)))
        }
        XCTAssertFalse(try preview(["commands_json": "[broken"]).contains("broken"))
    }

    func testBatchWireAndRawStepsHaveTheSameReadableArguments() throws {
        let steps = [
            ["command": "press", "args": ["combo": "cmd+l"]],
            ["command": "type", "args": ["ref_id": "@s1:e2", "text": "打开文档"]],
        ]
        let wire = String(decoding: try JSONSerialization.data(withJSONObject: steps), as: UTF8.self)
        let text = try preview(["commands_json": wire, "stop_on_error": true])
        XCTAssertEqual(text, try preview(["commands_json": steps, "stop_on_error": true]))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let commands = try XCTUnwrap(fields["commands_json"] as? [[String: Any]])
        XCTAssertEqual(commands.first?["command"] as? String, "press")
        XCTAssertEqual((commands.last?["args"] as? [String: String])?["text"], "打开文档")
        XCTAssertEqual(fields["stop_on_error"] as? Bool, true)
    }

    func testNestedCredentialsAndInlineDataStayOutOfHistory() throws {
        let args: [String: Any] = [
            "password": "leak1", "X-API-Key": "leak2", "authorization": ["Basic leak3"],
            "url": "https://site.invalid/?api%5Fkey=leak4", "link": "https://user:leak5@site.invalid",
            "value": "sk-proj-leak67890", "text": "Bearer leak7", "path": "data:image/png;base64,leak8",
            "output": "leak9", "stdout": "leak10", "image": ["payload": "leak11"],
            "inline": "leak12" + String(repeating: "x", count: 1500),
            "client_secret": "leak13", "accessToken": "leak14", "session_cookie": "leak15",
            "headers": [["name": "Authorization", "value": "leak16"]],
            "target": ["role": "AXSecureTextField", "text": "leak17"],
        ]
        let steps = try JSONSerialization.data(withJSONObject: [["command": "type", "args": args]])
        let text = try preview(["commands_json": String(decoding: steps, as: UTF8.self)])
        XCTAssertTrue(text.contains("type"))
        XCTAssertTrue(text.contains("[redacted]"))
        XCTAssertFalse(text.contains("leak"))
        XCTAssertFalse(text.contains("output"))
        XCTAssertFalse(text.contains("image"))
    }

    func testLargeBatchStaysBoundedAndKeepsItsFirstAction() throws {
        let step: [String: Any] = ["command": "type", "args": ["text": String(repeating: "字", count: 120)]]
        let text = try preview(["commands_json": Array(repeating: step, count: 64)])
        XCTAssertTrue(text.contains("type"))
        XCTAssertTrue(text.contains("…"))
    }
}
