import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport
import XCTest

@testable import OpenHootApplication

@MainActor
private final class SessionExecutor: TaskExecuting, VoiceExecuting {
    let thread = TaskSession(executor: "codex", id: "persistent-thread")
    private var onSteering: ((String) -> Void)?
    private var waiting: CheckedContinuation<ExecutionResult, Never>?
    private var acknowledgement: CheckedContinuation<TaskSteerOutcome, Never>?
    private var address: String?
    var started: [TaskRecord] = []
    var inputs: [VoiceInput] = []
    var guided: [VoiceInput] = []
    var cancelled: [String] = []
    var openThread = true
    var outcome: TaskSteerOutcome? = .accepted

    var supportsDrafts = true
    func acceptsSpeechPreviews(in session: TaskSession?) -> Bool { supportsDrafts }

    func observeSteering(_ changed: @escaping (String) -> Void) { onSteering = changed }
    func steeringID(for task: TaskRecord) -> String? { address }
    func ready(_ id: String = "turn") {
        address = id
        if let task = started.last { onSteering?(task.id) }
    }

    func run(_ task: TaskRecord, transcript: String, mayDefer: Bool, progress: @escaping (TaskProgress) -> Void)
        async -> ExecutionResult
    {
        XCTFail("A live session cannot start a legacy job")
        return .init(status: .failed, text: "")
    }

    func runVoiceTurn(
        _ task: TaskRecord, input: VoiceInput, tools: VoiceSessionTools, updates: VoiceTurnUpdates?,
        opened: @escaping @MainActor (TaskSession) -> Void,
        progress: @escaping (TaskProgress) -> Void
    ) async -> ExecutionResult {
        XCTAssertNil(waiting, "Two active turns")
        started.append(task)
        inputs.append(input)
        if openThread { opened(thread) }
        progress(.init("Reading"))
        return await withCheckedContinuation { waiting = $0 }
    }

    func steerVoiceTurn(_ task: TaskRecord, steeringID: String, input: VoiceInput) async -> TaskSteerOutcome {
        XCTAssertEqual(steeringID, address)
        XCTAssertNil(acknowledgement, "Two concurrent steering writes")
        guided.append(input)
        if let outcome { return outcome }
        return await withCheckedContinuation { acknowledgement = $0 }
    }

    func acknowledge(_ accepted: TaskSteerOutcome = .accepted) {
        acknowledgement?.resume(returning: accepted)
        acknowledgement = nil
    }

    func finish(_ text: String = "Done", status: ExecutionResult.Status = .done) {
        address = nil
        if let task = started.last { onSteering?(task.id) }
        var result = ExecutionResult(status: status, text: text)
        if openThread { result.session = thread }
        waiting?.resume(returning: result)
        waiting = nil
    }

    func cancel(_ id: String) {
        cancelled.append(id)
        acknowledge(.unconfirmed)
        finish(status: .cancelled)
    }

    func shutdown() async {
        acknowledge(.unconfirmed)
        finish(status: .cancelled)
    }
}

@MainActor
final class VoiceSessionTests: XCTestCase {
    @MainActor
    private final class Conversation {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let runner = SessionExecutor()
        let owner = UUID()
        let observer = UUID()
        let events = CoreEventLog()
        let observations = CoreEventLog()
        var streams: [TestStream] = []
        var core: CoreEngine!
        var stream: TestStream { streams.last! }

        init() throws {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            core = try CoreEngine(
                config: Configuration(environment: ["OPENHOOT_HOME": home.path]),
                detection: { _ in
                    XCTFail("There is no voice intent router")
                    return []
                }, executor: runner, voiceExecutor: runner,
                streamFactory: { [unowned self] in
                    let stream = TestStream()
                    streams.append(stream)
                    return stream
                })
            core.connect(id: owner, send: events.append)
            core.connect(id: observer, send: observations.append)
            send(.voiceSessionStart(id: "live", captureID: "mic"))
        }

        func send(_ message: AppMessage, by client: UUID? = nil) {
            core.message(id: client ?? owner, data: Data(message.json.utf8))
        }

        func partial(_ text: String, ms: Double) {
            stream.activity?(true)
            stream.onTokens([.init(text: text, isFinal: false, startMS: 0, endMS: ms)])
        }

        func say(_ text: String) {
            stream.emit(text)
            stream.emit("<end>")
        }

        func close() async throws {
            await core.shutdown()
            try FileManager.default.removeItem(at: home)
        }
    }

    func testControlIsExplicitOwnerBoundAndExpiresWithTheSessionOrConnector() async throws {
        let s = try Conversation()
        s.say("Open a window")
        try await until { s.runner.started.count == 1 }
        let tools = try XCTUnwrap(s.core.voiceSession?.tools)
        let connection = UUID()
        let decision = Task { await tools.authorize(tool: "open", connection: connection) }
        try await until { s.core.state.voiceSession?.controlRequest != nil }
        let request = try XCTUnwrap(s.core.state.voiceSession?.controlRequest)
        let approval = AppMessage.voiceSessionControl(id: "live", requestID: request.id, allow: true)
        s.send(approval, by: s.observer)
        s.send(.voiceSessionControl(id: "live", requestID: UUID(), allow: true))
        XCTAssertEqual(s.core.state.voiceSession?.controlRequest, request)
        XCTAssertNil(tools.granted)
        s.send(approval)
        let allowed = await decision.value
        XCTAssertTrue(allowed)
        XCTAssertEqual(s.core.state.voiceSession?.controlAllowed, true)
        let next = await tools.authorize(tool: "act", connection: connection)
        XCTAssertTrue(next)
        XCTAssertNil(tools.request)
        let changed = Task { await tools.authorize(tool: "act", connection: UUID()) }
        try await until { tools.request != nil }
        s.send(approval)
        XCTAssertNotNil(tools.request)
        s.stream.activity?(true)
        let obsolete = await changed.value
        XCTAssertFalse(obsolete)
        XCTAssertNil(tools.request)
        XCTAssertNil(tools.granted)
        s.send(.voiceSessionEnd(id: "live"))
        let closed = await tools.authorize(tool: "act", connection: connection)
        XCTAssertFalse(closed)
        try await s.close()
    }

