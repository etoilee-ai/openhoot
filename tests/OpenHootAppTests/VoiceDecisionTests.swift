import CoreGraphics
import Foundation
import ImageIO
import OpenHootConnectorContracts
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceDecisionTests: XCTestCase {
    private let terra = ChatGPTModel(
        slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
        supportedReasoningLevels: nil, inputModalities: nil)

    private func picture(_ patch: CGRect = .zero, window: UInt32 = 8) throws -> LocalToolPicture {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 3200,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(patch)
        let picture = try WindowPictures.encode(XCTUnwrap(context.makeImage()), motion: true)
        return LocalToolPicture(
            data: picture.jpeg, mimeType: "image/jpeg",
            view: .init(id: UUID().uuidString, app: "Canvas", window: window, changed: true))
    }

    private func signal(_ picture: LocalToolPicture) throws -> WindowSignal {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(picture.data as CFData, nil))
        return try XCTUnwrap(WindowSignal(XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))))
    }

    func testSceneNeedsSustainedRelevantChange() throws {
        let area = try SteeringRegion("250,200,750,800")
        let origin = try signal(picture())
        let changed = try signal(picture(CGRect(x: 270, y: 220, width: 120, height: 90)))
        let sidebar = try signal(picture(CGRect(x: 14, y: 45, width: 75, height: 340)))
        var watch = VoiceSceneChange()
        let start = ContinuousClock.now
        func noticed(_ scene: WindowSignal, at ms: Int) -> Bool {
            watch.changed(from: origin, to: scene, in: area, at: start + .milliseconds(ms))
        }
        XCTAssertFalse(noticed(sidebar, at: 0))
        XCTAssertFalse(noticed(sidebar, at: 300))
        XCTAssertFalse(noticed(changed, at: 330))
        XCTAssertFalse(noticed(origin, at: 362))
        XCTAssertFalse(noticed(changed, at: 400))
        XCTAssertFalse(noticed(changed, at: 435))
        XCTAssertFalse(watch.sustained(at: start + .milliseconds(449)))
        XCTAssertTrue(watch.sustained(at: start + .milliseconds(450)))
        XCTAssertTrue(noticed(changed, at: 460))
    }

    func testOnlyTheCurrentReceiptCanBeFocused() async throws {
        let original = try picture(CGRect(x: 300, y: 230, width: 170, height: 130))
        let other = try picture(CGRect(x: 330, y: 190, width: 40, height: 90))
        let area = try SteeringRegion("240,190,770,810")
        let frame = try XCTUnwrap(VoiceFrame.focus(original, region: area))
        XCTAssertNil(VoiceFrame.focus(original, region: try SteeringRegion("0,0,1000,1000")))
        var request = VoiceModelRequest(
            input: [
                .words(role: "user", text: "Continue the same activity"),
                .result(call: "local", text: "New observation", pictures: [other]),
            ], draft: nil, canNavigate: false, step: .init(last: "U", excluded: [], region: area))
        request.preparedFocus = frame
        XCTAssertNil(request.focus)
        func uploaded() throws -> Data {
            let body = try request.body(model: terra, transport: .socket(previous: nil, start: 0))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let input = try XCTUnwrap(object["input"] as? [[String: Any]])
            let parts = try XCTUnwrap(input.last?["content"] as? [[String: String]])
            XCTAssertEqual(parts.count, 2)
            let url = try XCTUnwrap(parts.last?["image_url"])
            return try XCTUnwrap(Data(base64Encoded: String(url.dropFirst("data:image/jpeg;base64,".count))))
        }
        XCTAssertEqual(try uploaded(), other.data)
        try await request.prepareFrame()
        let crop = try XCTUnwrap(request.focus)
        XCTAssertNotEqual(crop.jpeg, frame.jpeg)
        XCTAssertEqual(crop.source.id, other.view?.id)
        XCTAssertEqual(try uploaded(), crop.jpeg)
        XCTAssertEqual(request.surface?.data, other.data)
        request.step?.needsOverview = true
        try await request.prepareFrame()
        XCTAssertNil(request.focus)
        XCTAssertEqual(try uploaded(), other.data)
        request.step = .init(last: "U", excluded: ["U"], region: area)
        try await request.prepareFrame()
        XCTAssertNil(request.focus)
        XCTAssertEqual(try uploaded(), other.data)
    }

    func testDirectionKeepsCorrectionsAndOneImageWithoutImitatingEarlierMoves() throws {
        let image = try picture()
        let area = try SteeringRegion("200,200,800,800")
        var steering = VoiceSteering()
        var items: [VoiceItem] = [
            .words(role: "user", text: "Start moving"),
            .words(role: "assistant", text: "Which window?"),
            .words(role: "user", text: "Use the foreground"),
        ]
        var previous = try picture()
        for index in 1...9 {
            let receipt = index == 9 ? image : try picture()
            items = items.compactMap(\.withoutPictures)
            items.append(.directive(operation: "steer", text: "D"))
            items.append(.result(call: String(index), text: "Receipt \(index)", pictures: [receipt]))
            steering.record(
                direction: "D", from: previous, result: .init(data: Data(), pictures: [receipt]),
                input: &items, groupSize: 2, region: index == 1 ? area : nil)
            XCTAssertEqual(steering.next?.needsOverview, index == 8)
            previous = receipt
        }
        XCTAssertEqual(items.count, 11)
        var request = VoiceModelRequest(input: items, draft: nil, canNavigate: false, step: steering.next)
        let payload = try XCTUnwrap(try request.payload(from: 0, direct: true) as? [[String: Any]])
        XCTAssertEqual(payload.count, 4)
        XCTAssertEqual(
            payload.compactMap { $0["content"] as? String },
            [
                "Start moving", "Which window?", "Use the foreground",
            ])
        let parts = try XCTUnwrap(payload.last?["content"] as? [[String: String]])
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts.first?["text"], "Receipt 9")
        XCTAssertEqual(parts.last?["image_url"], "data:image/jpeg;base64," + image.data.base64EncodedString())
        request.input.insert(.words(role: "user", text: "L"), at: 3)
        let corrected = try XCTUnwrap(try request.payload(from: 0, direct: true) as? [[String: Any]])
        XCTAssertEqual(corrected[3]["content"] as? String, "L")
        request.step = .init(last: "D", excluded: Set(VoiceSteering.Step.directions), region: area)
        XCTAssertTrue(VoiceHints.instructions(for: request).contains("Inspect with ?"))
    }

    func testRepeatedInspectionsDoNotGrowTheNextDecision() throws {
        let shot = try picture()
        let area = try SteeringRegion("200,200,800,800")
        var request = VoiceModelRequest(
            input: [
                .words(role: "user", text: "Select a window"),
                .directive(operation: "ask", text: "Which one?"),
                .words(role: "user", text: "The current one"),
                .directive(operation: "session_plan", text: "Find the destination"),
                .result(call: "current", text: "Latest", pictures: [shot]),
            ], draft: nil, canNavigate: false, step: .init(last: "U", excluded: [], region: area))
        let expected = try request.body(model: terra, transport: .socket(previous: nil, start: 0))
        let text = String(decoding: expected, as: UTF8.self)
        XCTAssertTrue(text.contains("Which one?"))
        XCTAssertTrue(text.contains("Find the destination"))
        for _ in 0..<32 {
            request.input.insert(
                contentsOf: [
                    .directive(operation: "steer", text: "U"),
                    .result(call: "arrow", text: "Prior state", pictures: []),
                    .directive(operation: "inspect", text: "?"),
                    .result(call: "context", text: "Old viewport", pictures: []),
                ], at: request.input.count - 1)
        }
        XCTAssertEqual(try request.body(model: terra, transport: .socket(previous: nil, start: 0)), expected)
        request.step = nil
        let general = try request.body(model: terra, transport: .socket(previous: nil, start: 0))
        XCTAssertTrue(String(decoding: general, as: UTF8.self).contains("Old viewport"))
        request.reviewingWindow = true
        let fresh = try request.body(model: terra, transport: .socket(previous: nil, start: 0))
        XCTAssertFalse(String(decoding: fresh, as: UTF8.self).contains("Old viewport"))
    }

    /// Deliberately emit a plausible command and progress after cancellation.
    /// A single writer may act only on the newer full-window observation.
    private final class Device: VoiceComputer, VoiceModel, VoiceFrameObserver {
        var voiceGeneration: UUID? = UUID()
        var receipts: [LocalToolPicture] = []
        var inputs: [String] = []
        var calls: [String] = []
        var seen: [VoiceModelRequest] = []
        var progress: [String] = []
        var terminal: VoiceResponse.Event?
        var delay = true
        var cancelled = false
        var holdReply = false
        var browser: VoiceBrowserWindow.Monitor?
        var blocked: CheckedContinuation<Void, Never>?
        var overlap = false
        var outcomes: [String] = []
        var inspection: String?
        var upgrades = 0

        func prepareConnection() { upgrades += 1 }

        func dismissVoiceReview() {}

        func changed(since view: LocalToolPicture.View) async -> Bool {
            guard delay else { return false }
            while seen.count < 3, !Task.isCancelled { await Task.yield() }
            return !Task.isCancelled && seen.count == 3 && seen.last?.surface?.view == view
        }

        func respond(
            _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
        ) async throws -> VoiceCompletion {
            seen.append(request)
            func answer(_ name: String, _ args: String = "{}") -> VoiceCompletion {
                .init(items: [], callID: UUID().uuidString, name: name, arguments: args)
            }
            switch seen.count {
            case 1: return answer("inspect")
            case 2: return answer("steer", #"{"direction":"L","region":"240,190,770,810"}"#)
            case 3 where delay:
                if holdReply {
                    request.flight?.sent()
                    request.flight?.onRetire = { [weak self] in self?.outcomes.append("withdraw") }
                    request.flight?.onAccept = { [weak self] in self?.outcomes.append("stale") }
                    await withCheckedContinuation { blocked = $0 }
                } else {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { cancelled = true }
                }
                progress("Obsolete")
                return answer("steer", #"{"direction":"D"}"#)
            case 3:
                if let inspection { return answer("inspect", inspection) }
                return answer("voice_reply", #"{"kind":"performed","text":"Incomplete view"}"#)
            case 4:
                if let blocked {
                    overlap = true
                    request.flight?.onAccept = { [weak self] in self?.outcomes.append("accept") }
                    blocked.resume()
                    self.blocked = nil
                }
                guard request.step == nil, request.focus == nil else { throw VoiceServiceError.invalidCall }
                return answer("voice_reply", #"{"kind":"performed","text":"Verified"}"#)
            case 5 where browser != nil:
                return answer("voice_reply", #"{"kind":"performed","text":"Updated"}"#)
            default: throw VoiceServiceError.stream
            }
        }

        func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool = false)
            async throws -> LocalToolOutput
        {
            guard connection == voiceGeneration, !receipts.isEmpty else { throw DesktopView.stale }
            calls.append(name)
            if let key = arguments["direction"] as? String { inputs.append(key) }
            return .init(data: Data(), pictures: [receipts.removeFirst()])
        }

        func run() async {
            let harness = VoiceHarness(
                model: self, computer: self,
                send: { [weak self] response in
                    switch response.event {
                    case .completed, .failed, .cancelled: self?.terminal = response.event
                    case .progress(let text) where !text.isEmpty: self?.progress.append(text)
                    default: break
                    }
                }, invalidate: {}, browser: browser, observer: self)
            harness.begin("active")
            defer { harness.end() }
            harness.receive(
                .init(
                    .init(session: "active", turn: UUID(), revision: 1),
                    .input(text: "Move until the end", draft: false, utterance: nil)))
            let end = ContinuousClock.now + .milliseconds(450)
            while terminal == nil && ContinuousClock.now < end { await Task.yield() }
        }
    }

    func testRetiredPredictionAndCroppedCompletionRequireANewFullView() async throws {
        for delay in [true, false] {
            let device = Device()
            device.delay = delay
            let latest = try picture()
            device.receipts = [try picture(), try picture(), latest]
            await device.run()
            XCTAssertEqual(device.terminal, .completed("Verified"))
            XCTAssertEqual(device.seen.count, 4)
            XCTAssertEqual(device.inputs, ["L"])
            XCTAssertEqual(device.calls, ["inspect", "steer", "inspect"])
            XCTAssertEqual(device.cancelled, delay)
            XCTAssertEqual(device.upgrades, delay ? 2 : 1)
            XCTAssertEqual(device.seen.last?.reviewingWindow, true)
            XCTAssertTrue(device.progress.isEmpty)
            XCTAssertNotNil(device.seen.dropFirst(2).first?.focus)
            XCTAssertNil(device.seen.last?.step)
            XCTAssertEqual(device.seen.last?.surface?.view?.id, latest.view?.id)
            XCTAssertNotEqual(device.seen.last?.chain, device.seen.dropFirst(2).first?.chain)
        }
    }

    func testChangedBrowserFrameRejectsAStaleFullWindowConclusion() async throws {
        let device = Device()
        let target = VoiceBrowserWindow(pid: 12, id: 8, document: "https://example.com")
        device.browser = .init(read: { target }, exists: { $0 == target })
        device.delay = false
        func browserShot(changed: Bool = false) throws -> LocalToolPicture {
            let patch = CGRect(x: 300, y: 200, width: 135, height: 160)
            let shot = try picture(changed ? patch : .zero)
            return .init(
                data: shot.data, mimeType: "image/jpeg",
                view: .init(id: UUID().uuidString, app: "com.google.Chrome", window: 8, changed: true))
        }
        let latest = try browserShot(changed: true)
        device.receipts = [
            try browserShot(), try browserShot(), try browserShot(), latest, try browserShot(changed: true),
        ]
        await device.run()
        XCTAssertEqual(device.terminal, .completed("Updated"))
        XCTAssertEqual(device.inputs, ["L"])
        XCTAssertEqual(device.seen.count, 5)
        XCTAssertEqual(device.seen.last?.surface?.view?.id, latest.view?.id)
    }

    func testFreshDecisionStartsWhileObsoleteResponseIsStillOnTheWire() async throws {
        let device = Device()
        defer { device.blocked?.resume() }
        device.holdReply = true
        let latest = try picture()
        device.receipts = [try picture(), try picture(), latest]
        await device.run()
        XCTAssertTrue(device.overlap)
        XCTAssertEqual(device.terminal, .completed("Verified"))
        XCTAssertEqual(device.outcomes, ["withdraw", "accept"])
        XCTAssertEqual(device.calls, ["inspect", "steer", "inspect"])
        XCTAssertEqual(device.inputs, ["L"])
        XCTAssertTrue(device.progress.isEmpty)
        XCTAssertEqual(device.seen.last?.surface?.view?.id, latest.view?.id)
    }

    func testAQuestionMarkOnlyRequestsTheSameWindow() async throws {
        for args in ["{}", #"{"app":"Other"}"#] {
            let device = Device()
            device.delay = false
            device.inspection = args
            device.receipts = [try picture(), try picture(), try picture()]
            await device.run()
            XCTAssertEqual(device.upgrades, 1)
            XCTAssertEqual(device.inputs, ["L"])
            if args == "{}" {
                XCTAssertEqual(device.terminal, .completed("Verified"))
                XCTAssertEqual(device.calls, ["inspect", "steer", "inspect"])
                XCTAssertTrue(device.seen.last?.independentFrame == true)
            } else {
                XCTAssertEqual(device.terminal, .failed(VoiceServiceError.invalidCall.localizedDescription))
                XCTAssertEqual(device.calls, ["inspect", "steer"])
            }
        }
    }

    func testAReinspectionCannotTransferInputToAnotherWindow() async throws {
        let device = Device()
        device.receipts = [try picture(), try picture(), try picture(window: 9)]
        await device.run()
        XCTAssertEqual(device.terminal, .failed(VoiceServiceError.incomplete.localizedDescription))
        XCTAssertEqual(device.inputs, ["L"])
        XCTAssertEqual(device.seen.count, 3)
        XCTAssertTrue(device.progress.isEmpty)
    }
}
