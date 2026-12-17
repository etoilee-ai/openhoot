import CoreGraphics
import Foundation
import ImageIO
import OpenHootConnectorContracts
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

/// Exercise the entire voice loop through a real local WebSocket. The peer
/// sees only the JPEG in the outgoing request. It cannot see the device state.
@MainActor
final class VoiceFeedbackLoopTests: XCTestCase {
    private final class Transport: VoiceModel {
        let socket: VoiceSocket
        let session = ChatGPTPlan.Session(
            client: "loopback", token: "offline",
            model: ChatGPTModel(
                slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
                supportedReasoningLevels: nil, inputModalities: ["image", "text"]))
        init(_ url: URL) {
            socket = VoiceSocket { _ in VoiceWebSocket(URLRequest(url: url, timeoutInterval: 3)) }
        }
        func prepareConnection() { socket.prepare(session) }
        func closeVoice() { socket.close() }
        func respond(
            _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
        ) async throws -> VoiceCompletion {
            let result = try await socket.respond(request, session: session, progress: progress)
            return try XCTUnwrap(result)
        }
    }

    private final class Surface: VoiceComputer {
        let voiceGeneration: UUID? = UUID()
        var issued = [Data]()
        var actions = 0
        var stale = 0
        var view: LocalToolPicture.View?
        var marker = 0
        let total: Int

        init(total: Int) { self.total = total }
        func dismissVoiceReview() {}