    func testControlDenialSuppressesRepeatedRequestsUntilAnotherUserInput() async throws {
        let s = try Conversation()
        s.say("Open a window")
        try await until { s.runner.started.count == 1 }
        let tools = try XCTUnwrap(s.core.voiceSession?.tools)
        let connection = UUID()
        let pending = Task { await tools.authorize(tool: "open", connection: connection) }
        try await until { tools.request != nil }
        let request = try XCTUnwrap(tools.request)
        s.send(.voiceSessionControl(id: "live", requestID: request.id, allow: false))
        let allowed = await pending.value
        XCTAssertFalse(allowed)
        let repeatRequest = await tools.authorize(tool: "act", connection: connection)
        XCTAssertFalse(repeatRequest)
        XCTAssertNil(tools.request)
        s.runner.ready()
        s.say("One more change")
        try await until { s.core.state.voiceSession?.pending == 0 }
        let fresh = Task { await tools.authorize(tool: "act", connection: connection) }
        try await until { tools.request != nil }
        XCTAssertNotEqual(tools.request?.id, request.id)
        s.send(.voiceSessionEnd(id: "live"))
        let result = await fresh.value
        XCTAssertFalse(result)
        try await s.close()
    }

    func testEveryUtteranceGoesToOneModelInOrderEvenWhileStarting() async throws {
        let s = try Conversation()
        XCTAssertEqual(s.core.capture, "on")
        XCTAssertNil(s.core.state.voicePending)
        s.stream.activity?(true)
        XCTAssertEqual(s.core.state.voicePending, true)
        s.stream.onTokens([.init(text: "停止", isFinal: false)])
        XCTAssertTrue(s.runner.started.isEmpty)
        XCTAssertTrue(s.observations.typed("dictation").isEmpty)
        s.say("点击第二项。")
        s.say("改成第三项")
        s.say("停。")
        s.say("说说为什么这一步要停。")
        try await until { s.runner.started.count == 1 }
        XCTAssertEqual(s.runner.inputs.map(\.text), ["点击第二项。"])
        XCTAssertEqual(s.core.state.voiceSession?.pending, 3)
        s.runner.outcome = nil
        s.runner.ready()
        try await until { s.runner.guided.count == 1 }
        XCTAssertEqual(s.core.state.voicePending, true)
        s.runner.outcome = .accepted
        s.runner.acknowledge()
        try await until { s.core.state.voiceSession?.pending == 0 }
        XCTAssertEqual(s.runner.guided.map(\.text), ["改成第三项", "停。", "说说为什么这一步要停。"])
        XCTAssertEqual(s.runner.guided.map(\.revision), [2, 3, 4])
        XCTAssertEqual(s.runner.started.count, 1)
        XCTAssertTrue(s.runner.cancelled.isEmpty)
        XCTAssertNil(s.core.state.voicePending)
        XCTAssertEqual(s.core.ledger.tasks.count, 1)
        s.runner.finish()
        try await until { s.core.ledger.tasks.first?.status == "done" }
        XCTAssertEqual(s.core.capture, "on")
        XCTAssertFalse(s.stream.closed)
        try await s.close()
    }

    func testTurnBoundaryResumesOneConversationAndNeverForksASecondCard() async throws {
        let s = try Conversation()
        s.say("Read these changes")
        try await until { s.runner.started.count == 1 }
        s.say("Then summarize")
        XCTAssertEqual(s.core.state.voiceSession?.pending, 1)
        s.runner.finish("ASK: A literal example and no new job")
        try await until { s.runner.started.count == 2 }
        XCTAssertEqual(s.runner.started.map(\.revision), [1, 2])
        XCTAssertEqual(s.runner.started.last?.session, s.runner.thread)
        XCTAssertEqual(s.runner.started.first?.id, s.runner.started.last?.id)
        s.runner.finish()
        try await until { s.core.state.voiceSession?.working == false }
        let id = try XCTUnwrap(s.core.state.voiceSession?.taskID)
        s.send(.recordDelete(id: id))
        XCTAssertNotNil(s.core.ledger.task(id))
        s.send(.taskOpenSession(id: id))
        XCTAssertEqual(s.events.typed("task.session.opened").count, 1)
        s.say("接着做")
        try await until { s.runner.started.count == 3 }
        XCTAssertEqual(s.runner.started.last?.session, s.runner.thread)
        XCTAssertEqual(s.runner.started.last?.id, id)
        XCTAssertEqual(s.core.ledger.tasks.count, 1)
        XCTAssertTrue(s.core.ledger.history.isEmpty)
        try await s.close()
    }

