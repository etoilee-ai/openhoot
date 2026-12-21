import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import XCTest

@testable import OpenHootApplication
@testable import OpenHootKit

/// Drive the actual session through in-memory speech, model and desktop ports.
@MainActor
final class SkydiveSessionTests: XCTestCase {
    private struct Call {
        let session: UUID
        let turn: UUID
        let id: UUID
        let action: SkydiveAction

        func reply(_ outcome: SkydiveOutcome) -> SkydiveRequest {
            .reply(session, command: turn, call: id, result: outcome)
        }
    }

    @MainActor
    private final class Scene {
        enum Failure: Error { case model }
        var speech = TestStream()
        var ended = 0
        var listening = [UInt64]()
        var busy = [UInt64]()
        var calls = [Call]()
        var visualRequests = [SkydiveEvent]()
        var milestones = [String]()
        var comparisons = [(Data, Data)]()
        var control: SkydiveServices.Decide?
        var pictures = [Data]()
        var signals: SkydiveSignals?
        var eyeStream: SkydiveServices.ControlStream?
        var deliveries: [SkydiveEvent.VisualDelivery] = []
        var eyeAnswers: [String] = []
        var results = [String]()
        var failed = [String]()
        var drafts = [(epoch: UInt64, text: String)]()
        var transcripts = [String]()
        var speechMisses = [UInt64]()
        var processed = [UInt64]()
        var responses = [(turn: UUID, text: String)]()
        var summaries = [(turn: UUID, text: String)]()
        var parallel = [SkydiveWorkActivity]()
        var paths = [(id: UUID, update: SkydivePlanProgress)]()
        var guideLoads = [(ticket: UUID, scope: String)]()
        var guides = [UUID: SkydiveGuideRecord]()
        var recognizedTurns = [UUID]()
        var continuations = [UUID]()
        var waits = 0
        var recognized = [String]()
        var models = [String]()
        var failures = [SkydiveEvent.Problem]()
        var plans = [(prompt: String, tools: Data)]()
        var workspacePlans = [(receipt: String, png: Data)]()
        var planReplies = [String]()
        var steering: (@MainActor (String, String?) async throws -> Bool)?
        var beforeReady: (() -> Void)?
        var queuedSteps = [String: SkydiveQueuedStep]()
        var settledInputs = [Bool]()
        var beforeAnswer: (@MainActor () async throws -> Void)?
        var partial: String?
        var starts = 0
        var hasHistory = false
        var hostFailures = [Bool]()
        var primedTools = [Data]()
        var primedEfforts = [SkydiveReasoningEffort]()
        var planEfforts = [SkydiveReasoningEffort]()
        var preparations = [(epoch: UInt64, command: UUID, focus: UUID)]()
        var resets = 0
        func start(
            codexReachable: Bool = true, autoReady: Bool = true, catalog: Data? = nil,
            codexVision: Bool = false, windowLabels: Bool = false,
            effort: SkydiveReasoningEffort = .low, model: String? = nil, memory: Data? = nil, direct: Bool = false
        ) throws -> SkydiveSession {
            var services = SkydiveServices(
                speech: {
                    self.speech = TestStream()
                    self.speech.autoReady = autoReady
                    return self.speech
                },
                release: {},
                beginCodex: { tools, selected in
                    guard codexReachable else { throw SkydiveCodexIssue.connection }
                    self.primedTools.append(tools)
                    self.primedEfforts.append(selected.effort)
                },
                resetCodex: {
                    self.resets += 1
                    self.hasHistory = false
                },
                steer: steering,
                control: eyeStream ?? { instructions, _, view, _ in
                    XCTAssertEqual(instructions, SkydiveVision.instructions)
                    self.pictures.append(view.current)
                    if let old = view.before { self.comparisons.append((old, view.current)) }
                    return self.eyeAnswers.isEmpty
                        ? "Visible area \(view.current.last ?? 0)" : self.eyeAnswers.removeFirst()
                }, decide: control,
                codexPlan: { prompt, tools, selected, host, preview, _ in
                    self.planEfforts.append(selected.effort)
                    self.starts += 1
                    self.plans.append((try prompt(self.hasHistory), tools))
                    self.hasHistory = true
                    self.beforeReady?()
                    preview?(.readyForSpeech)
                    if let partial = self.partial {
                        preview?(.thinking("Comparing visible controls"))
                        preview?(.reply(partial))
                    }
                    // Simulate native app-server RPCs inside one turn. Fixture strings never reach production.
                    while !self.planReplies.isEmpty {
                        let value = self.planReplies.removeFirst()
                        if value.hasPrefix("PROGRESS ") { return .inProgress(String(value.dropFirst(9))) }
                        guard value.hasPrefix("ACTION ") || value.hasPrefix("TOOL ") else {
                            try await self.beforeAnswer?()
                            return .answer(value)
                        }
                        let pieces = value.split(separator: " ", maxSplits: value.hasPrefix("TOOL ") ? 2 : 1)
                        let key = pieces.count == 3 ? String(pieces[1]) : "native-" + UUID().uuidString
                        let object = try XCTUnwrap(
                            JSONSerialization.jsonObject(with: Data(pieces.last!.utf8)) as? [String: Any])
                        let name = try XCTUnwrap(object["tool"] as? String)
                        let args = try JSONSerialization.data(withJSONObject: object["arguments"] as Any)
                        let result = try await host(key, name, args, self.queuedSteps[key] ?? .none)
                        self.hostFailures.append(result.failed)
                        if result.frame != nil {
                            let receipt = try JSONEncoder().encode([
                                "call": key, "tool": name, "observation": result.text,
                            ])
                            self.workspacePlans.append(
                                (String(decoding: receipt, as: UTF8.self), self.pictures.last ?? Data()))
                        } else {
                            self.plans.append((result.text, tools))
                        }
                    }
                    throw Failure.model
                })
            services.signals = signals
            let session = try SkydiveSession(
                id: UUID(), owner: UUID(), services: services,
                catalog: catalog, screenshots: true,
                codexVision: codexVision, windowLabels: windowLabels,
                memory: memory, selection: .init(model: model, effort: effort), directVision: direct,
                send: receive,
                ended: { self.ended += 1 })
            session.start()
            return session
        }

        func say(_ text: String) {
            speech.onTokens([SpeechToken(text: text, isFinal: true), SpeechToken(text: "<end>", isFinal: true)])
        }

        private func receive(_ event: SkydiveEvent) {
            switch event {
            case .listening(_, let epoch): listening.append(epoch)
            case .busy(_, let epoch): busy.append(epoch)
            case .prepareControls(_, let epoch, let command, let focus):
                preparations.append((epoch, command, focus))
            case .visualDecision: visualRequests.append(event)
            case .visualAnswer(_, _, _, _, _, _, _, let delivery?): deliveries.append(delivery)
            case .progress(_, _, let text): milestones.append(text)
            case .perform(let session, let turn, let id, let action):
                calls.append(Call(session: session, turn: turn, id: id, action: action))
            case .result(_, _, let text): results.append(text)
            case .failed(_, _, let text): failed.append(text)
            case .transcribing(_, let epoch, let text): drafts.append((epoch, text))
            case .transcribed(_, _, let text): transcripts.append(text)
            case .inputSettled(_, _, let changed): settledInputs.append(changed)
            case .speechMissed(_, let epoch): speechMisses.append(epoch)
            case .audioProgress(_, let epoch): processed.append(epoch)
            case .response(_, let turn, let text): responses.append((turn, text))
            case .thinking(_, let turn, let text): summaries.append((turn, text))
            case .parallel(_, _, let work): parallel.append(work)
            case .planProgress(_, _, let plan, let update): paths.append((plan, update))
            case .loadGuides(_, _, let ticket, let scope): guideLoads.append((ticket, scope))
            case .saveGuides(_, _, let records):
                for record in records { guides[record.id] = record }
            case .inference(_, _, let model): models.append(model)
            case .began(_, _, _, let previous?): continuations.append(previous)
            case .waitingForSpeech: waits += 1
            case .recognized(_, let turn, let text):
                recognizedTurns.append(turn)
                recognized.append(text)
            case .stopped(_, let reason):
                if let reason { failures.append(reason) }
            default: break
            }
        }

        func action(_ index: Int) async throws -> Call {
            try await until(timeout: 0.5) { self.calls.indices.contains(index) }
            return try XCTUnwrap(calls.dropFirst(index).first)
        }
    }

    private let screenshotCatalog = Data(
        """
        [{"name":"desktop_screenshot","description":"Capture a single PNG",
        "inputSchema":{"type":"object","properties":{"app":{"type":"string"},"output_path":{"type":"string"}}}},
        {"name":"desktop_list_windows","description":"Windows","inputSchema":{"type":"object","properties":{}}}]
        """.utf8)

    private let controlsCatalog = Data(
        """
        [{"name":"desktop_find","description":"Find","inputSchema":{"type":"object","properties":{
            "app":{"type":"string"},"window_id":{"type":"string"},"surface":{"type":"string"},"root":{"type":"string"},
            "role":{"type":"string"},"name":{"type":"string"},"timeout_ms":{"type":"integer"}}}},
         {"name":"desktop_snapshot","description":"Read","inputSchema":{"type":"object","properties":{
            "app":{"type":"string"},"window_id":{"type":"string"},"surface":{"type":"string"},"root":{"type":"string"},
            "compact":{"type":"boolean"},"timeout_ms":{"type":"integer"}}}},
         {"name":"desktop_launch","description":"Launch","inputSchema":{"type":"object","properties":{"app":{"type":"string"}},"required":["app"]}},
         {"name":"desktop_type","description":"Type","inputSchema":{"type":"object","properties":{"text":{"type":"string"},"ref_id":{"type":"string"}},"required":["text","ref_id"]}},
         {"name":"desktop_set_value","description":"Set","inputSchema":{"type":"object","properties":{"value":{"type":"string"},"ref_id":{"type":"string"}},"required":["value","ref_id"]}},
         {"name":"desktop_maximize","description":"Maximize","inputSchema":{"type":"object","properties":{}}},
         {"name":"desktop_press","description":"Press","inputSchema":{"type":"object","properties":{"combo":{"type":"string"}},"required":["combo"]}},
         {"name":"desktop_mouse_click","description":"Click point","inputSchema":{"type":"object","properties":{"xy":{"type":"string"}},"required":["xy"]}},
         {"name":"desktop_click","description":"Click","inputSchema":{"type":"object",
            "properties":{"ref_id":{"type":"string"}},"required":["ref_id"]}}]
        """.utf8)

    private let launchCatalog = Data(
        """
        [{"name":"desktop_launch","description":"Launch","inputSchema":{"type":"object","properties":{
            "app":{"type":"string"},"activate":{"type":"boolean"}},"required":["app"]}},
         {"name":"desktop_snapshot","description":"Read","inputSchema":{"type":"object","properties":{}}}]
        """.utf8)

