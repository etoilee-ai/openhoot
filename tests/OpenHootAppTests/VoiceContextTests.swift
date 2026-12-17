import Foundation
import OpenHootConnectorContracts
import XCTest

@testable import OpenHootDesktop

final class VoiceContextTests: XCTestCase {
    private func picture(_ id: String) -> LocalToolPicture {
        .init(data: Data(id.utf8), mimeType: "image/jpeg", view: .init(id: id, app: "App", window: 1))
    }

    func testThousandDecisionsKeepTheCurrentViewGoalCorrectionQuestionAndLastPlan() throws {
        var input: [VoiceItem] = [
            .words(role: "user", text: "Continue working"),
            .directive(operation: "session_plan", text: "old"),
            .result(call: "old", text: "Updated", pictures: []),
            .directive(operation: "ask", text: "Which window?"),
            .result(call: "question", text: "Answered", pictures: []),
            .words(role: "user", text: "The second window"),
            .words(role: "user", text: "Actually the third"),
            .directive(operation: "session_plan", text: "current"),
            .result(call: "plan", text: "Updated", pictures: []),
        ]
        var trims = 0
        for index in 1...1000 {
            let id = String(index)
            input = input.compactMap(\.withoutPictures)
            input.append(.directive(operation: "gesture", text: id))
            input.append(.result(call: id, text: "Sent", pictures: [picture(id)]))
            if VoiceContext.compact(&input) { trims += 1 }
            XCTAssertLessThanOrEqual(input.count, 35)
            guard case .result(let call, _, let images) = input.last else { return XCTFail("Missing receipt") }
            XCTAssertEqual(call, id)
            XCTAssertEqual(images.first?.view?.id, id)
        }
        XCTAssertGreaterThan(trims, 0)
        XCTAssertLessThan(trims, 200)
        XCTAssertFalse(VoiceContext.compact(&input))
        let words = input.compactMap { item -> String? in
            if case .words("user", let text) = item { return text }
            return nil
        }
        XCTAssertEqual(words, ["Continue working", "The second window", "Actually the third"])
        let commands = input.compactMap { item -> String? in
            if case .directive(_, let command) = item { return command }
            return nil
        }
        XCTAssertEqual(Array(commands.prefix(2)), ["Which window?", "current"])
        XCTAssertEqual(commands.last, "1000")
        let receipts = input.compactMap { item -> String? in
            if case .result(let id, _, _) = item { return id }
            return nil
        }
        XCTAssertEqual(receipts, ["question", "plan"] + Array(commands.dropFirst(2)))
    }

    func testNativeResponsesRetainWholeReasoningMessageCallAndReceiptGroups() throws {
        var input: [VoiceItem] = [.words(role: "user", text: "Continue")]
        for index in 0..<48 {
            let id = "call_\(index)"
            let name = index == 1 ? "ask" : ([0, 2].contains(index) ? "session_plan" : "gesture")
            let parts = [
                ["type": "reasoning", "encrypted_content": id],
                ["type": "message", "role": "assistant", "id": id],
                ["type": "function_call", "name": name, "call_id": id, "arguments": "{}"],
            ]
            for item in parts { input.append(.output(try JSONSerialization.data(withJSONObject: item))) }
            input.append(.result(call: id, text: "Receipt", pictures: [picture(id)]))
            if name == "ask" { input.append(.words(role: "user", text: "This one")) }
        }
        XCTAssertTrue(VoiceContext.compact(&input))
        var ids: [String] = []
        var parts: [[String: String]] = []
        var images: [String] = []
        for item in input {
            switch item {
            case .output(let data):
                parts.append(try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String]))
            case .result(let id, _, let pictures):
                XCTAssertEqual(parts.map { $0["type"] }, ["reasoning", "message", "function_call"])
                XCTAssertEqual(parts.compactMap { $0["encrypted_content"] ?? $0["id"] ?? $0["call_id"] }, [id, id, id])
                ids.append(id)
                images += pictures.compactMap { $0.view?.id }
                parts.removeAll()
            case .words:
                XCTAssertTrue(parts.isEmpty)
            default: XCTFail("Unexpected item")
            }
        }
        XCTAssertTrue(parts.isEmpty)
        XCTAssertEqual(ids, ["call_1", "call_2"] + (40..<48).map { "call_\($0)" })
        XCTAssertEqual(images, ["call_47"])
    }

    func testForcedRebuildKeepsTheWriteAndItsEvidenceWithoutRepeatedlyResettingTheChain() {
        var input: [VoiceItem] = [
            .words(role: "user", text: "Move once"),
            .directive(operation: "inspect", text: "Look"),
            .result(call: "before", text: "View", pictures: []),
            .directive(operation: "gesture", text: "Move"),
            .result(call: "write", text: "Sent", pictures: []),
            .directive(operation: "inspect", text: "Look"),
            .result(call: "after", text: "Updated", pictures: [picture("new")]),
        ]
        XCTAssertFalse(VoiceContext.compact(&input))
        XCTAssertTrue(VoiceContext.compact(&input, force: true))
        XCTAssertEqual(input.count, 5)
        guard case .words("user", "Move once") = input.first,
            case .result("write", _, _) = input[2],
            case .result("after", _, let images) = input.last
        else { return XCTFail("Lost the request, submitted action or current receipt") }
        XCTAssertEqual(images.first?.view?.id, "new")
        XCTAssertFalse(VoiceContext.compact(&input, force: true))
    }

    func testLargeReceiptsTrimBeforeTheGroupThresholdWithoutSplittingIncompleteOutput() {
        let detail = String(repeating: "文", count: 24_000)
        var input: [VoiceItem] = [.words(role: "user", text: "Find the item")]
        for id in ["a", "b", "c"] {
            input.append(.directive(operation: "observe", text: id))
            input.append(.result(call: id, text: detail, pictures: [picture(id)]))
        }
        input.append(.directive(operation: "session_plan", text: "New plan"))
        XCTAssertFalse(VoiceContext.compact(&input))
        input.append(.result(call: "plan", text: "Updated", pictures: []))
        XCTAssertTrue(VoiceContext.compact(&input))
        XCTAssertEqual(input.count, 5)
        guard case .result("c", _, let images) = input[2] else { return XCTFail("Missing latest view") }
        XCTAssertEqual(images.first?.view?.id, "c")
        XCTAssertFalse(VoiceContext.compact(&input))
    }
}