    func testMutedOwnerCanDictateWithoutSteeringOrReplacingTheConversation() async throws {
        for done in [false, true] {
            let s = try Conversation()
            let mic = s.stream
            s.say("Keep working on my slides")
            try await until { s.runner.started.count == 1 }
            s.runner.ready()
            let taskID = try XCTUnwrap(s.core.state.voiceSession?.taskID)
            // Ordinary controls cannot take over a listening session, even from its owner.
            s.send(.dictationStart(id: "early"))
            s.send(.dictationDiscard)
            s.send(.captureStop)
            XCTAssertTrue(s.core.state.isCapturing)
            XCTAssertTrue(s.stream === mic)
            s.send(
                done
                    ? .voiceSessionFinish(id: "live", captureID: "mic")
                    : .voiceSessionMute(id: "live", captureID: "mic"))
            try await until { s.core.state.voiceSession?.muted == true && s.core.capture == "off" }

            s.send(.dictationStart(id: "other"), by: s.observer)
            XCTAssertNil(s.core.pendingStart)
            s.send(.dictationStart(id: "local"))
            s.send(.dictationDiscard, by: s.observer)
            try await until { s.streams.count == 2 && s.core.state.isCapturing }
            s.send(.captureStop, by: s.observer)
            s.send(.voiceSessionStart(id: "live", captureID: "busy"))
            XCTAssertEqual(s.core.state.voiceSession?.muted, true)
            XCTAssertTrue(s.core.state.isCapturing)
            XCTAssertEqual(s.streams.count, 2)
            s.core.audio(id: s.owner, data: Data(count: 320))
            XCTAssertEqual(s.stream.bytes, 320)
            XCTAssertEqual(mic.bytes, 0)
            s.say("Dictated locally")
            s.send(.captureStop)
            try await until { s.core.capture == "off" }
            let result = try XCTUnwrap(s.events.typed("dictation").last?["dictation"] as? [String: Any])
            XCTAssertEqual(result["id"] as? String, "local")
            XCTAssertEqual(result["ended"] as? Bool, true)
            XCTAssertTrue((result["text"] as? String)?.contains("Dictated locally") == true)
            XCTAssertTrue(s.observations.typed("dictation").isEmpty)
            XCTAssertTrue(s.runner.guided.isEmpty)
            XCTAssertEqual(s.core.state.voiceSession?.taskID, taskID)
            XCTAssertEqual(s.core.state.voiceSession?.muted, true)
            s.send(.voiceSessionStart(id: "live", captureID: "again"))
            s.say("Make slide two shorter")
            try await until { s.runner.guided.count == 1 }
            XCTAssertEqual(s.runner.guided.first?.text, "Make slide two shorter")
            XCTAssertEqual(s.runner.started.count, 1)
            XCTAssertTrue(s.runner.cancelled.isEmpty)
            try await s.close()
        }
    }

    func testSecondPressDiscardsOnlyLocalDictationAndResumesTheMutedThread() async throws {
        for pending in [true, false] {
            let s = try Conversation()
            s.send(.voiceSessionMute(id: "live", captureID: "mic"))
            try await until { s.core.capture == "off" }
            s.send(.dictationStart(id: "provisional"))
            var old: TestStream?
            if !pending {
                try await until { s.streams.count == 2 }
                old = s.stream
                s.stream.emit("Private words")
            }
            s.send(.dictationDiscard)
            s.send(.voiceSessionStart(id: "live", captureID: "second"))
            old?.emit("<end>")
            XCTAssertEqual(s.core.state.voiceSession?.captureID, "second")
            XCTAssertEqual(s.streams.count, pending ? 2 : 3)
            s.say("Find the report")
            try await until { s.runner.inputs.count == 1 }
            XCTAssertEqual(s.runner.inputs.first?.text, "Find the report")
            XCTAssertTrue(s.runner.guided.isEmpty)
            XCTAssertEqual(s.core.state.voiceSession?.id, "live")
            try await s.close()
        }
    }

    func testEndingVoiceWhileDictationIsQueuedOrRunningKeepsItsOutputPrivate() async throws {
        for queued in [true, false] {
            let s = try Conversation()
            s.send(.voiceSessionMute(id: "live", captureID: "mic"))
            try await until { s.core.capture == "off" }
            s.send(.dictationStart(id: "local"))
            if !queued { try await until { s.streams.count == 2 } }
            s.send(.voiceSessionEnd(id: "live"))
            try await until { s.streams.count == 2 && s.core.state.isCapturing }
            XCTAssertNil(s.core.state.voiceSession)
            s.stream.emit("Local only")
            s.send(.captureStop)
            try await until { s.core.capture == "off" }
            let final = try XCTUnwrap(s.events.typed("dictation").last?["dictation"] as? [String: Any])
            XCTAssertEqual(final["id"] as? String, "local")
            XCTAssertTrue((final["text"] as? String)?.contains("Local only") == true)
            XCTAssertTrue(s.observations.typed("dictation").isEmpty)
            XCTAssertTrue(s.runner.inputs.isEmpty)
            try await s.close()
        }
    }

    func testCancellingDictationDoesNotUnmuteOrEndTheVoiceSession() async throws {
        let s = try Conversation()
        s.send(.voiceSessionMute(id: "live", captureID: "mic"))
        try await until { s.core.capture == "off" }
        s.send(.dictationStart(id: "to-cancel"))
        try await until { s.streams.count == 2 }
        s.stream.emit("Never deliver this")
        s.send(.dictationDiscard)
        try await until { s.core.capture == "off" }
        XCTAssertTrue(s.stream.closed)
        XCTAssertEqual(s.core.state.voiceSession?.muted, true)
        XCTAssertEqual(s.core.state.voiceSession?.id, "live")
        XCTAssertTrue(s.runner.inputs.isEmpty)
        try await s.close()
    }

