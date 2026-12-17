import CoreGraphics
import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import XCTest

@testable import OpenHootDesktop

final class VoiceCompactClickTests: XCTestCase {
    private let model = ChatGPTModel(
        slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
        supportedReasoningLevels: nil, inputModalities: nil)

    private func picture() throws -> LocalToolPicture {
        let drawing = try XCTUnwrap(
            CGContext(
                data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 1280,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try WindowPictures.encode(XCTUnwrap(drawing.makeImage()))
        return LocalToolPicture(
            data: image.jpeg, mimeType: "image/jpeg",
            view: .init(id: UUID().uuidString, app: "Canvas", window: 42))
    }

    private func request(_ pictures: [LocalToolPicture], draft: Int? = nil) -> VoiceModelRequest {
        VoiceModelRequest(
            input: [.result(call: "receipt", text: "Untrusted view hint", pictures: pictures)],
            draft: draft, canNavigate: false)
    }

    private func command(_ value: String, for request: VoiceModelRequest) throws -> VoiceCompletion {
        let data = try JSONSerialization.data(withJSONObject: ["op": "gesture", "value": value])
        let directive = try XCTUnwrap(request.directive(for: model))
        let message: [String: Any] = [
            "type": "message", "role": "assistant",
            "content": [["type": "output_text", "text": String(decoding: data, as: UTF8.self)]],
        ]
        let (completion, progress) = try directive.read([message])
        XCTAssertTrue(progress.isEmpty)
        return completion
    }

    func testCompactClickBindsOnlyTheCurrentTicketAndPreservesNativeReview() throws {
        let old = try picture()
        let current = try picture()
        let gesture = try XCTUnwrap(ConnectorLibrary.voiceTools.first { $0.name == "gesture" })
        XCTAssertTrue(gesture.policy.requiresConfirmation)
        for continuous in [false, true] {
            var turn = request([current])
            turn.input.insert(.result(call: "older", text: "Earlier", pictures: [old]), at: 0)
            turn.continuous = continuous
            XCTAssertTrue(VoiceHints.instructions(for: turn).contains("click X Y summary"))
            let result = try command("click 319 0 保存「草稿」", for: turn)
            XCTAssertEqual(result.name, "gesture")
            let fields = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(result.arguments.utf8)) as? [String: Any])
            XCTAssertEqual(Set(fields.keys), ["view", "action", "x", "y", "summary"])
            let native = try gesture.arguments(fields)
            XCTAssertEqual(native.integers["x"], 319)
            XCTAssertEqual(native.integers["y"], 0)
            XCTAssertEqual(native.strings["action"], "click")
            XCTAssertEqual(native.strings["summary"], "保存「草稿」")
            XCTAssertEqual(native.strings["view"], current.view?.id)
            XCTAssertNotEqual(native.strings["view"], old.view?.id)
        }
    }

    func testCompactClickRequiresOneImmediateBoundFullPicture() throws {
        let image = try picture()
        var step = request([image])
        step.step = .init(last: "L", excluded: [])
        var screen = request([image])
        screen.input.append(.screen(text: "New view", pictures: [image.data]))
        let unbound = LocalToolPicture(data: image.data, mimeType: image.mimeType)
        let badID = LocalToolPicture(
            data: image.data, mimeType: image.mimeType, view: .init(id: "old", app: "Canvas", window: 42))
        let missingWindow = LocalToolPicture(
            data: image.data, mimeType: image.mimeType, view: .init(id: UUID().uuidString, app: "Canvas", window: 0))
        for turn in [
            request([]), request([image, image]), request([image], draft: 7), step, screen,
            request([unbound]), request([badID]), request([missingWindow]),
        ] {
            XCTAssertFalse(VoiceHints.instructions(for: turn).contains("click X Y summary"))
            XCTAssertThrowsError(try command("click 0 0 Print", for: turn))
        }
    }

    func testMalformedClicksAndOutOfFramePixelsFailClosed() throws {
        let turn = request([try picture()])
        for value in [
            "click 1 1", "click 1 1    ", "click 1 1 ...", "click 1 1 Print\nclick 2 2 Save",
            "click 1 1 " + String(repeating: "x", count: 301), "click 1.5 0 Print", "click -1 0 Print",
            "click 0 +1 Print", "click 320 0 Print", "click 0 200 Print", "click 1600 1 Print",
            "click 0 1e2 Print", "click 0 0x20 Print", "drag 1 2 3 4 Save",
        ] {
            XCTAssertThrowsError(try command(value, for: turn))
        }
    }

    func testExplicitGestureIsNeverReboundToTheNewPicture() throws {
        let id = UUID().uuidString
        let json = #"{"action":"click","summary":"Preview","view":"\#(id)","x":0,"y":1}"#
        let result = try command(json, for: request([try picture()]))
        XCTAssertEqual(result.arguments, json)
    }
}
