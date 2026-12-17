import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

/// Exercise the exact short-line request produced between a speech hold, helper
/// acknowledgement and the next actionable decision. No capture or native input.
@MainActor
final class VoiceSceneHandoffTests: XCTestCase {
    @MainActor private final class Probe: VoiceModel, VoiceComputer {
        let voiceGeneration: UUID? = UUID()
        var questions = false
        var frames: [String?] = []
        var grants: [Bool] = []
        var tools: [String] = []
        var lastImage: Data?
        var finished = false
        func dismissVoiceReview() {}
        func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool)
            async throws -> LocalToolOutput
        {
            tools.append(name)
            throw VoiceServiceError.invalidCall
        }

        func respond(_ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void)
            async throws -> VoiceCompletion
        {
            let model = ChatGPTModel(
                slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
                supportedReasoningLevels: nil, inputModalities: ["image", "text"])
            let body = try request.body(model: model, transport: .socket(previous: nil, start: 0))
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let hints = try XCTUnwrap(payload["instructions"] as? String)
            grants.append(hints.contains("drag X,Y"))
            frames.append(request.clickSurface?.view?.id)
            lastImage = request.clickSurface?.data
            var parser = VoiceLineParser(directive: try XCTUnwrap(request.directive(for: model)))
            if questions && frames.count == 1 { return try parser.parse("ask Which shape?") }
            if let view = request.clickSurface?.view {
                let gesture = try parser.parse("drag 20,21 32,40 121,92")
                XCTAssertEqual(gesture.name, "gesture")
                XCTAssertTrue(gesture.arguments.contains(view.id))
            }
            var final = VoiceLineParser(directive: try XCTUnwrap(request.directive(for: model)))
            return try final.parse("answer Test")
        }
    }

    private let image = Data([255, 216, 255, 1, 255, 217])
    private func publish(_ harness: VoiceHarness, presence: ComputerUsePresence, onHold: Bool) throws -> String {
        let control = presence.control
        let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        let capture = WindowPicture(jpeg: image, width: 640, height: 480, windowID: 17, frame: frame)
        let app = RunningApp(pid: 42, name: "Chrome", bundleID: "com.google.Chrome")
        let ticket = try onHold ? XCTUnwrap(control.sampleTicket) : control.ticket()
        var view = DesktopView(
            picture: capture, app: app, title: "Canvas", ticket: ticket, liveSample: true)
        view.browser = .init(app: app, id: 17, title: "Canvas", frame: frame, document: "https://example.org")
        XCTAssertTrue(onHold ? control.offer(view) : control.stage(view))
        var screen = TaskScreen(app: app.name, bundleID: app.bundleID, window: "Canvas", focused: nil, selection: nil)
        screen.liveView = .init(id: view.id, width: 640, height: 480)
        harness.sample(screen, image: image, time: Date(), pid: 42, window: .init(pid: 42, id: 17, frame: frame))
        return view.id
    }

    private func setup(_ probe: Probe, _ presence: ComputerUsePresence) -> VoiceHarness {
        let harness = VoiceHarness(
            model: probe, computer: probe,
            send: {
                if case .completed = $0.event { probe.finished = true }
            }, invalidate: { presence.invalidateActions() }, presence: presence, continuous: true, streamLines: true)
        harness.begin("live")
        harness.scenes.start()
        harness.scenes.focus(42)
        return harness
    }

    private func issue(_ harness: VoiceHarness, revision: Int = 1) {
        harness.receive(
            .init(
                .init(session: "live", turn: UUID(), revision: revision),
                .input(text: "Draw the shape", draft: false, utterance: revision)))
    }

    private func awaitReply(_ probe: Probe) async throws {
        let deadline = ContinuousClock.now + .milliseconds(600)
        while !probe.finished && .now < deadline { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertTrue(probe.finished)
        XCTAssertTrue(probe.tools.isEmpty)
    }

    func testSpeechAcknowledgementReleasesTheLatestPictureBeforeInference() async throws {
        let probe = Probe()
        let presence = ComputerUsePresence(idle: { _ in 100 })
        let harness = setup(probe, presence)
        defer { harness.end() }
        var state = VoiceSessionState(id: "live", captureID: "mic")
        state.revision = 1
        state.pending = 1
        state.working = true
        harness.update(state)
        presence.voiceInput(true)
        let id = try publish(harness, presence: presence, onHold: true)
        issue(harness)
        try await Task.sleep(for: .milliseconds(20))
        state.pending = 0
        harness.update(state)
        presence.voiceInput(false)
        try await awaitReply(probe)
        XCTAssertEqual(probe.frames, [id])
        XCTAssertEqual(probe.grants, [true])
        XCTAssertEqual(probe.lastImage, image)
    }

    func testAnswerReacquiresAViewInsteadOfSendingOnlyAReadOnlyCaption() async throws {
        let probe = Probe()
        probe.questions = true
        let presence = ComputerUsePresence(idle: { _ in 100 })
        let harness = setup(probe, presence)
        defer { harness.end() }
        let first = try publish(harness, presence: presence, onHold: false)
        var latest: String?
        harness.ask = { [weak harness] _ in
            guard let harness else { return nil }
            Task { @MainActor in
                do {
                    // A normal ScreenCaptureKit frame can outlive the ordinary 150 ms checkpoint.
                    try await Task.sleep(for: .milliseconds(175))
                    latest = try self.publish(harness, presence: presence, onHold: false)
                } catch { XCTFail("Failed to deliver the post-card sample.") }
            }
            return "Draw a curve"
        }
        issue(harness)
        try await awaitReply(probe)
        XCTAssertNotNil(latest)
        XCTAssertNotEqual(first, latest)
        XCTAssertEqual(probe.frames, [first, latest])
        XCTAssertEqual(probe.grants, [true, true])
    }
}