    func testMuteDropsOnlyOpenDraftAndRejectsOldAudioFramesAndForeignControls() async throws {
        let s = try Conversation()
        let first = s.stream
        s.say("Find the file")
        try await until { s.runner.started.count == 1 }
        s.runner.ready()
        first.emit("never send")
        let mute = AppMessage.voiceSessionMute(id: "live", captureID: "mic")
        s.send(mute, by: s.observer)
        s.send(.voiceSessionEnd(id: "live"), by: s.observer)
        s.send(.voiceSessionText(id: "live", requestID: UUID(), text: "foreign"), by: s.observer)
        s.send(.captureStop, by: s.observer)
        XCTAssertFalse(first.closed)
        s.send(mute)
        XCTAssertTrue(first.closed)
        XCTAssertEqual(s.core.state.voiceSession?.muted, true)
        first.emit("<end>")
        s.core.audio(id: s.owner, data: Data(count: 320))
        XCTAssertEqual(first.bytes, 0)
        let key = UUID()
        s.send(.voiceSessionText(id: "live", requestID: key, text: "Only a draft"))
        s.send(.voiceSessionText(id: "live", requestID: key, text: "Duplicate"))
        try await until { s.runner.guided.count == 1 }
        XCTAssertEqual(s.runner.guided.first?.text, "Only a draft")
        XCTAssertTrue(s.runner.guided.first?.frames.isEmpty == true)
        try await until { s.core.capture == "off" }
        s.send(.voiceSessionStart(id: "live", captureID: "mic"))
        XCTAssertEqual(s.streams.count, 1)
        s.send(.voiceSessionStart(id: "live", captureID: "new"))
        s.send(mute)
        s.send(
            .voiceSessionFrame(
                captureID: "mic", sequence: 10, capturedAt: nowMS(), screen: Self.screen, image: Self.jpeg(7)))
        s.say("Now show me")
        try await until { s.runner.guided.count == 2 }
        XCTAssertEqual(s.runner.guided.last?.text, "Now show me")
        XCTAssertTrue(s.runner.guided.last?.frames.isEmpty == true)
        XCTAssertEqual(s.core.state.voiceSession?.captureID, "new")
        XCTAssertEqual(s.streams.count, 2)
        XCTAssertTrue(s.runner.cancelled.isEmpty)
        try await s.close()
    }

    func testDisconnectEndAndFailureStopWorkDropDraftAndDoNotReopen() async throws {
        for outcome in 0...2 {
            let s = try Conversation()
            s.say("Draft")
            try await until { s.runner.started.count == 1 }
            s.runner.outcome = nil
            s.runner.ready()
            s.say("Queued instruction")
            try await until { s.runner.guided.count == 1 }
            s.stream.emit("partial")
            switch outcome {
            case 0: s.core.disconnect(id: s.owner)
            case 1: s.send(.voiceSessionEnd(id: "live"))
            default:
                s.stream.onFailure(.init(active: .init("speech.local_failed", text: "lost input")))
            }
            s.stream.emit("<end>")
            XCTAssertTrue(s.stream.closed)
            XCTAssertNil(s.core.state.voiceSession)
            try await until { s.core.capture == "off" && s.core.retiringVoice == nil }
            XCTAssertEqual(s.runner.started.count, 1)
            XCTAssertEqual(s.runner.guided.count, 1)
            XCTAssertEqual(s.runner.cancelled.count, 1)
            XCTAssertFalse(s.core.wakeups.suspended)
            try await s.close()
        }
    }

    func testHoldGroupsEndpointsAndPartialAloneNeverExecutes() async throws {
        let s = try Conversation()
        s.stream.onTokens([.init(text: "click", isFinal: false), .init(text: "<fin>", isFinal: true)])
        XCTAssertTrue(s.core.ledger.tasks.isEmpty)
        s.send(.voiceSessionHold(captureID: "mic", held: true))
        s.stream.onTokens(["First", "<end>", "Second", "<end>"].map { .init(text: $0, isFinal: true) })
        XCTAssertTrue(s.core.ledger.tasks.isEmpty)
        s.send(.voiceSessionHold(captureID: "mic", held: false))
        try await until { s.runner.inputs.count == 1 }
        XCTAssertEqual(s.runner.inputs.first?.text, "First\nSecond")
        XCTAssertEqual(s.core.state.voiceSession?.speaking, false)
        XCTAssertEqual(s.core.capture, "on")
        try await s.close()
    }

    func testUnconfirmedInputNeverReplaysAndAnUnsentMessageWaitsForTheNextTurn() async throws {
        for outcome in [TaskSteerOutcome.unconfirmed, .rejected, .unavailable] {
            let s = try Conversation()
            s.say("First")
            try await until { s.runner.started.count == 1 }
            s.runner.ready()
            s.runner.outcome = outcome
            s.say("Second")
            try await until { s.runner.guided.count == 1 }
            if outcome == .unavailable {
                XCTAssertEqual(s.core.state.voiceSession?.pending, 1)
            } else {
                XCTAssertEqual(s.core.state.voiceSession?.pending, 0)
                XCTAssertEqual(
                    s.core.state.voiceSession?.notice, outcome == .rejected ? .deliveryRejected : .deliveryUnknown)
            }
            s.runner.finish()
            try await until { s.core.ledger.tasks.first?.revision == 2 || s.core.state.voiceSession?.working == false }
            if outcome == .unavailable { try await until { s.runner.started.count == 2 } }
            XCTAssertEqual(s.runner.started.count, outcome == .unavailable ? 2 : 1)
            XCTAssertEqual(s.runner.guided.count, 1)
            try await s.close()
        }
    }

