import Foundation
import OpenHootConnectorContracts
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceLineStrokeTests: XCTestCase {
    private let directive = VoiceDirective(
        step: nil, names: ["gesture", "voice_reply", "inspect", "type_text"],
        clickSurface: LocalToolPicture(
            data: Data([1]), mimeType: "image/jpeg",
            view: .init(id: UUID().uuidString, app: "viewer", window: 17)),
        allowsMultiple: true)

    private func frame(_ event: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
    }

    private func stream(_ turn: VoiceLineTurn) throws -> VoiceLineEvents {
        var events = VoiceLineEvents(turn, directive: directive)
        let item = ["type": "message", "role": "assistant", "phase": "final_answer", "id": "a"]
        _ = try events.read(frame(["type": "response.output_item.added", "item": item, "output_index": 0]))
        return events
    }

    private func delta(_ text: String) throws -> String {
        try frame([
            "type": "response.output_text.delta", "item_id": "a", "output_index": 0,
            "content_index": 0, "delta": text,
        ])
    }

    private func completed(_ text: String) throws -> String {
        let message: [String: Any] = [
            "type": "message", "role": "assistant", "phase": "final_answer", "id": "a", "status": "completed",
            "content": [["type": "output_text", "text": text]],
        ]
        let response: [String: Any] = ["status": "completed", "output": [message]]
        return try frame(["type": "response.completed", "response": response])
    }

    func testOnlyCompleteReleaseOffersOneNativeDragWithAllPoints() async throws {
        let turn = VoiceLineTurn()
        defer { turn.stop() }
        var events = try stream(turn)
        let path = "move 10,20 300\ndrag(left)\nmove 33,45 1.5\nmove 50,60\nmove 10,20\n"
        _ = try events.read(delta(path + "relea"))
        XCTAssertFalse(turn.started)
        _ = try events.read(delta("se"))
        XCTAssertFalse(turn.started)
        _ = try events.read(delta("\n"))
        guard turn.started else { return XCTFail("The complete drag should be ready before the response ends.") }
        let candidate = try await turn.next()
        let drag = try XCTUnwrap(candidate)
        XCTAssertTrue(drag.predictive)
        XCTAssertEqual(turn.target, "viewer")
        XCTAssertEqual(drag.command.name, "gesture")
        var parser = VoiceLineParser(directive: directive)
        let compact = try parser.parse("drag 10,20 33,45 50,60 10,20")
        XCTAssertEqual(drag.command.arguments, compact.arguments)
        XCTAssertEqual(try events.read(completed(path + "release\n"))?.callID, drag.command.callID)
    }

    func testUnreleasedInterruptedAndRetiredStrokesNeverReachTheQueue() throws {
        let path = "move 10,20\nhold left\nmove 30,40\n"
        let unfinished = VoiceLineTurn()
        var events = try stream(unfinished)
        _ = try events.read(delta(path))
        XCTAssertThrowsError(try events.read(completed(path)))
        XCTAssertFalse(unfinished.started)

        let prefix = VoiceLineTurn()
        events = try stream(prefix)
        let partial = "drag 0,0 10,10\n" + path
        _ = try events.read(delta(partial))
        XCTAssertTrue(prefix.started)
        XCTAssertThrowsError(try events.read(completed(partial)))
        prefix.stop()

        let broken = VoiceLineTurn()
        events = try stream(broken)
        _ = try events.read(delta(path + "release"))
        XCTAssertThrowsError(try events.read(frame(["type": "response.incomplete"])))
        XCTAssertFalse(broken.started)

        let retired = VoiceLineTurn()
        events = try stream(retired)
        _ = try events.read(delta(path))
        retired.stop()
        XCTAssertThrowsError(try events.read(delta("release left\n")))
        XCTAssertFalse(retired.started)
    }

    func testLeftButtonAliasesAndCompactStrokesUseTheSameDeviceArguments() throws {
        var direct = VoiceLineParser(directive: directive)
        let click = try direct.parse("click 10,20")
        for spelling in ["click", "click left", "click(left)"] {
            var parser = VoiceLineParser(directive: directive)
            _ = try parser.parse("move 10,20 120")
            XCTAssertEqual(try parser.parse(spelling).arguments, click.arguments)
            XCTAssertTrue(parser.terminal)
        }
        var parser = VoiceLineParser(directive: directive)
        let target = try parser.parse("drag 10,20 30,40")
        for spelling in ["drag", "drag left", "hold", "hold left", "hold(left)"] {
            _ = try parser.parse("move 10,20")
            _ = try parser.parse(spelling)
            _ = try parser.parse("move 30,40")
            XCTAssertEqual(try parser.parse("release(left)").arguments, target.arguments)
            XCTAssertFalse(parser.pendingPointer)
            XCTAssertFalse(parser.terminal)
        }
        XCTAssertThrowsError(try parser.parse("hold"))
    }

    func testMalformedOrInterleavedLinesCannotCommitAPartialStroke() throws {
        for bad in [
            "release", "hold left", "drag(left)", "move -1,2", "move 1600,1", "move 1,2 0.5",
            "move 1,2 nan", "move 1,2 inf", "move 1,2 10 20", "click right",
        ] {
            var parser = VoiceLineParser(directive: directive)
            XCTAssertThrowsError(try parser.parse(bad), bad)
        }
        for bad in [
            "hold", "drag left", "drag 1,2 2,3", "click 3,4", "scroll 1,2 3", "move 1,2", "release",
            "release right", "release(left) 1,2", "inspect", "text wrong", "finish Premature",
        ] {
            var parser = VoiceLineParser(directive: directive)
            _ = try parser.parse("move 1,2")
            _ = try parser.parse("hold")
            XCTAssertThrowsError(try parser.parse(bad), bad)
        }
    }

    func testStagedAndCompactDragsShareTheSixtySixPointLimit() throws {
        var parser = VoiceLineParser(directive: directive)
        _ = try parser.parse("move 0,0")
        _ = try parser.parse("drag left")
        for i in 1...65 { _ = try parser.parse("move \(i),0") }
        var overflowing = parser
        XCTAssertThrowsError(try overflowing.parse("move 66,0"))
        let points = (0...65).map { "\($0),0" }.joined(separator: " ")
        let staged = try parser.parse("release left")
        XCTAssertEqual(staged.arguments, try parser.parse("drag " + points).arguments)
        XCTAssertThrowsError(try parser.parse("drag " + points + " 66,0"))
    }
}