        func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool = false) throws
            -> LocalToolOutput
        {
            XCTAssertEqual(connection, voiceGeneration)
            var refreshed = false
            if let view {
                XCTAssertEqual(name, "steer")
                XCTAssertEqual(arguments["view"] as? String, view.id)
                let direction = try XCTUnwrap(arguments["direction"] as? String)
                _ = try DirectionalInput(direction)
                guard marker < VoiceSteering.Step.directions.count else { throw DesktopView.stale }
                XCTAssertEqual(direction, VoiceSteering.Step.directions[marker])
                if actions == 3 && stale == 0 {
                    // The visible surface changed before posting. Consume this
                    // decision without input and supply a replacement image.
                    stale += 1
                    refreshed = true
                } else {
                    actions += 1
                }
            } else {
                XCTAssertEqual(name, "inspect")
            }
            XCTAssertLessThanOrEqual(actions, total)
            let context = try XCTUnwrap(
                CGContext(
                    data: nil, width: 200, height: 80, bitsPerComponent: 8,
                    bytesPerRow: 800, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(gray: CGFloat(issued.count % 50) / 200, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 80))
            // Each new picture chooses its own target, with no command plan.
            marker = actions == total ? 4 : (marker + Int.random(in: 1...3)) % 4
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: marker * 40, y: 0, width: 40, height: 80))
            let picture = try WindowPictures.encode(XCTUnwrap(context.makeImage()), motion: true)
            let next = LocalToolPicture.View(id: UUID().uuidString, app: "Canvas", window: 8, changed: true)
            self.view = next
            issued.append(picture.jpeg)
            return .init(
                data: Data("Check the latest picture.".utf8),
                pictures: [.init(data: picture.jpeg, mimeType: "image/jpeg", view: next)],
                outcome: refreshed ? .refreshed : .returned)
        }
    }

    /// The brightest of five strips encodes the next direction, or completion.
    private static func readMarker(_ data: Data) throws -> Int {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixels = [UInt8](repeating: 0, count: 200 * 80)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(
                CGContext(
                    data: bytes.baseAddress, width: 200, height: 80, bitsPerComponent: 8, bytesPerRow: 200,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 200, height: 80))
        }
        let centers = (0..<5).map { pixels[40 * 200 + $0 * 40 + 20] }
        return try XCTUnwrap(centers.firstIndex(where: { $0 > 180 }), "Invalid visible marker: \(centers)")
    }

    func testEachKeyNeedsItsOwnWireImageAndCompletedAnswerAcrossRebases() async throws {
        let surface = Surface(total: 38)
        let uploaded = try await Self.followMarkers(on: surface, deadline: .seconds(4))
        XCTAssertEqual(surface.actions, 38)
        XCTAssertEqual(surface.stale, 1)
        XCTAssertEqual(uploaded.count, 40)
        XCTAssertEqual(uploaded, surface.issued)
    }

    /// The same peer drives a synthetic Swift surface or the isolated Chrome
    /// test page. It can derive its choice only from a received JPEG.
    static func followMarkers(on surface: any VoiceComputer, deadline: Duration) async throws -> [Data] {
        let peer = try VoiceLoopbackPeer()
        defer { peer.stop() }
        let model = Transport(try await peer.start())
        var uploaded = [Data]()
        var replies = [VoiceResponse.Event]()
        var corrected = false
        peer.respond = { data, index in
            let request = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(request["model"] as? String, ChatGPTModel.terra)
            XCTAssertEqual(request["store"] as? Bool, false)
            XCTAssertEqual((request["reasoning"] as? [String: String])?["effort"], "none")
            XCTAssertEqual((request["tools"] as? [Any])?.count, 0)
            let input = try XCTUnwrap(request["input"] as? [[String: Any]])
            let images = input.compactMap { $0["content"] as? [[String: String]] }.flatMap { $0 }.compactMap {
                $0["image_url"]
            }
            var line = #"{"op":"inspect","value":""}"#
            if index > 1 {
                XCTAssertEqual(images.count, 1)
                let uri = try XCTUnwrap(images.first)
                let jpeg = try XCTUnwrap(Data(base64Encoded: String(uri.dropFirst("data:image/jpeg;base64,".count))))
                let marker = try Self.readMarker(jpeg)
                if index == 8 {
                    // An invalid complete answer is never a batch. The one
                    // constrained repair must receive exactly this image.
                    line = "LR"
                    corrected = true
                } else {
                    uploaded.append(jpeg)
                    if marker == 4 {
                        line = "DONE Finished"
                    } else {
                        let direction = VoiceSteering.Step.directions[marker]
                        let format = request["text"] as? [String: Any]
                        if index == 9 {
                            XCTAssertNotNil(format)
                            XCTAssertNil(request["previous_response_id"])
                            line = #"{"op":"\#(direction)","value":""}"#
                        } else if format != nil {
                            line = #"{"op":"steer","value":"\#(direction) 0,0,1000,1000"}"#
                        } else {
                            line = direction
                        }
                    }
                }
            } else {
                XCTAssertTrue(images.isEmpty)
            }
            let output = ["commentary", "final_answer"].map { phase in
                [
                    "type": "message", "role": "assistant", "phase": phase, "status": "completed",
                    "content": [["type": "output_text", "text": phase == "commentary" ? "LLL" : line]],
                ] as [String: Any]
            }
            return try JSONSerialization.data(withJSONObject: [
                "type": "response.completed",
                "response": ["status": "completed", "id": "reply-\(index)", "output": output] as [String: Any],
            ])
        }
        let runner = VoiceHarness(model: model, computer: surface, send: { replies.append($0.event) }, invalidate: {})
        defer { runner.end() }
        runner.begin("loop")
        let address = VoiceTurnAddress(session: "loop", turn: UUID(), revision: 1)
        runner.receive(.init(address, .input(text: "Follow the visible marker.", draft: false, utterance: nil)))
        let end = ContinuousClock.now + deadline
        while replies.last != .completed("Finished"), .now < end {
            if case .failed = replies.last { break }
            try await Task.sleep(for: .milliseconds(3))
        }
        XCTAssertEqual(replies.last, .completed("Finished"))
        XCTAssertTrue(corrected)
        XCTAssertEqual(peer.connections.count, 1)
        XCTAssertEqual(peer.requests.count, uploaded.count + 2)
        XCTAssertFalse(
            replies.contains {
                if case .progress(let text) = $0 { return !text.isEmpty }
                return false
            })
        return uploaded
    }
}