    func testMissingThreadFailsClosedAndCannotSendQueuedRequestsAsNewWork() async throws {
        let s = try Conversation()
        s.runner.openThread = false
        s.say("Find it")
        try await until { s.runner.started.count == 1 }
        s.say("Send it")
        s.runner.finish("Could not open", status: .failed)
        try await until { s.core.state.voiceSession?.muted == true }
        XCTAssertEqual(s.core.state.voiceSession?.notice, .conversationLost)
        s.send(.voiceSessionText(id: "live", requestID: UUID(), text: "Try again"))
        s.send(.voiceSessionStart(id: "live", captureID: "another"))
        XCTAssertEqual(s.runner.started.count, 1)
        XCTAssertEqual(s.streams.count, 1)
        XCTAssertEqual(s.core.state.voiceSession?.pending, 0)
        try await s.close()
    }

    func testStopBeforeThreadOpensDoesNotRelaunchOrLeaveAnOrphanMicrophone() async throws {
        let s = try Conversation()
        s.runner.openThread = false
        s.say("Look up the address")
        try await until { s.runner.started.count == 1 }
        let id = try XCTUnwrap(s.runner.started.first?.id)
        s.send(.taskCancel(id: id))
        try await until { s.core.state.voiceSession?.muted == true }
        XCTAssertEqual(s.core.state.voiceSession?.notice, .conversationLost)
        s.send(.voiceSessionText(id: "live", requestID: UUID(), text: "Keep going"))
        XCTAssertEqual(s.runner.started.count, 1)
        try await s.close()
    }

    func testStopIsImmediateEvenWhenASecondMessageIsWaiting() async throws {
        let s = try Conversation()
        s.say("Look up the address")
        try await until { s.runner.started.count == 1 }
        let id = try XCTUnwrap(s.runner.started.first?.id)
        s.say("Then check the price")
        s.send(.taskCancel(id: id), by: s.observer)
        XCTAssertTrue(s.runner.cancelled.isEmpty)
        s.send(.taskCancel(id: id))
        XCTAssertEqual(s.runner.cancelled, [id])
        s.say("What did you find?")
        try await until { s.runner.started.count == 2 }
        XCTAssertEqual(s.runner.inputs.map(\.text), ["Look up the address", "What did you find?"])
        XCTAssertEqual(s.runner.started.last?.session, s.runner.thread)
        XCTAssertEqual(s.core.capture, "on")
        try await s.close()
    }

    private static let screen = TaskScreen(app: "Editor", bundleID: "demo", window: "A", focused: nil, selection: nil)
    private static func jpeg(_ i: UInt8) -> Data { Data([255, 216, 255, i, 255, 217]) }

    func testMuteAndWindowChangesRevokePicturesAlreadyHandedToAStartingCLI() async throws {
        let s = try Conversation()
        s.send(
            .voiceSessionFrame(
                captureID: "mic", sequence: 1, capturedAt: nowMS(), screen: Self.screen, image: Self.jpeg(1)))
        s.say("Check")
        try await until { s.runner.started.count == 1 }
        let first = try XCTUnwrap(s.runner.inputs.first?.frameAccess)
        XCTAssertTrue(first.valid)
        var second = Self.screen
        second.window = "B"
        s.send(
            .voiceSessionFrame(captureID: "mic", sequence: 2, capturedAt: nowMS(), screen: second, image: Self.jpeg(2)))
        XCTAssertFalse(first.valid)
        s.runner.ready()
        s.say("Check this one too")
        try await until { s.runner.guided.count == 1 }
        let changed = try XCTUnwrap(s.runner.guided.first?.frameAccess)
        XCTAssertTrue(changed.valid)
        s.send(.voiceSessionMute(id: "live", captureID: "mic"))
        XCTAssertFalse(changed.valid)
        try await s.close()
    }

    func testFrameLimitAgeConsentClearDeduplicationAndWindowBoundaries() async throws {
        let s = try Conversation()
        func show(_ sequence: Int, _ value: UInt8, _ screen: TaskScreen? = Self.screen, age: Double = 0) {
            s.send(
                .voiceSessionFrame(
                    captureID: "mic", sequence: sequence, capturedAt: nowMS() - age,
                    screen: screen, image: screen == nil ? nil : Self.jpeg(value)))
        }
        for index in 1...4 { show(index, UInt8(index)) }
        show(5, 4)
        s.say("What just changed?")
        try await until { s.runner.started.count == 1 }
        XCTAssertEqual(s.runner.inputs.first?.frames.compactMap(\.image), [2, 3, 4].map { Self.jpeg($0) })
        XCTAssertNil(s.runner.started.first?.screen)
        s.runner.ready()
        var next = Self.screen
        next.window = "B"
        show(6, 5, next)
        s.say("Now?")
        try await until { s.runner.guided.count == 1 }
        XCTAssertEqual(s.runner.guided.first?.frames.compactMap(\.image), [Self.jpeg(5)])
        show(7, 1, nil)
        show(6, 6)
        s.say("Keep going")
        try await until { s.runner.guided.count == 2 }
        XCTAssertEqual(s.runner.guided.last?.frames.count, 0)
        show(8, 7, age: 6_000)
        s.say("Check once more")
        try await until { s.runner.guided.count == 3 }
        XCTAssertEqual(s.runner.guided.last?.frames.count, 0)
        XCTAssertTrue(s.observations.typed("capture.screen").isEmpty)
        try await s.close()
    }

