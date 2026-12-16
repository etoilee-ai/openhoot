import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

@MainActor
private final class VoiceBench: VoiceModel, VoiceComputer {
    private(set) var calls: [(String, [String: Any])] = []
    private(set) var requests: [VoiceModelRequest] = []
    private(set) var replies: [VoiceResponse] = []
    private(set) var invalidated = 0
    private(set) var dismissed = 0
    var voiceGeneration: UUID? = UUID()
    var events: [VoiceCompletion] = []
    var outcome: LocalToolOutput.Outcome = .returned
    var grant: Bool? = true
    var holdModel = false
    var holdTool = false
    var outgoing: CheckedContinuation<Void, Never>?
    var inTool: CheckedContinuation<Void, Never>?
    let turn = UUID()

    lazy var harness = VoiceHarness(
        model: self, computer: self,
        send: { [weak self] in self?.handle($0) },
        invalidate: { [weak self] in self?.invalidated += 1 })

    init() { harness.begin("live") }
    func address(_ revision: Int) -> VoiceTurnAddress {
        .init(session: "live", turn: turn, revision: revision)
    }

    func input(_ number: Int, _ text: String = "Open a window", draft: Bool = false, utterance: Int? = nil) {
        harness.receive(.init(address(number), .input(text: text, draft: draft, utterance: utterance)))
    }

    func enqueue(_ name: String, _ arguments: String = "{}", id: String = UUID().uuidString) {
        events.append(.init(items: [], callID: id, name: name, arguments: arguments))
    }

