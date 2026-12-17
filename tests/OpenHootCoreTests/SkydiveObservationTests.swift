import Foundation
import OpenHootContracts
import OpenHootSupport
import XCTest

@testable import OpenHootApplication
@testable import OpenHootExecution

@MainActor
final class SkydiveObservationTests: XCTestCase {
    private static let met =
        #"{"criterion":"Both versions present","verdict":"met","description":"Both versions are accounted for","missingEvidence":""}"#
    private static let mismatch =
        #"{"criterion":"Footer visible","verdict":"mismatch","description":"Footer missing","missingEvidence":""}"#
    private static let unknown =
        #"{"criterion":"Footer visible","verdict":"unknown","description":"Cropped view","missingEvidence":"Page boundary"}"#

    func testCoalescesChangesInvalidatesStaleResultsAndSkipsProtectedFocus() async throws {
        var inputs = [String]()
        var readers = [CheckedContinuation<String, Never>]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { input, _ in
            inputs.append(input)
            return await withCheckedContinuation { readers.append($0) }
        }
        let id = UUID()
        func surface(_ label: String) -> SkydiveScreenContext {
            .init(id: id, app: "App", focus: "group private-value", controls: [label])
        }
        let first = surface("One")
        observer.update(first)
        try await until { readers.count == 1 }
        XCTAssertFalse(inputs[0].contains("private-"))
        observer.update(surface("Two"))
        let last = surface("Three")
        observer.update(last)
        readers.removeFirst().resume(returning: #"{"description":"Obsolete"}"#)
        try await until { readers.count == 1 }
        XCTAssertEqual(inputs.count, 2)
        XCTAssertTrue(inputs[1].contains("Three"))
        XCTAssertNil(observer.context(for: first, starting: true))
        XCTAssertFalse(try XCTUnwrap(observer.context(for: last, starting: true)).contains("Obsolete"))
        readers.removeFirst().resume(returning: #"{"description":"Fresh"}"#)
        try await until { observer.context(for: last, starting: true)?.contains("Fresh") == true }
        observer.update(last)
        XCTAssertNil(observer.context(for: last, starting: false))
        let protected = SkydiveScreenContext(id: UUID(), app: "Other", title: "Secret")
        observer.update(protected)
        XCTAssertNil(observer.context(for: protected, starting: true))
        observer.reset()
        XCTAssertNil(observer.context(for: last, starting: true))
        XCTAssertEqual(inputs.count, 2)
    }

    func testLocalOnlyChangesDoNotTriggerInferenceAndExpiredInterpretationsCannotReturn() async throws {
        var reads = 0
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { _, _ in
            reads += 1
            return #"{"description":"Reply \#(reads)"}"#
        }
        defer { observer.reset() }
        let id = UUID()
        let surface = SkydiveScreenContext(id: id, app: "Demo", focus: "button label")
        let updated = SkydiveScreenContext(id: id, app: "Demo", focus: "button other")
        let start = ContinuousClock.now
        observer.update(surface, at: start)
        try await until { observer.context(for: surface, starting: true)?.contains("Reply 1") == true }
        observer.update(updated, at: start + .milliseconds(200))
        XCTAssertNil(observer.context(for: updated, starting: false))
        XCTAssertEqual(reads, 1)
        observer.update(updated, at: start + .seconds(3))
        XCTAssertFalse(try XCTUnwrap(observer.context(for: updated, starting: true)).contains("Reply 1"))
        try await until { observer.context(for: updated, starting: true)?.contains("Reply 2") == true }
    }

    func testSpeechAdvancesOnlyTheLatestPendingSurfaceAndKeepsTheSharedRateLimit() async throws {
        var inputs = [String]()
        var times = [ContinuousClock.Instant]()
        let interval = Duration.milliseconds(60)
        let observer = SkydiveObservation(settle: .seconds(10), minimumInterval: interval) { input, preview in
            XCTAssertNil(preview)
            inputs.append(input)
            times.append(.now)
            return #"{"description":"Ready"}"#
        }
        defer { observer.reset() }
        let id = UUID()
        func surface(_ name: String) -> SkydiveScreenContext {
            .init(
                id: id, app: "Demo", focus: "group private", controls: [name, "Options"],
                controlRoles: ["text_field", "private-role"])
        }
        observer.update(surface("Old"))
        try await Task.sleep(for: .milliseconds(5))
        observer.update(surface("Current"))
        observer.speechStarted()
        observer.speechStarted()
        try await until(timeout: 0.5) { inputs.count == 1 }
        XCTAssertTrue(inputs[0].contains("Current"))
        XCTAssertTrue(inputs[0].contains(#""controlRoles":["text_field","other"]"#))
        XCTAssertFalse(inputs[0].contains("private"))
        observer.speechStarted()
        observer.update(surface("New"))
        observer.speechStarted()
        try await until(timeout: 0.5) { inputs.count == 2 }
        XCTAssertTrue(inputs[1].contains("New"))
        XCTAssertGreaterThanOrEqual(times[1] - times[0], interval - .milliseconds(1))
    }

    func testFinalizedGoalDoesNotWaitForTheSurfaceToSettle() async throws {
        var inputs = [String]()
        let observer = SkydiveObservation(settle: .seconds(10)) { input, _ in
            inputs.append(input)
            return Self.met
        }
        defer { observer.reset() }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Demo", focus: "group"))
        try await Task.sleep(for: .milliseconds(5))
        observer.visualGoal("Compare versions", turn: turn, preview: Data([1]))
        try await until(timeout: 0.5) { !inputs.isEmpty }
        XCTAssertEqual(inputs, [#"{"finalizedRequest":"Compare versions"}"#])
        XCTAssertTrue(try XCTUnwrap(observer.takeCriteria(turn: turn)).contains("Both versions"))
        XCTAssertEqual(observer.takeAssessment(turn: turn)?.verdict, .met)
        XCTAssertNil(observer.takeAssessment(turn: turn))
    }

    func testNewestGoalTakesTheNextSharedSlotBeforeAPendingSurface() async throws {
        let interval = Duration.milliseconds(80)
        var inputs = [String]()
        var times = [ContinuousClock.Instant]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: interval) { input, preview in
            times.append(.now)
            inputs.append(input)
            return preview == nil ? #"{"description":"Ready"}"# : Self.met
        }
        defer { observer.reset() }
        let id = UUID()
        observer.update(.init(id: id, app: "Demo", focus: "group", controls: ["First"]))
        try await until(timeout: 0.5) { inputs.count == 1 }
        observer.update(.init(id: id, app: "Demo", focus: "group", controls: ["Second"]))
        try await Task.sleep(for: .milliseconds(5))
        let obsolete = UUID()
        observer.visualGoal("Obsolete", turn: obsolete, preview: Data([1]))
        observer.invalidateGoal(turn: obsolete)
        let current = UUID()
        observer.visualGoal("Review changes", turn: current, preview: Data([1]))
        observer.visualGoal("Review changes", turn: current, preview: Data([1]))
        try await until(timeout: 0.5) { inputs.count == 3 }
        XCTAssertEqual(inputs.count, 3)
        XCTAssertEqual(try XCTUnwrap(inputs.dropFirst().first), #"{"finalizedRequest":"Review changes"}"#)
        XCTAssertTrue(try XCTUnwrap(inputs.last).contains("Second"))
        XCTAssertNil(observer.takeCriteria(turn: obsolete))
        XCTAssertNotNil(observer.takeCriteria(turn: current))
        for (start, end) in zip(times, times.dropFirst()) {
            XCTAssertGreaterThanOrEqual(end - start, interval - .milliseconds(1))
        }
    }

    func testVisualGoalUsesOnlyTheChosenCropAndIsSupersededBySteering() async throws {
        var inputs = [String]()
        var replies = [CheckedContinuation<String, Never>]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { input, crop in
            XCTAssertEqual(crop, input.contains("finalizedRequest") ? Data([1]) : nil)
            inputs.append(input)
            if input.contains("finalizedRequest") {
                return await withCheckedContinuation { replies.append($0) }
            }
            return #"{"description":"Visible"}"#
        }
        defer { observer.reset() }
        let surface = SkydiveScreenContext(id: UUID(), app: "Demo", title: "Private", focus: "group")
        let turn = UUID()
        observer.update(surface)
        observer.visualGoal("Compare the two versions", turn: turn, preview: Data([1]))
        try await until { replies.count == 1 }
        let first = try XCTUnwrap(inputs.first(where: { $0.contains("finalizedRequest") }))
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: Data(first.utf8)),
            ["finalizedRequest": "Compare the two versions"])
        observer.invalidateGoal(turn: turn)
        replies.removeFirst().resume(returning: Self.met)
        try await until { observer.context(for: surface, starting: true)?.contains("Visible") == true }
        XCTAssertNil(observer.takeCriteria(turn: turn))
        observer.visualGoal(
            "Compare the two versions", turn: turn, preview: Data([1]), corrections: ["Include the footer"])
        try await until { replies.count == 1 }
        XCTAssertTrue(try XCTUnwrap(inputs.last).contains(#""laterInstructions":["Include the footer"]"#))
        replies.removeFirst().resume(returning: Self.mismatch)
        let conflict = await observer.finishAssessment(turn: turn)
        XCTAssertEqual(conflict?.verdict, .mismatch)
        XCTAssertTrue(try XCTUnwrap(conflict).prompt.contains("Footer missing"))
        XCTAssertNil(observer.takeCriteria(turn: turn))
        let other = UUID()
        observer.visualGoal("Finish the comparison", turn: other, preview: Data([1]))
        try await until { replies.count == 1 }
        replies.removeFirst().resume(returning: Self.met)
        var received: String?
        try await until {
            received = received ?? observer.takeCriteria(turn: other)
            return received != nil
        }
        XCTAssertTrue(try XCTUnwrap(received).contains("Both versions"))
        XCTAssertNil(observer.takeCriteria(turn: other))
        XCTAssertEqual(inputs.count, 4)
    }

    func testOnlyNewestSharedImageSurvivesBusyObserverAndWindowChangesDiscardItsResult() async throws {
        var frames = [Data]()
        var replies = [CheckedContinuation<String, Never>]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { _, crop in
            guard let crop else { return #"{"description":"Surface"}"# }
            frames.append(crop)
            return await withCheckedContinuation { replies.append($0) }
        }
        defer { observer.reset() }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Demo", focus: "group"))
        func submit(_ value: UInt8) {
            observer.visualGoal("Check the document", turn: turn, preview: Data([value]))
        }
        submit(1)
        try await until { replies.count == 1 }
        submit(2)
        submit(3)
        replies.removeFirst().resume(returning: Self.mismatch)
        try await until { replies.count == 1 }
        XCTAssertNil(observer.takeCriteria(turn: turn))
        XCTAssertEqual(frames, [Data([1]), Data([3])])
        submit(4)
        let next = SkydiveScreenContext(id: UUID(), app: "Other", focus: "button")
        observer.update(next)
        replies.removeFirst().resume(returning: Self.mismatch)
        try await until { observer.context(for: next, starting: true)?.contains("Surface") == true }
        XCTAssertNil(observer.takeCriteria(turn: turn))
        XCTAssertEqual(frames.count, 2)
    }

    func testOnlyCriterionCarriesAcrossActionsAndNeverAcrossAChangedObjective() async throws {
        var requests = [String]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { input, crop in
            guard crop != nil else { return #"{"description":"Surface"}"# }
            requests.append(input)
            return requests.count == 1 ? Self.unknown : Self.mismatch
        }
        defer { observer.reset() }
        let turn = UUID()
        let image = Data([3])
        observer.update(.init(id: UUID(), app: "Demo", focus: "group"))
        observer.visualGoal("Review", turn: turn, preview: image)
        try await until { requests.count == 1 }
        let note = try XCTUnwrap(observer.takeCriteria(turn: turn))
        XCTAssertTrue(note.contains("Page boundary"))
        XCTAssertTrue(note.contains("untrusted"))
        XCTAssertNil(observer.takeCriteria(turn: turn))
        let result = try XCTUnwrap(observer.takeAssessment(turn: turn))
        XCTAssertEqual(result.verdict, .unknown)
        XCTAssertEqual(result.missingEvidence, "Page boundary")
        XCTAssertNil(observer.takeAssessment(turn: turn))

        observer.invalidateGoal(turn: turn, keepingCriterion: true)
        observer.update(.init(id: UUID(), app: "Demo", focus: "text"))
        observer.visualGoal("Review", turn: turn, preview: image)
        try await until { requests.count == 2 }
        XCTAssertTrue(requests[1].contains(#""priorCriterion":"Footer visible""#))
        XCTAssertFalse(requests[1].contains("Page boundary"))
        XCTAssertFalse(requests[1].contains("Cropped view"))
        observer.visualGoal("Review", turn: turn, preview: image, corrections: ["Include latest edits"])
        XCTAssertNil(observer.takeAssessment(turn: turn))
        try await until { requests.count == 3 }
        XCTAssertFalse(requests[2].contains("priorCriterion"))
        XCTAssertTrue(requests[2].contains("Include latest edits"))
        observer.invalidateGoal(turn: turn)
        observer.visualGoal("Review", turn: turn, preview: image, corrections: ["Include latest edits"])
        try await until { requests.count == 4 }
        XCTAssertFalse(requests[3].contains("priorCriterion"))
        observer.visualGoal("New task", turn: turn, preview: image, corrections: ["Include latest edits"])
        try await until { requests.count == 5 }
        XCTAssertFalse(requests[4].contains("priorCriterion"))
        observer.visualGoal("New task", turn: turn, preview: Data())
        XCTAssertNil(observer.takeAssessment(turn: turn))
    }

    func testTerminalReviewDoesNotWaitForQueuedFramesOrSurviveCancellationAndReplacement() async throws {
        var replies = [CheckedContinuation<String, Never>]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { _, crop in
            guard crop != nil else { return #"{"description":"Surface"}"# }
            return await withCheckedContinuation { replies.append($0) }
        }
        defer { observer.reset() }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Demo", focus: "group"))
        observer.visualGoal("Review", turn: turn, preview: Data([1]))
        try await until { replies.count == 1 }
        let cancel = Task { await observer.finishAssessment(turn: turn, grace: .seconds(2)) }
        try await Task.sleep(for: .milliseconds(5))
        cancel.cancel()
        let cancelled = await cancel.value
        XCTAssertNil(cancelled)
        observer.visualGoal("Review", turn: turn, preview: Data([2]))
        let queued = await observer.finishAssessment(turn: turn, grace: .seconds(2))
        XCTAssertNil(queued)
        replies.removeFirst().resume(returning: Self.mismatch)
        try await until { replies.count == 1 }
        let pending = Task { await observer.finishAssessment(turn: turn, grace: .seconds(2)) }
        try await Task.sleep(for: .milliseconds(5))
        observer.invalidateGoal(turn: turn)
        let invalidated = await pending.value
        XCTAssertNil(invalidated)
        replies.removeFirst().resume(returning: Self.mismatch)
        observer.visualGoal("Review", turn: turn, preview: Data([3]))
        try await until { replies.count == 1 }
        let unavailable = await observer.finishAssessment(turn: turn, grace: .milliseconds(10))
        XCTAssertNil(unavailable)
        replies.removeFirst().resume(returning: Self.met)
        var late: SkydiveObservation.Assessment?
        try await until {
            late = late ?? observer.takeAssessment(turn: turn)
            return late?.verdict == .met
        }
    }

    func testMalformedReviewsCannotSubstituteForVisibleEvidence() {
        for value in [
            #"{"description":"Done"}"#,
            #"{"criterion":"Visible","verdict":"met","description":" ","missingEvidence":""}"#,
            #"{"criterion":"Visible","verdict":"mismatch","description":"Empty","missingEvidence":"More evidence"}"#,
            #"{"criterion":"","verdict":"unknown","description":"","missingEvidence":""}"#,
            #"{"criterion":"Ready","verdict":"done","description":"Done","missingEvidence":""}"#,
            Self.met.replacingOccurrences(of: "Both versions present", with: String(repeating: "X", count: 321)),
        ] {
            XCTAssertNil(try? SkydiveObservation.Assessment.parse(value))
        }
    }

    func testObserverOnlyAcceptsBoundedWorkspacePreviewsForFinalizedGoals() throws {
        let goal = #"{"finalizedRequest":"Finish the review"}"#
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        let oversized = png + Data(count: SkydiveRequest.maximumWorkspaceBytes)
        for (text, image) in [
            (#"{"app":"Editor"}"#, png), (#"{"finalizedRequest":" "}"#, png),
            (goal, Data("not PNG".utf8)), (goal, oversized),
        ] {
            XCTAssertThrowsError(
                try SkydiveObserverPolicy.turn(
                    thread: "eyes", options: SkydiveCodexSession.options(for: .init()), input: text, preview: image)
            ) {
                XCTAssertEqual($0 as? SkydiveCodexIssue, .isolation)
            }
        }
        let textOnly = try SkydiveObserverPolicy.turn(
            thread: "eyes", options: SkydiveCodexSession.options(for: .init()), input: goal)
        XCTAssertEqual(textOnly["input"] as? [[String: String]], [["type": "text", "text": goal]])
        let surfaceSchema = try XCTUnwrap(textOnly["outputSchema"] as? [String: Any])
        XCTAssertEqual(surfaceSchema["required"] as? [String], ["description"])
        let visual = try SkydiveObserverPolicy.turn(
            thread: "eyes", options: SkydiveCodexSession.options(for: .init()), input: goal, preview: png)
        let schema = try XCTUnwrap(visual["outputSchema"] as? [String: Any])
        XCTAssertEqual(schema["required"] as? [String], ["criterion", "description", "missingEvidence", "verdict"])
        let fields = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
        XCTAssertEqual(fields["verdict"]?["enum"] as? [String], ["met", "mismatch", "unknown"])
    }

    func testObserverIsAnIsolatedEphemeralThreadWithNoToolsOnSameConnection() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = root.appending(path: "observer-fixture")
        func thread(_ id: Int, _ name: String, _ mode: String, _ effort: String) -> String {
            #"{"id":\#(id),"result":{"thread":{"id":"\#(name)"},"model":"alternate-vision","approvalPolicy":"never","sandbox":{"type":"\#(mode)"},"reasoningEffort":"\#(effort)","serviceTier":"fast"}}"#
        }
        func completed(_ name: String, _ turn: String, _ text: String) -> [String] {
            [
                #"{"method":"item/completed","params":{"threadId":"\#(name)","turnId":"\#(turn)","item":{"type":"agentMessage","text":"\#(text)"}}}"#,
                #"{"method":"turn/completed","params":{"threadId":"\#(name)","turn":{"id":"\#(turn)","status":"completed","items":[]}}}"#,
            ]
        }
        let frames = [
            [#"{"id":1,"result":{}}"#], [],
            [thread(2, "main", "dangerFullAccess", "high")],
            [thread(3, "eyes", "readOnly", "low")],
            [#"{"method":"turn/started","params":{"threadId":"eyes","turn":{"id":"first"}}}"#],
            completed("main", "work", "Done") + completed("eyes", "first", "One"),
            completed("eyes", "second", "Two"),
        ]
        try IntentAgentFixture.install(at: cli, responses: frames)
        let client = IntentAgentConnection(
            kind: .codex, process: AgentProcess(wrapper: coreHelperURL()), timeout: 5, cwd: root
        ) { delay, expire in
            Task {
                try await Task.sleep(for: delay)
                expire()
            }
        }
        defer { client.close() }
        try client.start(
            launch: .init(executable: cli.path, node: nil, searchPath: "/usr/bin:/bin"),
            environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"],
            skydive: .init(configTools: .dedicated, servers: []), onExit: {})
        let options = SkydiveCodexSession.options(for: .init(model: "alternate-vision", effort: .high))
        try await client.beginSkydivePlanning(options: options, instructions: "Check", definitions: Data("[]".utf8))
        let goal = #"{"finalizedRequest":"Review window one"}"#
        let preview = Data([137, 80, 78, 71, 13, 10, 26, 10, 0, 5])
        let reader = Task { try await client.observeSkydive(goal, preview: preview) }
        defer { reader.cancel() }
        let calls = root.appending(path: "calls")
        try await until { (try? String(contentsOf: calls, encoding: .utf8).contains("Review window one")) == true }
        let answer = try await client.complete(options: options, instructions: "Check", messages: ["Speech"])
        let first = try await reader.value
        let next = try await client.observeSkydive("Window two")
        XCTAssertEqual([answer.text, first, next], ["Done", "One", "Two"])
        client.close()
        await client.finished?.value
        let requests = try Data(contentsOf: calls).split(separator: 10).map { try jsonObject(Data($0)) }
        let starts = requests.filter { $0["method"] as? String == "thread/start" }
        XCTAssertEqual(starts.count, 2)
        XCTAssertEqual(
            starts.compactMap { ($0["params"] as? [String: Any])?["model"] as? String },
            ["alternate-vision", "alternate-vision"])
        let configuration = try XCTUnwrap(starts.last?["params"] as? [String: Any])
        XCTAssertEqual(configuration["ephemeral"] as? Bool, true)
        XCTAssertEqual(configuration["sandbox"] as? String, "read-only")
        XCTAssertEqual(configuration["environments"] as? [String], [])
        XCTAssertEqual((configuration["dynamicTools"] as? [Any])?.count, 0)
        let config = try XCTUnwrap(configuration["config"] as? [String: Any])
        XCTAssertEqual(config["model_reasoning_effort"] as? String, "low")
        XCTAssertEqual(config["features.shell_tool"] as? Bool, false)
        XCTAssertEqual(config["features.unified_exec"] as? Bool, false)
        XCTAssertEqual(config["web_search"] as? String, "disabled")
        let turns = requests.filter { $0["method"] as? String == "turn/start" }
        let firstTurn = try XCTUnwrap(turns.first?["params"] as? [String: Any])
        let sandbox = try XCTUnwrap(firstTurn["sandboxPolicy"] as? [String: Any])
        XCTAssertEqual(sandbox["type"] as? String, "readOnly")
        XCTAssertEqual(sandbox["networkAccess"] as? Bool, false)
        XCTAssertEqual(
            firstTurn["input"] as? [[String: String]],
            [
                ["type": "text", "text": goal],
                ["type": "image", "url": "data:image/png;base64," + preview.base64EncodedString()],
            ])
        let lastTurn = try XCTUnwrap(turns.last?["params"] as? [String: Any])
        XCTAssertEqual(lastTurn["input"] as? [[String: String]], [["type": "text", "text": "Window two"]])
        XCTAssertEqual(
            turns.compactMap { ($0["params"] as? [String: Any])?["effort"] as? String }, ["low", "high", "low"])
        XCTAssertEqual(
            turns.compactMap { ($0["params"] as? [String: Any])?["threadId"] as? String }, ["eyes", "main", "eyes"])
    }
}