    func testSpeechProjectionAgreesTwiceUsesTheAudioClockAndDoesNotCompleteEnglishWords() {
        var p = SpeechProjection()
        XCTAssertNil(p.observe("Open Chrome", through: 560))
        XCTAssertNil(p.observe("Open Chrome now", through: 500))
        XCTAssertEqual(p.observe("Open Chromium now", through: 1040), "Open")
        XCTAssertNil(p.observe("Open Chromium now please", through: 1520))
        XCTAssertEqual(p.observe("Open Chromium now please go", through: 2480), "Open Chromium now please")
        XCTAssertNil(p.observe("Open Chromium now please go", through: 2480))
        XCTAssertNil(p.observe("Read the current window", through: 3000))
        XCTAssertEqual(p.observe("Read the current window again", through: 3480), "Read the current window")
        XCTAssertNil(p.observe("Read the current window again", through: .nan))
    }

    func testSpeechStartsBeforeTheEndpointAndOnlyTheFinalWordsEnterTheTask() async throws {
        let s = try Conversation()
        s.partial("请查看当前窗口", ms: 560)
        XCTAssertTrue(s.core.ledger.tasks.isEmpty)
        s.partial("请查看当前窗口的照片", ms: 1040)
        try await until { s.runner.inputs.count == 1 }
        XCTAssertEqual(s.runner.inputs.first?.stage, .preview(1))
        XCTAssertEqual(s.runner.inputs.first?.text, "请查看当前窗口")
        XCTAssertEqual(s.core.state.voiceSession?.preparingRevision, 1)
        XCTAssertTrue(s.core.ledger.tasks.isEmpty)
        XCTAssertTrue(try s.core.taskRepository.loadTasks().isEmpty)
        let id = try XCTUnwrap(s.core.state.voiceSession?.taskID)
        s.runner.ready()
        s.partial("请查看当前窗口的照片和备注", ms: 2600)
        s.partial("请查看当前窗口的照片和备注中第二张", ms: 4100)
        try await until { !s.runner.guided.isEmpty }
        s.say("请查看当前窗口的照片和备注，看第二张。")
        try await until { s.runner.guided.last?.stage == .settled(1) && s.core.state.voiceSession?.pending == 0 }
        XCTAssertNil(s.core.state.voiceSession?.preparingRevision)
        XCTAssertEqual(s.runner.guided.filter { !$0.stage.isPreview }.count, 1)
        XCTAssertEqual(s.runner.started.count, 1)
        XCTAssertEqual(s.core.ledger.tasks.map(\.id), [id])
        let card = try XCTUnwrap(s.core.ledger.task(id))
        XCTAssertEqual(card.title, "请查看当前窗口的照片和备注，看第二张。")
        XCTAssertEqual(card.instruction, card.title)
        XCTAssertEqual(card.quotes, [card.title])
        s.runner.finish()
        try await until { s.core.state.voiceSession?.working == false }
        try await s.close()
    }

    func testInFlightPreviewIsNeverOverwrittenButUnsentSnapshotsAreCoalesced() async throws {
        let s = try Conversation()
        s.say("Inspect")
        try await until { s.runner.inputs.count == 1 }
        s.runner.outcome = nil
        s.runner.ready()
        s.partial("先帮我看看", ms: 600)
        s.partial("先帮我看看第二个窗口", ms: 1100)
        try await until { s.runner.guided.count == 1 }
        s.partial("先帮我看看第二个窗口里面的消息", ms: 2500)
        s.partial("先帮我看看第二个窗口里面的消息，先别发", ms: 3900)
        XCTAssertEqual(s.core.state.voiceSession?.pending, 2)
        s.say("先别发，改成第三个窗口")
        XCTAssertEqual(s.core.state.voiceSession?.pending, 2)
        XCTAssertEqual(s.runner.guided.count, 1)
        s.runner.outcome = .accepted
        s.runner.acknowledge()
        try await until { s.core.state.voiceSession?.pending == 0 }
        XCTAssertEqual(s.runner.guided.map(\.stage), [.preview(2), .settled(2)])
        XCTAssertEqual(s.core.ledger.tasks.first?.quotes, ["Inspect", "先别发，改成第三个窗口"])
        try await s.close()
    }

    func testPreparationCanFinishEarlyAndResumeWhileStillSpeakingWithoutPublishingAnAnswer() async throws {
        let s = try Conversation()
        s.partial("请看一下这张", ms: 600)
        s.partial("请看一下这张表里面的时间", ms: 1100)
        try await until { s.runner.started.count == 1 }
        s.runner.finish("Do not publish this draft")
        try await until { s.core.state.voiceSession?.preparingRevision == nil }
        XCTAssertTrue(s.core.ledger.tasks.isEmpty)
        XCTAssertEqual(s.core.state.voiceSession?.working, true)
        s.partial("请看一下这张表里面的时间和地点", ms: 2600)
        try await until { s.runner.started.count == 2 }
        XCTAssertEqual(s.runner.inputs.last?.stage, .preview(1))
        XCTAssertEqual(s.runner.started.last?.session, s.runner.thread)
        s.runner.finish("Still preliminary")
        try await until { s.core.state.voiceSession?.preparingRevision == nil }
        s.say("最后只看地点。")
        try await until { s.runner.started.count == 3 }
        XCTAssertEqual(s.runner.inputs.last?.stage, .settled(1))
        XCTAssertEqual(Set(s.runner.started.map(\.id)).count, 1)
        XCTAssertEqual(Set(s.runner.started.map(\.revision)).count, 1)
        XCTAssertEqual(s.core.ledger.tasks.first?.quotes, ["最后只看地点。"])
        XCTAssertEqual(s.runner.started.last?.session, s.runner.thread)
        s.runner.finish("Final")
        try await until { s.core.ledger.tasks.first?.status == "done" }
        XCTAssertEqual(s.core.ledger.tasks.first?.summary, "Final")
        try await s.close()
    }

