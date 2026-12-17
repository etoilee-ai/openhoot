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
    var refreshes: Set<Int> = []
    var interruptions: Set<Int> = []
    var rejections: Set<Int> = []
    var unknown: Set<Int> = []
    var onUnknown: (() -> Void)?
    var oversized: Set<Int> = []
    let continuous: Bool
    var pictures: [LocalToolPicture] = []
    var holdModel = false
    var holdPredictionAt: Int?
    var holdTool = false
    var outgoing: CheckedContinuation<Void, Never>?
    var inTool: CheckedContinuation<Void, Never>?
    let turn = UUID()
    let presence: ComputerUsePresence?
    let browser: VoiceBrowserWindow.Monitor?

    lazy var harness = VoiceHarness(
        model: self, computer: self,
        send: { [weak self] in self?.handle($0) },
        invalidate: { [weak self] in self?.invalidated += 1 }, presence: presence, browser: browser,
        continuous: continuous)

    init(presence: ComputerUsePresence? = nil, browser: VoiceBrowserWindow.Monitor? = nil, continuous: Bool = false) {
        self.continuous = continuous
        self.browser = browser
        self.presence = presence
        harness.begin("live")
    }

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
    func blocked() { enqueue("voice_reply", #"{"kind":"blocked","text":"No evidence"}"#) }
    func answer() { enqueue("voice_reply", #"{"kind":"answer","text":"Hello"}"#) }

    func respond(
        _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion {
        requests.append(request)
        if oversized.contains(requests.count) { throw VoiceServiceError.contextTooLong }
        guard !events.isEmpty else { throw VoiceServiceError.stream }
        let event = events.removeFirst()
        if holdModel || requests.count == holdPredictionAt {
            holdModel = false
            await withCheckedContinuation { outgoing = $0 }
        }
        progress("Checking")
        return event
    }

    func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool = false)
        async throws -> LocalToolOutput
    {
        XCTAssertEqual(connection, voiceGeneration)
        calls.append((name, arguments))
        if holdTool {
            holdTool = false
            await withCheckedContinuation { inTool = $0 }
        }
        if unknown.contains(calls.count) {
            onUnknown?()
            throw LocalToolOutcomeUnknown("Partial change")
        }
        if rejections.contains(calls.count) { throw LocalToolError("Unavailable control") }
        if interruptions.contains(calls.count) { return .init(data: Data(), outcome: .interrupted) }
        let feedback = pictures.isEmpty ? [] : [pictures.removeFirst()]
        return LocalToolOutput(
            data: Data("Native result".utf8), pictures: feedback,
            outcome: refreshes.contains(calls.count) ? .refreshed : outcome)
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
    func testBlankTabWaitsWithoutInspectingOrClickingAnotherTabThenResumes() async {
        let blank = VoiceBrowserWindow(pid: 12, id: 31, document: "about:blank")
        let other = VoiceBrowserWindow(pid: 12, id: 31, document: "https://example.com/")
        var observations = [blank, other]
        let bench = VoiceBench(
            browser: .init(
                read: { observations.isEmpty ? blank : observations.removeFirst() },
                exists: { $0 == blank }))
        bench.enqueue("visit_homepage", #"{"host":"example.com"}"#)
        bench.done()
        bench.input(1)
        await bench.wait { bench.replies.last?.event == .waitingForIdle(true) }
        XCTAssertTrue(bench.calls.isEmpty)
        XCTAssertEqual(bench.requests.count, 1)
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.map(\.0), ["visit_homepage"])
        XCTAssertTrue(bench.replies.contains { $0.event == .waitingForIdle(false) })
    }

    func testPersistentTabChangeRetiresNavigationWithoutReadingTheOtherPage() async {
        let blank = VoiceBrowserWindow(pid: 12, id: 31, document: "about:blank")
        let other = VoiceBrowserWindow(pid: blank.pid, id: blank.id, document: "https://example.com/other")
        var initial = true
        let bench = VoiceBench(
            browser: .init(
                read: {
                    defer { initial = false }
                    return initial ? blank : other
                }, exists: { $0 == blank }), continuous: true)
        bench.enqueue("visit_homepage", #"{"host":"example.com"}"#, id: "visit")
        bench.enqueue("inspect")
        bench.blocked()
        bench.input(1)
        await bench.expect(1, .failed("No evidence"))
        XCTAssertTrue(bench.calls.isEmpty)
        XCTAssertEqual(bench.requests.count, 3)
        XCTAssertTrue(bench.replies.contains { $0.event == .waitingForIdle(false) })
        guard case .result(_, let status, let observations) = bench.requests.last?.input.last else {
            return XCTFail("Expected a scoped read failure")
        }
        XCTAssertTrue(status.contains("Repeating inspect"))
        XCTAssertFalse(status.contains(other.document))
        XCTAssertTrue(observations.isEmpty)
        guard case .result(let call, let note, let images) = bench.requests.dropFirst().first?.input.last else {
            return XCTFail("Expected the model to receive the unissued navigation receipt")
        }
        XCTAssertEqual(call, "visit")
        XCTAssertTrue(note.contains("not issued"))
        XCTAssertTrue(images.isEmpty)
        XCTAssertFalse(note.contains(other.document))
    }

    func testSpeechStartingDuringTabCheckBlocksTheWriteUntilSettled() async {
        let blank = VoiceBrowserWindow(pid: 12, id: 31, document: "about:blank")
        var reads = 0
        var delayed: CheckedContinuation<Void, Never>?
        let bench = VoiceBench(
            browser: .init(
                read: {
                    reads += 1
                    if reads == 2 { await withCheckedContinuation { delayed = $0 } }
                    return blank
                }, exists: { _ in true }))
        bench.enqueue("visit_homepage", #"{"host":"example.com"}"#)
        bench.done()
        bench.input(1)
        await bench.wait { delayed != nil }
        var state = VoiceSessionState(id: "live", captureID: "a")
        state.speaking = true
        bench.harness.update(state)
        delayed?.resume()
        for _ in 0..<8 { await Task.yield() }
        XCTAssertTrue(bench.calls.isEmpty)
        state.speaking = false
        bench.harness.update(state)
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.map(\.0), ["visit_homepage"])
    }

    func testCorrectionCancelsWaitForTheOriginalBlankWindow() async {
        let blank = VoiceBrowserWindow(pid: 12, id: 31, document: "about:blank")
        var initial = true
        let bench = VoiceBench(
            browser: .init(
                read: {
                    if initial {
                        initial = false
                        return blank
                    }
                    return VoiceBrowserWindow(pid: 12, id: 32, document: "about:blank")
                }, exists: { _ in true }))
        bench.enqueue("visit_homepage", #"{"host":"example.com"}"#)
        bench.input(1)
        await bench.wait { bench.replies.last?.event == .waitingForIdle(true) }
        bench.answer()
        bench.input(2, "Never mind. Just say hello.")
        await bench.expect(2, .completed("Hello"))
        XCTAssertTrue(bench.calls.isEmpty)
    }

    func testModelControlsTerminalAndOnlyNativeToolCanProduceEvidence() async {
        let bench = VoiceBench()
        bench.enqueue("session_plan", #"{"steps":[{"step":"Open","status":"inProgress"}]}"#)
        bench.enqueue("observe")
        bench.open()
        bench.done()
        bench.input(1)
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.map(\.0), ["observe", "open"])
        XCTAssertEqual(bench.calls.last?.1["picture"] as? Bool, true)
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

    func testChangingForegroundContinuesOneTurnWithoutReplayingOldPicturesOrLosingSpeech() async {
        let bench = VoiceBench()
        let views = (0...60).map { _ in UUID().uuidString }
        bench.enqueue("inspect")
        for (index, id) in views.enumerated() {
            bench.pictures.append(
                .init(
                    data: Data([UInt8(index)]), mimeType: "image/jpeg",
                    view: .init(id: id, app: "Browser", window: 23)))
            if index == 1 {
                bench.enqueue("steer", #"{"direction":"U","region":"200,100,700,900"}"#)
            } else if index > 1 {
                bench.enqueue("steer", #"{"direction":"U"}"#)
            }
        }
        bench.done()
        bench.input(1, "Keep moving")
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.count, 61)
        XCTAssertEqual(bench.calls.dropFirst().compactMap { $0.1["view"] as? String }, Array(views.dropLast()))
        XCTAssertEqual(bench.requests.compactMap(\.chain).reduce(into: Set<UUID>()) { $0.insert($1) }.count, 1)
        XCTAssertLessThanOrEqual(bench.requests.last?.input.count ?? 1000, 6)
        XCTAssertEqual(bench.requests.last?.surface?.view?.id, views.last)
        XCTAssertTrue(bench.replies.contains { $0.event == .progress("") })
        bench.answer()
        bench.input(2, "Where are we?")
        await bench.expect(2, .completed("Hello"))
        XCTAssertTrue(
            bench.requests.last?.input.contains { item in
                if case .words("user", "Keep moving") = item { return true }
                return false
            } == true)
    }

    private func steppingBench() -> VoiceBench {
        let bench = VoiceBench()
        bench.holdPredictionAt = 3
        bench.pictures = (0..<6).map {
            .init(
                data: Data([UInt8($0)]), mimeType: "image/jpeg",
                view: .init(id: UUID().uuidString, app: "Browser", window: 23))
        }
        bench.enqueue("inspect")
        bench.enqueue("steer", #"{"direction":"R","region":"200,100,700,900"}"#)
        return bench
    }

    func testOnlyOneArrowPerDecisionAndNoWritesWhileWaitingForVision() async {
        let bench = steppingBench()
        let ids = bench.pictures.compactMap { $0.view?.id }
        bench.enqueue("steer", #"{"direction":"D"}"#)
        bench.done()
        bench.input(1, "Keep moving")
        await bench.wait { bench.outgoing != nil }
        XCTAssertEqual(bench.requests.count, 3)
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "steer"])
        XCTAssertEqual(bench.calls.compactMap { $0.1["direction"] as? String }, ["R"])
        XCTAssertEqual(bench.calls.last?.1["region"] as? String, "200,100,700,900")
        XCTAssertEqual(bench.requests[2].surface?.view?.id, ids[1])
        XCTAssertEqual(bench.requests[2].step?.last, "R")
        bench.outgoing?.resume()
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "steer", "steer"])
        XCTAssertNil(bench.calls.last?.1["region"])
        XCTAssertEqual(bench.calls.compactMap { $0.1["view"] as? String }, Array(ids.prefix(2)))
        XCTAssertEqual(bench.requests.last?.surface?.view?.id, ids[2])
    }

    func testChangedSurfaceOnlyProvidesAFreshPictureAndNeverReplaysTheOldChoice() async {
        let bench = steppingBench()
        let ids = bench.pictures.compactMap { $0.view?.id }
        bench.refreshes = [2, 3, 4]
        for direction in ["D", "U", "L"] {
            bench.enqueue("steer", #"{"direction":"\#(direction)","region":"200,100,700,900"}"#)
        }
        bench.done()
        bench.input(1, "Keep moving")
        await bench.wait { bench.outgoing != nil }
        XCTAssertEqual(bench.requests.last?.surface?.view?.id, ids[1])
        XCTAssertNil(bench.requests.last?.step)
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "steer"])
        bench.outgoing?.resume()
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.compactMap { $0.1["direction"] as? String }, ["R", "D", "U", "L"])
        XCTAssertEqual(bench.calls.compactMap { $0.1["view"] as? String }, Array(ids.prefix(4)))
        XCTAssertEqual(Set(bench.requests.compactMap(\.chain)).count, 1)
        XCTAssertEqual(bench.requests.last?.step?.last, "L")
    }

    func testARefreshCannotProveAnOperationOrTransferControlToAnotherWindow() async {
        let bench = steppingBench()
        bench.refreshes = [2]
        bench.done()
        bench.done()
        bench.blocked()
        bench.input(1)
        await bench.wait { bench.outgoing != nil }
        bench.outgoing?.resume()
        await bench.expect(1, .failed("No evidence"))
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "steer"])

        let other = steppingBench()
        other.refreshes = [2]
        other.pictures[1] = .init(
            data: Data([5]), mimeType: "image/jpeg", view: .init(id: UUID().uuidString, app: "Browser", window: 29))
        other.input(1)
        await other.expect(1, .failed(VoiceServiceError.invalidCall.localizedDescription))
        XCTAssertEqual(other.requests.count, 2)
    }

    func testStepCannotOpenAnotherAppOrPassAnUnverifiedTarget() async {
        for name in ["open", "inspect", "computer_actions"] {
            let bench = steppingBench()
            bench.enqueue(name, #"{"app":"Another"}"#)
            bench.input(1, "Keep moving")
            await bench.wait { bench.outgoing != nil }
            bench.outgoing?.resume()
            await bench.expect(1, .failed(VoiceServiceError.invalidCall.localizedDescription))
            XCTAssertEqual(bench.calls.map(\.0), ["inspect", "steer"])
        }
    }

    func testCorrectionRetiresTheOutstandingDecisionBeforeAnyNewInput() async {
        let bench = steppingBench()
        bench.enqueue("steer", #"{"direction":"U"}"#)
        bench.answer()
        bench.input(1)
        await bench.wait { bench.outgoing != nil }
        bench.input(2, "Stop moving")
        bench.outgoing?.resume()
        await bench.expect(2, .completed("Hello"))
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "steer"])
        XCTAssertNil(bench.requests.last?.step)
        XCTAssertFalse(bench.replies.contains { $0.address.revision == 1 && $0.event == .completed("Hello") })
    }

    func testOldSequencesAndRepeatedOrUnboundKeysCannotAuthorizeMotion() async {
        for raw in [
            #"{"directions":"RLU","cycle":true}"#, #"{"direction":"R","cycle":true}"#, #"{"direction":"RR"}"#,
            #"{"direction":"D","view":"other","region":"0,0,1000,1000"}"#,
            #"{"direction":"D","region":"300,400,400,300"}"#, #"{"direction":"L"}"#,
            #"{"direction":"R","cycle":true,"region":"0,0,1000,1000"}"#,
        ] {
            let bench = VoiceBench()
            bench.pictures = [
                .init(
                    data: Data([1]), mimeType: "image/jpeg",
                    view: .init(id: UUID().uuidString, app: "Browser", window: 12))
            ]
            bench.enqueue("inspect")
            bench.enqueue("steer", raw)
            bench.enqueue("voice_reply", #"{"kind":"blocked","text":"No key"}"#)
            bench.input(1)
            await bench.expect(1, .failed("No key"))
            XCTAssertEqual(bench.calls.map(\.0), ["inspect"])
        }
    }

    func testNoVisibleChangeExcludesTheSameDirectionEvenIfJpegBytesDiffer() async {
        let bench = VoiceBench()
        bench.enqueue("inspect")
        bench.pictures = (1...2).map { i in
            .init(
                data: Data([UInt8(i)]), mimeType: "image/jpeg",
                view: .init(id: UUID().uuidString, app: "Browser", window: 12, changed: false))
        }
        bench.enqueue("steer", #"{"direction":"L","region":"200,100,700,900"}"#)
        bench.enqueue("steer", #"{"direction":"L"}"#)
        bench.enqueue("voice_reply", #"{"kind":"blocked","text":"No movement"}"#)
        bench.input(1, "Keep moving")
        await bench.expect(1, .failed("No movement"))
        XCTAssertEqual(bench.requests[2].step?.available, ["R", "U", "D"])
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "steer"])
    }

    func testRecurringScenesNeverEndTheTaskByCount() async {
        let bench = VoiceBench()
        bench.enqueue("inspect")
        for index in 0...96 {
            bench.pictures.append(
                .init(
                    data: Data([UInt8(index % 2)]), mimeType: "image/jpeg",
                    view: .init(id: UUID().uuidString, app: "Browser", window: 12)))
            guard index < 96 else { break }
            bench.enqueue(
                "steer", index == 0 ? #"{"direction":"L","region":"200,100,700,900"}"# : #"{"direction":"L"}"#)
        }
        bench.done()
        bench.input(1, "Keep moving")
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.count, 97)
        XCTAssertEqual(Set(bench.calls.compactMap { $0.1["view"] as? String }).count, 96)
    }

    func testConfirmedVoiceKeepsOneTurnAcrossLongMixedWorkAndStaleGestures() async {
        let bench = VoiceBench(continuous: true)
        let views = (0...128).map { _ in UUID().uuidString }
        bench.pictures = views.enumerated().map { index, id in
            .init(data: Data([UInt8(index)]), mimeType: "image/jpeg", view: .init(id: id, app: "Browser", window: 23))
        }
        bench.refreshes = [2, 4, 6, 32, 64, 96, 128]
        let steps = Array(repeating: #"{"step":"Read","status":"pending"}"#, count: 48).joined(separator: ",")
        bench.enqueue("session_plan", #"{"steps":[\#(steps)]}"#)
        bench.enqueue("inspect")
        for (index, id) in views.dropLast().enumerated() {
            if index.isMultiple(of: 2) || bench.refreshes.contains(index + 1) {
                bench.enqueue("gesture", #"{"view":"\#(id)","action":"click","x":45,"y":60,"summary":"Synthetic"}"#)
            } else {
                bench.enqueue("inspect")
            }
        }
        bench.done()
        let goal = "Work on the current window"
        bench.input(1, goal)
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.count, 129)
        XCTAssertTrue(bench.requests.allSatisfy(\.continuous))
        XCTAssertTrue(bench.replies.allSatisfy { $0.address == bench.address(1) })
        XCTAssertTrue(
            bench.replies.contains {
                if case .plan(let p) = $0.event { return p.count == 48 }
                return false
            })
        XCTAssertEqual(bench.requests.compactMap { $0.surface?.view?.id }, views)
        XCTAssertTrue(
            bench.requests.allSatisfy { request in
                guard case .words("user", let text) = request.input.first, text == goal else { return false }
                return request.input.count < 25
            })
        XCTAssertGreaterThan(Set(bench.requests.compactMap(\.chain)).count, 1)
    }

    func testConsecutiveRejectionsAndInterruptionsCanStillFinishWithoutReplaying() async {
        let bench = VoiceBench(continuous: true)
        bench.rejections = [1, 2, 3]
        for id in 1...3 { bench.enqueue("act", #"{"element":"e\#(id)","action":"press"}"#) }
        bench.interruptions = [4, 6, 8, 10]
        for _ in 0..<4 {
            bench.open()
            bench.enqueue("observe")
        }
        bench.open()
        bench.done()
        bench.input(1)
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.compactMap { $0.1["element"] as? String }, ["e1", "e2", "e3"])
        XCTAssertEqual(
            bench.calls.dropFirst(3).map(\.0),
            Array(repeating: ["open", "observe"], count: 4).flatMap { $0 } + ["open"])
    }

    func testRepeatedRejectedGestureOnUnchangedSurfaceUsesAQuestionAndFreshEvidence() async {
        let bench = VoiceBench(continuous: true)
        var questions = 0
        bench.harness.ask = { card in
            XCTAssertEqual(card.kind, .question)
            XCTAssertTrue(card.freeAnswer)
            XCTAssertFalse(card.needsDecision)
            questions += 1
            return "Use the other control"
        }
        // The synthetic app cannot be re-inspected by a real window lookup.
        // Each explicit inspection gives the same image with a different view ID.
        for x in [36, 38, 140] {
            let id = UUID().uuidString
            bench.pictures.append(
                .init(
                    data: Data([1, 2]), mimeType: "image/jpeg",
                    view: .init(id: id, app: "org.example.synthetic-window", window: 42)))
            bench.enqueue("inspect")
            bench.enqueue(
                "gesture",
                #"{"view":"\#(id)","action":"click","x":\#(x),"y":28,"summary":"Choose the control"}"#)
        }
        bench.rejections = [2, 4]
        bench.done()
        bench.input(1)
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(questions, 1)
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "gesture", "inspect", "gesture", "inspect", "gesture"])
        guard let request = bench.requests.dropFirst(2).first, case .result(_, let guidance, _) = request.input.last,
            let revised = bench.requests.dropFirst(4).first, case .words("user", let words) = revised.input.last
        else { return XCTFail("Expected a recovery receipt and the user's correction") }
        XCTAssertTrue(guidance.contains("Do not repeat this gesture"))
        XCTAssertEqual(words, "Use the other control")
        XCTAssertNil(revised.surface)
    }

    func testNewPixelsTargetsAndSuccessfulGesturesBreakTheRejectionSequence() async {
        let bench = VoiceBench(continuous: true)
        bench.harness.ask = { _ in
            XCTFail("A changed picture, target or successful input must allow another attempt")
            return nil
        }
        for (index, x) in [36, 36, 88, 88, 88, 88].enumerated() {
            let id = UUID().uuidString
            bench.pictures.append(
                .init(
                    data: Data([index == 0 ? 1 : 2]), mimeType: "image/jpeg",
                    view: .init(id: id, app: "org.example.synthetic-window", window: 42)))
            if index != 4 { bench.enqueue("inspect") }
            bench.enqueue(
                "gesture",
                #"{"view":"\#(id)","action":"click","x":\#(x),"y":28,"summary":"Choose the control"}"#)
        }
        // After the third rejection the fourth gesture succeeds and returns
        // the next fresh view directly. The fifth is a new isolated failure.
        bench.rejections = [2, 4, 6, 9]
        bench.done()
        bench.input(1)
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.compactMap { $0.1["x"] as? Int }, [36, 36, 88, 88, 88, 88])
    }

    func testStopRetiresAPendingDecisionAfterManyRounds() async {
        let bench = VoiceBench(continuous: true)
        for _ in 0..<64 { bench.enqueue("inspect") }
        bench.holdPredictionAt = 65
        bench.open()
        bench.input(1)
        await bench.wait { bench.outgoing != nil }
        bench.harness.receive(.init(bench.address(1), .stop))
        bench.outgoing?.resume()
        bench.answer()
        bench.input(2, "How are you?")
        await bench.expect(2, .completed("Hello"))
        XCTAssertEqual(bench.calls.map(\.0), Array(repeating: "inspect", count: 64))
        XCTAssertFalse(bench.replies.contains { $0.address.revision == 1 && $0.event == .completed("Opened") })
    }

    private let canvas = VoiceBrowserWindow(pid: 7, id: 42, document: "https://example.com/canvas")

    private func canvasPicture(_ id: String, window: UInt32 = 42, bytes: [UInt8] = [1]) -> LocalToolPicture {
        .init(data: Data(bytes), mimeType: "image/jpeg", view: .init(id: id, app: "com.google.Chrome", window: window))
    }

    private func drag(_ bench: VoiceBench, _ view: String, from x: Int) {
        bench.enqueue(
            "gesture",
            #"{"view":"\#(view)","action":"drag","x":\#(x),"y":80,"end_x":130,"end_y":100,"summary":"Stroke"}"#)
    }

    func testPartialDragUsesTheUpdatedCanvasAndDoesNotReplayTheStroke() async {
        let target = canvas
        let bench = VoiceBench(browser: .init(read: { target }, exists: { _ in true }), continuous: true)
        let before = UUID().uuidString
        let after = UUID().uuidString
        bench.pictures = [canvasPicture(before), canvasPicture(after, bytes: [2]), canvasPicture(UUID().uuidString)]
        bench.unknown = [2]
        bench.enqueue("inspect")
        drag(bench, before, from: 15)
        drag(bench, after, from: 84)
        bench.done()
        bench.input(1, "Draw on this canvas")
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "gesture", "inspect", "gesture"])
        XCTAssertEqual(bench.calls.compactMap { $0.1["x"] as? Int }, [15, 84])
        XCTAssertEqual(bench.calls.compactMap { $0.1["view"] as? String }, [before, after])
        XCTAssertEqual(bench.invalidated, 1)
        XCTAssertEqual(bench.requests.count, 4)
        guard let request = bench.requests.dropFirst(2).first, case .result(_, let note, _) = request.input.last else {
            return XCTFail("Expected a fresh receipt for the interrupted drag")
        }
        XCTAssertEqual(request.surface?.view?.id, after)
        XCTAssertTrue(note.contains("Do not replay"))
        XCTAssertNotEqual(request.chain, bench.requests.first?.chain)
        XCTAssertTrue(bench.replies.allSatisfy { $0.address == bench.address(1) })
    }

    func testUnusableDragEvidenceNeverReachesTheNextDecisionOrReleasesOldCoordinates() async {
        let target = canvas
        let before = UUID().uuidString
        let after = UUID().uuidString
        for bad in [canvasPicture(before), canvasPicture(after, window: 41), canvasPicture(after, bytes: [])] {
            let bench = VoiceBench(browser: .init(read: { target }, exists: { _ in true }), continuous: true)
            bench.pictures = [canvasPicture(before), bad, canvasPicture(after)]
            bench.unknown = [2]
            bench.enqueue("inspect")
            drag(bench, before, from: 15)
            drag(bench, before, from: 15)
            bench.blocked()
            bench.input(1)
            await bench.expect(1, .failed("No evidence"))
            XCTAssertEqual(bench.calls.map(\.0), ["inspect", "gesture", "inspect", "inspect"])
            XCTAssertEqual(bench.requests.dropFirst(2).first?.surface?.view?.id, after)
        }
    }

    func testDragWaitsForOriginalDocumentAndStopsWithoutReadingAnotherTab() async {
        let target = canvas
        let other = VoiceBrowserWindow(pid: target.pid, id: target.id, document: "https://example.com/other")
        var current = target
        let bench = VoiceBench(browser: .init(read: { current }, exists: { _ in true }), continuous: true)
        let before = UUID().uuidString
        bench.pictures = [canvasPicture(before)]
        bench.onUnknown = { current = other }
        bench.unknown = [2]
        bench.enqueue("inspect")
        drag(bench, before, from: 15)
        bench.input(1)
        await bench.wait { bench.replies.last?.event == .waitingForIdle(true) }
        bench.harness.receive(.init(bench.address(1), .stop))
        current = target
        bench.answer()
        bench.input(2, "Say hello")
        await bench.expect(2, .completed("Hello"))
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "gesture"])
        XCTAssertEqual(bench.requests.count, 3)
    }

    func testDragRechecksLocallyAfterMissingPictureAndDoesNotClaimSuccess() async {
        let target = canvas
        let bench = VoiceBench(browser: .init(read: { target }, exists: { _ in true }), continuous: true)
        let before = UUID().uuidString
        bench.pictures = [canvasPicture(before), canvasPicture(UUID().uuidString)]
        bench.unknown = [2]
        bench.rejections = [3]
        bench.enqueue("inspect")
        drag(bench, before, from: 15)
        bench.done()
        bench.blocked()
        bench.input(1)
        await bench.expect(1, .failed("No evidence"))
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "gesture", "inspect", "inspect"])
        XCTAssertEqual(bench.requests.count, 4)
    }

    func testChangedCanvasKeepsIssuedInputsWithoutTheRejectedDragOrOldCoordinates() async {
        let target = canvas
        let bench = VoiceBench(browser: .init(read: { target }, exists: { _ in true }), continuous: true)
        let first = UUID().uuidString
        let second = UUID().uuidString
        let moved = UUID().uuidString
        bench.pictures = [canvasPicture(first), canvasPicture(second), canvasPicture(moved)]
        bench.refreshes = [3]
        bench.enqueue("inspect")
        bench.enqueue("act", #"{"element":"e1","action":"press"}"#)
        drag(bench, second, from: 15)
        bench.blocked()
        bench.input(1)
        await bench.expect(1, .failed("No evidence"))
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "act", "gesture"])
        guard let request = bench.requests.last, case .result(_, let note, _) = request.input.last else {
            return XCTFail("Expected refreshed picture and prior input receipt")
        }
        XCTAssertEqual(request.surface?.view?.id, moved)
        XCTAssertTrue(request.independentFrame)
        XCTAssertTrue(note.contains("click (AX press)"))
        XCTAssertFalse(note.contains("drag"))
        XCTAssertFalse(note.contains(second))
    }

    func testTwoFailedDragReadsReturnToModelWithoutReplayingOrReleasingWrites() async {
        let target = canvas
        let bench = VoiceBench(browser: .init(read: { target }, exists: { _ in true }), continuous: true)
        let before = UUID().uuidString
        bench.pictures = [canvasPicture(before)]
        bench.unknown = [2]
        bench.rejections = [3, 4]
        bench.enqueue("inspect")
        drag(bench, before, from: 15)
        drag(bench, before, from: 15)
        bench.open()  // Even an action without coordinates must wait for evidence.
        bench.blocked()
        bench.input(1)
        await bench.expect(1, .failed("No evidence"))
        XCTAssertEqual(bench.calls.map(\.0), ["inspect", "gesture", "inspect", "inspect"])
        XCTAssertEqual(bench.requests.count, 5)
        guard let request = bench.requests.dropFirst(2).first,
            case .result(_, let note, let images) = request.input.last
        else { return XCTFail("Expected the model to receive an unverified stroke receipt") }
        XCTAssertTrue(note.contains("Do not replay"))
        XCTAssertTrue(images.isEmpty)
        XCTAssertNil(request.surface)
        XCTAssertNotEqual(request.chain, bench.requests.first?.chain)
    }

    func testOtherUnknownWritesAreNeverRetriedAsDrags() async {
        let bench = VoiceBench(continuous: true)
        bench.unknown = [1]
        bench.open()
        bench.input(1)
        await bench.expect(1, .failed(VoiceServiceError.uncertain.localizedDescription))
        XCTAssertEqual(bench.calls.map(\.0), ["open"])
        XCTAssertEqual(bench.requests.count, 1)
    }

    func testOversizedResponseChainRebuildsWithoutRepostingTheAction() async {
        let bench = VoiceBench()
        bench.oversized = [4]
        bench.enqueue("observe")
        bench.enqueue("inspect")
        bench.open()
        bench.done()
        bench.input(1)
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.map(\.0), ["observe", "inspect", "open"])
        XCTAssertNotEqual(bench.requests.first?.chain, bench.requests.last?.chain)
        XCTAssertLessThan(bench.requests.last?.input.count ?? 99, 4)
    }

    func testSteeringCannotSupplyItsOwnViewOrUseAStalePicture() async {
        let bench = VoiceBench()
        bench.enqueue("steer", #"{"direction":"U"}"#)
        bench.enqueue("inspect")
        bench.pictures = [
            .init(
                data: Data([0]), mimeType: "image/jpeg",
                view: .init(id: UUID().uuidString, app: "Browser", window: 23))
        ]
        bench.enqueue("steer", #"{"direction":"L","view":"00000000-0000-0000-0000-000000000001"}"#)
        bench.enqueue("steer", #"{"direction":"D"}"#)
        bench.enqueue("voice_reply", #"{"kind":"blocked","text":"No target"}"#)
        bench.input(1)
        await bench.expect(1, .failed("No target"))
        XCTAssertEqual(bench.calls.map(\.0), ["inspect"])
        bench.enqueue("steer", #"{"direction":"L"}"#)
        bench.input(2, draft: true, utterance: 3)
        await bench.wait { bench.events.isEmpty }
        XCTAssertEqual(bench.calls.count, 1)
    }

    func testCompletionDoesNotCarryAcrossUserInstructionsOrRelyOnWords() async {
        let bench = VoiceBench()
        bench.done()
        bench.done()
        bench.blocked()
        bench.input(1)
        await bench.expect(1, .failed("No evidence"))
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
        bench.blocked()
        bench.input(4, "Open a different app")
        await bench.expect(4, .failed("No evidence"))
    }

    func testStaleResponseCannotOperateOrEmitProgressAfterSteerOrStop() async {
        let bench = VoiceBench()
        bench.holdModel = true
        bench.open()
        bench.answer()
        bench.input(1)
        await bench.wait { bench.outgoing != nil }
        bench.input(2, "Just tell me")
        // The old model ignores cancellation. The correction must finish
        // without waiting for it, unlike a native input that has already posted.
        await bench.expect(2, .completed("Hello"))
        XCTAssertEqual(bench.requests.count, 2)
        bench.outgoing?.resume()
        await Task.yield()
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

    @MainActor private final class Person {
        var idle = ComputerUsePresence.quiet
    }

    func testUserInputWaitsThenReobservesAndResumesTheSameTurn() async {
        let person = Person()
        let presence = ComputerUsePresence(idle: { _ in person.idle })
        let bench = VoiceBench(presence: presence)
        bench.holdTool = true
        bench.open()
        bench.open()  // A premature retry must not reach the computer.
        bench.enqueue("observe")
        bench.open()
        bench.done()
        bench.input(1)
        await bench.wait { bench.inTool != nil }
        person.idle = 0
        bench.outcome = .userInput
        bench.inTool?.resume()
        await bench.wait {
            if case .waiting = presence.activity { return true }
            return false
        }
        XCTAssertEqual(bench.replies.last?.event, .waitingForIdle(true))
        XCTAssertEqual(bench.requests.count, 1)
        XCTAssertEqual(bench.calls.map(\.0), ["open"])
        XCTAssertFalse(
            bench.replies.contains {
                switch $0.event {
                case .failed, .completed, .cancelled: return true
                default: return false
                }
            })
        bench.outcome = .returned
        person.idle = ComputerUsePresence.quiet
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.map(\.0), ["open", "observe", "open"])
        XCTAssertTrue(bench.replies.allSatisfy { $0.address == bench.address(1) })
        XCTAssertTrue(bench.replies.contains { $0.event == .waitingForIdle(false) })
        XCTAssertNil(presence.activity)
    }

    func testStoppingWhileBusyPreventsThePendingOpenAfterIdle() async {
        let person = Person()
        person.idle = 0
        let presence = ComputerUsePresence(idle: { _ in person.idle })
        let bench = VoiceBench(presence: presence)
        bench.open()
        bench.input(1)
        await bench.wait {
            if case .waiting = presence.activity { return true }
            return false
        }
        XCTAssertTrue(bench.calls.isEmpty)
        bench.harness.receive(.init(bench.address(1), .stop))
        person.idle = ComputerUsePresence.quiet
        bench.answer()
        bench.input(2, "Just tell me")
        await bench.expect(2, .completed("Hello"))
        XCTAssertTrue(bench.calls.isEmpty)
        XCTAssertNil(presence.activity)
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
        XCTAssertEqual(bench.calls.first?.1["picture"] as? Bool, false)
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

    func testInterruptedActionRequiresANewObservationBeforeMoreWrites() async {
        let bench = VoiceBench()
        bench.open()
        bench.open()
        bench.enqueue("observe")
        bench.open()
        bench.done()
        bench.outcome = .interrupted
        bench.holdModel = true
        bench.input(1)
        await bench.wait { bench.outgoing != nil }
        bench.holdModel = true
        bench.outgoing?.resume()
        await bench.wait { bench.requests.count == 2 }
        bench.outcome = .returned
        bench.outgoing?.resume()
        await bench.expect(1, .completed("Opened"))
        XCTAssertEqual(bench.calls.map(\.0), ["open", "observe", "open"])
        XCTAssertNotEqual(bench.requests.first?.chain, bench.requests.last?.chain)
    }

    func testCommandSequenceRespectsNativePolicyAndDoesNotExecuteCancelledOrDraftUpdates() async {
        let bench = VoiceBench()
        let pair = #"{"updates":[{"id":"m","type":"move","element":"e1"},{"id":"c","type":"click","element":"e1"}]}"#
        bench.enqueue("computer_actions", pair)
        bench.input(1, draft: true, utterance: 1)
        await bench.wait { bench.requests.count == 1 }
        bench.enqueue(
            "computer_actions", #"{"updates":[{"id":"t","type":"text","op":"begin"},{"id":"t","op":"cancelled"}]}"#)
        bench.enqueue("computer_actions", pair)
        bench.done()
        bench.input(2)
        await bench.expect(2, .completed("Opened"))
        XCTAssertEqual(bench.calls.map(\.0), ["act"])
        XCTAssertEqual(bench.calls.first?.1["action"] as? String, "press")
        XCTAssertEqual(bench.calls.first?.1["element"] as? String, "e1")
        XCTAssertTrue(
            bench.requests.last?.input.contains {
                if case .result(_, let text, _) = $0 { return text.contains("[m,c]") }
                return false
            } == true)
    }

    func testCancelledSequenceCannotClaimSuccessFromAnEarlierOpen() async {
        let bench = VoiceBench()
        bench.open()
        bench.enqueue(
            "computer_actions", #"{"updates":[{"id":"t","type":"text","op":"begin"},{"id":"t","op":"cancelled"}]}"#)
        bench.done()
        bench.done()
        bench.blocked()
        bench.input(1)
        await bench.expect(1, .failed("No evidence"))
        XCTAssertEqual(bench.calls.map(\.0), ["open"])
    }

    func testDeclinedAndRejectedNativeActionsFailExplicitly() async {
        let declined = VoiceBench()
        declined.open()
        declined.outcome = .declined
        declined.input(1)
        await declined.expect(1, .cancelled)
        XCTAssertEqual(declined.requests.count, 1)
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

private actor SyntheticMac: VoiceGestureDevice {
    var window: String?
    var operations: [String] = []
    var inputChanged = false
    func changeInput() { inputChanged = true }

    func checkAccess() async throws {}

    func perform(_ tool: String, _ arguments: LocalToolArguments, check: LocalAccessCheck) async throws -> Data {
        try check()
        if inputChanged { throw ActInterruption.takeover }
        operations.append(tool)
        switch tool {
        case "open": window = try arguments.text("target")
        case "observe", "act", "type_text": break
        case "press_key":
            guard arguments.continuousVoice || operations.dropLast().last == "approved" else {
                throw LocalToolError("Approval missing")
            }
        default: throw LocalToolError("Unexpected operation")
        }
        return Data((window ?? "None").utf8)
    }

    func prepare(_ tool: String, _ arguments: LocalToolArguments) async throws -> LocalToolMutation {
        if tool == "computer_commands", arguments.continuousVoice {
            return .init(review: .init(title: "Batch", detail: "Synthetic")) { [self] check in
                try check()
                await recordBatch()
                return Data("Synthetic receipt".utf8)
            }
        }
        guard tool == "confirm" else { throw LocalToolError("Unknown review") }
        return .init(review: .init(title: "Confirm", detail: "Synthetic")) { [self] check in
            try check()
            await self.approve()
            return Data("Approved".utf8)
        }
    }

    func approve() { operations.append("approved") }
    func recordBatch() { operations.append("computer_commands") }
    func voiceGesture(_ args: LocalToolArguments, check: LocalAccessCheck) throws -> LocalToolOutput? {
        try check()
        guard args.continuousVoice else { return nil }
        operations.append("gesture")
        return LocalToolOutput(data: Data())
    }
}

extension DirectVoiceTests {
    func testNativeInputChangeSurvivesTheConnectorBoundary() async throws {
        let device = SyntheticMac()
        let library = ConnectorLibrary(computerUse: device)
        library.activate()
        defer { library.setAccount(nil) }
        let connection = try XCTUnwrap(library.voiceGeneration)
        await device.changeInput()
        let output = try await library.callVoiceTool(
            "open", arguments: ["target": "Calculator"], connection: connection)
        XCTAssertEqual(output.outcome, .userInput)
        let operations = await device.operations
        XCTAssertTrue(operations.isEmpty)
    }

    func testContinuousVoiceIsLocalToTheDevBundle() {
        let dev = "ai.adastralab.openhoot.dev"
        XCTAssertTrue(VoiceHarness.continuousVoice(bundleID: dev, environment: "development"))
        XCTAssertFalse(VoiceHarness.continuousVoice(bundleID: dev, environment: "production"))
        XCTAssertFalse(VoiceHarness.continuousVoice(bundleID: "ai.adastralab.openhoot", environment: "development"))
        XCTAssertFalse(VoiceHarness.continuousVoice(bundleID: nil, environment: nil))
    }

    func testContinuousVoiceExecutesWithoutCreatingAReviewOrApproval() async throws {
        let device = SyntheticMac()
        let library = ConnectorLibrary(computerUse: device)
        library.activate()
        defer { library.setAccount(nil) }
        let computer = try XCTUnwrap(library.computerUse)
        var reviews = 0
        computer.review = { _ in
            reviews += 1
            return .declined(userReply: nil)
        }
        let model = VoiceBench()
        var events = [VoiceResponse.Event]()
        let live = VoiceHarness(
            model: model, computer: library, send: { events.append($0.event) }, invalidate: {}, continuous: true)
        defer { live.end() }
        live.begin("live")
        var questions = 0
        live.ask = { card in
            XCTAssertEqual(card.kind, .question)
            questions += 1
            return "First"
        }
        model.enqueue("ask", #"{"question":"Which window?"}"#)
        model.enqueue("act", #"{"element":"e1","action":"press"}"#)
        model.enqueue("press_key", #"{"key":"return"}"#)
        let id = UUID().uuidString
        model.enqueue("gesture", #"{"view":"\#(id)","action":"click","x":45,"y":60,"summary":"Synthetic"}"#)
        model.enqueue("computer_commands", #"{"view":"\#(id)","batch":1,"updates":"[]"}"#)
        model.done()
        live.receive(.init(model.address(1), .input(text: "Use the sample controls", draft: false, utterance: nil)))
        await model.wait { events.last == .completed("Opened") }
        XCTAssertEqual(questions, 1)
        XCTAssertTrue(model.requests.allSatisfy(\.continuous))
        XCTAssertEqual(reviews, 0)
        let operations = await device.operations
        XCTAssertEqual(operations, ["act", "press_key", "gesture", "computer_commands"])
        let generation = try XCTUnwrap(library.voiceGeneration)
        let confirm = ["summary": "Synthetic check", "key": "return"]
        do {
            _ = try await library.callVoiceTool("confirm", arguments: confirm, connection: generation, continuous: true)
            XCTFail("A direct invocation must not mint an approval")
        } catch is LocalToolError {}
        XCTAssertEqual(reviews, 0)
        let normal = try await library.callVoiceTool("confirm", arguments: confirm, connection: generation)
        XCTAssertEqual(normal.outcome, .declined)
        XCTAssertEqual(reviews, 1)
    }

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
