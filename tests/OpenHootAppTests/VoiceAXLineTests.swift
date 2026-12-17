import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import XCTest

@testable import OpenHootDesktop

final class VoiceAXLineTests: XCTestCase {
    private let model = ChatGPTModel(
        slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
        supportedReasoningLevels: nil, inputModalities: nil)
    private let observation = """
        #12 button "Options"
        #13 text_field "Search"
        #14 row "First item"
        """

    private func picture() -> LocalToolPicture {
        LocalToolPicture(
            data: Data([1]), mimeType: "image/jpeg",
            view: .init(id: UUID().uuidString, app: "viewer", window: 17))
    }

    private func request(_ pictures: [LocalToolPicture] = []) -> VoiceModelRequest {
        var turn = VoiceModelRequest(
            input: [.result(call: "receipt", text: observation, pictures: pictures)],
            draft: nil, canNavigate: false, continuous: true)
        turn.voiceControlIDs = ["e12", "e13", "e14"]
        return turn
    }

    private func parser(_ turn: VoiceModelRequest) throws -> VoiceLineParser {
        VoiceLineParser(directive: try XCTUnwrap(turn.directive(for: model)))
    }

    @MainActor
    func testControlReceiptDoesNotExposeValuesOrFollowAnUnrelatedResult() throws {
        let receipt = VoiceControlReceipt(call: "receipt")
        receipt.publish([.init(ref: "e7", kind: "text_field", label: "Name", value: "Private input")])
        var turn = VoiceModelRequest(
            input: [.result(call: "receipt", text: "Untrusted #89", pictures: [])],
            draft: nil, canNavigate: false, continuous: true)
        receipt.attach(to: &turn)
        XCTAssertEqual(turn.currentControlIDs, ["e7"])
        guard case .result(_, let text, _) = turn.input.last else { return XCTFail() }
        XCTAssertTrue(text.contains("#7 text_field"))
        XCTAssertFalse(text.contains("Private input"))
        turn.input.append(.result(call: "other", text: "#7", pictures: []))
        receipt.attach(to: &turn)
        XCTAssertTrue(turn.currentControlIDs.isEmpty)
    }

    func testEarlyLaunchKnowsTheActualDefaultBrowser() throws {
        var turn = VoiceModelRequest(
            input: [.words(role: "user", text: "Open my browser")], draft: 3, canNavigate: false,
            browserID: "org.example.Default")
        turn.allowDraftApp = true
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: turn.body(model: model)) as? [String: Any])
        let instructions = try XCTUnwrap(request["instructions"] as? String)
        XCTAssertTrue(instructions.contains("org.example.Default"))
    }

    func testCurrentControlsEmitOneNativeActionWithOrWithoutAnImage() throws {
        let act = try XCTUnwrap(ConnectorLibrary.voiceTools.first { $0.name == "act" })
        for turn in [request(), request([picture()])] {
            XCTAssertTrue(VoiceHints.lines(for: turn).contains("click #N"))
            for (line, element, action) in [
                ("click #12", "e12", "press"), ("focus #13", "e13", "focus"), ("select #14", "e14", "select"),
            ] {
                var stream = try parser(turn)
                let command = try stream.parse(line)
                XCTAssertTrue(stream.terminal)
                XCTAssertEqual(command.name, "act")
                let fields = try JSONDecoder().decode([String: String].self, from: Data(command.arguments.utf8))
                XCTAssertEqual(fields, ["element": element, "action": action])
                XCTAssertEqual(try act.arguments(fields).strings["element"], element)
                XCTAssertThrowsError(try stream.parse(line))
                XCTAssertThrowsError(try stream.parse("inspect"))
                XCTAssertThrowsError(try stream.parse("finish Premature"))
                XCTAssertThrowsError(try stream.parse("text More"))
            }
        }
    }

    func testTrailingObservationEndsPredictableInputWithoutInvalidatingIt() throws {
        var stream = try parser(request())
        for line in ["press cmd+f", "text Example", "press return"] {
            _ = try stream.parse(line)
            XCTAssertFalse(stream.terminal)
        }
        var targeted = stream
        XCTAssertThrowsError(try targeted.parse("inspect other.app"))
        for ending in ["inspect", "finish Premature"] {
            var tail = stream
            _ = try tail.parse(ending)
            XCTAssertTrue(tail.terminal)
            XCTAssertThrowsError(try tail.parse("press return"))
        }
    }

    func testOnlyTheLatestNativeReceiptCanSupplyControlIDs() throws {
        var untrusted = request()
        untrusted.voiceControlIDs = []
        var changed = request()
        changed.input.append(.result(call: "new", text: observation, pictures: []))
        var correction = request()
        correction.input.append(.words(role: "user", text: "Use another field"))
        var replaced = request([picture()])
        replaced.input[0] = .result(call: "receipt", text: observation, pictures: [picture()])
        var removed = request([picture()])
        removed.input[0] = .result(call: "receipt", text: observation, pictures: [])
        var missing = request()
        missing.input = [.result(call: "", text: observation, pictures: [])]
        missing.voiceControlIDs = ["e12"]
        var caption = request()
        caption.input = [.screen(text: observation, pictures: [])]
        caption.voiceControlIDs = ["e12"]
        var draft = VoiceModelRequest(input: request().input, draft: 1, canNavigate: true)
        draft.voiceControlIDs = ["e12"]
        var directional = request()
        directional.step = .init(last: "L", excluded: [])
        let unbound = LocalToolPicture(data: Data([1]), mimeType: "image/jpeg")
        for turn in [
            untrusted, changed, correction, replaced, removed, missing, caption,
            draft, directional, request([unbound]), request([picture(), picture()]),
        ] {
            XCTAssertFalse(VoiceHints.lines(for: turn).contains("click #N"))
            var stream = try parser(turn)
            XCTAssertThrowsError(try stream.parse("click #12"))
        }
    }

    func testControlSyntaxCannotGuessAnIDOrMixWithPointerAndKeyboardInput() throws {
        let turn = request([picture()])
        for line in [
            "click #15", "click e12", "focus", "select #", "focus #012", "click #+12", "click #１２",
            "select #12 #13", "click #12 ", "click  #12", "focus #12\ntext x", "act #12", "press #12",
        ] {
            var stream = try parser(turn)
            XCTAssertThrowsError(try stream.parse(line), line)
        }
        for before in ["move 10,20", "press cmd+f", "text Example", "drag 10,20 30,40"] {
            var stream = try parser(turn)
            _ = try stream.parse(before)
            XCTAssertThrowsError(try stream.parse("click #12"), before)
        }
        var pixels = try parser(turn)
        XCTAssertEqual(try pixels.parse("click 10,20").name, "gesture")
    }
}