    func testBareActivationRunsBeforeInferenceAndSharesItsReceiptWithQueuedSpeech() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: launchCatalog)
        defer { session.close(nil) }
        scene.hasHistory = true
        scene.planReplies = ["Ready", "Done"]
        scene.say("请打开画板。")
        let launch = try await scene.action(0)
        XCTAssertTrue(scene.models.isEmpty)
        XCTAssertEqual(launch.action.target, "desktop_launch")
        XCTAssertEqual(launch.action.exactLaunchOnly, true)
        let fields = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(launch.action.arguments)) as? [String: Any])
        XCTAssertEqual(fields["app"] as? String, "画板")
        XCTAssertEqual(fields["activate"] as? Bool, true)
        scene.say("选择第二个文档。")
        session.receive(launch.reply(.verified("Canvas is foreground.")))
        try await until { scene.results.count == 2 }
        XCTAssertEqual(scene.results, ["已打开画板。", "Ready"])
        XCTAssertEqual(scene.calls.count, 1)
        XCTAssertEqual(scene.starts, 1)
        let prompt = try XCTUnwrap(scene.plans.first?.prompt)
        XCTAssertTrue(prompt.contains("desktop_launch"))
        XCTAssertTrue(prompt.contains("选择第二个文档"))
        scene.say("看看内容")
        try await until { scene.results.count == 3 }
        XCTAssertFalse(try XCTUnwrap(scene.plans.last?.prompt).contains("Recent dialogue."))
    }

    func testUnresolvedNameDoesNotClaimSuccessOrBlockOrdinaryPlanning() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: launchCatalog)
        defer { session.close(nil) }
        scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Already visible"]
        scene.say("Open Inspector.")
        let launch = try await scene.action(0)
        XCTAssertEqual(launch.action.exactLaunchOnly, true)
        session.receive(launch.reply(.retryableObservation("No exact application match. Nothing launched.")))
        let read = try await scene.action(1)
        XCTAssertNil(read.action.exactLaunchOnly)
        XCTAssertEqual(read.action.target, "desktop_snapshot")
        XCTAssertTrue(try XCTUnwrap(scene.plans.first?.prompt).contains("Nothing launched."))
        session.receive(read.reply(.verified("Inspector visible")))
        try await until { scene.results == ["Already visible"] }
        XCTAssertEqual(scene.starts, 1)
    }

    func testExplicitStopOrChangeRetiresPendingActivation() async throws {
        for next in ["停止。", "不对，换个应用。"] {
            let scene = Scene()
            let session = try scene.start(catalog: launchCatalog)
            defer { session.close(nil) }
            scene.planReplies = ["Changed"]
            scene.say("Launch Notes")
            let launch = try await scene.action(0)
            scene.say(next)
            try await until { scene.recognized.last == next }
            session.receive(launch.reply(.verified("Notes is foreground.")))
            try await until { !scene.results.isEmpty }
            XCTAssertFalse(scene.results.contains("Opened Notes."))
            XCTAssertEqual(scene.calls.count, 1)
        }
    }

    func testActivationNeverExtractsAPrefixOrActsOnQuotedOrNegatedSpeech() {
        XCTAssertEqual(SkydiveUtterance.activation("Please switch to Desk Pro.")?.app, "Desk Pro")
        for text in [
            "他说打开画板。", "不要打开画板", "打开画板然后发送文件", "不是，打开画板", "打开画板？",
            "Open Desk and share", "Open https://example.org", "Open /tmp/file", "Open Desk, then save",
        ] {
            XCTAssertNil(SkydiveUtterance.activation(text), text)
        }
    }

    func testLivePageReplacesControlsInsideOneTurnAndExpiresOnDesktop() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let id = UUID()
        func update(_ controls: String?) {
            session.receive(
                .context(
                    session.id, epoch: 0,
                    value:
                        .init(id: id, app: "Browser", focus: "group", isBrowser: true, webControls: controls)))
        }
        update("@web1234567890abcdef:e1 button Options")
        scene.planReplies = [
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"web1234567890abcdef:e1"}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@web4567890abcdef123:e2"}}"#,
            "Done",
        ]
        scene.say("Open settings")
        let first = try await scene.action(0)
        XCTAssertTrue(scene.plans.first?.prompt.contains("button Options") == true)
        let args = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(first.action.arguments))
        XCTAssertEqual(args["ref_id"], "@web1234567890abcdef:e1")
        update("@web4567890abcdef123:e2 menuitem Settings")
        session.receive(first.reply(.verified("Opened")))
        let second = try await scene.action(1)
        XCTAssertTrue(scene.plans.last?.prompt.contains("menuitem Settings") == true)
        XCTAssertFalse(scene.plans.last?.prompt.contains("button Options") == true)
        update(nil)
        session.receive(second.reply(.verified("Ready")))
        try await until { scene.results == ["Done"] }
        XCTAssertTrue(scene.plans.last?.prompt.contains("Page controls expired") == true)
        XCTAssertEqual(scene.calls.map(\.action.target), ["desktop_click", "desktop_click"])
    }

    func testContinuousWorkUsesFreshControlsAndSpeechCanStopAnOutstandingOperation() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.say("请边听边整理成摘要。")
        let initial = try await scene.action(0)
        XCTAssertEqual(initial.action.target, "desktop_snapshot")
        let id = try XCTUnwrap(initial.action.continuousID)
        session.receive(initial.reply(.verified("@old:e1 button Add")))
        try await until { scene.results.count == 1 }
        XCTAssertTrue(scene.plans.isEmpty)
        scene.planReplies = [#"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@new:e1"}}"#, "Updated"]
        scene.say("我们讨论了第二季度的预算。")
        let observation = try await scene.action(1)
        XCTAssertEqual(observation.action.continuousID, id)
        session.receive(observation.reply(.verified("@new:e1 button Add")))
        let edit = try await scene.action(2)
        XCTAssertEqual(edit.action.target, "desktop_click")
        XCTAssertEqual(edit.action.continuousID, id)
        XCTAssertTrue(scene.plans[0].prompt.contains("摘要") && scene.plans[0].prompt.contains("预算"))
        XCTAssertTrue(scene.plans[0].prompt.contains("@new:e1") && !scene.plans[0].prompt.contains("@old:e1"))
        session.receive(edit.reply(.verified("ok")))
        let check = try await scene.action(3)
        XCTAssertEqual(check.action.target, "desktop_snapshot")
        session.receive(check.reply(.verified("@edited:e2 row Item")))
        try await until { scene.results.last == "Updated" }
        scene.say("第三季度需要调整。")
        let next = try await scene.action(4)
        XCTAssertEqual(next.action.continuousID, id)
        scene.planReplies = [#"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@later:e3"}}"#]
        session.receive(next.reply(.verified("@later:e3 button Add")))
        let interrupted = try await scene.action(5)
        XCTAssertTrue(scene.plans[2].prompt.contains("预算") && scene.plans[2].prompt.contains("第三季度"))
        XCTAssertFalse(scene.plans[2].prompt.contains("@edited:e2"))
        scene.planReplies = [#"ACTION {"tool":"desktop_launch","arguments":{"app":"浏览器"}}"#, "Opened"]
        scene.say("打开另一个应用是这段讲解中的一句话。")
        scene.say("下一句内容。")
        scene.say("停一下，然后打开浏览器。")
        session.receive(interrupted.reply(.verified("Late")))
        let switched = try await scene.action(6)
        XCTAssertEqual(switched.action.target, "desktop_launch")
        XCTAssertNil(switched.action.continuousID)
        session.receive(switched.reply(.verified("Opened")))
        try await until { scene.results.last == "Opened" }
        XCTAssertTrue(scene.busy.isEmpty)
        XCTAssertEqual(scene.calls.count, 7)
    }

    func testContinuousNarrationKeepsTheCurrentEditAndQueuesTheNextMaterial() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.say("As I speak, organize a timeline")
        let initial = try await scene.action(0)
        session.receive(initial.reply(.verified("Ready")))
        try await until { scene.results.count == 1 }

        scene.planReplies = [
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@new:e1"}}"#, "Updated", "Added",
        ]
        scene.say("First event")
        let read = try await scene.action(1)
        scene.speech.onTokens([.init(text: "Second", isFinal: false)])
        scene.say("Second event")
        session.receive(read.reply(.verified("@new:e1 button Add")))
        let edit = try await scene.action(2)
        XCTAssertEqual(edit.action.target, "desktop_click")
        scene.speech.onTokens([.init(text: "", isFinal: false, isSpeechBegan: true)])
        scene.say("Third event")
        XCTAssertEqual(scene.settledInputs, [false, false])
        session.receive(edit.reply(.verified("ok")))
        let check = try await scene.action(3)
        session.receive(check.reply(.verified("Updated")))
        let next = try await scene.action(4)
        XCTAssertEqual(next.action.continuousID, initial.action.continuousID)
        session.receive(next.reply(.verified("Ready")))
        try await until { scene.results.last == "Added" }
        let prompt = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertTrue(prompt.contains("Second event") && prompt.contains("Third event"))
        XCTAssertTrue(scene.failed.isEmpty)
    }

    func testContinuousWorkDoesNotExecuteNarratedCommandsAfterFocusIsLost() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.say("As I speak, organize a timeline")
        let first = try await scene.action(0)
        session.receive(first.reply(.verified("@old:e1 button Add")))
        try await until { scene.results.count == 1 }
        scene.say("Open Notes")
        let read = try await scene.action(1)
        XCTAssertEqual(read.action.target, "desktop_snapshot")
        scene.say("Open Mail")
        session.receive(read.reply(.blocked("Window changed")))
        try await until { scene.failed == ["Window changed"] }
        XCTAssertTrue(scene.plans.isEmpty)
        XCTAssertEqual(scene.calls.count, 2)
        XCTAssertNil(SkydiveOngoing.interruption("输入“停一下”"))
        XCTAssertNil(SkydiveOngoing.interruption("The conversation should stop here."))
    }

    func testNewEvidenceCarriesWorkAcrossCheckpointsUntilVerified() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog, effort: .high)
        defer { session.close(nil) }
        let read = #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#
        let click = #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@s1:e1"}}"#
        let gaps = (1...6).map { "Waiting on item \($0)" }
        scene.planReplies =
            [click, "PROGRESS Opened"] + gaps.flatMap { [read, "PROGRESS " + $0] }
            + [click, read, "All items visible"]
        scene.say("Review the items in the panel")
        let open = try await scene.action(0)
        session.receive(open.reply(.delivered("Opened panel")))
        for i in 1...7 {
            let call = try await scene.action(i)
            XCTAssertEqual(call.turn, open.turn)
            XCTAssertEqual(call.action.target, "desktop_snapshot")
            session.receive(call.reply(.verified("Item \(i)")))
        }
        try await until { scene.results == ["All items visible"] }
        XCTAssertEqual(scene.starts, 8)
        XCTAssertEqual(scene.planEfforts, Array(repeating: .high, count: 8))
        XCTAssertEqual(scene.summaries.map(\.text), ["Opened"] + gaps)
        XCTAssertEqual(scene.calls.count, 8)
        XCTAssertTrue(scene.plans.contains { $0.prompt.contains("already ran") })
        XCTAssertTrue(scene.milestones.contains("[reassess] Repeated input withheld. Checking another approach."))
        XCTAssertEqual(scene.plans.filter { $0.prompt.contains("Review the items") }.count, 1)
        XCTAssertTrue(scene.failed.isEmpty)
    }

    func testCheckpointReceivesTheMissingResultAndGapWithoutAModelCallToInspect() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let scope = SkydiveScreenContext(id: UUID(), app: "Demo", focus: "group")
        session.receive(.context(session.id, epoch: 0, value: scope))
        scene.planReplies = [
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#,
            "PROGRESS The last section is still collapsed",
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@b:e2"}}"#, "Both sections expanded",
        ]
        scene.say("Expand both sections")
        let first = try await scene.action(0)
        session.receive(first.reply(.delivered("ok")))
        let check = try await scene.action(1)
        XCTAssertEqual(scene.starts, 1)
        XCTAssertEqual(check.action.target, "desktop_snapshot")
        XCTAssertEqual(check.action.focusID, scope.id)
        XCTAssertNotEqual(check.action.prefersWorkspace, true)
        session.receive(check.reply(.verified("@b:e2 button Details")))
        let last = try await scene.action(2)
        XCTAssertEqual(first.turn, last.turn)
        XCTAssertEqual(last.action.target, "desktop_click")
        let continuation = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertTrue(continuation.contains("The last section is still collapsed"))
        XCTAssertTrue(continuation.contains("@b:e2 button Details"))
        session.receive(last.reply(.verified("Expanded")))
        try await until { scene.results == ["Both sections expanded"] }
        XCTAssertEqual(scene.starts, 2)
        XCTAssertEqual(scene.calls.count, 3)
    }

    func testCheckpointDropsAReadThatCrossedFocusAndDoesNotReadAgain() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        func focus(_ app: String) {
            session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: app, focus: "group")))
        }
        focus("Demo")
        scene.planReplies = [
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#, "Premature", "Still premature",
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Checked",
        ]
        scene.say("Expand the panel")
        let first = try await scene.action(0)
        session.receive(first.reply(.delivered("ok")))
        let check = try await scene.action(1)
        focus("Other")
        session.receive(check.reply(.verified("private control")))
        let explicit = try await scene.action(2)
        XCTAssertNil(explicit.action.focusID)
        XCTAssertEqual(scene.starts, 3)
        XCTAssertFalse(scene.plans.contains { $0.prompt.contains("private control") })
        session.receive(explicit.reply(.verified("Expanded")))
        try await until { scene.results == ["Checked"] }
    }

    func testRotatedCheckpointRestoresDispatchedWorkWithoutReplayingTheAction() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        let click = #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#
        let read = #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#
        scene.planReplies = [click, "PROGRESS Stale status @a:e1", click, read, "Panel verified"]
        scene.say("Expand the panel")
        let first = try await scene.action(0)
        scene.hasHistory = false
        session.receive(first.reply(.delivered("Raw desktop output")))
        let check = try await scene.action(1)
        XCTAssertEqual(check.turn, first.turn)
        XCTAssertEqual(check.action.target, "desktop_snapshot")
        let restored = try XCTUnwrap(scene.plans.first { $0.prompt.contains("Finalized user speech") }?.prompt)
        XCTAssertTrue(restored.contains("Expand the panel"))
        XCTAssertTrue(restored.contains("Recent inputs dispatched (effects unverified): desktop_click"))
        XCTAssertTrue(restored.contains("lacks a result observation"))
        XCTAssertFalse(restored.contains("@a:e1"))
        XCTAssertFalse(restored.contains("Raw desktop output"))
        XCTAssertFalse(restored.contains("Stale status"))
        XCTAssertTrue(scene.plans.contains { $0.prompt.contains("already ran") })
        session.receive(check.reply(.verified("Panel expanded")))
        try await until { scene.results == ["Panel verified"] }
        XCTAssertEqual(scene.calls.count, 2)
        XCTAssertTrue(scene.failed.isEmpty)
    }

    func testCheckpointCannotReplayStaleObservationsOrResumeWithoutHistory() async throws {
        let read = #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#
        for loseHistory in [false, true] {
            let scene = Scene()
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            scene.planReplies = [
                read, "PROGRESS Missing", read, "PROGRESS Same", read, "PROGRESS Still missing", "Unreachable",
            ]
            scene.say("Find the selected item")
            let first = try await scene.action(0)
            scene.hasHistory = !loseHistory
            session.receive(first.reply(.verified("@s1:e1 row Item")))
            if !loseHistory {
                let second = try await scene.action(1)
                session.receive(second.reply(.verified("@s2:e3 row Item")))
                let third = try await scene.action(2)
                XCTAssertTrue(try XCTUnwrap(scene.plans.last).prompt.contains("different way"))
                session.receive(third.reply(.verified("@s3:e7 row Item")))
            }
            try await until { scene.failed.count == 1 }
            XCTAssertEqual(scene.failed, [loseHistory ? "Missing" : "Still missing"])
            XCTAssertEqual(scene.starts, loseHistory ? 2 : 3)
            XCTAssertTrue(scene.results.isEmpty)
        }
    }

    func testUnchangedStateAndANarrativePauseCanBothRecoverWithinOneRequest() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        let read = #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#
        let request = "Expand the two sections"
        scene.planReplies = [
            read, "PROGRESS First is closed", read, "PROGRESS Still closed",
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@s2:e5"}}"#,
            read, "PROGRESS Second is closed", "PROGRESS Second needs attention",
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@s3:e7"}}"#,
            "Both open", read, "Both verified",
        ]
        scene.say(request)
        let outcomes: [SkydiveOutcome] = [
            .verified("@s1:e2 row First"), .verified("@s2:e5 row First"), .delivered("Dispatched"),
            .verified("@s3:e7 row Second"), .delivered("Dispatched"), .verified("Both expanded"),
        ]
        for (index, outcome) in outcomes.enumerated() {
            let call = try await scene.action(index)
            XCTAssertTrue(scene.results.isEmpty)
            session.receive(call.reply(outcome))
        }
        try await until { scene.results == ["Both verified"] }
        XCTAssertEqual(scene.recognized, [request])
        XCTAssertEqual(Set(scene.calls.map(\.turn)).count, 1)
        XCTAssertEqual(scene.calls.filter { $0.action.target == "desktop_click" }.count, 2)
        XCTAssertEqual(scene.plans.filter { $0.prompt.contains("different way") }.count, 2)
        XCTAssertEqual(scene.plans.filter { $0.prompt.contains("lacks a result observation") }.count, 1)
        XCTAssertTrue(scene.failed.isEmpty)
    }

    func testUnknownDeliveryNeverStartsAnotherStageOrReplaysInput() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        let click = #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@s1:e1"}}"#
        scene.planReplies = [click, "PROGRESS Uncertain", click, "Unreachable"]
        scene.say("Submit the form")
        let call = try await scene.action(0)
        session.receive(call.reply(.uncertain("Connection lost")))
        try await until { scene.failed.count == 1 }
        XCTAssertEqual(scene.calls.count, 1)
        XCTAssertEqual(scene.starts, 1)
        XCTAssertTrue(scene.results.isEmpty)
    }

    private let visualCatalog = Data(
        """
        [{"name":"desktop_drag","description":"Drag","inputSchema":{"type":"object","properties":{
        "from_xy":{"type":"string"},"to_xy":{"type":"string"}}}},
        {"name":"desktop_snapshot","description":"Read","inputSchema":{"type":"object","properties":{}}},
        {"name":"desktop_press","description":"Press","inputSchema":{"type":"object","properties":{"combo":{"type":"string"}}}}]
        """.utf8)

    func testTimedInputNeedsAPreviewAndCanContinueFromItsChangedReceipt() async throws {
        let scene = Scene()
        scene.control = { _, _, _ in "!" }
        let session = try scene.start(catalog: visualCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(id: UUID(), app: "Viewer", focus: "group")
        session.receive(.context(session.id, epoch: 0, value: context))
        let hold = #"ACTION {"tool":"desktop_hold","arguments":{"keys":["down","left"],"duration_ms":180}}"#
        scene.planReplies = [hold, #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, hold, hold, hold, "Done"]
        scene.say("Move to the lower left")
        func reply(_ call: Call, _ value: UInt8) {
            let frame = SkydiveActionPreview(
                png: Data([137, 80, 78, 71, 13, 10, 26, 10, value]), context: context.id,
                window: 3, bounds: [30, 50, 400, 200],
                frameID: value == 1 ? "aaaaaaaaaaaa" : "bbbbbbbbbbbb", pixelBounds: [0, 0, 400, 200],
                captureOffsetMS: 8, changedSinceFrameID: value == 2 ? "aaaaaaaaaaaa" : nil)
            let result: SkydiveOutcome = call.action.isObservation ? .verified("View") : .delivered("Released")
            session.receive(.reply(session.id, command: call.turn, call: call.id, result: result, preview: frame))
        }
        let view = try await scene.action(0)
        XCTAssertEqual(view.action.target, "desktop_snapshot")
        XCTAssertEqual(scene.hostFailures, [true])
        reply(view, 1)
        for index in 1...2 {
            let input = try await scene.action(index)
            XCTAssertEqual(input.action.target, SkydiveKeyHold.name)
            XCTAssertEqual(input.action.expectedSurface, context.id)
            XCTAssertEqual(input.action.prefersWorkspace, true)
            reply(input, 2)
        }
        try await until { scene.hostFailures.count == 5 }
        XCTAssertEqual(scene.hostFailures, [true, false, false, false, true])
        XCTAssertEqual(scene.calls.count, 3)
        let comparison = try XCTUnwrap(scene.comparisons.first)
        XCTAssertEqual(comparison.0.last, 1)
        XCTAssertEqual(comparison.1.last, 2)
        XCTAssertTrue(scene.workspacePlans[1].receipt.contains("Recent movements"))
        XCTAssertTrue(scene.workspacePlans[1].receipt.contains("The view changed since the previous preview"))
        XCTAssertTrue(scene.workspacePlans[2].receipt.contains("duration unknown, down+left"))
    }

    func testSpeechDuringMotionDropsQueuedKeysAndActsOnAFreshViewInTheSameTurn() async throws {
        let scene = Scene()
        let correction = "Go to the first section instead"
        scene.steering = { [weak scene] text, _ in
            XCTAssertEqual(text, correction)
            scene?.planReplies.append(contentsOf: [
                #"ACTION {"tool":"desktop_control","arguments":{"goal":"First section","mode":"motion"}}"#,
                "First section visible",
            ])
            return true
        }
        scene.control = { instructions, goal, _ in
            let task = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
            XCTAssertEqual(task.finalizedRequest, "Go to the last section")
            XCTAssertFalse(instructions.contains(correction))
            switch scene.pictures.last?.last {
            case 1:
                XCTAssertEqual(task.stage, "Last section")
                XCTAssertTrue(task.laterInstructions.isEmpty)
                return "down 480\nright 220"
            case 2:
                XCTAssertEqual(task.stage, "First section")
                XCTAssertEqual(task.laterInstructions, [correction])
                XCTAssertTrue(scene.comparisons.isEmpty)
                return "up 180\n@ Revisiting the first section"
            default:
                XCTAssertEqual(task.previousIntent, "Revisiting the first section")
                XCTAssertEqual(scene.pictures.last?.last, 3)
                return "!"
            }
        }
        let session = try scene.start(catalog: visualCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(id: UUID(), app: "Document Viewer", focus: "group")
        session.receive(.context(session.id, epoch: 0, value: context))
        func reply(_ call: Call, _ value: UInt8) {
            let frame = SkydiveActionPreview(
                png: Data([137, 80, 78, 71, 13, 10, 26, 10, value]), context: context.id,
                window: 3, bounds: [30, 50, 400, 200], captureOffsetMS: 8)
            let outcome: SkydiveOutcome = call.action.isObservation ? .verified("View") : .delivered("Released")
            session.receive(.reply(session.id, command: call.turn, call: call.id, result: outcome, preview: frame))
        }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_control","arguments":{"goal":"Last section","mode":"motion"}}"#
        ]
        scene.say("Go to the last section")
        reply(try await scene.action(0), 1)
        let moving = try await scene.action(1)
        XCTAssertEqual(try SkydiveKeyHold(data: XCTUnwrap(moving.action.arguments))?.keys, ["down"])
        scene.speech.onTokens([.init(text: "", isFinal: false, startMS: 0, isSpeechBegan: true)])
        scene.say(correction)
        try await until { scene.recognized.last == correction }
        XCTAssertEqual(scene.settledInputs, [true])
        session.receive(moving.reply(.delivered("Keys released early.")))
        let fresh = try await scene.action(2)
        XCTAssertEqual(fresh.action.target, "desktop_snapshot")
        reply(fresh, 2)
        let revised = try await scene.action(3)
        XCTAssertEqual(try SkydiveKeyHold(data: XCTUnwrap(revised.action.arguments))?.keys, ["up"])
        reply(revised, 3)
        try await until { scene.results == ["First section visible"] }
        XCTAssertEqual(
            scene.calls.map(\.action.target), ["desktop_snapshot", "desktop_hold", "desktop_snapshot", "desktop_hold"])
        XCTAssertEqual(Set(scene.calls.map(\.turn)), [moving.turn])
        XCTAssertEqual(scene.recognizedTurns, [moving.turn, moving.turn])
        XCTAssertEqual(scene.milestones.suffix(2), ["Revisiting the first section", ""])
        XCTAssertTrue(scene.failed.isEmpty)
    }

    func testDelegatedShortcutBindsToTheObservedFocusButDoesNotExposeItsIDToTheTool() async throws {
        let scene = Scene()
        scene.control = { _, _, _ in "tap g" }
        let session = try scene.start(catalog: visualCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(id: UUID(), app: "Viewer", focus: "canvas")
        session.receive(.context(session.id, epoch: 0, value: context))
        scene.planReplies = [
            #"ACTION {"tool":"desktop_control","arguments":{"goal":"Show grid","mode":"motion","tap_keys":["g"],"evidence":"G toggles grid"}}"#
        ]
        scene.say("Show the grid")
        let read = try await scene.action(0)
        let frame = SkydiveActionPreview(
            png: Data([137, 80, 78, 71, 13, 10, 26, 10]), context: context.id,
            window: 7, bounds: [30, 50, 400, 200], captureOffsetMS: 16)
        session.receive(
            .reply(session.id, command: read.turn, call: read.id, result: .verified("Preview"), preview: frame))
        let press = try await scene.action(1)
        XCTAssertEqual(press.action.target, "desktop_press")
        XCTAssertEqual(press.action.focusID, context.id)
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: XCTUnwrap(press.action.arguments)), ["combo": "g"])
    }

    func testDisplacedDelegatedClickReturnsNewEvidenceAndDoesNotReplay() async throws {
        let scene = Scene()
        scene.control = { _, _, _ in "click 100,150" }
        var entries = try XCTUnwrap(JSONSerialization.jsonObject(with: visualCatalog) as? [[String: Any]])
        entries.append([
            "name": "desktop_mouse_click", "description": "Click",
            "inputSchema": ["type": "object", "properties": ["xy": ["type": "string"]], "required": ["xy"]]
                as [String: Any],
        ])
        let session = try scene.start(catalog: JSONSerialization.data(withJSONObject: entries), codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(id: UUID(), app: "Viewer", focus: "canvas")
        session.receive(.context(session.id, epoch: 0, value: context))
        scene.planReplies = [
            #"ACTION {"tool":"desktop_control","arguments":{"goal":"Navigate","mode":"motion","click_scope":"Filters","evidence":"Panel visible"}}"#,
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Done",
        ]
        scene.say("Inspect the filters")
        let read = try await scene.action(0)
        func frame(_ id: String, _ byte: UInt8) -> SkydiveActionPreview {
            .init(
                png: Data([137, 80, 78, 71, 13, 10, 26, 10, byte]), context: context.id, window: 7,
                bounds: [30, 50, 400, 200], frameID: id, pixelBounds: [0, 0, 400, 200])
        }
        let before = frame("aaaaaaaaaaaa", 1)
        let after = frame("bbbbbbbbbbbb", 2)
        session.receive(
            .reply(session.id, command: read.turn, call: read.id, result: .verified("View"), preview: before))
        let click = try await scene.action(1)
        XCTAssertEqual(click.action.target, "desktop_mouse_click")
        XCTAssertEqual(click.action.frameID, before.frameID)
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: XCTUnwrap(click.action.arguments)), ["xy": "100,150"])
        session.receive(
            .reply(
                session.id, command: click.turn, call: click.id, result: .displacedPointer, preview: after,
                recovery: .refresh))
        let next = try await scene.action(2)
        XCTAssertEqual(next.action.target, "desktop_snapshot")
        XCTAssertEqual(scene.hostFailures, [true])
        XCTAssertEqual(scene.workspacePlans.map(\.png), [after.png])
        XCTAssertTrue(scene.workspacePlans.first?.receipt.contains("bbbbbbbbbbbb") == true)
    }

    func testVisualHandoffIncludesTheCurrentFrameGeometryAndTime() async throws {
        let scene = Scene()
        scene.control = { _, _, _ in "!" }
        let session = try scene.start(catalog: visualCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(id: UUID(), app: "Viewer", focus: "group")
        session.receive(.context(session.id, epoch: 0, value: context))
        let control = #"ACTION {"tool":"desktop_control","arguments":{"goal":"Navigate","mode":"motion"}}"#
        scene.planReplies = [
            control, control, #"ACTION {"tool":"desktop_hold","arguments":{"keys":["right"],"duration_ms":100}}"#,
            "Done",
        ]
        scene.say("Move to the next item")
        let read = try await scene.action(0)
        let frame = SkydiveActionPreview(
            png: Data([137, 80, 78, 71, 13, 10, 26, 10]), context: context.id,
            window: 7, bounds: [30, 50, 400, 200], frameID: "abc456abc456", pixelBounds: [0, 0, 400, 200],
            captureOffsetMS: 16)
        session.receive(
            .reply(session.id, command: read.turn, call: read.id, result: .verified("Preview"), preview: frame))
        let hold = try await scene.action(1)
        XCTAssertEqual(hold.action.target, SkydiveKeyHold.name)
        XCTAssertEqual(scene.workspacePlans.count, 2)
        let receipt = try XCTUnwrap(scene.workspacePlans.last?.receipt)
        XCTAssertTrue(receipt.contains("w-7"))
        XCTAssertTrue(receipt.contains("frame_id=abc456abc456"))
        XCTAssertTrue(receipt.contains("image pixels from top left"))
        XCTAssertFalse(receipt.contains("screen x,y"))
        XCTAssertTrue(receipt.contains("16 ms after tool return"))
        XCTAssertEqual(scene.calls.count, 2)
    }

    func testDirectVisualControlRoutesOnlyTheApprovedFrameAndConsumesOneDecision() async throws {
        let scene = Scene()
        scene.control = { _, goal, _ in
            let task = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
            XCTAssertEqual(task.finalizedRequest, "Navigate to the next section")
            XCTAssertEqual(task.stage, "Navigate")
            XCTAssertTrue(goal.contains("Visible arrow"))
            return "A"
        }
        let session = try scene.start(catalog: visualCatalog, codexVision: true, direct: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(id: UUID(), app: "Editor", focus: "group")
        session.receive(.context(session.id, epoch: 0, value: context))
        scene.planReplies = [
            #"ACTION {"tool":"desktop_control","arguments":{"goal":"Navigate","mode":"keys","keys":["left","right"]}}"#,
            "Done",
        ]
        scene.say("Navigate to the next section")
        let read = try await scene.action(0)
        XCTAssertEqual(read.action.previewOnly, true)
        let frame = SkydiveActionPreview(
            png: Data([137, 80, 78, 71, 13, 10, 26, 10]), context: context.id,
            window: 3, bounds: [30, 50, 400, 200], frameID: "aaaaaaaaaaaa", pixelBounds: [0, 0, 400, 200])
        session.receive(
            .reply(session.id, command: read.turn, call: read.id, result: .verified("Preview"), preview: frame))
        try await until { !scene.visualRequests.isEmpty }
        guard
            case .visualDecision(let id, let epoch, let command, let ticket, let ref, _, let goal) =
                try JSONDecoder().decode(SkydiveEvent.self, from: JSONEncoder().encode(scene.visualRequests[0]))
        else { return XCTFail("Expected a visual decision") }
        XCTAssertEqual(ref, frame.frameID)
        XCTAssertFalse(goal.contains("Navigate to the next section"))
        for part in [SkydiveVisualPart.delta("Visible arrow"), .completed] {
            let reply = SkydiveRequest.visualReply(id, epoch: epoch, command: command, ticket: ticket, part: part)
            session.receive(try JSONDecoder().decode(SkydiveRequest.self, from: JSONEncoder().encode(reply)))
        }
        let key = try await scene.action(1)
        XCTAssertEqual(key.action.target, "desktop_press")
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: XCTUnwrap(key.action.arguments)), ["combo": "left"])
        XCTAssertEqual(scene.visualRequests.count, 1)
        XCTAssertEqual(scene.starts, 1)
    }

    func testARecoverableFailureCanChangeStrategyButCannotSustainIdenticalStages() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        let lookup = #"ACTION {"tool":"desktop_find","arguments":{"name":"Preview"}}"#
        scene.planReplies = [
            lookup, "PROGRESS Looking", lookup, "PROGRESS Unchanged", "PROGRESS No route", "Unreachable",
        ]
        scene.say("Find the preview")
        for index in 0...1 {
            let call = try await scene.action(index)
            session.receive(call.reply(.retryableObservation("No match")))
        }
        try await until { scene.failed == ["No route"] }
        XCTAssertEqual(scene.starts, 3)
        XCTAssertEqual(scene.calls.count, 2)
    }

    func testCheckpointYieldsToNewQueuedInstructions() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "PROGRESS More", "Updated"]
        scene.say("Read the list")
        let read = try await scene.action(0)
        scene.say("Show the calendar instead")
        session.receive(read.reply(.verified("First row")))
        try await until { scene.results.contains("Updated") }
        XCTAssertTrue(try XCTUnwrap(scene.plans.last).prompt.contains("Show the calendar instead"))
        XCTAssertTrue(scene.summaries.isEmpty)
        XCTAssertEqual(scene.starts, 2)
    }

    func testMainKeepSelectedEffortAcrossPlannerReset() async throws {
        do {
            let scene = Scene()
            let session = try scene.start(
                catalog: controlsCatalog, effort: .medium, model: "alternate-vision")
            defer { session.close(nil) }
            try await until { scene.listening == [0] && !scene.primedTools.isEmpty }
            scene.planReplies = ["Ready", "Updated"]
            scene.say("Check this view")
            try await until { scene.results == ["Ready"] }
            session.receive(.cancel(session.id, epoch: 1))
            scene.say("Check the second view")
            try await until { scene.results == ["Ready", "Updated"] }
            XCTAssertEqual(scene.resets, 1)
            XCTAssertEqual(scene.primedEfforts, [.medium])
            XCTAssertEqual(scene.models, ["alternate-vision", "alternate-vision"])
            XCTAssertEqual(scene.planEfforts, [.medium, .medium])
        }
    }

    func testFreshConnectionRecoversAcceptedSteeringWithoutRepeatingWarmHistory() async throws {
        let scene = Scene()
        scene.steering = { _, _ in true }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Checked", "Rechecked", "Ready", "Next",
        ]
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.say("Inspect this document")
        let read = try await scene.action(0)
        scene.say("Actually use the second tab")
        try await until { scene.recognized.count == 2 }
        session.receive(read.reply(.verified("@s2:e1 button Example")))
        try await until { scene.results.count == 1 }
        XCTAssertEqual(scene.results, ["Rechecked"])
        XCTAssertTrue(try XCTUnwrap(scene.plans.last).prompt.contains("correction arrived"))
        scene.say("What is next?")
        try await until { scene.results.count == 2 }
        XCTAssertFalse(try XCTUnwrap(scene.plans.last?.prompt).contains("second tab"))
        scene.hasHistory = false
        scene.say("Continue there")
        try await until { scene.results.count == 3 }
        let next = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertTrue(next.contains("Inspect this document"))
        XCTAssertTrue(next.contains("Actually use the second tab"))
        XCTAssertFalse(next.contains("@s2:e1"))
    }

    func testReadyInputsShareOneVisualCheckpointAndSeeLiveChanges() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let focus = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: focus, app: "Sample", focus: "group")))
        scene.queuedSteps["native-click"] = .input
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            #"TOOL native-click {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#,
            #"ACTION {"tool":"desktop_press","arguments":{"combo":"down"}}"#,
            "Selected",
        ]
        scene.say("Focus the list and move down")
        session.receive(try await scene.action(0).reply(.verified("@a:e1 list Items")))
        let click = try await scene.action(1)
        XCTAssertNotEqual(click.action.prefersWorkspace, true)
        session.receive(.context(session.id, epoch: 0, value: .init(id: focus, app: "Sample", focus: "list")))
        session.receive(click.reply(.delivered("Focused")))
        let key = try await scene.action(2)
        XCTAssertEqual(key.action.target, "desktop_press")
        XCTAssertEqual(key.action.prefersWorkspace, true)
        XCTAssertTrue(try XCTUnwrap(scene.plans.last).prompt.contains("list"))
        session.receive(key.reply(.verified("Moved")))
        try await until { scene.results == ["Selected"] }
        XCTAssertEqual(scene.calls.count, 3)
    }

    func testObserverCarriesChangesAcrossIndependentInputs() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog, codexVision: true, windowLabels: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let focus = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: focus, app: "Sample", focus: "group")))
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#,
            #"ACTION {"tool":"desktop_press","arguments":{"combo":"down"}}"#,
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            "Selected",
        ]
        scene.say("Focus the list and select the next item")
        let read = try await scene.action(0)
        XCTAssertEqual(read.action.prefersWorkspace, true)
        session.receive(read.reply(.verified("@a:e1 list Items")))
        let click = try await scene.action(1)
        XCTAssertNotEqual(click.action.prefersWorkspace, true)
        session.receive(click.reply(.delivered("Pressed")))
        // No queued-step hint. The next independent input can run before
        // the observer has published the first input's changed controls.
        let key = try await scene.action(2)
        XCTAssertEqual(key.action.target, "desktop_press")
        XCTAssertNotEqual(key.action.prefersWorkspace, true)
        let change = try XCTUnwrap(SkydiveScreenContext.Change(bounds: .init(x: 5, y: 6, width: 40, height: 80)))
        let update = SkydiveScreenContext(
            id: focus, app: "Sample", focus: "list", controls: ["Updated row"], change: change)
        session.receive(.context(session.id, epoch: 0, value: update))
        session.receive(key.reply(.delivered("Moved")))
        let check = try await scene.action(3)
        XCTAssertNil(check.action.focusID)
        XCTAssertEqual(check.action.prefersWorkspace, true)
        let receipt = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertTrue(receipt.contains("Updated row"))
        XCTAssertTrue(receipt.contains("[5,6,40,80]"))
        session.receive(check.reply(.verified("@b:e1 row Updated row [selected]")))
        try await until { scene.results == ["Selected"] }
        XCTAssertEqual(scene.calls.count, 4)
        XCTAssertFalse(try XCTUnwrap(scene.plans.last?.prompt).contains("[5,6,40,80]"))
    }

    func testObserverKeepsRecoveryAndFinalEvidence() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog, codexVision: true, windowLabels: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "group")
        session.receive(.context(session.id, epoch: 0, value: context))
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@b:e2"}}"#,
            "Done", "Verified",
        ]
        scene.say("Enable the panel")
        session.receive(try await scene.action(0).reply(.verified("@a:e1 button Enable")))
        session.receive(try await scene.action(1).reply(.retryableObservation("STALE_REF expired")))
        let recovery = try await scene.action(2)
        XCTAssertEqual(recovery.action.arguments, SkydiveAction.receiptSnapshot)
        XCTAssertEqual(recovery.action.focusID, context.id)
        session.receive(recovery.reply(.verified("@b:e2 button Enable")))
        let click = try await scene.action(3)
        XCTAssertEqual(click.action.target, "desktop_click")
        session.receive(click.reply(.delivered("Pressed")))
        let finalRead = try await scene.action(4)
        XCTAssertEqual(finalRead.action.target, "desktop_snapshot")
        XCTAssertEqual(finalRead.action.focusID, context.id)
        XCTAssertNotEqual(finalRead.action.arguments, SkydiveAction.receiptSnapshot)
        XCTAssertTrue(scene.results.isEmpty)
        session.receive(finalRead.reply(.verified("@c:e3 checkbox Panel [checked]")))
        try await until { scene.results == ["Verified"] }
        XCTAssertEqual(scene.calls.count, 5)
    }

    func testQueuedInputCannotFollowAClickIntoAnotherWindow() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Sample", focus: "group")))
        scene.queuedSteps["native-click"] = .input
        scene.planReplies = [
            #"TOOL native-click {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#,
            #"ACTION {"tool":"desktop_press","arguments":{"combo":"down"}}"#,
            "Changed",
        ]
        scene.say("Focus this list and move down")
        let click = try await scene.action(0)
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Different")))
        session.receive(click.reply(.verified("Focused")))
        try await until { scene.results == ["Changed"] }
        XCTAssertEqual(scene.hostFailures, [false, true])
        XCTAssertEqual(scene.calls.map(\.action.target), ["desktop_click"])
    }

    func testSnapshotQueuedAfterClickReplacesOnlyTheOptionalRead() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "group")
        session.receive(.context(session.id, epoch: 0, value: context))
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            #"TOOL native-click {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#,
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            "Panel enabled",
        ]
        scene.queuedSteps["native-click"] = .snapshot
        scene.say("Enable the panel")
        session.receive(try await scene.action(0).reply(.verified("@a:e1 button Enable")))
        let click = try await scene.action(1)
        session.receive(click.reply(.delivered("Pressed")))
        let read = try await scene.action(2)
        XCTAssertEqual(read.action.target, "desktop_snapshot")
        XCTAssertNotEqual(read.action.arguments, SkydiveAction.receiptSnapshot)
        session.receive(read.reply(.verified("@b:e1 checkbox Panel [checked]")))
        try await until { scene.results == ["Panel enabled"] }
        XCTAssertEqual(scene.calls.count, 3)
        XCTAssertTrue(try XCTUnwrap(scene.plans.last).prompt.contains("[checked]"))
    }

    func testRejectedKeyRetiresOldTargetsAndOnlyRefreshesABoundWindow() async throws {
        for recovery: SkydiveTargetRecovery in [.refresh, .expired] {
            let scene = Scene()
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            let context = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "group")
            session.receive(.context(session.id, epoch: 0, value: context))
            scene.planReplies = [
                #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
                #"ACTION {"tool":"desktop_press","arguments":{"combo":"cmd+f"}}"#,
                #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
                #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@c:e3"}}"#,
                "Panel enabled",
            ]
            scene.say("Enable the panel")
            session.receive(try await scene.action(0).reply(.verified("@a:e1 button Options")))
            let key = try await scene.action(1)
            session.receive(
                .reply(
                    key.session, command: key.turn, call: key.id, result: .retryableObservation("Target unavailable"),
                    recovery: recovery))
            var index = 2
            if recovery == .refresh {
                let attached = try await scene.action(index)
                XCTAssertEqual(attached.action.arguments, SkydiveAction.receiptSnapshot)
                XCTAssertEqual(attached.action.focusID, context.id)
                session.receive(attached.reply(.verified("@b:e2 button Tools")))
                index += 1
            }
            let standalone = try await scene.action(index)
            XCTAssertNil(standalone.action.focusID)
            XCTAssertTrue(scene.plans[2].prompt.contains("Previous control references expired"))
            XCTAssertEqual(scene.plans[2].prompt.contains("@b:e2"), recovery == .refresh)
            session.receive(standalone.reply(.verified("@c:e3 button Enable")))
            session.receive(try await scene.action(index + 1).reply(.verified("Enabled")))
            try await until { scene.results == ["Panel enabled"] }
            XCTAssertEqual(scene.calls.filter { $0.action.target == "desktop_press" }.count, 1)
        }
    }

    func testDisplacedPointWithNoNewImageCanReturnFreshControlsFromItsWindow() async throws {
        for recovery: SkydiveTargetRecovery in [.refresh, .expired] {
            let scene = Scene()
            let session = try scene.start(catalog: controlsCatalog, codexVision: true)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            let context = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "group")
            session.receive(.context(session.id, epoch: 0, value: context))
            scene.planReplies = [
                #"ACTION {"tool":"desktop_mouse_click","arguments":{"xy":"100,120"}}"#,
                #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
                "Done",
            ]
            scene.say("Select the highlighted control")
            let click = try await scene.action(0)
            session.receive(
                .reply(
                    click.session, command: click.turn, call: click.id,
                    result: .displacedPointer, preview: nil, recovery: recovery))
            if recovery == .refresh {
                let read = try await scene.action(1)
                XCTAssertEqual(read.action.target, "desktop_snapshot")
                XCTAssertEqual(read.action.arguments, SkydiveAction.receiptSnapshot)
                XCTAssertEqual(read.action.focusID, context.id)
                session.receive(read.reply(.verified("@b:e2 button Select")))
            }
            let next = try await scene.action(recovery == .refresh ? 2 : 1)
            XCTAssertNil(next.action.focusID)
            XCTAssertEqual(scene.plans[1].prompt.contains("@b:e2"), recovery == .refresh)
            XCTAssertEqual(scene.calls.filter { $0.action.target == "desktop_mouse_click" }.count, 1)
            session.receive(next.reply(.verified("@c:e3 button Enable")))
        }
    }

    func testDisplacedClickReturnsTheNewObservationWithoutReplayingTheClick() async throws {
        let scene = Scene()
        let signals = SkydiveSignals()
        scene.signals = signals
        scene.eyeStream = { _, question, view, _ in
            XCTAssertTrue(question.hasSuffix(SkydiveVision.reacquire))
            scene.pictures.append(view.current)
            return "Current panel\nFilters (35,50)"
        }
        let session = try scene.start(catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "group")
        session.receive(.context(session.id, epoch: 0, value: context))
        scene.planReplies = [
            #"ACTION {"tool":"desktop_mouse_click","arguments":{"xy":"100,120"}}"#,
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            "Done",
        ]
        scene.say("Select the highlighted control")
        let click = try await scene.action(0)
        XCTAssertEqual(click.action.target, "desktop_mouse_click")
        signals.reflection.goal = "Select the highlighted control"
        signals.reflection.milestone = "Open filters"
        signals.reflection.check = { _ in
            XCTFail("A rejected input has no effect to verify")
            return ""
        }
        signals.reflection.observe("Initial panel", frame: 0)
        var png = Data([137, 80, 78, 71, 13, 10, 26, 10]) + Data(repeating: 0, count: 16)
        png[19] = 200
        png[23] = 100
        let preview = SkydiveActionPreview(
            png: png, context: context.id, window: 5, bounds: [30, 50, 400, 200],
            frameID: "abcdef012345", pixelBounds: [0, 0, 200, 100])
        session.receive(
            .reply(
                click.session, command: click.turn, call: click.id,
                result: .displacedPointer, preview: preview, recovery: .refresh))
        let next = try await scene.action(1)
        XCTAssertEqual(next.action.target, "desktop_snapshot")
        XCTAssertNil(next.action.focusID)
        XCTAssertEqual(scene.hostFailures, [true])
        XCTAssertEqual(scene.workspacePlans.map(\.png), [png])
        let receipt = try XCTUnwrap(scene.workspacePlans.first?.receipt)
        XCTAssertTrue(receipt.contains("No input sent") && receipt.contains("v1.1"))
        session.receive(next.reply(.verified("@c:e3 button Enable")))
    }

    private func pointerFrame(_ id: String, _ index: UInt8, on focus: UUID) -> SkydiveActionPreview {
        var png = Data([137, 80, 78, 71, 13, 10, 26, 10]) + Data(repeating: 0, count: 16)
        png[19] = 200
        png[23] = 100
        png.append(index)
        let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
        return .init(
            png: png, context: focus, window: 5, bounds: [0, 0, 200, 100],
            frameID: id, pixelBounds: [0, 0, 200, 100], captureOffsetMS: 20,
            capturedUptimeMS: index == 1 ? now - 1 : now)
    }

    func testDisplacedDragReturnsBothFreshTargetsWithoutReplaying() async throws {
        let scene = Scene()
        scene.signals = SkydiveSignals()
        scene.eyeAnswers = ["Item (35,50)\nFolder (90,50)", "Item (38,50)\nFolder (95,50)"]
        let session = try scene.start(catalog: visualCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let focus = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: focus, app: "Sample", focus: "group")))
        let snapshot = #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#
        scene.planReplies = [
            snapshot, #"ACTION {"tool":"desktop_drag","arguments":{"from_id":"v1.1","to_id":"v1.2"}}"#,
            snapshot, "Done",
        ]
        scene.say("Move the item to the folder")
        let read = try await scene.action(0)
        session.receive(
            .reply(
                session.id, command: read.turn, call: read.id, result: .verified("View"),
                preview: pointerFrame("aaaaaaaaaaaa", 1, on: focus)))
        let drag = try await scene.action(1)
        XCTAssertEqual(drag.action.target, "desktop_drag")
        XCTAssertEqual(drag.action.frameID, "aaaaaaaaaaaa")
        session.receive(
            .reply(
                session.id, command: drag.turn, call: drag.id, result: .displacedPointer,
                preview: pointerFrame("bbbbbbbbbbbb", 2, on: focus), recovery: .refresh))
        let next = try await scene.action(2)
        XCTAssertEqual(next.action.target, "desktop_snapshot")
        XCTAssertNil(next.action.focusID)
        XCTAssertEqual(scene.hostFailures, [false, true])
        let receipt = try XCTUnwrap(scene.workspacePlans.last?.receipt)
        XCTAssertTrue(receipt.contains("No input sent") && receipt.contains("v2.1") && receipt.contains("v2.2"))
        session.receive(next.reply(.verified("View")))
    }

    private func assertBoundClick(_ call: Call, frame: String, xy: String) throws {
        XCTAssertEqual(call.action.target, "desktop_mouse_click")
        XCTAssertEqual(call.action.frameID, frame)
        let args = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(call.action.arguments))
        XCTAssertEqual(args, ["xy": xy])
    }

    private func beginPointRoute(
        _ scene: Scene, in session: SkydiveSession, conditional: Bool, nextView: String
    ) async throws -> (Call, SkydiveActionPreview) {
        try await until { scene.listening == [0] }
        let focus = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: focus, app: "Sample", focus: "group")))
        scene.eyeAnswers = ["Panel\nFilters (35,50)\nReset (90,50)", nextView]
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            conditional
                ? #"ACTION {"tool":"desktop_mouse_click","arguments":{"point_id":"v1.1","then_visible":["Recent"]}}"#
                : #"ACTION {"tool":"desktop_mouse_click","arguments":{"point_id":"v1.1"}}"#,
            "Done",
        ]
        scene.say(conditional ? "Open filters and select Recent" : "Open filters")
        let read = try await scene.action(0)
        XCTAssertEqual(read.action.target, "desktop_snapshot")
        session.receive(
            .reply(
                session.id, command: read.turn, call: read.id, result: .verified("View"),
                preview: pointerFrame("aaaaaaaaaaaa", 1, on: focus)))
        let click = try await scene.action(1)
        try assertBoundClick(click, frame: "aaaaaaaaaaaa", xy: "35,50")
        XCTAssertEqual(scene.hostFailures, [false])
        XCTAssertEqual(scene.calls.count, 2)
        return (click, pointerFrame("bbbbbbbbbbbb", 2, on: focus))
    }

    func testDisplacedPointRebindsToTheSameUniqueControlBeforeDispatch() async throws {
        let scene = Scene()
        scene.signals = SkydiveSignals()
        let session = try scene.start(catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        let (first, after) = try await beginPointRoute(
            scene, in: session, conditional: false, nextView: "Panel\nReset (90,50)\nFilters (38,50)")
        session.receive(
            .reply(
                session.id, command: first.turn, call: first.id, result: .displacedPointer,
                preview: after, recovery: .refresh))
        let relocated = try await scene.action(2)
        try assertBoundClick(relocated, frame: "bbbbbbbbbbbb", xy: "38,50")
        XCTAssertNotEqual(relocated.id, first.id)
        XCTAssertEqual(relocated.turn, first.turn)
        XCTAssertEqual(scene.pictures.last, after.png)
        XCTAssertTrue(scene.milestones.contains("[ready] Target relocated. Using the current view."))
        session.receive(relocated.reply(.verified("Menu opened")))
        try await until { scene.results == ["Done"] }
        XCTAssertEqual(scene.hostFailures, [false, false])
        XCTAssertEqual(scene.calls.count, 3)
    }

    func testChangedControlCanBeChosenAgainOnlyByANewDecision() async throws {
        let scene = Scene()
        scene.signals = SkydiveSignals()
        let session = try scene.start(catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        let (first, after) = try await beginPointRoute(
            scene, in: session, conditional: false, nextView: "Panel\nFilters (35,50) | Ready\nReset (90,50)")
        scene.planReplies.insert(#"ACTION {"tool":"desktop_mouse_click","arguments":{"point_id":"v2.1"}}"#, at: 0)
        session.receive(
            .reply(
                session.id, command: first.turn, call: first.id, result: .displacedPointer,
                preview: after, recovery: .refresh))
        let retry = try await scene.action(2)
        try assertBoundClick(retry, frame: "bbbbbbbbbbbb", xy: "35,50")
        XCTAssertEqual(scene.hostFailures, [false, true])
        XCTAssertFalse(scene.milestones.contains("[ready] Target relocated. Using the current view."))
        session.receive(retry.reply(.verified("Menu opened")))
        try await until { scene.results == ["Done"] }
        XCTAssertEqual(scene.calls.count, 3)
    }

    func testDisplacedPointCannotReauthorizeFromAnOlderCapture() async throws {
        let scene = Scene()
        scene.signals = SkydiveSignals()
        let session = try scene.start(catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        let (first, after) = try await beginPointRoute(
            scene, in: session, conditional: false, nextView: "Panel\nFilters (38,50)\nReset (90,50)")
        let late = SkydiveActionPreview(
            png: after.png, context: after.context, window: after.window, bounds: after.bounds,
            frameID: after.frameID, pixelBounds: after.pixelBounds, capturedUptimeMS: 0)
        scene.planReplies.insert(#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, at: 0)
        session.receive(
            .reply(
                session.id, command: first.turn, call: first.id, result: .displacedPointer,
                preview: late, recovery: .refresh))
        let next = try await scene.action(2)
        XCTAssertEqual(next.action.target, "desktop_snapshot")
        XCTAssertTrue(scene.milestones.contains("[reassess] Input was not sent. Checking the target again."))
        XCTAssertEqual(scene.hostFailures, [false, true])
    }

    func testConditionalPointRouteDispatchesNewControlFromPostActionInventory() async throws {
        let scene = Scene()
        scene.signals = SkydiveSignals()
        let session = try scene.start(catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        let (first, after) = try await beginPointRoute(
            scene, in: session, conditional: true, nextView: "Menu\nAll (40,20)\nRecent (45,70)")
        session.receive(
            .reply(session.id, command: first.turn, call: first.id, result: .delivered("ok"), preview: after))
        let next = try await scene.action(2)
        try assertBoundClick(next, frame: "bbbbbbbbbbbb", xy: "45,70")
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertEqual(next.turn, first.turn)
        XCTAssertEqual(scene.pictures.last, after.png)
        XCTAssertEqual(scene.hostFailures, [false])
        XCTAssertTrue(scene.milestones.contains("[ready] Condition met. Running the next action."))
        session.receive(next.reply(.verified("Recent selected")))
        try await until { scene.results == ["Done"] }
        XCTAssertTrue(scene.milestones.contains("[progress] Conditional actions dispatched. Checking the result."))
        XCTAssertTrue(scene.plans.last?.prompt.contains("Route dispatched 2 inputs") == true)
        XCTAssertEqual(scene.hostFailures, [false, false])
        XCTAssertEqual(scene.calls.count, 3)
    }

    func testConditionalPointRouteReturnsToPlannerWhenDestinationIsAmbiguous() async throws {
        let scene = Scene()
        scene.signals = SkydiveSignals()
        let session = try scene.start(catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        let (first, after) = try await beginPointRoute(
            scene, in: session, conditional: true, nextView: "Menu\nRecent (45,70)\nRecent (90,70)")
        scene.planReplies.insert(#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, at: 0)
        session.receive(
            .reply(session.id, command: first.turn, call: first.id, result: .delivered("ok"), preview: after))
        let next = try await scene.action(2)
        XCTAssertEqual(next.action.target, "desktop_snapshot")
        XCTAssertTrue(scene.milestones.contains("[reassess] Condition unmet. Remaining actions skipped."))
        XCTAssertTrue(scene.workspacePlans.last?.receipt.contains("Reassess without replay") == true)
        XCTAssertEqual(scene.hostFailures, [false, true])
        session.receive(next.reply(.verified("Menu")))
        try await until { scene.results == ["Done"] }
        XCTAssertEqual(scene.calls.count, 3)
    }

    func testRefusedKeyOnlySkipsControlReadWhenThePreviewCanBeShared() async throws {
        for changedFocus in [false, true] {
            let scene = Scene()
            let session = try scene.start(catalog: controlsCatalog, codexVision: true)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            let context = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "group")
            session.receive(.context(session.id, epoch: 0, value: context))
            scene.planReplies = [
                #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
                #"ACTION {"tool":"desktop_press","arguments":{"combo":"cmd+f"}}"#,
                #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
                "Done",
            ]
            scene.say("Check the available controls")
            session.receive(try await scene.action(0).reply(.verified("@a:e1 button Options")))
            let key = try await scene.action(1)
            let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
            let preview = SkydiveActionPreview(
                png: png, context: context.id, window: 5, bounds: [30, 50, 400, 200],
                inputContext: changedFocus ? UUID() : nil)
            session.receive(
                .reply(
                    key.session, command: key.turn, call: key.id,
                    result: .retryableObservation("PROCESS_FOCUS refused"),
                    preview: preview, recovery: .refresh))
            if changedFocus {
                let read = try await scene.action(2)
                XCTAssertEqual(read.action.arguments, SkydiveAction.receiptSnapshot)
                XCTAssertEqual(read.action.focusID, context.id)
                session.receive(read.reply(.verified("@b:e2 button Tools")))
            }
            let next = try await scene.action(changedFocus ? 3 : 2)
            XCTAssertNil(next.action.focusID)
            XCTAssertEqual(scene.hostFailures, [false, true])
            XCTAssertEqual(scene.workspacePlans.map(\.png), changedFocus ? [] : [png])
            let receipt = try XCTUnwrap(scene.workspacePlans.first?.receipt ?? scene.plans.last?.prompt)
            XCTAssertTrue(receipt.contains("Not executed. PROCESS_FOCUS"))
            XCTAssertEqual(receipt.contains("@b:e2"), changedFocus)
            session.receive(next.reply(.verified("@c:e3 button Enable")))
        }
    }

    func testControlFeedbackReplacesReferencesWithoutReplayingARejectedInput() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "group")
        session.receive(.context(session.id, epoch: 0, value: context))
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@b:e2"}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@c:e3"}}"#,
            "Panel enabled",
        ]
        scene.say("Enable the panel")
        let outcomes: [SkydiveOutcome] = [
            .verified("@a:e1 button Options"), .delivered("Pressed"), .verified("@b:e2 button Enable"),
            .retryableObservation("Expired before dispatch"), .verified("@c:e3 button Enable"),
            .delivered("Pressed"), .verified("@d:e4 checkbox Panel [checked]"),
        ]
        for (index, outcome) in outcomes.enumerated() {
            let call = try await scene.action(index)
            if index > 0, index.isMultiple(of: 2) {
                XCTAssertEqual(call.action.target, "desktop_snapshot")
                XCTAssertEqual(call.action.focusID, context.id)
                XCTAssertEqual(call.action.arguments, SkydiveAction.receiptSnapshot)
                XCTAssertNotEqual(call.action.prefersWorkspace, true)
            }
            session.receive(call.reply(outcome))
        }
        try await until { scene.results == ["Panel enabled"] }
        XCTAssertEqual(scene.hostFailures, [false, false, true, false])
        XCTAssertEqual(scene.calls.count, 7)
        XCTAssertEqual(scene.starts, 1)
        XCTAssertTrue(scene.plans[2].prompt.contains("@b:e2"))
        XCTAssertTrue(scene.plans[3].prompt.contains("Not executed"))
        XCTAssertTrue(scene.plans[3].prompt.contains("@c:e3"))
        XCTAssertTrue(scene.plans[4].prompt.contains("[checked]"))
    }

    func testInlineControlReadCannotCrossFocusOrStartASecondReadAtCheckpoint() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        func focus() {
            session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Sample", focus: "group")))
        }
        focus()
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#,
            "PROGRESS Waiting for the new panel",
            #"ACTION {"tool":"desktop_find","arguments":{"name":"New panel"}}"#, "Opened",
        ]
        scene.say("Open the panel")
        let first = try await scene.action(0)
        session.receive(first.reply(.verified("@a:e1 button Show")))
        let input = try await scene.action(1)
        session.receive(input.reply(.delivered("Pressed")))
        let read = try await scene.action(2)
        XCTAssertEqual(read.action.arguments, SkydiveAction.receiptSnapshot)
        focus()
        session.receive(read.reply(.verified("@expired:e1 button Stale")))
        let lookup = try await scene.action(3)
        XCTAssertEqual(lookup.action.target, "desktop_find")
        session.receive(lookup.reply(.verified("@next:e2 group New panel")))
        try await until { scene.results == ["Opened"] }
        XCTAssertFalse(scene.plans.contains { $0.prompt.contains("@expired") })
    }

    func testFocusReceiptIncludesCurrentControlsWithoutAnotherPlanningTurnOrInputReplay() async throws {
        let scene = Scene()
        scene.planReplies = [
            #"ACTION {"tool":"desktop_type","arguments":{"ref_id":"@old:e1","text":"sample"}}"#,
            #"ACTION {"tool":"desktop_type","arguments":{"ref_id":"@new:e2","text":"sample"}}"#, "Checked",
        ]
        let session = try scene.start(
            catalog: controlsCatalog,
            codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Fixture", focus: "group")))
        scene.say("Enter sample in the field")
        let original = try await scene.action(0)
        let newFocus = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: newFocus, app: "Fixture", focus: "text_field")))
        session.receive(original.reply(.focusOnly("Focus timeout")))
        let read = try await scene.action(1)
        XCTAssertEqual(read.action.target, "desktop_snapshot")
        XCTAssertEqual(read.action.focusID, newFocus)
        XCTAssertNotEqual(read.action.prefersWorkspace, true)
        XCTAssertTrue(scene.hostFailures.isEmpty)
        session.receive(read.reply(.verified("@new:e2 textfield [focused]")))
        let next = try await scene.action(2)
        XCTAssertEqual(next.action.target, "desktop_type")
        XCTAssertTrue(String(decoding: try XCTUnwrap(next.action.arguments), as: UTF8.self).contains("@new:e2"))
        session.receive(next.reply(.verified("ok")))
        try await until { scene.results.count == 1 }
        XCTAssertEqual(scene.hostFailures, [true, false])
        XCTAssertEqual(scene.starts, 1)
        XCTAssertTrue(scene.plans[1].prompt.contains("input never started"))
        XCTAssertTrue(scene.plans[1].prompt.contains("@new:e2 textfield [focused]"))
    }

    func testMissedActionAndReadCannotEndTheGoalBeforeAReview() async throws {
        let scene = Scene()
        scene.planReplies = [
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#,
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Done too early",
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@b:e2"}}"#, "Updated",
        ]
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.say("Select the other option")
        let first = try await scene.action(0)
        session.receive(first.reply(.retryableObservation("Stale target")))
        let check = try await scene.action(1)
        session.receive(check.reply(.verified("@b:e2 button Other")))
        let next = try await scene.action(2)
        XCTAssertEqual(first.turn, next.turn)
        XCTAssertTrue(scene.plans.contains { $0.prompt.contains("only partly ran") })
        XCTAssertTrue(scene.results.isEmpty)
        session.receive(next.reply(.verified("Selected")))
        try await until { scene.results == ["Updated"] }
        XCTAssertEqual(scene.starts, 2)
    }

    func testIncompleteInsertionKeepsGoalOpenAndAcceptsADifferentEditWithoutNewSpeech() async throws {
        for receipt in [
            SkydiveOutcome.focusOnly("Timeout"), .partialInput(confirmed: nil, requested: 3),
            .partialInput(confirmed: 1, requested: 3),
        ] {
            let scene = Scene()
            scene.planReplies = [
                #"ACTION {"tool":"desktop_type","arguments":{"ref_id":"@old:e1","text":"abc"}}"#,
                "Done",
                #"ACTION {"tool":"desktop_set_value","arguments":{"ref_id":"@new:e3","value":"abc"}}"#, "Corrected",
            ]
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            let editor = SkydiveScreenContext(id: UUID(), app: "Fixture", focus: "text_field")
            session.receive(.context(session.id, epoch: 0, value: editor))
            scene.say("Set the document title to abc")
            let type = try await scene.action(0)
            session.receive(type.reply(receipt))
            let read = try await scene.action(1)
            XCTAssertEqual(read.action.focusID, editor.id)
            session.receive(read.reply(.verified("@new:e3 textfield [focused] [can set_value]")))
            let edit = try await scene.action(2)
            XCTAssertEqual(edit.action.target, "desktop_set_value")
            XCTAssertTrue(scene.plans[1].prompt.contains("@new:e3"))
            XCTAssertTrue(scene.plans[2].prompt.contains("edit is unresolved"))
            session.receive(edit.reply(.verified("Value verified")))
            try await until { scene.results == ["Corrected"] }
            XCTAssertEqual(scene.starts, 2)
        }
    }

    func testLostTypingReceiptResolvesInPlaceAndTheSameGoalContinuesWithoutMoreSpeech() async throws {
        let scene = Scene()
        scene.planReplies = [
            #"ACTION {"tool":"desktop_type","arguments":{"ref_id":"@old:e1","text":"orchard"}}"#,
            "PROGRESS Choose a result",
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@new:e8"}}"#, "Opened",
        ]
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let editor = SkydiveScreenContext(id: UUID(), app: "Fixture", focus: "text_field")
        session.receive(.context(session.id, epoch: 0, value: editor))
        scene.say("Open the matching document")
        let type = try await scene.action(0)
        session.receive(type.reply(.uncertain("No response")))
        let read = try await scene.action(1)
        XCTAssertEqual(read.action.focusID, editor.id)
        XCTAssertEqual(read.action.target, "desktop_snapshot")
        session.receive(read.reply(.inputObserved("@new:e1 textfield [focused]\n@new:e8 row Orchard")))
        let next = try await scene.action(2)
        XCTAssertEqual(next.action.target, "desktop_click")
        XCTAssertEqual(scene.calls.map(\.action.target), ["desktop_type", "desktop_snapshot", "desktop_click"])
        XCTAssertTrue(scene.plans[1].prompt.contains("same editor"))
        XCTAssertTrue(scene.plans[1].prompt.contains("@new:e8"))
        XCTAssertFalse(scene.plans[1].prompt.contains("Only read"))
        session.receive(next.reply(.verified("Opened")))
        try await until { scene.results == ["Opened"] }
        XCTAssertEqual(scene.hostFailures, [false, false])
        XCTAssertEqual(scene.starts, 2)
    }

    func testUnconfirmedEditorDoesNotTurnAProgressLabelIntoTheFinalAnswer() async throws {
        for reply in ["PROGRESS Open the matching document", "Done"] {
            let scene = Scene()
            scene.planReplies = [
                #"ACTION {"tool":"desktop_type","arguments":{"ref_id":"@old:e1","text":"orchard"}}"#,
                reply,
            ]
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            session.receive(
                .context(session.id, epoch: 0, value: .init(id: UUID(), app: "Fixture", focus: "text_field")))
            scene.say("Open the matching document")
            let type = try await scene.action(0)
            session.receive(type.reply(.uncertain("No response")))
            let read = try await scene.action(1)
            session.receive(read.reply(.verified("@new:e8 row [value matches last input]")))
            try await until { scene.failed.count == 1 }
            XCTAssertTrue(scene.failed[0].contains("original field"))
            XCTAssertEqual(scene.calls.count, 2)
            XCTAssertTrue(scene.results.isEmpty)
        }
    }

    func testFocusRecoveryDoesNotExposeAnotherWindowOrAuthorizeAWrongTarget() async throws {
        for changeDuringRead in [false, true] {
            let scene = Scene()
            scene.planReplies = [
                #"ACTION {"tool":"desktop_type","arguments":{"ref_id":"@old:e1","text":"sample"}}"#,
                #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@new:e2"}}"#, "Done", "Done", "Done",
            ]
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Fixture")))
            scene.say("Enter sample in the field")
            let type = try await scene.action(0)
            let change = SkydiveRequest.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Other"))
            if !changeDuringRead { session.receive(change) }
            session.receive(type.reply(.focusOnly("Focus timeout")))
            if changeDuringRead {
                let read = try await scene.action(1)
                session.receive(change)
                session.receive(read.reply(.verified("@new:e2 private")))
            }
            try await until { !scene.failed.isEmpty }
            XCTAssertTrue(scene.results.isEmpty)
            XCTAssertTrue(try XCTUnwrap(scene.failed.first).contains("verify"))
            XCTAssertEqual(scene.hostFailures, [true, true])
            XCTAssertEqual(scene.calls.count, changeDuringRead ? 2 : 1)
            XCTAssertFalse(scene.plans.contains { $0.prompt.contains("private") })
        }
    }

    func testUncertainDeliveryIsReportedAsFailureAndAllowsInspectionOnly() async throws {
        let scene = Scene()
        scene.planReplies = [
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@s1:e1"}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@s2:e2"}}"#,
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Checked",
        ]
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.say("Inspect the settings")
        let action = try await scene.action(0)
        session.receive(action.reply(.uncertain("Transport closed")))
        let read = try await scene.action(1)
        XCTAssertEqual(read.action.target, "desktop_snapshot")
        session.receive(read.reply(.verified("Settings")))
        try await until { scene.results.count == 1 }
        XCTAssertEqual(scene.hostFailures, [true, true, false])
        XCTAssertEqual(scene.calls.count, 2)
    }

    func testBackgroundSpeechStaysVisibleAndLiteralDictationPreservesIt() async throws {
        for words in ["他说，打开另一个窗口。", "切换切换切换切换。"] {
            let scene = Scene()
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            scene.say(words)
            scene.say("输入。")
            try await until { scene.waits == 1 }
            XCTAssertEqual(scene.recognized, ["输入。"])
            XCTAssertTrue(scene.plans.isEmpty)
            scene.planReplies = ["Done"]
            scene.say(words)
            try await until { scene.results.contains("Done") }
            XCTAssertEqual(scene.transcripts, [words, "输入。", words])
            XCTAssertEqual(scene.starts, 1)
            XCTAssertTrue(scene.plans.first?.prompt.hasSuffix("\"\(words)\"") == true)
        }
    }

    func testQuietRevisionDoesNotOverrideAnEstablishedVoiceLevel() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_launch","arguments":{"app":"Editor"}}"#, "Editor ready", "Selection",
        ]
        func speak(_ text: String, amplitude: UInt8, start: Double) {
            session.receive(.audio(session.id, epoch: 0, pcm: Data(repeating: amplitude, count: 3200)))
            scene.speech.onTokens([
                .init(text: text, isFinal: true),
                .init(text: "<end>", isFinal: true, utteranceRangeMS: start..<(start + 100)),
            ])
        }
        speak("Open Editor", amplitude: 32, start: 0)
        let launch = try await scene.action(0)
        session.receive(launch.reply(.verified("Opened")))
        try await until { scene.results == ["Editor ready"] }
        scene.speech.onTokens([.init(text: "Old partial", isFinal: false)])
        speak("Close the window", amplitude: 1, start: 100)
        speak("Read the selection", amplitude: 1, start: 200)
        try await until { scene.results.count == 2 }
        XCTAssertEqual(scene.transcripts, ["Open Editor", "Close the window", "Read the selection"])
        XCTAssertEqual(scene.recognized, ["Open Editor", "Read the selection"])
        let prompt = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertTrue(prompt.contains("Speech evidence"))
        XCTAssertFalse(prompt.contains("Old partial") || prompt.contains("Close the window"))
    }

    func testReleasedGestureGetsBoundReadBeforeNewWorkWithoutMoreSpeech() async throws {
        try await verifyGestureRecovery(
            script: #"ACTION {"tool":"desktop_drag","arguments":{"paths":[[[1,5],[1,10]],[[2,5],[2,10]]]}}"#,
            receipt: .partialGesture(completed: 1, started: 1, total: 2))
    }

    func testInterruptedNativeBatchGetsBoundReadBeforeNewWorkWithoutMoreSpeech() async throws {
        try await verifyGestureRecovery(
            script: """
                ACTION {"tool":"desktop_batch","arguments":{"commands_json":[\
                ["mouse-click",{"xy":"7,9"}],["drag",{"from_xy":"1,5","to_xy":"1,10"}]],"stop_on_error":true}}
                """,
            receipt: .interruptedBatch(completed: 1, total: 2))
    }

    private func verifyGestureRecovery(script: String, receipt: SkydiveOutcome) async throws {
        let catalog = Data(
            """
            [{"name":"desktop_drag","description":"Move","inputSchema":{"type":"object",
            "properties":{"from_xy":{"type":"string"},"to_xy":{"type":"string"}}}},
            {"name":"desktop_mouse_click","description":"Select","inputSchema":{"type":"object",
            "properties":{"xy":{"type":"string"}}}},
            {"name":"desktop_batch","description":"Batch","inputSchema":{"type":"object",
            "properties":{"commands_json":{"type":"string"},"stop_on_error":{"type":"boolean"}}}},
            {"name":"desktop_snapshot","description":"Read","inputSchema":{"type":"object","properties":{}}}]
            """.utf8)
        let scene = Scene()
        let session = try scene.start(catalog: catalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let surface = SkydiveScreenContext(id: UUID(), app: "Editor", focus: "group")
        session.receive(.context(session.id, epoch: 0, value: surface))
        scene.planReplies = [
            script,
            #"ACTION {"tool":"desktop_drag","arguments":{"paths":[[[2,5],[2,10]]]}}"#,
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Aligned",
        ]
        scene.say("Align both items")
        let first = try await scene.action(0)
        session.receive(first.reply(receipt))
        let check = try await scene.action(1)
        XCTAssertEqual(check.action.target, "desktop_snapshot")
        XCTAssertEqual(check.action.focusID, surface.id)
        session.receive(check.reply(.verified("@s:e1 group First item aligned")))
        let next = try await scene.action(2)
        XCTAssertEqual(next.action.target, "desktop_drag")
        XCTAssertTrue(scene.plans.last?.prompt.contains("First item aligned") == true)
        session.receive(next.reply(.delivered("Released")))
        let verify = try await scene.action(3)
        session.receive(verify.reply(.verified("@t:e1 group Items aligned")))
        try await until { scene.results == ["Aligned"] }
        XCTAssertEqual(scene.starts, 1)
    }

    func testProtectedShortcutCanReplanWithoutForcingTheOriginalKey() async throws {
        let tools = Data(
            """
            [{"name":"desktop_press","description":"Press","inputSchema":{"type":"object",
            "properties":{"combo":{"type":"string"}},"required":["combo"]}},
            {"name":"desktop_close_app","description":"Quit","inputSchema":{"type":"object",
            "properties":{"app":{"type":"string"}},"required":["app"]}}]
            """.utf8)
        let scene = Scene()
        scene.planReplies = [
            #"ACTION {"tool":"desktop_press","arguments":{"combo":"cmd+q"}}"#,
            #"ACTION {"tool":"desktop_close_app","arguments":{"app":"Example"}}"#, "Closed",
        ]
        let session = try scene.start(catalog: tools)
        defer { session.close(nil) }
        scene.say("Quit Example")
        let shortcut = try await scene.action(0)
        session.receive(shortcut.reply(.retryableObservation("SHORTCUT_BLOCKED Protected shortcut not sent.")))
        let alternative = try await scene.action(1)
        XCTAssertEqual(alternative.action.target, "desktop_close_app")
        session.receive(alternative.reply(.verified("Closed")))
        try await until { scene.results == ["Closed"] }
        XCTAssertEqual(scene.hostFailures, [true, false])
    }

    func testRepeatUsesSpokenTimingEvenIfTranscriptsArriveAfterTheSwitch() throws {
        let hearing = SkydiveHearing()
        hearing.note(at: 0) { $0.surface = UUID() }
        hearing.note(at: 100) {
            $0.inFlight = "desktop_click"
            $0.action += 1
        }
        hearing.note(at: 300) {
            $0.surface = UUID()
            $0.inFlight = nil
        }
        func at(_ ms: Double) -> SkydiveSpeechInput {
            hearing.begin(at: ms)
            defer { hearing.end() }
            var input = SkydiveSpeechInput("Close", draft: "", level: nil, reference: nil)
            input.onset = hearing.onset
            return input
        }
        let first = at(120)
        let reminder = try XCTUnwrap(hearing.context(for: first, following: [at(200)]))
        let fresh = try XCTUnwrap(hearing.context(for: first, following: [at(340)]))
        XCTAssertTrue(reminder.contains("no intervening action"))
        XCTAssertTrue(fresh.contains("Before fragment 2, the surface changed"))
        XCTAssertNil(hearing.context(for: at(350), following: []))
    }

    func testDecoderCanConsumeAudioButFailToEndAnUtterance() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let first = scene.speech
        first.onTokens([.init(text: "", isFinal: false, startMS: 0, isSpeechBegan: true)])
        for part in ["Some", "Some words"] {
            for _ in 0..<5 { first.onAudioProcessed(32_000) }
            first.onTokens([.init(text: part, isFinal: false)])
            XCTAssertFalse(first.closed)
        }
        for _ in 0..<6 {
            first.onTokens([.init(text: "Some words", isFinal: false)])
            first.onAudioProcessed(32_000)
        }
        XCTAssertTrue(first.closed)
        XCTAssertEqual(scene.speechMisses, [0])
        XCTAssertTrue(scene.transcripts.isEmpty)
        scene.planReplies = ["Done"]
        scene.say("Read selection")
        try await until { scene.results == ["Done"] }
        XCTAssertEqual(scene.recognized, ["Read selection"])
    }

    func testNewImperativeAfterAFalseStartCanChangeFocus() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Editor")))
        scene.say("点点一个。")
        try await until { scene.waits == 1 }
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Files")))
        scene.planReplies = ["Done"]
        scene.say("打开第四个。")
        try await until { scene.results == ["Done"] }
        let prompt = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertFalse(prompt.contains("点点一个"))
        XCTAssertTrue(prompt.hasSuffix("打开第四个。"))
    }

    func testFocusChangesWhileDecidingCannotRetargetKeys() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let replacement = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Editor")))
        scene.beforeReady = { [weak session] in
            guard let session else { return }
            session.receive(.context(session.id, epoch: 0, value: .init(id: replacement, app: "Editor")))
        }
        let key = #"ACTION {"tool":"desktop_press","arguments":{"combo":"cmd+f"}}"#
        scene.planReplies = [key, key, #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, key, "Done"]
        scene.say("Search this document")
        let read = try await scene.action(0)
        XCTAssertEqual(scene.hostFailures, [true, true])
        XCTAssertEqual(read.action.target, "desktop_snapshot")
        session.receive(read.reply(.verified("Document")))
        let fresh = try await scene.action(1)
        XCTAssertEqual(fresh.action.target, "desktop_press")
        let action = try JSONDecoder().decode(SkydiveAction.self, from: JSONEncoder().encode(fresh.action))
        XCTAssertEqual(action.expectedSurface, replacement)
    }

    func testVoiceOnsetHoldsOnlyWritesAndResumesAfterAnEmptyEndpoint() async throws {
        let scene = Scene()
        scene.beforeReady = { [weak scene] in
            scene?.speech.onTokens([.init(text: "", isFinal: false, startMS: 0, isSpeechBegan: true)])
        }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            #"ACTION {"tool":"desktop_launch","arguments":{"app":"Notes"}}"#, "Done",
        ]
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.say("Show my notes")
        let read = try await scene.action(0)
        session.receive(read.reply(.verified("Window")))
        try await until { scene.hostFailures.count == 1 }
        XCTAssertEqual(scene.calls.count, 1)
        scene.speech.emit("<end>")
        XCTAssertEqual(scene.settledInputs, [false])
        let input = try await scene.action(1)
        XCTAssertEqual(input.action.target, "desktop_launch")
        session.receive(input.reply(.verified("Ready")))
        try await until { scene.results == ["Done"] }
    }

    func testNewSpeechRetiresAProposedWriteEvenIfSteeringIsAcceptedBeforeItResumes() async throws {
        let scene = Scene()
        var accepted = [String]()
        scene.steering = { words, _ in
            accepted.append(words)
            return true
        }
        scene.beforeReady = { [weak scene] in
            scene?.beforeReady = nil
            scene?.speech.onTokens([.init(text: "", isFinal: false, startMS: 0, isSpeechBegan: true)])
        }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_launch","arguments":{"app":"Old"}}"#, "Superseded", "Ready",
        ]
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.say("Open the selected app")
        try await until { scene.planReplies.count == 2 }
        XCTAssertTrue(scene.calls.isEmpty)
        scene.say("不不，改成另外一个。")
        XCTAssertEqual(scene.settledInputs, [true])
        try await until { !scene.results.isEmpty || !scene.failed.isEmpty }
        XCTAssertEqual(accepted, ["不不，改成另外一个。"])
        XCTAssertEqual(scene.hostFailures, [true])
        XCTAssertTrue(scene.calls.isEmpty)
        XCTAssertEqual(scene.recognized, scene.transcripts)
    }

    func testBackloggedSpeechReachesOneDecisionBeforeEitherTargetCanRun() async throws {
        let scene = Scene()
        scene.steering = { _, _ in false }
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "List ready", "Done"]
        scene.say("List the documents")
        let read = try await scene.action(0)
        for words in ["打开第二份。", "不不不，选最后那份。", "项目预算。"] {
            scene.speech.onTokens([.init(text: "", isFinal: false, startMS: 0, isSpeechBegan: true)])
            scene.say(words)
            await Task.yield()
        }
        session.receive(read.reply(.verified("List")))
        try await until { scene.results.count == 2 }
        XCTAssertEqual(scene.starts, 2)
        XCTAssertEqual(scene.calls.count, 1)
        XCTAssertEqual(scene.recognized, scene.transcripts)
        XCTAssertEqual(Set(scene.recognizedTurns.dropFirst()).count, 1)
        let request = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertTrue(request.contains("3 speech fragments"))
        XCTAssertTrue(request.hasSuffix("打开第二份。\n不不不，选最后那份。\n项目预算。"))
    }

    func testModelWaitDoesNotSpliceMisheardWordsIntoTheNextRequestOrLockOldFocus() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        scene.planReplies = [
            "WAIT_FOR_SPEECH", #"ACTION {"tool":"desktop_launch","arguments":{"app":"Maps"}}"#, "Ready",
        ]
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Notes")))
        scene.say("Open logs")
        try await until { scene.waits == 1 }
        scene.say("Hmm.")
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Finder")))
        scene.speech.onTokens([.init(text: "", isFinal: false, startMS: 0, isSpeechBegan: true)])
        scene.say("Open Maps")
        let call = try await scene.action(0)
        XCTAssertEqual(call.action.target, "desktop_launch")
        session.receive(call.reply(.verified("Maps opened")))
        try await until { !scene.results.isEmpty }
        XCTAssertEqual(scene.results, ["Ready"])
        XCTAssertEqual(scene.recognized, ["Open logs", "Open Maps"])
        XCTAssertTrue(scene.continuations.isEmpty)
        let prompt = try XCTUnwrap(scene.plans.dropFirst().first?.prompt)
        XCTAssertFalse(prompt.contains("Open logs"))
        XCTAssertTrue(prompt.hasSuffix("Open Maps"))
    }

    func testFinalSpeechDuringTurnStartupWaitsForItsID() async throws {
        let scene = Scene()
        var delivered = [String]()
        scene.steering = { text, _ in
            delivered.append(text)
            return true
        }
        scene.beforeReady = { [weak scene] in
            scene?.beforeReady = nil
            scene?.say("Include both panels")
            XCTAssertTrue(delivered.isEmpty)
        }
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Old answer", "Done"]
        scene.say("Read the list")
        let read = try await scene.action(0)
        try await until { delivered == ["Include both panels"] }
        session.receive(read.reply(.verified("Both panels")))
        try await until { scene.results == ["Done"] }
        XCTAssertEqual(Set(scene.recognizedTurns).count, 1)
    }

    func testCodexStreamsAndSteersFinalSpeechWhileHostIsRunning() async throws {
        for accepted in [true, false] {
            let scene = Scene()
            var delivered = [String]()
            scene.steering = { text, _ in
                delivered.append(text)
                return accepted
            }
            scene.partial = "Checking"
            scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Done", "Next"]
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            scene.say("Look at the current window")
            let read = try await scene.action(0)
            XCTAssertEqual(scene.responses.map(\.text), ["Checking"])
            XCTAssertEqual(scene.summaries.map(\.text), ["Comparing visible controls"])
            XCTAssertEqual(scene.summaries.first?.turn, scene.responses.first?.turn)
            scene.speech.onTokens([SpeechToken(text: "change", isFinal: false)])
            XCTAssertTrue(delivered.isEmpty)
            let background = ["嗯。", "They said close the window.", "切换切换切换切换。"]
            for phrase in background { scene.say(phrase) }
            scene.say("Use the other tab")
            try await until { delivered.count == 1 }
            XCTAssertEqual(scene.transcripts, ["Look at the current window"] + background + ["Use the other tab"])
            session.receive(read.reply(.verified("Page")))
            try await until { scene.results.count == (accepted ? 1 : 2) }
            XCTAssertEqual(delivered, ["Use the other tab"])
            XCTAssertEqual(scene.starts, 2)
            XCTAssertEqual(scene.results, accepted ? ["Next"] : ["Done", "Next"])
            XCTAssertEqual(scene.recognized, ["Look at the current window", "Use the other tab"])
            XCTAssertEqual(Set(scene.recognizedTurns).count, accepted ? 1 : 2)
        }
    }

    func testCorrectionAcknowledgedAfterTheOldAnswerIsCheckedWithoutRepeatingSpeech() async throws {
        let scene = Scene()
        var acknowledgement: CheckedContinuation<Bool, Never>?
        scene.steering = { _, _ in await withCheckedContinuation { acknowledgement = $0 } }
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        let read = #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#
        scene.planReplies = [read, "Old answer", read, "Latest answer"]
        scene.say("Check the list")
        let first = try await scene.action(0)
        scene.say("Include the second column")
        try await until { acknowledgement != nil }
        session.receive(first.reply(.verified("First column")))
        try await until { scene.planReplies.first == read }
        XCTAssertTrue(scene.results.isEmpty)
        acknowledgement?.resume(returning: true)
        let next = try await scene.action(1)
        XCTAssertEqual(next.turn, first.turn)
        XCTAssertTrue(try XCTUnwrap(scene.plans.last).prompt.contains("correction arrived"))
        XCTAssertFalse(scene.plans.contains { $0.prompt.contains("Include the second column") })
        session.receive(next.reply(.verified("Both columns")))
        try await until { scene.results == ["Latest answer"] }
        XCTAssertEqual(scene.recognized, ["Check the list", "Include the second column"])
    }

    func testActionStartedAfterSteeringNeedsNoExtraPlanningTurn() async throws {
        let scene = Scene()
        scene.steering = { _, _ in true }
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        let read = #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#
        scene.planReplies = [read, read, "Latest answer"]
        scene.say("Check the list")
        let first = try await scene.action(0)
        scene.say("Include the second column")
        try await until { scene.recognized.count == 2 }
        session.receive(first.reply(.verified("First column")))
        let next = try await scene.action(1)
        session.receive(next.reply(.verified("Both columns")))
        try await until { scene.results == ["Latest answer"] }
        XCTAssertEqual(scene.starts, 1)
    }

    func testObjectAndFollowUpVerbCanSteerAnActiveReadWithoutStartingAnotherTask() async throws {
        let scene = Scene()
        var updates = [String]()
        scene.steering = { text, _ in
            updates.append(text)
            return true
        }
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@s1:e5"}}"#, "Selected",
        ]
        scene.say("找到我的。")
        let first = try await scene.action(0)
        scene.say("项目蓝图。")
        try await until { updates.count == 1 }
        scene.say("选中。")
        try await until { scene.recognized.count == 3 }
        XCTAssertEqual(updates, ["项目蓝图。", "选中。"])
        session.receive(first.reply(.verified("@s1:e5 button 项目蓝图")))
        let click = try await scene.action(1)
        XCTAssertEqual(click.turn, first.turn)
        session.receive(click.reply(.verified("Selected")))
        try await until { scene.results == ["Selected"] }
        XCTAssertEqual(scene.starts, 1)
        XCTAssertEqual(scene.waits, 0)
    }

    func testReadOnlyCheckpointRestoresTheGoalAndCorrectionAfterConnectionRotation() async throws {
        let scene = Scene()
        scene.steering = { _, _ in true }
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Old result", "Reviewed"]
        scene.say("Inspect the title")
        let read = try await scene.action(0)
        scene.say("Include the author")
        try await until { scene.recognized.count == 2 }
        scene.hasHistory = false
        session.receive(read.reply(.verified("@s1:e3 row Title")))
        try await until { scene.results == ["Reviewed"] }
        let prompt = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertTrue(prompt.contains(#"["Inspect the title","Include the author"]"#))
        XCTAssertFalse(prompt.contains("@s1:e3"))
        XCTAssertEqual(scene.calls.count, 1)
    }

    func testUnansweredGoalSurvivesReconnectWithoutBindingAnOldTarget() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = ["WAIT_FOR_SPEECH", #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Reviewed"]
        scene.say("Review the second column")
        try await until { scene.waits == 1 }
        scene.hasHistory = false
        scene.say("I mean the pending rows.")
        let read = try await scene.action(0)
        let prompt = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertTrue(prompt.contains("Review the second column"))
        XCTAssertTrue(prompt.hasSuffix("I mean the pending rows."))
        session.receive(read.reply(.verified("Rows")))
        try await until { scene.results == ["Reviewed"] }
        XCTAssertEqual(scene.calls.count, 1)
    }

    func testDictationBodyCanBeginWithPartOrAllOfTheInputVerb() async throws {
        for body in ["入职资料", "输入法有问题"] {
            let scene = Scene()
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            scene.planReplies = ["Done"]
            scene.say("输入。")
            try await until { scene.waits == 1 }
            scene.say(body)
            try await until { scene.results == ["Done"] }
            XCTAssertEqual(scene.recognized, ["输入。", body])
            XCTAssertEqual(scene.plans.map(\.prompt), ["输入 \"\(body)\""])
        }
    }

    func testSplitCorrectionSteersOnceWithBothTranscripts() async throws {
        let scene = Scene()
        var submitted = [String]()
        scene.steering = { text, _ in
            submitted.append(text)
            return true
        }
        scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Old answer", "Done"]
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.say("Review the note")
        let read = try await scene.action(0)
        scene.say("输入。")
        await Task.yield()
        XCTAssertTrue(submitted.isEmpty)
        scene.say("输入法有问题。")
        try await until { scene.recognized.count == 3 }
        XCTAssertEqual(submitted, [#"输入 "输入法有问题。""#])
        XCTAssertEqual(scene.recognized, scene.transcripts)
        session.receive(read.reply(.verified("Note")))
        try await until { scene.results == ["Done"] }
    }

    func testDeclinedSteerKeepsSpeechInOrderAndIsNotSubmittedTwice() async throws {
        let scene = Scene()
        var attempts = [String]()
        scene.steering = { text, _ in
            attempts.append(text)
            return false
        }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            #"ACTION {"tool":"desktop_launch","arguments":{"app":"Old"}}"#, "Done", "Next", "Last",
        ]
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.say("Check the window")
        let read = try await scene.action(0)
        scene.say("Select the next tab")
        try await until { attempts.count == 1 }
        scene.say("Read its title")
        await Task.yield()
        session.receive(read.reply(.verified("Page")))
        try await until { scene.results.count == 3 }
        XCTAssertEqual(attempts, ["Select the next tab"])
        XCTAssertEqual(scene.calls.count, 1)
        XCTAssertEqual(scene.hostFailures, [false, true])
        XCTAssertEqual(scene.recognized, ["Check the window", "Select the next tab", "Read its title"])
    }

    func testUnconfirmedSteerNeverReplaysAndCancelsWaitingHost() async throws {
        let scene = Scene()
        scene.steering = { _, _ in throw SkydiveCodexIssue.connection }
        scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Ignored"]
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.say("Check the selection")
        let read = try await scene.action(0)
        scene.say("Choose the second option")
        try await until { scene.failed.count == 1 }
        session.receive(read.reply(.verified("Late")))
        XCTAssertEqual(scene.starts, 1)
        XCTAssertEqual(scene.calls.count, 1)
        XCTAssertTrue(scene.results.isEmpty)
    }

    func testDraftPreparesSurfaceForFirstDecisionWithoutSharingWordsOrStartingWork() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog, windowLabels: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        scene.speech.onTokens([SpeechToken(text: "unsettled words", isFinal: false)])
        let id = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: id, app: "Demo", focus: "group")))
        let surface = SkydiveScreenContext(id: id, app: "Demo", focus: "group", controls: ["Options"])
        session.receive(.context(session.id, epoch: 0, value: surface))
        scene.speech.onTokens([SpeechToken(text: "replacement draft", isFinal: false)])
        XCTAssertTrue(scene.parallel.isEmpty)
        XCTAssertTrue(scene.plans.isEmpty && scene.calls.isEmpty)
        scene.planReplies = ["Ready"]
        scene.say("Describe the panel")
        try await until { scene.results == ["Ready"] }
        XCTAssertEqual(scene.starts, 1)
        let prompt = try XCTUnwrap(scene.plans.first?.prompt)
        XCTAssertTrue(prompt.contains("Options"))
        XCTAssertFalse(prompt.contains("unsettled") || prompt.contains("replacement"))
        XCTAssertTrue(prompt.hasSuffix("Describe the panel"))
    }

    func testEarlySnapshotFeedsTheFirstDecisionAndPostInputVerification() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog, windowLabels: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let surface = SkydiveScreenContext(
            id: UUID(), app: "Sample", focus: "group", controls: ["Header"], controlRoles: ["checkbox"])
        scene.speech.onTokens([.init(text: "private draft", isFinal: false)])
        session.receive(.context(session.id, epoch: 0, value: surface))
        let token = try XCTUnwrap(scene.preparations.first)
        XCTAssertEqual(token.focus, surface.id)
        let controls = "@a:e1 checkbox Header\n@a:e2 button Close"
        session.receive(.preparedControls(session.id, epoch: 0, command: token.command, text: controls))
        scene.speech.onTokens([.init(text: "different draft", isFinal: false)])
        session.receive(.context(session.id, epoch: 0, value: surface))
        XCTAssertEqual(scene.preparations.count, 1)
        XCTAssertTrue(scene.calls.isEmpty && scene.plans.isEmpty && scene.recognizedTurns.isEmpty)
        scene.planReplies = [#"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#, "Enabled"]
        scene.say("Enable the header")
        let first = try await scene.action(0)
        XCTAssertEqual(first.turn, token.command)
        XCTAssertEqual(first.action.target, "desktop_click")
        let prompt = try XCTUnwrap(scene.plans.first?.prompt)
        XCTAssertTrue(prompt.contains(controls))
        XCTAssertFalse(prompt.contains("draft"))
        session.receive(first.reply(.delivered("Clicked")))
        let read = try await scene.action(1)
        XCTAssertEqual(read.action.focusID, surface.id)
        XCTAssertEqual(read.action.arguments, SkydiveAction.receiptSnapshot)
        session.receive(read.reply(.verified("@b:e1 checkbox Header [checked]")))
        try await until { scene.results == ["Enabled"] }
        XCTAssertEqual(scene.starts, 1)
        XCTAssertTrue(scene.plans.last?.prompt.contains("[checked]") == true)
        scene.planReplies = ["Ready"]
        scene.say("Inspect header")
        try await until { scene.starts == 2 }
        XCTAssertFalse(try XCTUnwrap(scene.plans.last?.prompt).contains("@a:e1"))
    }

    func testInitialControlsNeverDelaySpeechOrCrossSurfacesOrUnrelatedRequests() async throws {
        enum Variant: CaseIterable { case late, changed, unrelated, wrongEpoch, labelsDisabled }
        for variant in Variant.allCases {
            let scene = Scene()
            let session = try scene.start(catalog: controlsCatalog, windowLabels: variant != .labelsDisabled)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            let surface = SkydiveScreenContext(
                id: UUID(), app: "Sample", focus: "group", controls: ["Header"], controlRoles: ["checkbox"])
            session.receive(.context(session.id, epoch: 0, value: surface))
            scene.speech.onTokens([.init(text: "Header", isFinal: false)])
            XCTAssertEqual(scene.preparations.count, variant == .labelsDisabled ? 0 : 1)
            let token = scene.preparations.first?.command ?? UUID()
            let reply = SkydiveRequest.preparedControls(
                session.id, epoch: variant == .wrongEpoch ? 1 : 0, command: token, text: "@old:e1 checkbox Header")
            if variant != .late { session.receive(reply) }
            if variant == .changed {
                session.receive(.context(session.id, epoch: 0, value: nil))
                session.receive(.context(session.id, epoch: 0, value: surface))
                XCTAssertEqual(scene.preparations.count, 1)
            }
            scene.planReplies = ["Ready"]
            scene.say(variant == .unrelated ? "Describe the application" : "Check Header")
            if variant == .late { session.receive(reply) }
            try await until { scene.results == ["Ready"] }
            XCTAssertNotEqual(scene.recognizedTurns.first, token)
            XCTAssertFalse(try XCTUnwrap(scene.plans.first?.prompt).contains("@old:e1"))
        }
    }

    func testDraftRolesPrepareOnlyTheSameSurfaceWhenSnapshotIsUnavailable() async throws {
        for switched in [true, false] {
            let scene = Scene()
            let session = try scene.start(catalog: controlsCatalog, windowLabels: true)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            let context = SkydiveScreenContext(
                id: UUID(), app: "Sample", focus: "group", controls: ["Layout", "Header"],
                controlRoles: ["tab", "checkbox"])
            session.receive(.context(session.id, epoch: 0, value: context))
            scene.speech.onTokens([SpeechToken(text: "Private draft Layout", isFinal: false)])
            XCTAssertTrue(scene.parallel.isEmpty)
            XCTAssertTrue(scene.calls.isEmpty && scene.plans.isEmpty)
            scene.planReplies = ["Ready"]
            if switched {
                session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Other", focus: "group")))
            }
            scene.say("Check the Header")
            try await until { scene.results == ["Ready"] }
            XCTAssertTrue(scene.calls.isEmpty)
            let prompt = try XCTUnwrap(scene.plans.first?.prompt)
            XCTAssertEqual(prompt.contains("Possible matching control roles: checkbox"), !switched)
            XCTAssertEqual(prompt.contains("Layout"), !switched)
            XCTAssertFalse(prompt.contains("Private"))
            XCTAssertTrue(prompt.hasSuffix("Check the Header"))
        }
    }

    func testLateObservationRidesActualSpeechWithoutSteeringOnItsOwn() async throws {
        let scene = Scene()
        var messages = [(String, String?)]()
        scene.steering = { text, context in
            messages.append((text, context))
            return true
        }
        let session = try scene.start(catalog: controlsCatalog, windowLabels: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(id: UUID(), app: "Demo", focus: "group", controls: ["Panels"])
        session.receive(.context(session.id, epoch: 0, value: context))
        scene.speech.onTokens([SpeechToken(text: "Inspect", isFinal: false)])
        scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "OK", "Updated"]
        scene.say("Inspect this window")
        let read = try await scene.action(0)
        let changed = SkydiveScreenContext(id: context.id, app: "Demo", focus: "group", controls: ["Details"])
        session.receive(.context(session.id, epoch: 0, value: changed))
        XCTAssertTrue(messages.isEmpty)
        scene.say("Include details")
        try await until { !messages.isEmpty }
        XCTAssertEqual(messages.first?.0, "Include details")
        let delta = try XCTUnwrap(messages[0].1)
        XCTAssertTrue(delta.contains("Details"))
        XCTAssertFalse(delta.contains("Panels"))
        session.receive(read.reply(.verified("Details")))
        try await until { scene.results == ["Updated"] }
    }

    func testObservationStaysLiveWithoutLearningOrHistoricalToolRanking() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog, windowLabels: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        // A late desktop report must not turn learning back on.
        let control = try XCTUnwrap(SkydiveAffordance(role: "button", label: "MemoryOnly"))
        let source = SkydiveScreenContext(
            id: UUID(), app: "Sample", title: "Document", focus: "group", controls: ["Tabs"], controlRoles: ["tab"],
            knowledge: .init(
                scope: SkydiveSurfaceInfo.digest("sample"), name: "Sample", page: "panel", revision: "1",
                kind: .desktop, controls: [control], demonstration: control))
        session.receive(.context(session.id, epoch: 0, value: source))
        scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Done", "OK", "Switched"]
        scene.say("Check the tabs")
        let read = try await scene.action(0)
        XCTAssertTrue(scene.plans[0].prompt.contains("Tabs"))
        XCTAssertTrue(scene.plans[0].prompt.contains("Possible matching control roles: tab"))
        session.receive(read.reply(.verified("@s1:e1 button Nearby")))
        try await until { scene.results.count == 1 }
        XCTAssertFalse(scene.plans[1].prompt.contains("Tabs"))
        scene.say("Describe the current view")
        try await until { scene.results.count == 2 }
        let prompt = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertTrue(prompt.contains("Tabs"))
        XCTAssertFalse(prompt.contains("desktop_snapshot returned button"))
        XCTAssertFalse(scene.plans.contains { $0.prompt.contains("MemoryOnly") })
        XCTAssertTrue(scene.guideLoads.isEmpty && scene.guides.isEmpty)
        XCTAssertFalse(prompt.contains("Nearby") || prompt.contains("@s1:e1") || prompt.contains("Check the tabs"))
        XCTAssertFalse(prompt.contains("Possible matching control roles"))
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Other", focus: "group")))
        scene.say("Inspect the other window")
        try await until { scene.results.count == 3 }
        let switched = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertFalse(switched.contains("Tabs") || switched.contains("desktop_snapshot returned button"))
    }

    func testLookupHintsStayWithinTheObservedSurface() async throws {
        enum Surface: CaseIterable { case current, disabled, protected, changed }
        for mode in Surface.allCases {
            let scene = Scene()
            let session = try scene.start(catalog: controlsCatalog, windowLabels: mode != .disabled)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            func publish() {
                let value = SkydiveScreenContext(
                    id: UUID(), app: "Panel", focus: mode == .protected ? nil : "group", controls: ["She Zhi"])
                session.receive(.context(session.id, epoch: 0, value: value))
            }
            publish()
            scene.planReplies = [#"ACTION {"tool":"desktop_find","arguments":{"name":"设置"}}"#, "Done"]
            scene.say("Inspect the labels")
            let read = try await scene.action(0)
            if mode == .changed { publish() }
            session.receive(read.reply(.retryableObservation("No such label")))
            try await until { scene.plans.count > 1 }
            let receipt = scene.plans[1].prompt
            XCTAssertEqual(receipt.contains("Nearby labels matching"), mode == .current, "\(mode)")
            if mode == .disabled || mode == .protected { XCTAssertFalse(receipt.contains("She Zhi")) }
            XCTAssertEqual(scene.calls.map(\.action.target), ["desktop_find"])
        }
    }

    func testSearchReplansFromAReadMissThroughFocusTypingAndVerification() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        XCTAssertEqual(scene.primedTools.count, 1)
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Directory")))
        scene.planReplies = [
            #"ACTION {"tool":"desktop_find","arguments":{"name":"Orchard"}}"#,
            #"ACTION {"tool":"desktop_snapshot","arguments":{"compact":true}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@s1:e1"}}"#,
            #"ACTION {"tool":"desktop_find","arguments":{"role":"textfield"}}"#,
            #"ACTION {"tool":"desktop_type","arguments":{"ref_id":"@s2:e2","text":"Orchard"}}"#,
            #"ACTION {"tool":"desktop_snapshot","arguments":{"compact":true}}"#,
            "找到一个结果",
        ]
        let steps: [(String, SkydiveOutcome)] = [
            ("desktop_find", .retryableObservation("No such label")),
            ("desktop_snapshot", .verified("@s1:e1 button Search")),
            ("desktop_click", .verified("Pressed")),
            ("desktop_find", .verified("@s2:e2 focused empty")),
            ("desktop_type", .verified("Typed")),
            ("desktop_snapshot", .verified("1 matching row")),
        ]
        scene.say("嗯，搜索 Orchard。")
        for (index, step) in steps.enumerated() {
            let call = try await scene.action(index)
            XCTAssertEqual(call.action.target, step.0)
            session.receive(call.reply(step.1))
        }
        try await until { scene.results == ["找到一个结果"] }
        XCTAssertEqual(scene.plans.count, steps.count + 1)
        XCTAssertEqual(scene.starts, 1)
        let trace = scene.plans.map(\.prompt).joined()
        for value in ["Directory", "No such label", "@s1:e1", "@s2:e2", "Orchard", "1 matching row"] {
            XCTAssertTrue(trace.contains(value), value)
        }
        XCTAssertTrue(scene.plans.allSatisfy { $0.tools == scene.primedTools.first })
    }

    func testSpokenPauseRetainsTheQuestionAndEscapeClearsThePlanner() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Chat")))
        scene.planReplies = ["要发什么？", "已收到正文", "好的"]
        scene.say("嗯。我要给同事发消息。")
        try await until { scene.results.count == 1 }
        scene.say("嗯，发送。")
        try await until { scene.waits == 1 }
        XCTAssertEqual(scene.plans.count, 1)
        scene.say("今天提前开会。")
        try await until { scene.results.count == 2 }
        let request = try XCTUnwrap(scene.plans.last?.prompt)
        for value in ["Chat", "今天提前开会"] { XCTAssertTrue(request.contains(value), value) }
        XCTAssertFalse(request.contains("同事") || request.contains("要发什么"))
        XCTAssertTrue(scene.calls.isEmpty)
        XCTAssertEqual(scene.primedTools.count, 1)
        session.receive(.cancel(session.id, epoch: 1))
        scene.say("查看窗口")
        try await until { scene.results.count == 3 }
        XCTAssertEqual(scene.resets, 1)
        XCTAssertEqual(scene.plans.last?.prompt, "查看窗口")
    }

    func testFailedWorkIsAvailableToFollowUpButNoOldRefOrRejectedPayloadSurvives() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#,
            #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@s2:e7"}}"#,
            #"ACTION {"tool":"desktop_type","arguments":{"ref_id":"@s2:e8","text":"private literal"}}"#,
            "Checking the selection.",
        ]
        scene.say("Select Orchard and edit the title.")
        let read = try await scene.action(0)
        session.receive(read.reply(.verified("@s2:e7 row Orchard\n@s2:e8 field unrelated")))
        let click = try await scene.action(1)
        session.receive(click.reply(.verified("Pressed")))
        let type = try await scene.action(2)
        session.receive(type.reply(.blocked("Not available")))
        try await until { scene.failed.count == 1 }
        scene.say("Continue there.")
        try await until { scene.results.count == 1 }
        let next = try XCTUnwrap(scene.plans.last?.prompt)
        for fact in [
            "Select Orchard", "desktop_click delivered row Orchard", "desktop_type not executed", "unfinished",
        ] {
            XCTAssertTrue(next.contains(fact), fact)
        }
        XCTAssertFalse(next.contains("@s2") || next.contains("private literal") || next.contains("unrelated"))
        XCTAssertEqual(scene.calls.count, 3)
    }

    func testSpeechDuringPreparationKeepsTheLiteralOrReplacesTheGoal() async throws {
        for (body, expected) in [("打开下一项。", #"输入 "打开下一项。""#), ("不对，换一个项目。", "不对，换一个项目。")] {
            let scene = Scene()
            var received = [String]()
            scene.steering = { text, _ in
                received.append(text)
                return true
            }
            scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Old", "Updated"]
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            scene.say("打开项目，然后输入。")
            let read = try await scene.action(0)
            scene.say(body)
            try await until { scene.recognized.count == 2 }
            XCTAssertEqual(received, [expected])
            session.receive(read.reply(.verified("Read")))
            try await until { scene.results == ["Updated"] }
            XCTAssertEqual(scene.calls.count, 1)
        }
    }

    func testPrepareBeforeBodyAndResumeAfterHistoryRotates() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog, windowLabels: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let scope = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "group")
        session.receive(.context(session.id, epoch: 0, value: scope))
        scene.planReplies = [
            "WAIT_FOR_SPEECH", #"ACTION {"tool":"desktop_click","arguments":{"ref_id":"@a:e1"}}"#,
            "WAIT_FOR_SPEECH", #"ACTION {"tool":"desktop_type","arguments":{"ref_id":"@b:e2","text":"Title"}}"#, "Done",
        ]
        scene.say("打开项目，然后输入。")
        let read = try await scene.action(0)
        XCTAssertEqual(read.action.focusID, scope.id)
        session.receive(read.reply(.verified("@a:e1 button Project")))
        let open = try await scene.action(1)
        XCTAssertTrue(try XCTUnwrap(scene.plans.last).prompt.contains("@a:e1"))
        XCTAssertEqual(open.action.target, "desktop_click")
        let editor = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "text_field")
        session.receive(.context(session.id, epoch: 0, value: editor))
        session.receive(open.reply(.verified("Opened")))
        try await until { scene.waits == 1 }
        XCTAssertEqual(scene.calls.count, 2)
        scene.hasHistory = false
        scene.speech.onTokens([.init(text: "Tit", isFinal: false)])
        let prefetch = try XCTUnwrap(scene.preparations.last)
        XCTAssertEqual(prefetch.focus, editor.id)
        session.receive(
            .preparedControls(session.id, epoch: 0, command: prefetch.command, text: "@b:e2 textfield [focused]"))
        XCTAssertEqual(scene.calls.count, 2)
        scene.say("Title")
        let edit = try await scene.action(2)
        XCTAssertEqual(edit.turn, prefetch.command)
        XCTAssertEqual(scene.continuations, [open.turn])
        XCTAssertEqual(edit.action.target, "desktop_type")
        let prompt = try XCTUnwrap(scene.plans.last).prompt
        XCTAssertTrue(prompt.contains("打开项目") && prompt.contains("desktop_click") && prompt.hasSuffix(#"输入 "Title""#))
        XCTAssertTrue(prompt.contains("@b:e2"))
        XCTAssertFalse(prompt.contains("@a:e1"))
        session.receive(edit.reply(.verified("Typed")))
        try await until { scene.results == ["Done"] }
    }

    func testWaitAfterNavigationRetainsTheCurrentTaskWithoutReissuingNavigation() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_launch","arguments":{"app":"Sample"}}"#,
            "WAIT_FOR_SPEECH", "Ready",
        ]
        scene.say("Start editing in Sample.")
        let launch = try await scene.action(0)
        session.receive(launch.reply(.verified("Opened")))
        try await until { scene.waits == 1 }
        scene.say("Use this for the title.")
        try await until { scene.results == ["Ready"] }
        let prompt = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertTrue(scene.plans[1].prompt.contains("desktop_launch delivered Sample"))
        XCTAssertFalse(prompt.contains("awaitingSpeech") || prompt.contains("desktop_launch"))
        XCTAssertFalse(prompt.contains("WAIT_FOR_SPEECH"))
        XCTAssertTrue(prompt.hasSuffix("Use this for the title."))
        XCTAssertEqual(scene.calls.count, 1)
    }

    func testOptedInWorkspaceImageBelongsOnlyToTheMatchingNativeReceipt() async throws {
        let scene = Scene()
        let session = try scene.start(
            catalog: screenshotCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Sample")))
        let key = "native-" + UUID().uuidString
        scene.planReplies = [
            #"TOOL \#(key) {"tool":"desktop_screenshot","arguments":{"app":"Sample"}}"#,
            #"TOOL native-\#(UUID()) {"tool":"desktop_list_windows","arguments":{}}"#,
            "Finished",
        ]
        scene.say("Check the current view and open windows.")
        let capture = try await scene.action(0)
        let png = Data("Synthetic workspace pixels".utf8)
        func preview(_ id: UUID, _ bytes: Data) -> SkydiveRequest {
            .screenshotPart(
                capture.session, command: capture.turn, call: id, offset: 0, total: bytes.count, bytes: bytes,
                evidence: #"{"frame_id":"abc456abc456","image_content_xywh":[30,22,800,400],"window_id":"w-7"}"#,
                workspace: true)
        }
        session.receive(preview(UUID(), Data([0])))
        session.receive(preview(capture.id, png))
        let next = try await scene.action(1)
        session.receive(preview(capture.id, png))
        session.receive(next.reply(.verified("Sample window")))
        try await until { scene.results == ["Finished"] }
        XCTAssertEqual(scene.workspacePlans.map(\.png), [png])
        let receipt = try XCTUnwrap(scene.workspacePlans.first?.receipt)
        let fields = try JSONDecoder().decode([String: String].self, from: Data(receipt.utf8))
        XCTAssertEqual(fields["call"], key)
        XCTAssertEqual(fields["tool"], "desktop_screenshot")
        XCTAssertTrue(fields["observation"]?.contains("image_content_xywh") == true)
        XCTAssertTrue(fields["observation"]?.contains("including margins") == true)
        XCTAssertFalse(receipt.contains("Bounds are global"))
        XCTAssertEqual(scene.plans.count, 2)
        for text in scene.plans.map(\.prompt) + [receipt] {
            XCTAssertFalse(text.contains(png.base64EncodedString()) || text.contains("Synthetic workspace pixels"))
        }
    }

    func testMissingForegroundDoesNotAuthorizeASharedCrop() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: screenshotCatalog, codexVision: true)
        defer { session.close(nil) }
        scene.planReplies = [#"ACTION {"tool":"desktop_screenshot","arguments":{}}"#, "Done"]
        scene.say("Inspect the front document.")
        let capture = try await scene.action(0)
        session.receive(
            .screenshotPart(
                capture.session, command: capture.turn, call: capture.id, offset: 0, total: 1, bytes: Data([1]),
                evidence: "Synthetic crop", workspace: true))
        try await until { scene.results == ["Done"] }
        XCTAssertTrue(scene.workspacePlans.isEmpty)
        XCTAssertEqual(scene.hostFailures, [true])
    }

    private func deliverPanelImage(to session: SkydiveSession, for capture: Call) -> Data {
        var png = Data([137, 80, 78, 71, 13, 10, 26, 10]) + Data(repeating: 0, count: 16)
        png[19] = 200
        png[23] = 100
        session.receive(
            .screenshotPart(
                capture.session, command: capture.turn, call: capture.id, offset: 0, total: png.count, bytes: png,
                evidence: #"{"frame_id":"abc456abc456","image_content_xywh":[0,0,200,100],"window_id":"w-7"}"#,
                workspace: true))
        return png
    }

    func testMissingOpeningFrameDoesNotConsumeAnExplicitRead() async throws {
        let scene = Scene()
        let signals = SkydiveSignals()
        scene.signals = signals
        let session = try scene.start(catalog: screenshotCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Sample", focus: "group")))
        scene.beforeReady = { XCTAssertNotNil(signals.opening) }
        scene.eyeAnswers = ["Panel (10,30,60,80) | available"]
        scene.planReplies = [#"ACTION {"tool":"desktop_screenshot","arguments":{}}"#, "Done"]
        scene.say("Inspect the options.")
        let opening = try await scene.action(0)
        session.receive(opening.reply(.blocked("No current frame.")))
        let requested = try await scene.action(1)
        XCTAssertEqual(requested.action.target, "desktop_screenshot")
        XCTAssertNotEqual(requested.id, opening.id)
        let png = deliverPanelImage(to: session, for: requested)
        try await until { scene.results == ["Done"] }
        XCTAssertEqual(scene.hostFailures, [false])
        XCTAssertEqual(scene.pictures, [png])
        XCTAssertEqual(scene.calls.count, 2)
    }

    func testCanvasWithToolbarPreparesOneMapAndResolvesAreaWithoutASecondVisualCall() async throws {
        let scene = Scene()
        let signals = SkydiveSignals()
        scene.signals = signals
        var catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: controlsCatalog) as? [[String: Any]])
        let screenshot = try XCTUnwrap(JSONSerialization.jsonObject(with: screenshotCatalog) as? [[String: Any]])
        catalog.append(try XCTUnwrap(screenshot.first))
        let session = try scene.start(catalog: JSONSerialization.data(withJSONObject: catalog), codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let scope = SkydiveScreenContext(
            id: UUID(), app: "Browser", focus: "webarea", controls: ["Preferences"], isBrowser: true,
            webControls:
                "@web0123456789abcdef:e1 button Preferences [xy 180,25]\ncanvas Main [xy 100,50] [bounds 0,0,200,100]")
        session.receive(.context(session.id, epoch: 0, value: scope))
        scene.beforeReady = { XCTAssertNotNil(signals.opening) }
        scene.eyeAnswers = ["= Indicator (22,12)\nPanel (10,30,60,80) | available\nSettings (180,25)"]
        scene.planReplies = [
            #"ACTION {"tool":"desktop_screenshot","arguments":{}}"#,
            #"ACTION {"tool":"desktop_mouse_click","arguments":{"point_id":"v1.1"}}"#,
            "Done",
        ]
        scene.say("Select the panel")
        let capture = try await scene.action(0)
        XCTAssertEqual(capture.action.target, "desktop_screenshot")
        let png = deliverPanelImage(to: session, for: capture)
        let action = try await scene.action(1)
        try assertBoundClick(action, frame: "abc456abc456", xy: "35,55")
        session.receive(action.reply(.verified("Panel selected")))
        try await until { scene.results == ["Done"] }
        XCTAssertEqual(scene.pictures, [png])
        XCTAssertEqual(scene.calls.count, 2)
    }

    func testStreamedTargetsReleaseDecisionBeforeTheRestOfTheInventory() async throws {
        let scene = Scene()
        let signals = SkydiveSignals()
        scene.signals = signals
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var complete = false
        let rows = "New panel\nExpand (30,10)\nCollapse (60,10)\n"
        let extra = "Preferences (25,50)\nShortcut Z"
        scene.eyeStream = { _, _, _, emit in
            try emit("New panel\nExpand (30,10)\nCollapse (60,")
            try emit("10)\nPre")
            for await _ in gate { break }
            try emit(String(extra.dropFirst(3)))
            complete = true
            return rows + extra
        }
        let session = try scene.start(catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let focus = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: focus, app: "Sample", focus: "group")))
        scene.planReplies = [
            #"ACTION {"tool":"desktop_mouse_click","arguments":{"frame_id":"aaaaaaaabbbb","xy":"100,120"}}"#,
            "Done",
        ]
        var report: String?
        scene.beforeAnswer = {
            XCTAssertFalse(complete)
            release.yield()
            await signals.eye.finish()
            report = signals.take()
        }
        scene.say("Open the options.")
        let click = try await scene.action(0)
        var png = Data([137, 80, 78, 71, 13, 10, 26, 10]) + Data(repeating: 0, count: 16)
        png[19] = 150
        png[23] = 150
        let frame = SkydiveActionPreview(
            png: png, context: focus, window: 5, bounds: [0, 0, 150, 150],
            frameID: "0123456789ab", pixelBounds: [0, 0, 150, 150], captureOffsetMS: 20)
        session.receive(
            .reply(session.id, command: click.turn, call: click.id, result: .delivered("ok"), preview: frame))
        try await until { scene.results == ["Done"] }
        let first = try XCTUnwrap(scene.workspacePlans.first?.receipt)
        XCTAssertTrue(first.contains("v1.1") && first.contains("v1.2"))
        XCTAssertFalse(first.contains("Preferences") || first.contains("Pre\""))
        let note = try XCTUnwrap(report)
        XCTAssertTrue(note.contains("Preferences") && note.contains("v1.3") && note.contains("Shortcut Z"))
        XCTAssertFalse(note.contains("Expand"))
        guard case .progressive(let firstMS) = scene.deliveries.first else {
            return XCTFail("Missing first target time")
        }
        XCTAssertGreaterThanOrEqual(firstMS, 0)
        XCTAssertEqual(scene.calls.count, 1)
    }

    func testChangedWorkspacePushesOnceInsideDecisionWithoutTakingDesktopSlot() async throws {
        let scene = Scene()
        let signals = SkydiveSignals()
        scene.signals = signals
        let session = try scene.start(catalog: controlsCatalog, codexVision: true)
        let (gates, release) = AsyncStream<Void>.makeStream()
        defer {
            release.finish()
            session.close(nil)
        }
        try await until { scene.listening == [0] }
        let focus = UUID()
        let view = SkydiveScreenContext(id: focus, app: "Editor", focus: "group", controls: ["Inspect"])
        session.receive(.context(session.id, epoch: 0, value: view))
        scene.planReplies = [#"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Done"]
        var deciding = false
        scene.beforeAnswer = {
            deciding = true
            for await _ in gates { break }
        }
        scene.eyeAnswers = ["Panel", "Additional choices (20,40)"]
        scene.say("Inspect the options.")
        let read = try await scene.action(0)
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        let anchor = "0123456789ab"
        let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
        let frame = SkydiveActionPreview(
            png: png, context: focus, window: 5, bounds: [0, 0, 160, 100], frameID: anchor,
            pixelBounds: [0, 0, 160, 100], capturedUptimeMS: now - 10)
        session.receive(
            .reply(session.id, command: read.turn, call: read.id, result: .verified("Panel"), preview: frame))
        try await until { deciding }
        let next = png + Data([7])
        func push(_ base: String, _ context: UUID, _ when: Int, _ bytes: Data) {
            session.receive(
                .scene(
                    session.id, epoch: 0, command: read.turn, after: base,
                    capturedUptimeMS: when, context: context, png: bytes))
        }
        push("123456789abc", focus, now, next)
        push(anchor, UUID(), now, next)
        push(anchor, focus, now - 10, next)
        push(anchor, focus, now, png)
        push(anchor, focus, now, Data([1]))
        push(anchor, focus, now, next)
        push(anchor, focus, now, next + Data([8]))
        await signals.eye.finish()
        XCTAssertEqual(scene.pictures, [png, next])
        XCTAssertEqual(scene.deliveries, [.background])
        XCTAssertEqual(scene.calls.count, 1)
        let note = try XCTUnwrap(signals.take())
        XCTAssertTrue(
            note.contains("Live change after #1") && note.contains("#2") && note.contains("Additional choices"))
        XCTAssertFalse(note.contains("frame_id=") || note.contains("v2."))
        XCTAssertNil(signals.take())
        release.yield()
        try await until { scene.results == ["Done"] }
    }

    func testActionPreviewStaysWithItsOperationAndFocus() async throws {
        let scene = Scene()
        let session = try scene.start(
            catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let focus = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: focus, app: "Sample")))
        let key = "native-" + UUID().uuidString
        scene.planReplies = [
            #"TOOL \#(key) {"tool":"desktop_snapshot","arguments":{}}"#,
            #"TOOL native-\#(UUID()) {"tool":"desktop_snapshot","arguments":{}}"#,
            "Finished",
        ]
        scene.say("Read the current controls.")
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        for (index, context) in [focus, UUID()].enumerated() {
            let read = try await scene.action(index)
            let frame = SkydiveActionPreview(
                png: png, context: context, window: 5, bounds: [30, 50, 400, 200],
                frameID: index == 0 ? "abc456abc456" : "bbb333bbb333", pixelBounds: [0, 0, 800, 400])
            session.receive(
                .reply(read.session, command: read.turn, call: read.id, result: .verified("Visible"), preview: frame))
        }
        try await until { scene.results == ["Finished"] }
        XCTAssertEqual(scene.workspacePlans.map(\.png), [png])
        XCTAssertTrue(scene.workspacePlans.first?.receipt.contains(key) == true)
        XCTAssertTrue(scene.workspacePlans.first?.receipt.contains("w-5") == true)
        XCTAssertFalse(scene.plans.last?.prompt.contains("w-5") == true)
        XCTAssertTrue(scene.workspacePlans.first?.receipt.contains("frame_id=abc456abc456") == true)
        XCTAssertFalse(scene.plans.last?.prompt.contains("bbb333bbb333") == true)
    }

    func testPointerPreviewAfterFocusChangeRequiresBothMatchingContexts() async throws {
        let scene = Scene()
        let session = try scene.start(
            catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let first = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: first, app: "Sample")))
        scene.planReplies = [
            #"TOOL native-\#(UUID()) {"tool":"desktop_click","arguments":{"ref_id":"@e9"}}"#,
            #"TOOL native-\#(UUID()) {"tool":"desktop_click","arguments":{"ref_id":"@e3"}}"#,
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Done",
        ]
        scene.say("Select both controls.")
        for index in 0..<2 {
            let call = try await scene.action(index)
            let current = UUID()
            session.receive(.context(session.id, epoch: 0, value: .init(id: current, app: "Sample")))
            let frame = SkydiveActionPreview(
                png: Data([137, 80, 78, 71, 13, 10, 26, 10]), context: current, window: 3,
                bounds: [30, 50, 400, 200], inputContext: first)
            session.receive(
                .reply(call.session, command: call.turn, call: call.id, result: .delivered("ok"), preview: frame))
        }
        let verify = try await scene.action(2)
        session.receive(verify.reply(.verified("Selection")))
        try await until { scene.results == ["Done"] }
        XCTAssertEqual(scene.workspacePlans.count, 1)
        XCTAssertTrue(scene.workspacePlans.first?.receipt.contains("w-3") == true)
    }

    func testVisualFeedbackDistinguishesMidActionPixelsFromALaterFrame() async throws {
        let scene = Scene()
        let session = try scene.start(
            catalog: controlsCatalog, codexVision: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let focus = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: focus, app: "Sample")))
        scene.planReplies = [
            #"TOOL native-\#(UUID()) {"tool":"desktop_click","arguments":{"ref_id":"@e5"}}"#,
            #"TOOL native-\#(UUID()) {"tool":"desktop_click","arguments":{"ref_id":"@e6"}}"#,
            #"TOOL native-\#(UUID()) {"tool":"desktop_click","arguments":{"ref_id":"@e7"}}"#,
            "Done",
        ]
        scene.say("Select all three controls.")
        let ids = ["aaaaaaaaaaaa", "bbbbbbbbbbbb", "cccccccccccc"]
        for (index, offset) in [-22, -17, 13].enumerated() {
            let call = try await scene.action(index)
            let frame = SkydiveActionPreview(
                png: Data([137, 80, 78, 71, 13, 10, 26, 10, index == 2 ? 2 : 1]), context: focus, window: 5,
                bounds: [30, 50, 400, 200], frameID: ids[index], pixelBounds: [0, 0, 400, 200],
                captureOffsetMS: offset, unchangedAfterReturn: index == 1 ? true : nil,
                stableSinceFrameID: index > 0 ? ids[index - 1] : nil, changedSinceFrameID: index == 2 ? ids[1] : nil)
            session.receive(
                .reply(call.session, command: call.turn, call: call.id, result: .delivered("ok"), preview: frame))
        }
        try await until { scene.results == ["Done"] }
        XCTAssertEqual(scene.workspacePlans.count, 3)
        XCTAssertTrue(scene.workspacePlans.first?.receipt.contains("22 ms before tool return") == true)
        let confirmed = try XCTUnwrap(scene.workspacePlans.dropFirst().first?.receipt)
        XCTAssertTrue(confirmed.contains("17 ms before tool return"))
        XCTAssertTrue(confirmed.contains("unchanged pixels after return"))
        XCTAssertTrue(confirmed.contains("nearly unchanged"))
        XCTAssertFalse(confirmed.contains("may be partial"))
        let changed = try XCTUnwrap(scene.workspacePlans.last?.receipt)
        XCTAssertTrue(changed.contains("13 ms after tool return"))
        XCTAssertTrue(changed.contains("A small portion of the view changed"))
        XCTAssertFalse(changed.contains(ids[1]))
    }

    func testPrimaryRequestExcludesAutomaticWindowLabelsAndImages() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let context = SkydiveScreenContext(
            id: UUID(), app: "Editor", title: "Private title", focus: "textfield Private value",
            controls: ["Private control"])
        session.receive(.context(session.id, epoch: 0, value: context))
        scene.speech.onTokens([SpeechToken(text: "Open a different file", isFinal: false)])
        XCTAssertEqual(scene.drafts.last?.text, "Open a different file")
        XCTAssertTrue(scene.plans.isEmpty && scene.calls.isEmpty)
        scene.planReplies = ["OK"]
        scene.say("Organize the table")
        try await until { scene.results == ["OK"] }
        XCTAssertEqual(scene.models, ["GPT-6.1 Terra"])
        XCTAssertEqual(scene.plans.count, 1)
        XCTAssertEqual(scene.primedTools, scene.plans.map(\.tools))
        let request = try XCTUnwrap(scene.plans.first?.prompt)
        XCTAssertTrue(request.contains("Editor") && request.contains("textfield"))
        XCTAssertTrue(request.hasSuffix("Organize the table"))
        XCTAssertFalse(request.contains("different file"))
        XCTAssertFalse(request.contains("Private"))
        XCTAssertTrue(scene.workspacePlans.isEmpty && scene.calls.isEmpty)
    }

    func testPartialSpeechReplacesOnlyItsUnsettledSuffixAndClearsAtEachEndpoint() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        scene.speech.emit("请帮我")
        for suffix in ["打开", "打开", "打开邮件", "打开微信"] {
            scene.speech.onTokens([SpeechToken(text: suffix, isFinal: false)])
        }
        XCTAssertTrue(scene.recognized.isEmpty)
        scene.say("打开微信")
        XCTAssertEqual(scene.drafts.map(\.text), ["请帮我", "请帮我打开", "请帮我打开邮件", "请帮我打开微信", ""])
        XCTAssertEqual(scene.recognized, ["请帮我打开微信"])
        scene.speech.onTokens([SpeechToken(text: "discard", isFinal: false)])
        scene.speech.emit("<end>")
        XCTAssertEqual(scene.drafts.suffix(2).map(\.text), ["discard", ""])
        XCTAssertEqual(scene.speechMisses, [0])
        XCTAssertEqual(scene.transcripts, ["请帮我打开微信"])
        XCTAssertEqual(scene.recognized.count, 1)
    }

    func testSpeechRepairKeepsTheOutstandingActionAndFinalsButInvalidatesTheOldDraft() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_launch","arguments":{"app":"Editor"}}"#,
            "Editor ready", "Selected", "Read",
        ]
        scene.say("Open Editor")
        let launch = try await scene.action(0)
        scene.say("Select the heading")
        let old = scene.speech
        old.onTokens([SpeechToken(text: "Unfinished", isFinal: false)])
        session.receive(.restartSpeech(session.id, epoch: 1))
        XCTAssertFalse(old.closed)
        session.receive(.restartSpeech(session.id, epoch: 0))
        XCTAssertTrue(old.closed)
        let next = scene.speech
        session.receive(.restartSpeech(session.id, epoch: 0))
        XCTAssertTrue(next === scene.speech)
        old.onAudioProcessed(32_000)
        old.emit("late")
        old.emit("<end>")
        old.onFailure(CaptureProblem(active: .fixture("late failure")))
        XCTAssertEqual(scene.drafts.last?.text, "")
        XCTAssertEqual(scene.speechMisses, [0])
        next.onAudioProcessed(31_360)
        XCTAssertTrue(scene.processed.isEmpty)
        next.onAudioProcessed(640)
        XCTAssertEqual(scene.processed, [0])
        scene.say("Read the selection")
        XCTAssertEqual(scene.transcripts, ["Open Editor", "Select the heading", "Read the selection"])
        XCTAssertEqual(scene.recognized, ["Open Editor"])
        session.receive(launch.reply(.verified("Opened")))
        try await until { scene.results.count == 3 }
        XCTAssertEqual(scene.recognized, scene.transcripts)
        XCTAssertEqual(scene.calls.count, 1)
        XCTAssertTrue(scene.failures.isEmpty)
    }

    func testFailingRecognizerCannotLoopOrReviveAfterStop() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        try await until { scene.listening == [0] }
        let failed = scene.speech
        let problem = CaptureProblem(active: .fixture("Audio backlog"))
        failed.onFailure(problem)
        XCTAssertTrue(failed.closed)
        XCTAssertTrue(scene.failures.isEmpty)
        let replacement = scene.speech
        replacement.onFailure(problem)
        XCTAssertEqual(scene.failures, [.speech])
        session.receive(.restartSpeech(session.id, epoch: 0))
        replacement.onAudioProcessed(32_000)
        XCTAssertTrue(scene.processed.isEmpty)
        XCTAssertTrue(scene.speech === replacement)
        XCTAssertTrue(replacement.closed)
    }

    func testOversizedUtteranceNeverErasesTheVisibleDraftOrRunsAPrefix() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        scene.speech.onTokens([SpeechToken(text: "Draft", isFinal: false)])
        scene.speech.emit(String(repeating: "长", count: 1400))
        XCTAssertEqual(scene.drafts.map(\.text), ["Draft"])
        scene.speech.emit("<end>")
        XCTAssertEqual(scene.speechMisses, [0])
        XCTAssertTrue(scene.transcripts.isEmpty && scene.recognized.isEmpty && scene.calls.isEmpty)
    }

    func testPauseBeforeTheObjectCannotStartPlanningOrActing() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = ["Done"]
        scene.say("我想让你帮我写一封。")
        try await until { scene.waits == 1 }
        XCTAssertTrue(scene.calls.isEmpty && scene.plans.isEmpty)
        scene.say("给团队的通知。")
        try await until { scene.results == ["Done"] }
        XCTAssertEqual(scene.plans.map(\.prompt), ["我想让你帮我写一封给团队的通知。"])
    }

    func testQueuedFragmentsShareOneGoalAndKeepTheFollowingCommandSeparate() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_snapshot","arguments":{}}"#, "Ready", "Drafted", "Saved",
        ]
        scene.say("Check the editor")
        let read = try await scene.action(0)
        scene.say("起草一份。")
        scene.say("项目说明。")
        scene.say("保存文件。")
        session.receive(read.reply(.verified("Editor")))
        try await until { scene.results.count == 3 }
        XCTAssertEqual(scene.starts, 3)
        XCTAssertEqual(scene.recognized, scene.transcripts)
        XCTAssertEqual(Array(scene.plans.suffix(2).map(\.prompt)), ["起草一份项目说明。", "保存文件。"])
        XCTAssertEqual(Set(scene.recognizedTurns.dropFirst().prefix(2)).count, 1)
        XCTAssertEqual(Set(scene.recognizedTurns).count, 3)
    }

    func testQueuedSpeechUsesEachPreviousResultAndPreservesClauseBoundaries() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        scene.planReplies = [
            #"ACTION {"tool":"desktop_launch","arguments":{"app":"Editor"}}"#,
            "Editor ready", "New document ready", "Text entered", "Three words",
        ]
        scene.say("Open Editor")
        let launch = try await scene.action(0)
        let followUps = ["Create a document", "Type", "A short note", "Count the words"]
        for text in followUps { scene.say(text) }
        XCTAssertEqual(scene.transcripts, ["Open Editor"] + followUps)
        XCTAssertEqual(scene.recognized, ["Open Editor"])
        XCTAssertTrue(scene.busy.isEmpty)
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Editor", title: "private")))
        session.receive(launch.reply(.verified("Opened")))
        try await until { scene.results.count == 4 }
        XCTAssertEqual(scene.recognized, ["Open Editor"] + followUps)
        XCTAssertEqual(scene.transcripts, ["Open Editor"] + followUps)
        XCTAssertEqual(scene.waits, 1)
        XCTAssertEqual(scene.calls.count, 1)
        let next = scene.plans.suffix(3).map(\.prompt)
        XCTAssertFalse(next.first?.contains("Editor ready") == true)
        XCTAssertTrue(next.first?.contains(#""app":"Editor""#) == true)
        XCTAssertFalse(next.contains { $0.contains("private") })
        XCTAssertTrue(next.first?.hasSuffix("Create a document") == true)
        let joined = try XCTUnwrap(next.dropFirst().first)
        XCTAssertFalse(joined.contains("New document ready"))
        XCTAssertTrue(joined.hasSuffix(#""A short note""#))
        XCTAssertFalse(next.last?.contains("Text entered") == true)
        XCTAssertTrue(next.last?.hasSuffix("Count the words") == true)
    }

    func testSpokenStopClearsEvenAFullQueueBeforeReadiness() async throws {
        let scene = Scene()
        let session = try scene.start(autoReady: false, catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { !scene.primedTools.isEmpty }
        for index in 1...9 { scene.say("Open item \(index)") }
        XCTAssertEqual(scene.busy, [0])
        scene.say("Stop")
        scene.speech.onReady()
        try await until { scene.results == ["Stopped. Still listening."] }
        XCTAssertEqual(scene.recognized, ["Stop"])
        XCTAssertTrue(scene.plans.isEmpty)
        XCTAssertTrue(scene.calls.isEmpty)
    }

    func testEscapeDropsPendingAudioLateCallbacksAndOldReplies() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        let old = scene.speech
        scene.planReplies = [
            #"ACTION {"tool":"desktop_launch","arguments":{"app":"Mail"}}"#,
            #"ACTION {"tool":"desktop_launch","arguments":{"app":"Notes"}}"#,
        ]
        scene.say("Open Mail")
        let first = try await scene.action(0)
        scene.say("Pending")
        scene.say("Open Contacts")
        scene.say("Show the first entry")
        XCTAssertTrue(scene.busy.isEmpty)
        session.receive(.cancel(session.id, epoch: 1))
        session.receive(.cancel(session.id, epoch: 1))
        try await until { scene.listening.last == 1 }
        XCTAssertTrue(old.closed)
        old.onAudioProcessed(32_000)
        scene.speech.onAudioProcessed(0)
        XCTAssertTrue(scene.processed.isEmpty)
        scene.speech.onAudioProcessed(640)
        XCTAssertEqual(scene.processed, [1])
        old.emit("Old transcript")
        old.emit("<end>")
        old.onFailure(CaptureProblem(active: .fixture("Old failure")))
        session.receive(first.reply(.verified("Stale reply")))
        session.receive(.audio(session.id, epoch: 0, pcm: Data(count: 32)))
        session.receive(.audio(UUID(), epoch: 1, pcm: Data(count: 32)))
        session.receive(.audio(session.id, epoch: 1, pcm: Data(count: 3)))
        session.receive(.audio(session.id, epoch: 1, pcm: Data(count: 32_002)))
        session.receive(.audio(session.id, epoch: 1, pcm: Data(count: 8)))
        XCTAssertEqual(scene.speech.bytes, 8)
        scene.say("Open Notes")
        let next = try await scene.action(1)
        XCTAssertNotEqual(next.turn, first.turn)
        session.receive(.stop(session.id))
        session.receive(next.reply(.verified("After stop")))
        session.receive(.stop(session.id))
        XCTAssertTrue(scene.speech.closed)
        XCTAssertEqual(scene.ended, 1)
        XCTAssertEqual(scene.plans.map(\.prompt), ["Open Mail", "Open Notes"])
        XCTAssertTrue(scene.results.isEmpty)
    }

    func testEscDuringLookupPreventsSendingStaleObservationsToCodexOrClicking() async throws {
        let scene = Scene()
        scene.planReplies = [#"ACTION {"tool":"desktop_find","arguments":{"name":"Sample"}}"#]
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let request = "Activate the Sample control"
        scene.say(request)
        let find = try await scene.action(0)
        session.receive(.cancel(session.id, epoch: 1))
        session.receive(find.reply(.verified("@sample:e1 button Sample")))
        try await until { scene.listening.last == 1 }
        XCTAssertEqual(scene.calls.map(\.action.target), ["desktop_find"])
        XCTAssertEqual(scene.plans.map(\.prompt), [request])
    }

    func testCodexFailureAndRecursionNeverInvokeAnotherPlanner() async throws {
        for scenario in ["unavailable", "recursive"] {
            let scene = Scene()
            if scenario == "recursive" {
                scene.planReplies = [#"ACTION {"tool":"codex","arguments":{"target":"Another plan"}}"#]
            }
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            scene.say("Activate the Sample control")
            try await until { scene.failed.count == 1 }
            XCTAssertEqual(scene.plans.count, 1, scenario)
            XCTAssertTrue(scene.calls.isEmpty, scenario)
            XCTAssertEqual(scene.starts, 1)
        }
    }

    func testProviderFailuresReportTheCauseAndKeepListening() async throws {
        let cases: [(SkydiveCodexIssue, SkydiveNotice)] = [
            (.signIn, .codexSignIn), (.invalidResponse, .invalidResponse), (.model, .modelUnavailable),
            (.rejected, .requestRejected), (.usageLimit, .usageLimit), (.routerCredits, .routerCredits),
            (.routerRateLimit, .routerRateLimit), (.routerKey, .routerKey),
        ]
        for (issue, notice) in cases {
            let scene = Scene()
            scene.planReplies = ["unused"]
            scene.beforeAnswer = { throw issue }
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            scene.say("Activate the Sample control")
            try await until { scene.failed.count == 1 && scene.listening == [0, 0] }
            XCTAssertEqual(scene.failed, [notice.rawValue])
            XCTAssertEqual(scene.starts, 1)
            XCTAssertTrue(scene.calls.isEmpty && scene.ended == 0)
        }
    }

    func testUnavailableCodexStopsBeforeListening() async throws {
        let scene = Scene()
        let session = try scene.start(codexReachable: false, catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.ended == 1 }
        XCTAssertEqual(scene.failures, [.codex])
        XCTAssertTrue(scene.listening.isEmpty && scene.calls.isEmpty)
        XCTAssertTrue(scene.plans.isEmpty)
    }

}

extension SkydiveSessionTests {
    private var dependentSteps: String {
        #"""
        ACTION {"tool":"desktop_plan","arguments":{"steps":[
            {"op":"click","role":"button","label":"Panel","unless":{"role":"button","label":"Details"}},
            {"op":"click","role":"button","label":"Details"},
            {"op":"expect","role":"button","label":"Done","state":"selected"}
        ]}}
        """#
    }

    private func planPage(_ name: String, _ ref: String, focus: UUID? = nil) throws -> SkydiveOutcome {
        let page = SkydivePlanPage(
            text: "\(ref) button \(name)",
            controls: [
                .init(ref: ref, role: "button", label: name, states: ["selected"])
            ], complete: true, focusID: focus)
        return .verified(String(decoding: try JSONEncoder().encode(page), as: UTF8.self))
    }

    func testPracticedTabSelectionRebindsFreshControlsAfterReloadWithoutAskingThePlanner() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog, memory: Data())
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let tab = try XCTUnwrap(SkydiveAffordance(role: "tab", label: "Overview"))
        let surface = SkydiveSurfaceInfo(
            scope: SkydiveSurfaceInfo.digest("sample.editor"), name: "Sample", page: "workspace",
            revision: "1", kind: .desktop, controls: [tab])
        let plan = #"""
            ACTION {"tool":"desktop_plan","arguments":{"steps":[
                {"op":"click","role":"tab","label":"Overview",
                 "verify":{"role":"tab","label":"Overview","state":"selected"}}
            ]}}
            """#
        func page(_ ref: String, selected: Bool) throws -> SkydiveOutcome {
            let page = SkydivePlanPage(
                text: "\(ref) tab Overview" + (selected ? " [selected]" : ""),
                controls: [.init(ref: ref, role: "tab", label: "Overview", states: selected ? ["selected"] : [])],
                complete: true, focusID: nil)
            return .verified(String(decoding: try JSONEncoder().encode(page), as: UTF8.self))
        }

        for round in 1...4 {
            // Leave and re-enter the app so the only learned state comes from saved guide events.
            if round > 1 { session.receive(.context(session.id, epoch: 0, value: nil)) }
            let context = SkydiveScreenContext(
                id: UUID(), app: "Sample", bundle: "sample.editor", focus: "group", controls: ["Overview"],
                controlRoles: ["tab"], appVersion: "1", knowledge: surface)
            session.receive(.context(session.id, epoch: 0, value: context))
            XCTAssertEqual(scene.guideLoads.count, round)
            let load = try XCTUnwrap(scene.guideLoads.last)
            XCTAssertEqual(load.scope, surface.scope)
            session.receive(.guides(session.id, epoch: 0, ticket: load.ticket, records: Array(scene.guides.values)))
            if round <= 3 { scene.planReplies = [plan, "Overview shown"] }
            let first = scene.calls.count
            let ref = "@fresh\(round):e1"
            scene.say("Select the Overview tab")
            let read = try await scene.action(first)
            XCTAssertEqual(read.action.target, "desktop_snapshot")
            session.receive(read.reply(try page(ref, selected: false)))
            let click = try await scene.action(first + 1)
            XCTAssertEqual(click.action.target, "desktop_click")
            XCTAssertEqual(
                try JSONDecoder().decode([String: String].self, from: XCTUnwrap(click.action.arguments)),
                ["ref_id": ref])
            session.receive(click.reply(.delivered("ok")))
            let check = try await scene.action(first + 2)
            XCTAssertEqual(check.action.target, "desktop_snapshot")
            XCTAssertEqual(check.action.planWait?.state, "selected")
            session.receive(check.reply(try page("@after\(round):e2", selected: true)))
            try await until { scene.results.count == round || !scene.failed.isEmpty }
            XCTAssertTrue(scene.failed.isEmpty)
            XCTAssertEqual(scene.starts, min(round, 3))
            let skills = scene.guides.values.filter { $0.kind == .skill }
            XCTAssertEqual(skills.count, 1)
            let skill = try XCTUnwrap(skills.first)
            XCTAssertEqual(skill.successes, round)
            XCTAssertEqual(skill.status, round < 3 ? .verified : .practiced)
        }
        XCTAssertEqual(scene.results.last, "Selected Overview.")
        XCTAssertEqual(scene.models.count, 3)
        XCTAssertTrue(scene.parallel.contains { $0.kind == .skill && $0.state == .used })
    }

    func testPlanBindsEachInputToNewEvidenceInOneHostCall() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Sample", focus: "group")))
        scene.planReplies = [dependentSteps, "Details shown"]
        scene.say("Expand the details in the panel")
        let initial = try await scene.action(0)
        let lease = try XCTUnwrap(initial.action.planID)
        XCTAssertEqual(initial.action.target, "desktop_snapshot")
        session.receive(initial.reply(try planPage("Panel", "@first:e1")))
        for (index, ref) in ["@first:e1", "@second:e9"].enumerated() {
            let click = try await scene.action(1 + index * 2)
            XCTAssertEqual(click.action.planID, lease)
            XCTAssertEqual(click.action.target, "desktop_click")
            XCTAssertEqual(
                try JSONDecoder().decode([String: String].self, from: XCTUnwrap(click.action.arguments)),
                ["ref_id": ref])
            session.receive(click.reply(.delivered("ok")))
            let read = try await scene.action(2 + index * 2)
            XCTAssertEqual(read.action.planID, lease)
            XCTAssertEqual(read.action.target, "desktop_snapshot")
            XCTAssertEqual(read.action.planWait?.label, index == 0 ? "Details" : nil)
            let page = try index == 0 ? planPage("Details", "@second:e9") : planPage("Done", "@final:e2")
            session.receive(read.reply(page))
        }
        try await until { scene.results == ["Details shown"] }
        XCTAssertEqual(scene.hostFailures, [false])
        XCTAssertEqual(scene.calls.count, 5)
        XCTAssertEqual(Set(scene.paths.map(\.id)), [lease])
        guard case .started(let args) = scene.paths.first?.update else { return XCTFail("Missing plan trace") }
        XCTAssertTrue(args?.contains("Details") == true)
        XCTAssertEqual(
            Array(scene.paths.map(\.update).dropFirst()),
            [
                .step(number: 1, operation: "click"), .step(number: 2, operation: "click"),
                .step(number: 3, operation: "expect"), .finished(failed: false),
            ])
        let reply = try XCTUnwrap(scene.plans.last?.prompt)
        XCTAssertTrue(reply.contains("3 expect: observed"))
        XCTAssertTrue(reply.contains("@final:e2"))
        XCTAssertFalse(reply.contains("@first:e1"))
    }

    func testPlanWaitsForNewEditorAndTypesOnlyOnceOnFreshEmptyEvidence() async throws {
        let scene = Scene()
        // Only a desktop that reports editor bounds can offer typing in a plan.
        let catalog = String(decoding: controlsCatalog, as: UTF8.self).replacingOccurrences(
            of: #""compact":{"type":"boolean"}"#,
            with: #""compact":{"type":"boolean"},"include_bounds":{"type":"boolean"}"#)
        let session = try scene.start(catalog: Data(catalog.utf8))
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let old = UUID()
        let fresh = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: old, app: "Sample", focus: "button")))
        scene.planReplies = [
            #"""
            ACTION {"tool":"desktop_plan","arguments":{"steps":[
                {"op":"click","label":"Add"},{"op":"type","text":"Heading"}
            ]}}
            """#, "Heading added",
        ]
        scene.say("Add the heading")
        let initial = try await scene.action(0)
        let options = try JSONSerialization.jsonObject(with: XCTUnwrap(initial.action.arguments)) as? [String: Any]
        XCTAssertEqual(options?["include_bounds"] as? Bool, true)
        session.receive(initial.reply(try planPage("Add", "@first:e1", focus: old)))
        let click = try await scene.action(1)
        session.receive(click.reply(.delivered("ok")))
        let read = try await scene.action(2)
        XCTAssertEqual(read.action.planWait?.waitsForEditor, true)
        XCTAssertEqual(read.action.planID, initial.action.planID)
        session.receive(.context(session.id, epoch: 0, value: .init(id: fresh, app: "Sample", focus: "textfield")))
        func editor(_ state: String) throws -> SkydiveOutcome {
            let page = SkydivePlanPage(
                text: "@new:e5 textfield",
                controls: [.init(ref: "@new:e5", role: "textfield", label: "", states: ["focused", state])],
                complete: true, focusID: fresh, waitMilliseconds: 74)
            return .verified(String(decoding: try JSONEncoder().encode(page), as: UTF8.self))
        }
        session.receive(read.reply(try editor("empty")))
        let type = try await scene.action(3)
        let args = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(type.action.arguments))
        XCTAssertEqual(args, ["ref_id": "@new:e5", "text": "Heading"])
        session.receive(type.reply(.delivered("ok")))
        let verify = try await scene.action(4)
        session.receive(verify.reply(try editor("valueMatched")))
        try await until { !scene.hostFailures.isEmpty }
        XCTAssertEqual(scene.hostFailures, [false])
        XCTAssertEqual(
            scene.calls.map { $0.action.target },
            [
                "desktop_snapshot", "desktop_click", "desktop_snapshot", "desktop_type", "desktop_snapshot",
            ])
    }

    func testPlanRebindsAfterExpectedFocusChangeAndRejectsStaleEvidence() async throws {
        for stale in [false, true] {
            let scene = Scene()
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            let old = UUID()
            let fresh = UUID()
            session.receive(.context(session.id, epoch: 0, value: .init(id: old, app: "Sample", focus: "group")))
            scene.planReplies = [
                #"""
                ACTION {"tool":"desktop_plan","arguments":{"steps":[
                  {"op":"click","role":"button","label":"Panel","verify":{"role":"button","label":"Details","state":"selected"}},
                  {"op":"branch","when":{"role":"button","label":"Details","state":"selected"},
                   "then":[{"op":"click","role":"button","label":"Details"}],"otherwise":[{"op":"yield"}]},
                  {"op":"yield"}
                ]}}
                """#, "Details shown",
            ]
            scene.say("Open the details panel")
            let initial = try await scene.action(0)
            session.receive(initial.reply(try planPage("Panel", "@first:e1")))
            let first = try await scene.action(1)
            session.receive(.context(session.id, epoch: 0, value: nil))
            session.receive(first.reply(.delivered("ok")))
            let after = try await scene.action(2)
            XCTAssertEqual(after.action.planID, initial.action.planID)
            XCTAssertEqual(after.action.target, "desktop_snapshot")
            XCTAssertEqual(after.action.planWait?.state, "selected")
            session.receive(.context(session.id, epoch: 0, value: .init(id: fresh, app: "Sample", focus: "button")))
            let page = SkydivePlanPage(
                text: "@next:e2 button Details",
                controls: [
                    .init(ref: "@next:e2", role: "button", label: "Details", states: ["selected"])
                ], complete: true, focusID: stale ? old : fresh, waitMilliseconds: 51)
            session.receive(after.reply(.verified(String(decoding: try JSONEncoder().encode(page), as: UTF8.self))))
            if !stale {
                let second = try await scene.action(3)
                XCTAssertEqual(second.action.target, "desktop_click")
                session.receive(second.reply(.delivered("ok")))
                let final = try await scene.action(4)
                session.receive(final.reply(try planPage("Done", "@last:e1")))
            }
            try await until { !scene.hostFailures.isEmpty }
            XCTAssertEqual(scene.hostFailures.first, stale)
            XCTAssertEqual(scene.calls.count, stale ? 3 : 5)
            if !stale {
                XCTAssertTrue(scene.plans.last?.prompt.contains("branch: then") == true)
                XCTAssertTrue(scene.plans.last?.prompt.contains("Yielded at step") == true)
            }
        }
    }

    func testUntilCanObserveDelayedControlsWithoutReplayingAnInput() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let focus = UUID()
        session.receive(.context(session.id, epoch: 0, value: .init(id: focus, app: "Sample", focus: "group")))
        scene.planReplies = [
            #"""
            ACTION {"tool":"desktop_plan","arguments":{"steps":[
                {"op":"until","role":"row","label":"Preview"},
                {"op":"branch","when":{"role":"button","label":"Update"},
                 "then":[{"op":"click","role":"button","label":"Update"}],"otherwise":[{"op":"yield"}]}
            ]}}
            """#, "Preview ready",
        ]
        scene.say("Check the preview")
        let first = try await scene.action(0)
        XCTAssertEqual(first.action.planWait?.timeoutMilliseconds, 2000)
        session.receive(first.reply(try planPage("Loading", "@first:e1", focus: focus)))
        let second = try await scene.action(1)
        XCTAssertEqual(second.action.target, "desktop_snapshot")
        XCTAssertLessThan(try XCTUnwrap(second.action.planWait?.timeoutMilliseconds), 2000)
        let page = SkydivePlanPage(
            text: "@fresh:e1 row Preview", controls: [.init(ref: "@fresh:e1", role: "row", label: "Preview")],
            complete: true, focusID: focus)
        session.receive(second.reply(.verified(String(decoding: try JSONEncoder().encode(page), as: UTF8.self))))
        try await until { !scene.hostFailures.isEmpty }
        XCTAssertEqual(scene.hostFailures, [false])
        XCTAssertEqual(scene.calls.count, 2)
        XCTAssertTrue(scene.plans.last?.prompt.contains("branch: otherwise") == true)
    }

    func testPlanNeverContinuesOnUncertainInputOrChangedWindow() async throws {
        for changed in [false, true] {
            let scene = Scene()
            let session = try scene.start(catalog: controlsCatalog)
            defer { session.close(nil) }
            try await until { scene.listening == [0] }
            session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Sample", focus: "group")))
            scene.planReplies = [dependentSteps, "Stopped"]
            scene.say("Expand the details in the panel")
            let initial = try await scene.action(0)
            session.receive(initial.reply(try planPage("Panel", "@first:e1")))
            let click = try await scene.action(1)
            if changed {
                session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Other", focus: "group")))
                session.receive(click.reply(.delivered("ok")))
            } else {
                session.receive(click.reply(.uncertain("timed out")))
                let read = try await scene.action(2)
                XCTAssertEqual(read.action.target, "desktop_snapshot")
                session.receive(read.reply(try planPage("Details", "@second:e9")))
            }
            try await until { !scene.hostFailures.isEmpty }
            XCTAssertEqual(scene.hostFailures.first, true)
            XCTAssertEqual(scene.calls.filter { $0.action.target == "desktop_click" }.count, 1)
        }
    }

    func testPlanHoldsBackRemainingInputsOnAcceptedSpeech() async throws {
        let scene = Scene()
        scene.steering = { _, _ in true }
        let session = try scene.start(catalog: controlsCatalog)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Sample", focus: "group")))
        scene.planReplies = [dependentSteps, "Old answer", "Revised"]
        scene.say("Expand the details in the panel")
        let read = try await scene.action(0)
        scene.say("Use the other panel")
        try await until { scene.recognized.last == "Use the other panel" }
        session.receive(read.reply(try planPage("Panel", "@first:e1")))
        try await until { scene.results == ["Revised"] }
        XCTAssertEqual(scene.hostFailures, [true])
        XCTAssertEqual(scene.calls.count, 1)
    }

    func testPlanWaitsForTheControlThenReadsItsActualReference() async throws {
        let scene = Scene()
        var entries = try XCTUnwrap(JSONSerialization.jsonObject(with: controlsCatalog) as? [[String: Any]])
        let properties = [
            "text": ["type": "string"], "window_id": ["type": "string"], "timeout": ["type": "integer"],
        ]
        entries.append([
            "name": "desktop_wait", "description": "Wait",
            "inputSchema": ["type": "object", "properties": properties] as [String: Any],
        ])
        let session = try scene.start(catalog: JSONSerialization.data(withJSONObject: entries))
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        session.receive(.context(session.id, epoch: 0, value: .init(id: UUID(), app: "Sample", focus: "group")))
        scene.planReplies = [dependentSteps, "Details shown"]
        scene.say("Expand the details in the panel")
        let sequence: [(String, SkydiveOutcome)] = [
            ("desktop_snapshot", try planPage("Panel", "@first:e1")),
            ("desktop_click", .delivered("ok")),
            ("desktop_snapshot", try planPage("Loading", "@pending:e1")),
            ("desktop_wait", .verified("Ready")),
            ("desktop_snapshot", try planPage("Details", "@second:e9")),
            ("desktop_click", .delivered("ok")),
            ("desktop_snapshot", try planPage("Done", "@last:e7")),
        ]
        for (index, expected) in sequence.enumerated() {
            let call = try await scene.action(index)
            XCTAssertEqual(call.action.target, expected.0)
            XCTAssertEqual(call.action.planID, scene.calls.first?.action.planID)
            session.receive(call.reply(expected.1))
        }
        try await until { scene.results == ["Details shown"] }
        XCTAssertEqual(scene.hostFailures, [false])
    }
}

extension SkydiveSessionTests {
    func testLiveLiteralRevisionsOnlyWriteFinalSpeech() async throws {
        let scene = Scene()
        let session = try scene.start(catalog: controlsCatalog, windowLabels: true)
        defer { session.close(nil) }
        try await until { scene.listening == [0] }
        let surface = SkydiveScreenContext(
            id: UUID(), app: "Editor", focus: "textfield", controls: ["标题"], controlRoles: ["text_field"])
        session.receive(.context(session.id, epoch: 0, value: surface))
        scene.speech.onTokens([.init(text: "在标题输入「旧", isFinal: false)])
        let token = try XCTUnwrap(scene.preparations.first)
        session.receive(
            .preparedControls(
                session.id, epoch: 0, command: token.command, text: "@s:e1 textfield 标题 [focused] [can type] [empty]"))
        XCTAssertTrue(scene.plans.isEmpty && scene.calls.isEmpty)
        scene.speech.onTokens([.init(text: "在标题输入「新的草", isFinal: false)])
        XCTAssertTrue(scene.calls.isEmpty)
        scene.planReplies = [#"ACTION {"tool":"desktop_type","arguments":{"ref_id":"@s:e1","text":"新的草稿"}}"#, "已完成"]
        scene.say("在标题输入「新的草稿」。")
        let call = try await scene.action(0)
        XCTAssertEqual(call.action.target, "desktop_type")
        let fields = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(call.action.arguments))
        XCTAssertEqual(fields["text"], "新的草稿")
        XCTAssertFalse(try XCTUnwrap(scene.plans.first).prompt.contains("旧"))
        session.receive(call.reply(.delivered("Input dispatched.")))
        let read = try await scene.action(1)
        XCTAssertEqual(read.action.target, "desktop_snapshot")
        session.receive(read.reply(.inputObserved("@s:e1 textfield 标题 [value matches last input]")))
        try await until { scene.results == ["已完成"] }
        XCTAssertEqual(scene.calls.count, 2)
    }
}
