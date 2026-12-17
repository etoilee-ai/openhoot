import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceLineHarnessTests: XCTestCase {
    @MainActor private final class Device: VoiceComputer, VoiceModel {
        enum Scenario { case normal, broken, corrected, answer }
        let voiceGeneration: UUID? = UUID()
        var trace: [String] = []
        var waiting: [Bool] = []
        var scenario = Scenario.normal
        var calls = 0
        var onOpen: (() -> Void)?
        var latestRequest: VoiceModelRequest?
        var launchTicket: Int?
        var onRequest: (() throws -> Void)?
        func dismissVoiceReview() {}

        func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool)
            async throws -> LocalToolOutput
        {
            XCTAssertEqual(waiting.last, false, "A local action should show the eye")
            trace.append(name)
            if name == "open" {
                launchTicket = VoiceInputFence.confirmedLaunch
                onOpen?()
            }
            if name == "inspect" {
                let picture = LocalToolPicture(
                    data: Data([1, 2]), mimeType: "image/jpeg",
                    view: .init(id: UUID().uuidString, app: "com.google.Chrome", window: 15))
                return .init(data: Data("Fresh".utf8), pictures: [picture])
            }
            return .init(data: Data(name.utf8))
        }

        func respond(_ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void)
            async throws -> VoiceCompletion
        {
            XCTAssertEqual(waiting.last, true)
            calls += 1
            latestRequest = request
            try onRequest?()
            guard calls < 3 else { throw VoiceServiceError.unavailable }
            let model = ChatGPTModel(
                slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
                supportedReasoningLevels: nil, inputModalities: ["image", "text"])
            let directive = try XCTUnwrap(request.directive(for: model))
            var parser = VoiceLineParser(directive: directive)
            if calls == 2 {
                if scenario == .corrected { return try parser.parse("answer Changed") }
                XCTAssertNotNil(request.surface)
                return try parser.parse("finish Verified")
            }
            let stream = try XCTUnwrap(request.lineTurn)
            var events = VoiceLineEvents(stream, directive: directive)
            func frame(_ object: [String: Any]) throws -> String {
                String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
            }
            func message(_ id: String, _ phase: String) -> [String: Any] {
                ["type": "message", "phase": phase, "role": "assistant", "id": id]
            }
            func delta(_ body: String, comment: Bool = false) throws -> String {
                try frame([
                    "type": "response.output_text.delta", "item_id": comment ? "c" : "a",
                    "output_index": comment ? 0 : 1, "content_index": 0, "delta": body,
                ])
            }
            let comment = message("c", "commentary")
            var final = message("a", "final_answer")
            _ = try events.read(frame(["type": "response.output_item.added", "item": comment, "output_index": 0]))
            _ = try events.read(delta("press return\n", comment: true))
            _ = try events.read(frame(["type": "response.output_item.added", "item": final, "output_index": 1]))
            XCTAssertEqual(waiting, [true])
            if scenario == .answer {
                _ = try events.read(delta("answer "))
                XCTAssertEqual(waiting, [true])
                _ = try events.read(delta("First"))
                XCTAssertEqual(waiting, [true, false])
                XCTAssertFalse(stream.started)
                _ = try events.read(delta(" words"))
                final["status"] = "completed"
                final["content"] = [["type": "output_text", "text": "answer First words"]]
                let response: [String: Any] = ["status": "completed", "output": [comment, final]]
                return try XCTUnwrap(events.read(frame(["type": "response.completed", "response": response])))
            }
            let first = "open com.google."
            let second = "Chrome\nhotkey cmd+"
            _ = try events.read(delta(first))
            XCTAssertFalse(stream.started)
            XCTAssertEqual(waiting, [true])
            _ = try events.read(delta(second))
            XCTAssertEqual(waiting, [true, false])
            let deadline = ContinuousClock.now + .milliseconds(250)
            while trace.isEmpty && !Task.isCancelled && .now < deadline { await Task.yield() }
            XCTAssertEqual(trace, ["open"])
            if scenario == .broken { throw VoiceServiceError.stream }
            try Task.checkCancellation()
            let last = "t\ntext example.org\npress return\nfinish Premature\n"
            _ = try events.read(delta(last))
            final["status"] = "completed"
            final["content"] = [["type": "output_text", "text": first + second + last]]
            let response: [String: Any] = ["status": "completed", "output": [comment, final]]
            return try XCTUnwrap(events.read(frame(["type": "response.completed", "response": response])))
        }
    }

    private func run(_ scenario: Device.Scenario) async -> [String] {
        let device = Device()
        device.scenario = scenario
        var terminal: VoiceResponse.Event?
        let harness = VoiceHarness(
            model: device, computer: device,
            send: { response in
                switch response.event {
                case .completed, .failed, .cancelled: terminal = response.event
                default: break
                }
            }, invalidate: {}, continuous: true, streamLines: true)
        let turn = UUID()
        harness.onModelWaiting = { device.waiting.append($0) }
        harness.begin("live")
        XCTAssertTrue(device.waiting.isEmpty)
        defer { harness.end() }
        if scenario == .corrected {
            device.onOpen = { [weak harness] in
                harness?.receive(
                    .init(
                        .init(session: "live", turn: turn, revision: 2),
                        .input(text: "Just explain it", draft: false, utterance: 2)))
            }
        }
        harness.receive(
            .init(
                .init(session: "live", turn: turn, revision: 1),
                .input(text: "Open the page", draft: false, utterance: 1)))
        let deadline = ContinuousClock.now + .milliseconds(500)
        while terminal == nil && .now < deadline { await Task.yield() }
        if scenario == .answer {
            XCTAssertEqual(terminal, .completed("First words"))
            XCTAssertEqual(device.waiting, [true, false])
            XCTAssertEqual(device.calls, 1)
        } else {
            XCTAssertEqual(terminal, .completed(scenario == .corrected ? "Changed" : "Verified"))
            XCTAssertEqual(device.waiting, [true, false, true, false])
            XCTAssertEqual(device.calls, 2)
        }
        return device.trace
    }

    func testFirstInputPrecedesStreamEndAndCompletionRequiresFreshEvidence() async {
        let trace = await run(.normal)
        XCTAssertEqual(trace, ["open", "press_key", "type_text", "press_key", "inspect"])
    }
    func testBrokenSuffixInspectsInsteadOfReplaying() async {
        let trace = await run(.broken)
        XCTAssertEqual(trace, ["open", "inspect"])
    }
    func testChangedRevisionDiscardsTheOldTail() async {
        let trace = await run(.corrected)
        XCTAssertEqual(trace, ["open"])
    }

    func testOnlyTheNewestModelCallCanClearTheWait() {
        let wait = VoiceModelWait()
        var states: [Bool] = []
        wait.changed = { states.append($0) }
        let obsolete = wait.begin()
        let current = wait.begin()
        obsolete()
        XCTAssertEqual(states, [true])
        wait.reset()
        let next = wait.begin()
        current()
        XCTAssertEqual(states, [true, false, true])
        next()
        XCTAssertEqual(states, [true, false, true, false])
    }

    func testWaitingEndsWithFirstAnswerTextBeforeStreamCompletion() async {
        let trace = await run(.answer)
        XCTAssertTrue(trace.isEmpty)
    }

    func testNextSpokenClauseDoesNotStrandTheFirstConfirmedLaunch() async {
        let device = Device()
        device.scenario = .corrected
        let harness = VoiceHarness(
            model: device, computer: device, send: { _ in }, invalidate: {}, continuous: true, streamLines: true)
        let turn = UUID()
        harness.onModelWaiting = { device.waiting.append($0) }
        harness.begin("live")
        defer { harness.end() }
        var state = VoiceSessionState(id: "live", captureID: "microphone")
        state.revision = 3
        state.working = true
        harness.update(state)
        device.onRequest = { [weak harness] in
            state.speaking = true
            harness?.update(state)
        }
        harness.receive(
            .init(
                .init(session: "live", turn: turn, revision: 3),
                .input(text: "Open Chrome", draft: false, utterance: 1)))
        let limit = ContinuousClock.now + .milliseconds(350)
        while device.trace.isEmpty && .now < limit { await Task.yield() }
        XCTAssertTrue(state.speaking)
        XCTAssertEqual(device.launchTicket, 3)
        XCTAssertEqual(device.trace, ["open"])
        device.onRequest = nil
        state.speaking = false
        state.revision = 4
        harness.update(state)
        harness.receive(
            .init(
                .init(session: "live", turn: turn, revision: 4),
                .input(text: "Actually only tell me the title", draft: false, utterance: 2)))
        while device.calls < 2 && .now < limit { await Task.yield() }
        XCTAssertEqual(device.calls, 2)
        XCTAssertTrue(
            device.latestRequest?.input.contains(where: {
                if case .words("assistant", let text) = $0 { return text.contains("Opened com.google.Chrome") }
                return false
            }) == true)
        XCTAssertEqual(device.trace, ["open"], "The original keystroke suffix must be discarded")
    }

    func testSpeechLaunchIsUnavailableDuringWithdrawalOrReply() {
        var state = VoiceSessionState(id: "live", captureID: "microphone")
        state.revision = 3
        state.working = true
        state.speaking = true
        XCTAssertEqual(state.speakingLaunchRevision, 3)
        state.preparingRevision = 3
        XCTAssertNil(state.speakingLaunchRevision)
        state.preparingRevision = nil
        state.pending = 1
        XCTAssertNil(state.speakingLaunchRevision)
        state.pending = 0
        state.replyCardID = UUID()
        XCTAssertNil(state.speakingLaunchRevision)
        state.replyCardID = nil
        state.captureID = nil
        XCTAssertNil(state.speakingLaunchRevision)
    }

    func testEndingDraftAndFailedPredictionBothClearTheWait() async {
        let device = Device()
        let harness = VoiceHarness(
            model: device, computer: device, send: { _ in }, invalidate: {}, continuous: true, streamLines: true)
        harness.onModelWaiting = { device.waiting.append($0) }
        defer { harness.end() }
        for draft in [true, false] {
            device.waiting.removeAll()
            harness.begin("live")
            device.onRequest = { [weak harness, weak device] in
                if draft {
                    harness?.end()
                    XCTAssertEqual(device?.waiting, [true, false])
                }
                throw VoiceServiceError.unavailable
            }
            harness.receive(
                .init(
                    .init(session: "live", turn: UUID(), revision: 1),
                    .input(text: "Open the page", draft: draft, utterance: 1)))
            let limit = ContinuousClock.now + .milliseconds(250)
            while device.waiting.count < 2 && .now < limit { await Task.yield() }
            XCTAssertEqual(device.waiting, [true, false])
        }
        XCTAssertTrue(device.trace.isEmpty)
        XCTAssertEqual(device.calls, 2)
    }
}
