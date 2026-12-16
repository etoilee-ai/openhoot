import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop
@testable import OpenHootViews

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
                    case .completed, .failed, .cancelled: return true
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
        XCTAssertEqual(bench.authorizationCount, 0)
        XCTAssertTrue(bench.replies.contains { $0.event == .progress("Checking") })
        XCTAssertTrue(bench.replies.contains { $0.event == .plan([.init(step: "Open", status: .inProgress)]) })
        bench.open()
        bench.done()
        bench.input(2, "One more")
        await bench.expect(2, .completed("Opened"))
        XCTAssertEqual(bench.authorizationCount, 0)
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
        XCTAssertEqual(bench.authorizationCount, 0)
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

    func testOrdinaryActionsWaitForSpeechAndStayOnTheOriginalConnection() async {
        let bench = VoiceBench()
        var state = VoiceSessionState(id: "live", captureID: "a")
        state.speaking = true
        bench.harness.update(state)
        bench.open()
        bench.done()
        bench.input(1)
        await bench.wait { !bench.requests.isEmpty }
        XCTAssertTrue(bench.calls.isEmpty)
        state.speaking = false
        bench.harness.update(state)
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.authorizationCount, 0)
        XCTAssertEqual(bench.calls.map(\.0), ["open"])
        bench.voiceGeneration = UUID()
        bench.open()
        bench.input(2)
        await bench.expect(2, .failed(VoiceServiceError.disconnected.localizedDescription))
        XCTAssertEqual(bench.calls.count, 1)
        bench.harness.end()
        bench.harness.receive(.init(bench.address(2), .authorization(request: UUID(), allowed: true)))
        bench.input(3)
        await Task.yield()
        XCTAssertEqual(bench.calls.count, 1)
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
        for (outcome, event) in [
            (
                LocalToolOutput.Outcome.interrupted,
                VoiceResponse.Event.failed(VoiceServiceError.incomplete.localizedDescription)
            ),
            (.declined, .cancelled),
        ] {
            let bench = VoiceBench()
            bench.open()
            bench.outcome = outcome
            bench.input(1)
            await bench.expect(1, event)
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
        case "observe", "act", "type_text": break
        case "press_key":
            guard operations.dropLast().last == "approved" else { throw LocalToolError("Approval missing") }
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
    func testNativeReviewOnlyAfterOrdinaryNavigationAndTyping() async throws {
        let device = SyntheticMac()
        let library = ConnectorLibrary(computerUse: device)
        library.activate()
        defer { library.setAccount(nil) }
        let computer = try XCTUnwrap(library.computerUse)
        let queue = ConnectorActionQueue()
        queue.setIslandVisible(true)
        let model = VoiceBench()
        var events: [VoiceResponse.Event] = []
        let live = VoiceHarness(model: model, computer: library, send: { events.append($0.event) }, invalidate: {})
        let id = computer.id
        computer.review = { [weak queue] in await queue?.confirm($0, connector: id) }
        computer.dismiss = { [weak queue] in queue?.dismiss(id) }
        live.begin("live")
        defer { live.end() }
        queue.onVisible = { [weak queue, weak live] visible in
            live?.cards.present(visible, card: visible.flatMap { queue?.replyCard(for: $0) }, captureID: "mic")
        }
        live.cards.onState = { [weak queue] _, state in queue?.replyState = state }
        live.cards.onDecision = { [weak queue] target, decision, heard in
            queue?.handle(decision, heard: heard, for: target)
        }
        model.open()
        model.enqueue("act", #"{"element":"e1","action":"press"}"#)
        model.enqueue("type_text", #"{"text":"sample"}"#)
        model.enqueue("confirm", #"{"summary":"Send sample","key":"return"}"#)
        model.enqueue("openhoot_reply_judgment", #"{"decision":"confirm","option":null}"#)
        model.enqueue("press_key", #"{"key":"return","approval":"sample"}"#)
        model.done()
        live.receive(.init(model.address(1), .input(text: "Prepare a sample", draft: false, utterance: nil)))
        await model.wait { queue.review != nil }
        let first = await device.operations
        XCTAssertEqual(first, ["open", "act", "type_text"])
        let current = try XCTUnwrap(queue.review?.id)
        queue.appeared(current)
        guard case .listen(let token, "mic") = events.last else { return XCTFail("Expected only native review") }
        var state = VoiceSessionState(id: "live", captureID: "mic")
        state.revision = 1
        state.replyCardID = token
        live.update(state)
        state.speaking = true
        live.update(state)
        live.cards.partial(.init(text: "", unconfirmed: "Yes", id: "mic"))
        XCTAssertEqual(queue.replyState, .hearing("", tentative: "Yes"))
        XCTAssertNil(queue.answered)
        XCTAssertEqual(model.requests.count, 4)
        state.speaking = false
        state.replyCardID = nil
        live.update(state)
        live.receive(.init(model.address(1), .reply(card: token, captureID: "mic", text: "Yes, send it")))
        await model.wait { events.contains(.completed("Opened")) }
        let operations = await device.operations
        XCTAssertEqual(operations, ["open", "act", "type_text", "approved", "press_key"])
        XCTAssertEqual(queue.answered?.decision, .approved)
        XCTAssertFalse(
            events.contains {
                if case .authorize = $0 { return true }
                return false
            })
        XCTAssertEqual(
            events.filter {
                if case .listen = $0 { return true }
                return false
            }.count, 1)
    }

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
                case .authorize: XCTFail("Ordinary actions must not ask for a blanket grant")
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

@MainActor
final class VoiceCardTests: XCTestCase {
    private func token(_ bench: VoiceBench) throws -> UUID {
        guard case .listen(let token, "mic") = bench.replies.last?.event else {
            throw VoiceServiceError.incomplete
        }
        return token
    }

    func testAskShowsTheDraftAndReturnsTheFinalWordsInsideTheOriginalTurn() async throws {
        let bench = VoiceBench()
        let queue = ConnectorActionQueue()
        let cards = bench.harness.cards
        queue.setIslandVisible(true)
        queue.onVisible = { [weak queue] id in
            cards.present(id, card: id.flatMap { queue?.replyCard(for: $0) }, captureID: "mic")
        }
        cards.onState = { [weak queue] _, state in queue?.replyState = state }
        cards.onDecision = { [weak queue] id, decision, words in
            queue?.handle(decision, heard: words, for: id)
        }
        bench.harness.ask = { question in await queue.ask(question, connector: .official("computer-use")) }
        bench.enqueue("ask", #"{"question":"Which window?","options":["First","Last"]}"#)
        bench.answer()
        bench.input(1)
        await bench.wait { queue.review != nil }
        let id = try XCTUnwrap(queue.review?.id)
        queue.appeared(id)
        let binding = try token(bench)
        XCTAssertEqual(queue.replyState, .preparing)
        var state = VoiceSessionState(id: "live", captureID: "mic")
        state.revision = 1
        state.replyCardID = binding
        bench.harness.update(state)
        XCTAssertEqual(queue.replyState, .listening)
        state.speaking = true
        bench.harness.update(state)
        cards.partial(.init(text: "Stale", unconfirmed: "", id: "old"))
        XCTAssertEqual(queue.replyState, .listening)
        cards.partial(.init(text: "Use", unconfirmed: " another", id: "mic"))
        XCTAssertEqual(queue.replyState, .hearing("Use", tentative: " another"))
        var snapshot = CoreState.initial
        snapshot.voiceSession = state
        snapshot.voicePending = true
        XCTAssertFalse(cards.requiresInputHold(in: snapshot, visible: id))
        XCTAssertTrue(cards.requiresInputHold(in: snapshot, visible: UUID()))
        XCTAssertNil(queue.answered)
        XCTAssertEqual(bench.requests.count, 1)
        state.speaking = false
        state.replyCardID = nil
        bench.harness.update(state)
        let reply = VoiceRequest(bench.address(1), .reply(card: binding, captureID: "mic", text: "Use the third"))
        bench.harness.receive(reply)
        bench.harness.receive(reply)
        await bench.expect(1, .completed("Hello"))
        XCTAssertEqual(queue.answered?.heard, "Use the third")
        XCTAssertEqual(bench.requests.count, 2)
        XCTAssertEqual(bench.authorizationCount, 0)
        XCTAssertTrue(bench.calls.isEmpty)
        guard case .words("user", let result) = bench.requests.last?.input.last else {
            return XCTFail("The answer must return to the waiting tool")
        }
        XCTAssertTrue(result.contains("Use the third"))
        bench.harness.end()
    }

    func testFirstSpeechSnapshotKeepsOnlyTheVisibleReviewTicketAlive() throws {
        let bench = VoiceBench()
        let cards = bench.harness.cards
        let id = UUID()
        let address = bench.address(1)
        cards.expect(address, kind: .confirmation)
        cards.present(id, card: .init(kind: .confirmation, text: "Send the sample?"), captureID: "mic")
        defer { cards.end() }
        var live = VoiceSessionState(id: "live", captureID: "mic")
        live.revision = 1
        live.replyCardID = try token(bench)
        cards.update(live)
        let presence = ComputerUsePresence(idle: { _ in 10 })
        let ticket = try presence.control.ticket()
        var snapshot = CoreState.initial
        snapshot.voiceSession = live
        snapshot.voicePending = true
        snapshot.voiceSession?.speaking = true
        // The island applies the incoming snapshot before followVoice advances its local copy.
        presence.voiceInput(cards.requiresInputHold(in: snapshot, visible: id))
        XCTAssertNoThrow(try presence.control.check(ticket))
        live.speaking = true
        cards.update(live)
        presence.voiceInput(cards.requiresInputHold(in: snapshot, visible: id))
        XCTAssertNoThrow(try presence.control.check(ticket))
        XCTAssertTrue(cards.requiresInputHold(in: snapshot, visible: nil))
        var other = snapshot
        other.voiceSession?.captureID = "other"
        XCTAssertTrue(cards.requiresInputHold(in: other, visible: id))
        other = snapshot
        other.voiceSession?.replyCardID = UUID()
        XCTAssertTrue(cards.requiresInputHold(in: other, visible: id))
        other = snapshot
        other.voiceSession?.pending = 1
        XCTAssertTrue(cards.requiresInputHold(in: other, visible: id))
        snapshot.voicePending = nil
        snapshot.voiceSession?.speaking = false
        snapshot.voiceSession?.replyCardID = nil
        presence.voiceInput(cards.requiresInputHold(in: snapshot, visible: id))
        XCTAssertNoThrow(try presence.control.check(ticket))
        // New speech outside the listening window must invalidate the old ticket permanently.
        snapshot.voicePending = true
        snapshot.voiceSession?.speaking = true
        presence.voiceInput(cards.requiresInputHold(in: snapshot, visible: id))
        presence.voiceInput(false)
        XCTAssertThrowsError(try presence.control.check(ticket))
    }

    func testOnlyTheCurrentVisibleNativeReviewReceivesOneDecision() async throws {
        let bench = VoiceBench()
        let cards = bench.harness.cards
        let id = UUID()
        let address = bench.address(1)
        let card = ReviewSpeechCard(kind: .confirmation, text: "Send the sample note?")
        var answers: [ReviewSpeechDecision] = []
        cards.onDecision = { _, decision, _ in answers.append(decision) }
        var state = VoiceSessionState(id: "live", captureID: "mic")
        state.revision = 1
        cards.expect(address, kind: .confirmation)
        cards.present(id, card: card, captureID: "mic")
        let old = try token(bench)
        state.replyCardID = old
        cards.update(state)
        cards.present(nil, card: nil, captureID: nil)
        cards.present(id, card: card, captureID: "mic")
        let fresh = try token(bench)
        XCTAssertNotEqual(old, fresh)
        cards.receive(address, card: fresh, captureID: "mic", text: "Before the listening state")
        state.replyCardID = fresh
        cards.update(state)
        cards.receive(address, card: old, captureID: "mic", text: "First")
        cards.receive(address, card: fresh, captureID: "other", text: "Another mic")
        cards.receive(bench.address(2), card: fresh, captureID: "mic", text: "Newer")
        XCTAssertTrue(bench.requests.isEmpty)
        bench.enqueue("openhoot_reply_judgment", #"{"decision":"confirm","option":null}"#)
        cards.receive(address, card: fresh, captureID: "mic", text: "Send it")
        cards.receive(address, card: fresh, captureID: "mic", text: "Duplicate")
        await bench.wait { answers.count == 1 }
        XCTAssertEqual(answers, [.confirm])
        XCTAssertEqual(bench.requests.count, 1)
        let model = ChatGPTModel(
            slug: "test", displayName: "Test", visibility: "list",
            supportedReasoningLevels: nil, inputModalities: nil)
        let data = try XCTUnwrap(bench.requests.first).body(model: model)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let tools = try XCTUnwrap(body["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, ["openhoot_reply_judgment"])
        XCTAssertEqual(bench.requests.first?.input.count, 1)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("data:image/"))
        cards.end()
    }

    func testInvalidDecisionAndCollapsedCardCannotGrantApproval() async throws {
        for (name, arguments, folded) in [
            ("act", #"{"decision":"confirm","option":null}"#, false),
            ("openhoot_reply_judgment", #"{"decision":"confirm","option":0}"#, false),
            ("openhoot_reply_judgment", #"{"decision":"answer","option":null}"#, false),
            ("openhoot_reply_judgment", #"{"decision":"confirm","option":null}"#, true),
        ] {
            let bench = VoiceBench()
            let cards = bench.harness.cards
            let address = bench.address(1)
            var answers: [ReviewSpeechDecision] = []
            cards.onDecision = { _, decision, _ in answers.append(decision) }
            cards.expect(address, kind: .confirmation)
            cards.present(UUID(), card: .init(kind: .confirmation, text: "Send?"), captureID: "mic")
            let key = try token(bench)
            var state = VoiceSessionState(id: "live", captureID: "mic")
            state.revision = 1
            state.replyCardID = key
            cards.update(state)
            bench.holdModel = folded
            bench.enqueue(name, arguments)
            cards.receive(address, card: key, captureID: "mic", text: "Change the address first")
            if folded {
                await bench.wait { bench.outgoing != nil }
                cards.present(nil, card: nil, captureID: nil)
                bench.outgoing?.resume()
                await Task.yield()
                XCTAssertTrue(answers.isEmpty)
            } else {
                await bench.wait { !answers.isEmpty }
                XCTAssertEqual(answers, [.answer])
            }
            cards.end()
        }
    }

    func testInvalidAskCannotAuthorizeOrOperate() async {
        let bench = VoiceBench()
        bench.harness.ask = { _ in
            XCTFail("Invalid question was shown")
            return nil
        }
        for (i, args) in [
            #"{"question":"","options":[]}"#, #"{"question":"Where?","options":["A","A"]}"#,
            #"{"question":"Where?","options":["A","B","C","D"]}"#, #"{"question":"Send?","approval":true}"#,
        ].enumerated() {
            bench.enqueue("ask", args)
            bench.input(i + 1)
            await bench.expect(i + 1, .failed(VoiceServiceError.invalidCall.localizedDescription))
        }
        XCTAssertTrue(bench.calls.isEmpty)
    }
}