    func testNoDraftWhenHeldOrWhenTheExecutorCannotSteer() async throws {
        for held in [true, false] {
            let s = try Conversation()
            s.runner.supportsDrafts = held
            s.send(.voiceSessionHold(captureID: "mic", held: held))
            s.partial("Look at the list", ms: 580)
            s.partial("Look at the list on the left", ms: 1060)
            XCTAssertTrue(s.core.ledger.tasks.isEmpty)
            s.say("Look at the list on the right")
            if held {
                XCTAssertTrue(s.core.ledger.tasks.isEmpty)
                s.send(.voiceSessionHold(captureID: "mic", held: false))
            }
            try await until { s.runner.inputs.count == 1 }
            XCTAssertEqual(s.runner.inputs.first?.stage, .message)
            XCTAssertEqual(s.runner.inputs.first?.text, "Look at the list on the right")
            try await s.close()
        }
    }

    func testPermissionDoesNotLetAnUnfinishedUtteranceTypeOrReuseAnOldRevision() async throws {
        let s = try Conversation()
        s.say("Review the list")
        try await until { s.runner.inputs.count == 1 }
        let tools = try XCTUnwrap(s.core.voiceSession?.tools)
        let connection = UUID()
        let grant = Task { await tools.authorize(tool: "act", connection: connection) }
        try await until { tools.request != nil }
        tools.decide(try XCTUnwrap(tools.request).id, allow: true)
        let approved = await grant.value
        XCTAssertTrue(approved)
        s.runner.ready()
        s.partial("看看第二个选项", ms: 560)
        s.partial("看看第二个选项是干什么的", ms: 1040)
        try await until { s.core.state.voiceSession?.preparingRevision == 2 }
        for (tool, id, revision, allowed) in [
            ("act", connection, 2, true), ("type_text", connection, 2, false), ("act", UUID(), 2, false),
            ("act", connection, 1, false), ("gesture", connection, 2, false),
            ("computer_commands", connection, 2, false),
        ] {
            let action = await tools.authorize(tool: tool, connection: id, draft: revision)
            XCTAssertEqual(action, allowed)
        }
        let unmarked = await tools.authorize(tool: "act", connection: connection)
        XCTAssertFalse(unmarked)
        s.say("改成第一个选项。")
        try await until { s.core.state.voiceSession?.pending == 0 }
        let stale = await tools.authorize(tool: "act", connection: connection, draft: 2)
        XCTAssertFalse(stale)
        let settled = await tools.authorize(tool: "type_text", connection: connection)
        XCTAssertTrue(settled)
        try await s.close()
    }

    func testMuteOrEndWhileWaitingForMoreWordsNeverReopensAProcess() async throws {
        for mute in [true, false] {
            let s = try Conversation()
            s.partial("看看当前的窗口", ms: 580)
            s.partial("看看当前的窗口上方", ms: 1060)
            try await until { s.runner.inputs.count == 1 }
            s.runner.finish("Preliminary")
            try await until { s.core.state.voiceSession?.preparingRevision == nil }
            s.send(mute ? .voiceSessionMute(id: "live", captureID: "mic") : .voiceSessionEnd(id: "live"))
            try await until { s.core.capture == "off" }
            s.say("stale speech")
            XCTAssertEqual(s.runner.inputs.count, 1)
            XCTAssertTrue(s.core.ledger.tasks.isEmpty)
            XCTAssertTrue(s.core.ledger.history.isEmpty)
            XCTAssertTrue(try s.core.taskRepository.loadTasks().isEmpty)
            if mute {
                s.send(.voiceSessionText(id: "live", requestID: UUID(), text: "Start here"))
                try await until { s.runner.inputs.count == 2 }
                XCTAssertEqual(s.runner.started.last?.id, s.runner.started.first?.id)
                XCTAssertEqual(s.runner.started.last?.session, s.runner.thread)
                XCTAssertEqual(s.core.ledger.tasks.first?.quotes, ["Start here"])
            }
            try await s.close()
        }
    }

    func testWithdrawalAndPreparationFailureKeepLastResultInMemoryAndOnDisk() async throws {
        for fail in [true, false] {
            let s = try Conversation()
            s.say("First task")
            try await until { s.runner.started.count == 1 }
            s.runner.finish("Keep this answer")
            try await until { s.core.ledger.tasks.first?.status == "done" }
            let previous = try XCTUnwrap(s.core.ledger.tasks.first)
            let saved = try s.core.taskRepository.loadTasks()
            XCTAssertEqual(saved.first?.summary, "Keep this answer")
            s.partial("Please look", ms: 580)
            s.partial("Please look for", ms: 1060)
            try await until { s.runner.started.count == 2 }
            XCTAssertEqual(s.core.ledger.tasks, [previous])
            XCTAssertEqual(try s.core.taskRepository.loadTasks(), saved)
            if fail {
                s.runner.finish("Cannot prepare", status: .failed)
            } else {
                s.send(.voiceSessionMute(id: "live", captureID: "mic"))
            }
            try await until { s.core.state.voiceSession?.working == false }
            XCTAssertEqual(s.core.ledger.tasks, [previous])
            XCTAssertEqual(try s.core.taskRepository.loadTasks(), saved)
            try await s.close()
        }
    }