    func open() { enqueue("open", #"{"target":"Calculator"}"#) }
    func done() { enqueue("voice_reply", #"{"kind":"performed","text":"Opened"}"#) }
    func answer() { enqueue("voice_reply", #"{"kind":"answer","text":"Hello"}"#) }

    func respond(
        _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion {
        requests.append(request)
        guard !events.isEmpty else { throw VoiceServiceError.stream }
        let event = events.removeFirst()
        if holdModel {
            holdModel = false
            await withCheckedContinuation { outgoing = $0 }
        }
        progress("Checking")
        return event
    }

    func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID) async throws -> LocalToolOutput {
        XCTAssertEqual(connection, voiceGeneration)
        calls.append((name, arguments))
        if holdTool {
            holdTool = false
            await withCheckedContinuation { inTool = $0 }
        }
        return LocalToolOutput(data: Data("Native result".utf8), outcome: outcome)
    }

    func dismissVoiceReview() { dismissed += 1 }

    func handle(_ response: VoiceResponse) {
        replies.append(response)
        if case .authorize(let id, _, _, _) = response.event, let grant {
            harness.receive(.init(response.address, .authorization(request: id, allowed: grant)))
        }
    }

    var authorizationCount: Int {
        replies.filter {
            if case .authorize = $0.event { return true }
            return false
        }.count
    }

    func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let limit = ContinuousClock.now + .milliseconds(350)
        while !condition() && ContinuousClock.now < limit { await Task.yield() }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    func terminal(_ revision: Int) async -> VoiceResponse.Event? {
        var result: VoiceResponse.Event?
        await wait {
            result =
                self.replies.first {
                    guard $0.address.revision == revision else { return false }
                    switch $0.event {
                    case .completed, .failed: return true
                    default: return false
                    }
                }?.event
            return result != nil
        }
        return result
    }

    func expect(_ revision: Int, _ value: VoiceResponse.Event, file: StaticString = #filePath, line: UInt = #line) async
    {
        let result = await terminal(revision)
        XCTAssertEqual(result, value, file: file, line: line)
    }
}

@MainActor
final class DirectVoiceTests: XCTestCase {
    func testModelControlsTerminalAndOnlyNativeToolCanProduceEvidence() async {
        let bench = VoiceBench()
        bench.enqueue("session_plan", #"{"steps":[{"step":"Open","status":"inProgress"}]}"#)
        bench.enqueue("observe")
        bench.open()
        bench.done()
        bench.input(1)
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.map(\.0), ["observe", "open"])
        XCTAssertEqual(bench.authorizationCount, 1)
        XCTAssertTrue(bench.replies.contains { $0.event == .progress("Checking") })
        XCTAssertTrue(bench.replies.contains { $0.event == .plan([.init(step: "Open", status: .inProgress)]) })
        bench.open()
        bench.done()
        bench.input(2, "One more")
        await bench.expect(2, .completed("Opened"))
        XCTAssertEqual(bench.authorizationCount, 1)
        XCTAssertTrue(
            bench.requests.last?.input.contains { item in
                if case .words("user", "Open a window") = item { return true }
                return false
            } == true)
        bench.harness.end()
        bench.harness.begin("live")
        bench.open()
        bench.done()
        bench.input(3)
        await bench.expect(3, .completed("Opened"))
        XCTAssertEqual(bench.authorizationCount, 2)
        XCTAssertEqual(bench.requests.dropLast().last?.input.count, 1)
    }

    func testCompletionDoesNotCarryAcrossUserInstructionsOrRelyOnWords() async {
        let bench = VoiceBench()
        bench.done()
        bench.done()
        bench.input(1)
        await bench.expect(1, .failed(VoiceServiceError.noAction.localizedDescription))
        XCTAssertEqual(bench.calls.count, 0)
        bench.answer()
        bench.input(2, "How does this work?")
        await bench.expect(2, .completed("Hello"))
        XCTAssertEqual(bench.authorizationCount, 0)
        bench.open()
        bench.done()
        bench.input(3)
        await bench.expect(3, .completed("Opened"))
        bench.done()
        bench.done()
        bench.input(4, "Open a different app")
        await bench.expect(4, .failed(VoiceServiceError.noAction.localizedDescription))
    }

    func testStaleResponseCannotOperateOrEmitProgressAfterSteerOrStop() async {
        let bench = VoiceBench()
        bench.holdModel = true
        bench.open()
        bench.answer()
        bench.input(1)
        await bench.wait { bench.outgoing != nil }
        bench.input(2, "Just tell me")
        bench.outgoing?.resume()
        await bench.expect(2, .completed("Hello"))
        XCTAssertEqual(bench.replies.filter { $0.address.revision == 1 }.map(\.event), [.received])
        XCTAssertTrue(bench.calls.isEmpty)
        bench.outgoing = nil
        bench.holdModel = true
        bench.open()
        bench.input(3)
        await bench.wait { bench.outgoing != nil }
        bench.harness.receive(.init(bench.address(3), .stop))
        bench.outgoing?.resume()
        bench.input(3)
        bench.harness.receive(
            .init(
                .init(session: "foreign", turn: UUID(), revision: 4),
                .input(text: "Open", draft: false, utterance: nil)))
        bench.answer()
        bench.input(4, "What time is it?")
        await bench.expect(4, .completed("Hello"))
        XCTAssertTrue(bench.calls.isEmpty)
        XCTAssertEqual(bench.requests.count, 4)
    }

    func testHoldActionsDuringSpeechAndDiscardPendingApprovalOnNewInput() async {
        let bench = VoiceBench()
        bench.grant = nil
        var state = VoiceSessionState(id: "live", captureID: "a")
        state.speaking = true
        bench.harness.update(state)
        bench.open()
        bench.input(1)
        await bench.wait { !bench.requests.isEmpty }
        XCTAssertEqual(bench.authorizationCount, 0)
        state.speaking = false
        bench.harness.update(state)
        await bench.wait { bench.authorizationCount == 1 }
        guard case .authorize(let id, _, _, _) = bench.replies.last?.event else { return XCTFail("No approval") }
        bench.answer()
        bench.input(2, "Wait")
        bench.harness.receive(.init(bench.address(1), .authorization(request: id, allowed: true)))
        await bench.expect(2, .completed("Hello"))
        XCTAssertTrue(bench.calls.isEmpty)
        bench.grant = false
        bench.open()
        bench.input(3)
        await bench.expect(3, .failed(VoiceServiceError.declined.localizedDescription))
        XCTAssertTrue(bench.calls.isEmpty)
    }

    func testInterruptingNativeActionWaitsForRetirementAndRequiresObservation() async {
        let bench = VoiceBench()
        bench.holdTool = true
        bench.open()
        bench.input(1)
        await bench.wait { bench.inTool != nil }
        bench.open()
        bench.enqueue("observe")
        bench.open()
        bench.done()
        bench.input(2, "Do it differently")
        XCTAssertEqual(bench.invalidated, 1)
        XCTAssertEqual(bench.dismissed, 1)
        XCTAssertEqual(bench.requests.count, 1)
        bench.inTool?.resume()
        await bench.expect(2, .completed("Opened"))
        XCTAssertEqual(bench.calls.map(\.0), ["open", "observe", "open"])
        XCTAssertEqual(bench.replies.filter { $0.event == .completed("Opened") }.count, 1)
    }

    func testDraftObservesWithoutDeliveringAndCannotOpenAnApp() async {
        let bench = VoiceBench()
        bench.enqueue("observe")
        bench.input(1, "Can you look", draft: true, utterance: 1)
        await bench.wait { bench.calls.count == 1 }
        bench.open()
        bench.input(2, "Can you look at this", draft: true, utterance: 1)
        await bench.wait { bench.requests.count == 2 }
        XCTAssertEqual(bench.authorizationCount, 0)
        XCTAssertEqual(bench.calls.map(\.0), ["observe"])
        XCTAssertTrue(bench.replies.allSatisfy { $0.event == .received })
        bench.answer()
        bench.input(3, "What is this?", utterance: 1)
        await bench.expect(3, .completed("Hello"))
        XCTAssertTrue(
            bench.requests.last?.input.contains {
                if case .screen(let text, _) = $0 { return text.contains("Native result") }
                return false
            } == true)
    }

    func testInterruptedAndRejectedNativeActionsFailExplicitly() async {
        for (outcome, error) in [
            (LocalToolOutput.Outcome.interrupted, VoiceServiceError.incomplete), (.declined, .declined),
        ] {
            let bench = VoiceBench()
            bench.open()
            bench.outcome = outcome
            bench.input(1)
            await bench.expect(1, .failed(error.localizedDescription))
            XCTAssertEqual(bench.requests.count, 1)
        }
        let bench = VoiceBench()
        bench.enqueue("shell")
        bench.input(1)
        await bench.expect(1, .failed(VoiceServiceError.unsupported.localizedDescription))
        bench.voiceGeneration = nil
        bench.open()
        bench.input(2)
        await bench.expect(2, .failed(VoiceServiceError.disconnected.localizedDescription))
        XCTAssertTrue(bench.calls.isEmpty)
    }
}

private actor SyntheticMac: LocalToolDevice {
    var window: String?
    var operations: [String] = []

    func checkAccess() async throws {}

    func perform(_ tool: String, _ arguments: LocalToolArguments, check: LocalAccessCheck) async throws -> Data {
        try check()
        operations.append(tool)
        switch tool {
        case "open": window = try arguments.text("target")
        case "observe": break
        default: throw LocalToolError("Unexpected operation")
        }
        return Data((window ?? "None").utf8)
    }

    func prepare(_ tool: String, _ arguments: LocalToolArguments) async throws -> LocalToolMutation {
        guard tool == "confirm" else { throw LocalToolError("Unknown review") }
        return .init(review: .init(title: "Confirm", detail: "Synthetic")) { [self] check in
            try check()
            await self.approve()
            return Data("Approved".utf8)
        }
    }

    func approve() { operations.append("approved") }
}

extension DirectVoiceTests {
    func testNativeDispatchUsesActualManifestAndReturnsTheChangedWindowToModel() async throws {
        let device = SyntheticMac()
        let library = ConnectorLibrary(computerUse: device)
        XCTAssertNil(library.voiceGeneration)
        library.activate()
        defer { library.setAccount(nil) }
        let generation = try XCTUnwrap(library.voiceGeneration)
        let model = VoiceBench()
        var live: VoiceHarness!
        var final: String?
        live = VoiceHarness(
            model: model, computer: library,
            send: { response in
                switch response.event {
                case .authorize(let request, let name, let id, _):
                    XCTAssertEqual(name, "open")
                    XCTAssertEqual(id, generation)
                    live.receive(.init(response.address, .authorization(request: request, allowed: true)))
                case .completed(let text): final = text
                case .failed(let text): XCTFail(text)
                default: break
                }
            }, invalidate: {})
        defer {
            live.end()
            live = nil
        }
        live.begin("live")
        model.open()
        model.enqueue("observe", #"{"picture":false}"#)
        model.done()
        live.receive(.init(model.address(1), .input(text: "Show Calculator", draft: false, utterance: nil)))
        await model.wait { final != nil }
        XCTAssertEqual(final, "Opened")
        let nativeActions = await device.operations
        XCTAssertEqual(nativeActions, ["open", "observe"])
        guard case .result(_, let text, _) = model.requests.last?.input.last else {
            return XCTFail("Missing observation")
        }
        XCTAssertEqual(text, "Calculator")
        let parameters = ["summary": "Synthetic check", "key": "return"]
        library.computerUse?.review = { _ in .declined(userReply: nil) }
        let rejected = try await library.callVoiceTool("confirm", arguments: parameters, connection: generation)
        XCTAssertEqual(rejected.outcome, .declined)
        library.computerUse?.review = { _ in .approved }
        _ = try await library.callVoiceTool("confirm", arguments: parameters, connection: generation)
        let approved = await device.operations
        XCTAssertEqual(approved, ["open", "observe", "approved"])
        library.setAccount(nil)
        library.activate()
        XCTAssertNotEqual(library.voiceGeneration, generation)
        do {
            _ = try await library.callVoiceTool("open", arguments: ["target": "Old"], connection: generation)
            XCTFail("Stale connector dispatched")
        } catch { XCTAssertTrue(error is LocalToolError) }
        let retained = await device.window
        XCTAssertEqual(retained, "Calculator")
    }

    func testSyntheticModelCheckSendsOnlyOneSampleAndNeverExecutes() async throws {
        let bench = VoiceBench()
        bench.enqueue("observe", #"{"picture":false}"#)
        try await VoiceModelRequest.checkToolSupport(using: bench)
        XCTAssertEqual(bench.requests.count, 1)
        XCTAssertEqual(bench.requests.first?.input.count, 1)
        guard case .words("user", _) = bench.requests.first?.input.first else { return XCTFail("Unexpected input") }
        XCTAssertTrue(bench.calls.isEmpty)
        bench.open()
        do {
            try await VoiceModelRequest.checkToolSupport(using: bench)
            XCTFail("Unexpected tool")
        } catch { XCTAssertEqual(error as? VoiceServiceError, .unsupported) }
        XCTAssertEqual(bench.requests.count, 2)
        XCTAssertTrue(bench.calls.isEmpty)
    }

    func testRapidQueuedSpeechCoalescesWithoutLosingEarlierCommittedWords() async {
        let bench = VoiceBench()
        var state = VoiceSessionState(id: "live", captureID: "capture")
        state.revision = 3
        state.pending = 2
        bench.harness.update(state)
        bench.answer()
        bench.input(1, "Show the calendar")
        bench.input(2, "Tomorrow")
        bench.input(3, "Tell me instead")
        state.pending = 0
        bench.harness.update(state)
        await bench.expect(3, .completed("Hello"))
        XCTAssertEqual(bench.requests.count, 1)
        let words = bench.requests.first?.input.compactMap { item -> String? in
            if case .words("user", let text) = item { return text }
            return nil
        }
        XCTAssertEqual(words, ["Show the calendar", "Tomorrow", "Tell me instead"])
    }
}

extension VoiceModelRequest {
    @MainActor
    fileprivate static func checkToolSupport(using model: any VoiceModel) async throws {
        let prompt =
            "Connectivity check. Call observe once with picture=false and no other arguments. Do not answer in text."
        let request = Self(input: [.words(role: "user", text: prompt)], draft: nil, canNavigate: false)
        let result = try await model.respond(request) { _ in }
        guard result.name == "observe",
            let fields = try? JSONSerialization.jsonObject(with: Data(result.arguments.utf8)) as? [String: Any],
            fields.count == 1, fields["picture"] as? Bool == false,
            let tool = ConnectorLibrary.voiceTools.first(where: { $0.name == "observe" }),
            (try? tool.arguments(fields)) != nil
        else { throw VoiceServiceError.unsupported }
    }

}