    func testMuteDoesNotCancelPreviouslyCommittedWorkForAnUnsentDraft() async throws {
        let s = try Conversation()
        s.say("Read the list")
        try await until { s.runner.inputs.count == 1 }
        s.partial("Read them", ms: 580)
        s.partial("Read them all", ms: 1060)
        XCTAssertEqual(s.core.state.voiceSession?.pending, 1)
        s.send(.voiceSessionMute(id: "live", captureID: "mic"))
        XCTAssertEqual(s.core.state.voiceSession?.pending, 0)
        XCTAssertTrue(s.runner.cancelled.isEmpty)
        s.runner.ready()
        s.runner.finish("Last answer")
        try await until { s.core.ledger.tasks.first?.status == "done" }
        XCTAssertTrue(s.runner.guided.isEmpty)
        try await s.close()
    }

    func testRewrittenPartialWithdrawsNavigationEvenBeforeNextStableTextAndLateAck() async throws {
        let s = try Conversation()
        s.partial("Read these words", ms: 580)
        s.partial("Read these words at the top", ms: 1060)
        try await until { s.core.state.voiceSession?.preparingRevision == 1 && !s.runner.started.isEmpty }
        s.partial("Find something", ms: 1540)
        XCTAssertNil(s.core.state.voiceSession?.preparingRevision)
        XCTAssertEqual(s.core.state.voiceSession?.revision, 1)
        s.runner.ready()
        s.runner.outcome = nil
        s.partial("Find something different", ms: 2020)
        try await until { s.runner.guided.count == 1 }
        s.partial("Look again", ms: 2500)
        s.runner.acknowledge()
        try await until { s.core.state.voiceSession?.pending == 0 }
        XCTAssertNil(s.core.state.voiceSession?.preparingRevision)
        s.runner.outcome = .accepted
        s.partial("Look again on the left", ms: 2980)
        try await until { s.core.state.voiceSession?.preparingRevision == 3 }
        s.say("Look at the last one.")
        try await until { s.core.ledger.tasks.first?.title == "Look at the last one." }
        XCTAssertEqual(s.runner.guided.map(\.stage), [.preview(1), .preview(1), .settled(1)])
        try await s.close()
    }

    func testDeclinedDraftCannotOpenNavigationAndTheEndpointStillWins() async throws {
        for outcome in [TaskSteerOutcome.rejected, .unconfirmed] {
            let s = try Conversation()
            s.partial("Read them", ms: 580)
            s.partial("Read them all please", ms: 1060)
            try await until { s.runner.inputs.count == 1 }
            s.runner.outcome = outcome
            s.runner.ready()
            s.partial("Read them all please starting at the end", ms: 2500)
            try await until { !s.runner.guided.isEmpty && s.core.state.voiceSession?.pending == 0 }
            XCTAssertNil(s.core.state.voiceSession?.preparingRevision)
            XCTAssertFalse(s.core.voiceSession?.tools.canNavigate() == true)
            s.runner.outcome = .accepted
            s.say("Read the first")
            try await until { s.core.ledger.tasks.first?.title == "Read the first" }
            XCTAssertEqual(s.runner.guided.map(\.stage), [.preview(1), .settled(1)])
            try await s.close()
        }
    }

    func testDoneDrainsOnlySuccessfulFinalWordsAndEscCanWithdrawThem() async throws {
        for outcome in ["confirmed", "noBoundary", "failed", "cancel", "draft"] {
            let s = try Conversation()
            let mic = s.stream
            s.partial("Please check", ms: 560)
            mic.holdStop = true
            if outcome != "draft" {
                mic.finalTokens = [["text": "Please check prices", "is_final": true]]
                if outcome != "noBoundary" { mic.finalTokens.append(["text": "<end>", "is_final": true]) }
            }
            if outcome == "failed" {
                mic.stopFailure = .init(active: .init("speech.failed", text: "Unavailable"), allowsPartialResult: true)
            }
            let finish = AppMessage.voiceSessionFinish(id: "live", captureID: "mic")
            s.send(finish, by: s.observer)
            s.send(.voiceSessionFinish(id: "live", captureID: "old"))
            XCTAssertEqual(s.core.capture, "on")
            s.send(finish)
            try await until { mic.stopped }
            XCTAssertTrue(s.runner.inputs.isEmpty)
            if outcome == "cancel" { s.send(.voiceSessionEnd(id: "live")) }
            mic.resumeStop()
            try await until { s.core.capture == "off" }
            if outcome == "confirmed" || outcome == "noBoundary" {
                try await until { s.runner.inputs.count == 1 }
                XCTAssertEqual(s.runner.inputs.first?.text, "Please check prices")
                XCTAssertTrue(s.core.state.voiceSession?.muted == true)
            } else {
                XCTAssertTrue(s.runner.inputs.isEmpty)
            }
            try await s.close()
        }
    }
}
