import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

@MainActor
final class SkydiveAnticipationTests: XCTestCase {
    func testPredictionBudgetIncludesTimeSpentBeforeTheSpeechEndpoint() {
        XCTAssertEqual(SkydiveDraft.allowance(lead: .milliseconds(20), complete: false), .milliseconds(75))
        XCTAssertEqual(SkydiveDraft.allowance(lead: .milliseconds(200), complete: true), .milliseconds(1300))
        XCTAssertEqual(SkydiveDraft.allowance(lead: .milliseconds(1200), complete: false), .milliseconds(300))
        XCTAssertEqual(SkydiveDraft.allowance(lead: .seconds(2), complete: true), .zero)
    }

    func testHintsAreSingleUseLimitedToOneGoalAndNeverContainArguments() async throws {
        var calls = [SkydiveAdviceMode]()
        let scene = SkydiveScreenContext(
            id: UUID(), app: "Editor", title: "Private title", focus: "group",
            controls: ["Private label"], controlRoles: ["button"])
        let hints = SkydiveAnticipation { input, mode in
            XCTAssertFalse(input.contains("Private"))
            calls.append(mode)
            return #"{"description":"Check selection"}"#
        }
        func run(_ mode: SkydiveAdviceMode, _ tool: String) {
            hints.start(mode, tool: tool, goal: "Update selection", corrections: [], surface: scene, recent: [])
        }
        run(.anticipate, "desktop_snapshot")
        run(.anticipate, "desktop_batch")
        run(.anticipate, "desktop_drag")
        try await until { !calls.isEmpty }
        XCTAssertEqual(calls, [.anticipate])
        XCTAssertTrue(hints.take(on: scene)?.contains("Check selection") == true)
        XCTAssertNil(hints.take(on: scene))
        run(.recover, "desktop_click")
        try await until { calls.count == 2 }
        XCTAssertNil(hints.take(on: .init(id: UUID(), app: scene.app)))
        XCTAssertNil(hints.take(on: scene))
        hints.reset()
        run(.anticipate, "desktop_plan")
        try await until { calls.count == 3 }
        hints.reset()
        XCTAssertNil(hints.take(on: scene))
    }

    func testLatePredictionsCannotReplaceRecoveryOrSurviveAnInterruption() async throws {
        var waiting: CheckedContinuation<String, Never>?
        var recovered = false
        var events = [SkydiveWorkActivity]()
        let scene = SkydiveScreenContext(id: UUID(), app: "Editor", focus: "group")
        let report: SkydiveWorkTrace.Report = { events.append($0) }
        let hints = SkydiveAnticipation(report: report) { _, mode in
            if mode == .anticipate { return await withCheckedContinuation { waiting = $0 } }
            recovered = true
            return #"{"description":"Recovery"}"#
        }
        hints.start(.anticipate, tool: "desktop_drag", goal: "Move", corrections: [], surface: scene, recent: [])
        try await until { waiting != nil }
        hints.start(.recover, tool: "desktop_drag", goal: "Move", corrections: [], surface: scene, recent: [])
        try await until { recovered }
        waiting?.resume(returning: #"{"description":"Obsolete"}"#)
        await Task.yield()
        XCTAssertTrue(hints.take(on: scene)?.contains("Recovery") == true)
        XCTAssertNil(hints.take(on: scene))
        hints.reset()
        XCTAssertEqual(events.filter { $0.kind == .anticipation }.map(\.state), [.started, .discarded])
        XCTAssertEqual(events.filter { $0.kind == .recovery }.map(\.state), [.started, .ready, .used])
        XCTAssertEqual(Set(events.map(\.id)).count, 2)
        XCTAssertEqual(events.compactMap(\.detail), ["desktop_drag", "desktop_drag"])
    }

    func testGoalOverlapsFirstDecisionAndOrdinaryInputsRollOnlyOnProgress() async throws {
        let scene = SkydiveScreenContext(
            id: UUID(), app: "Editor", title: "Private title", focus: "group",
            controls: ["Private one", "Private two"], controlRoles: ["button", "text_field"])
        var tools = [String]()
        let hints = SkydiveAnticipation { input, mode in
            XCTAssertEqual(mode, .anticipate)
            XCTAssertFalse(input.contains("Private"))
            let payload = try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any]
            tools.append(try XCTUnwrap(payload?["tool"] as? String))
            return #"{"description":"Check the newly focused control"}"#
        }
        defer { hints.reset() }
        var history = [String]()
        func issue(_ name: String) {
            hints.prepare(tool: name, goal: "Update selection", corrections: [], surface: scene, recent: history)
            hints.endInput()
            history.append(name)
        }
        hints.prepareGoal(goal: "Update selection", corrections: [], surface: scene, recent: history)
        try await until { tools == ["goal"] }
        issue("desktop_click")
        XCTAssertNotNil(hints.take(on: scene))
        issue("desktop_snapshot")
        issue("desktop_type")
        try await until { tools.count == 2 }
        XCTAssertNotNil(hints.take(on: scene))
        issue("desktop_type")
        issue("desktop_type")
        issue("desktop_scroll")
        try await until { tools.count == 3 }
        XCTAssertNotNil(hints.take(on: scene))
        issue("desktop_scroll")
        issue("desktop_scroll")
        issue("desktop_scroll")
        await Task.yield()
        XCTAssertEqual(tools, ["goal", "desktop_type", "desktop_scroll"])
    }

    func testRunningActionCanUseItsOwnForecastAfterExpiryButCannotCarryItIntoTheNextAction() async throws {
        let page = SkydiveScreenContext(
            id: UUID(), app: "Browser", focus: "group", isBrowser: true,
            webControls: "@web0123456789abcdef:e1 button Private [xy 12,33]\n"
                + "@web0123456789abcdef:e2 link Next [xy 20,50]")
        var events = [SkydiveWorkActivity]()
        let read: SkydiveAnticipation.Read = { input, _ in
            XCTAssertFalse(input.contains("Private") || input.contains("@web") || input.contains("12,33"))
            XCTAssertTrue(input.contains("button") && input.contains("link"))
            return #"{"description":"Check selection"}"#
        }
        let hints = SkydiveAnticipation(lifetime: .zero, report: { events.append($0) }, read: read)
        defer { hints.reset() }
        for use in [true, false] {
            events.removeAll()
            hints.prepareGoal(goal: "Select", corrections: [], surface: page, recent: [])
            hints.prepare(tool: "desktop_drag", goal: "Select", corrections: [], surface: page, recent: [])
            try await until { events.last?.state == .ready }
            if use {
                XCTAssertNotNil(hints.take(on: page))
                XCTAssertEqual(events.last?.detail, "receipt")
            }
            hints.endInput()
            XCTAssertNil(hints.take(on: page))
            XCTAssertEqual(events.last?.state, use ? .used : .discarded)
            hints.reset()
        }
    }

    func testLateSingleInputHintDrainsWithoutInterruptingTheReadOnlyThread() async throws {
        let scene = SkydiveScreenContext(id: UUID(), app: "Editor", focus: "group")
        var waiting: CheckedContinuation<String, Never>?
        var events = [SkydiveWorkActivity]()
        let report: SkydiveWorkTrace.Report = { events.append($0) }
        let hints = SkydiveAnticipation(report: report) { _, mode in
            XCTAssertEqual(mode, .anticipate)
            let answer = await withCheckedContinuation { waiting = $0 }
            XCTAssertFalse(Task.isCancelled)
            return answer
        }
        defer { hints.reset() }
        hints.prepare(tool: "desktop_press", goal: "Update", corrections: [], surface: scene, recent: [])
        try await until { waiting != nil }
        hints.endInput()
        XCTAssertNil(hints.take(on: scene))
        hints.prepare(tool: "desktop_click", goal: "Update", corrections: [], surface: scene, recent: ["desktop_press"])
        waiting?.resume(returning: #"{"description":"Stale"}"#)
        try await until { events.last?.state == .discarded }
        XCTAssertNil(hints.take(on: scene))
        XCTAssertEqual(events.map(\.state), [.started, .discarded])
    }

    func testGoalRequiresUsefulControlRolesAndRejectsReplacedControls() async throws {
        let id = UUID()
        let old = SkydiveScreenContext(
            id: id, app: "Editor", focus: "group", controls: ["A", "B"], controlRoles: ["button", "unknown"])
        let current = SkydiveScreenContext(
            id: id, app: "Editor", focus: "group", controls: ["B", "C"], controlRoles: ["button", "tab"])
        var calls = 0
        let hints = SkydiveAnticipation { _, _ in
            calls += 1
            return #"{"description":"Handoff"}"#
        }
        hints.prepareGoal(goal: "Update", corrections: [], surface: old, recent: [])
        await Task.yield()
        XCTAssertEqual(calls, 0)
        hints.prepareGoal(goal: "Update", corrections: [], surface: current, recent: [])
        try await until { calls == 1 }
        hints.focusChanged(from: current, to: old)
        XCTAssertNil(hints.take(on: old))
    }

    func testContinuationBecomesUsedOnlyWhenTheCurrentPageAcceptsIt() async throws {
        var events = [SkydiveWorkActivity]()
        let scene = SkydiveScreenContext(id: UUID(), app: "Editor", focus: "group")
        let report: SkydiveWorkTrace.Report = { events.append($0) }
        let hints = SkydiveAnticipation(report: report) { _, _ in
            #"{"steps":[{"op":"click","role":"button","state":"any"}]}"#
        }
        for valid in [false, true] {
            hints.start(.continuation, tool: "desktop_plan", goal: "Task", corrections: [], surface: scene, recent: [])
            try await until { events.last?.state == .ready }
            let page = SkydivePlanPage(
                text: "Screen data", controls: [.init(ref: "@ref", role: "button", label: "Private")], complete: valid)
            XCTAssertEqual(hints.finishPlan(on: scene, page: page) != nil, valid)
            hints.reset()
        }
        XCTAssertTrue(events.allSatisfy { $0.kind == .continuation })
        XCTAssertEqual(events.map(\.state), [.started, .ready, .discarded, .started, .ready, .used])
        XCTAssertEqual(events.compactMap(\.detail), ["desktop_plan", "desktop_plan"])
    }

    func testSingleConditionalPlanHandsOffOnlyRolesAndVerifiedState() async throws {
        let catalog = """
            [{"name":"desktop_snapshot","description":"Read","inputSchema":{"type":"object","properties":{
                "window_id":{"type":"string"},"timeout_ms":{"type":"integer"}}}},
             {"name":"desktop_click","description":"Click","inputSchema":{"type":"object","properties":{
                "ref_id":{"type":"string"}}}}]
            """
        let tools = try SkydiveTools(catalog: Data(catalog.utf8))
        let data = """
            {"steps":[{"op":"click","role":"button","label":"Private target",
                "when":{"role":"privateRole","label":"Private gate"},
                "verify":{"role":"tab","label":"Private result","state":"selected"}}]}
            """
        let plan = try SkydivePlan(Data(data.utf8), catalog: XCTUnwrap(tools.planCatalog))
        let scene = SkydiveScreenContext(id: UUID(), app: "Editor", focus: "group")
        var prepared = false
        let hints = SkydiveAnticipation { input, mode in
            XCTAssertEqual(mode, .continuation)
            XCTAssertTrue(input.contains("click button when control verify tab selected"))
            XCTAssertFalse(input.lowercased().contains("private"))
            prepared = true
            return #"{"steps":[{"op":"expect","role":"tab","state":"selected"}]}"#
        }
        hints.preparePlan(plan, goal: "Update", corrections: [], surface: scene, recent: [])
        try await until { prepared }
        let page = SkydivePlanPage(
            text: "Screen data", controls: [.init(ref: "@ref", role: "tab", label: "Private result")], complete: true)
        XCTAssertNil(hints.finishPlan(on: scene, page: page))
    }

    func testCancelledPreparationsAreSilentAndMalformedAdviceFails() async throws {
        var events = [SkydiveWorkActivity]()
        let scene = SkydiveScreenContext(id: UUID(), app: "Editor", focus: "group")
        let report: SkydiveWorkTrace.Report = { events.append($0) }
        let hints = SkydiveAnticipation(report: report) { _, _ in "malformed" }
        hints.prepare(tool: "desktop_drag", goal: "Task", corrections: [], surface: scene, recent: [])
        hints.endInput()
        hints.start(.recover, tool: "desktop_click", goal: "Task", corrections: [], surface: scene, recent: [])
        try await until { events.last?.state == .failed }
        hints.reset()
        XCTAssertEqual(events.map(\.state), [.started, .failed])
        XCTAssertTrue(events.allSatisfy { $0.kind == .recovery })
    }

    func testNoSuggestionReleasesTheLaneWithoutReportingAFailure() async throws {
        var events = [SkydiveWorkActivity]()
        let scene = SkydiveScreenContext(id: UUID(), app: "Editor", focus: "group")
        let report: SkydiveWorkTrace.Report = { events.append($0) }
        let hints = SkydiveAnticipation(report: report) { _, _ in
            events.count == 1 ? #"{"description":""}"# : #"{"description":"Check focus"}"#
        }
        hints.prepare(tool: "desktop_click", goal: "Update", corrections: [], surface: scene, recent: [])
        try await until { events.last?.state == .discarded }
        hints.prepare(
            tool: "desktop_type", goal: "Update", corrections: [], surface: scene,
            recent: ["desktop_click", "desktop_snapshot"])
        try await until { events.last?.state == .ready }
        XCTAssertNotNil(hints.take(on: scene))
        XCTAssertEqual(events.map(\.state), [.started, .discarded, .started, .ready, .used])
    }

    private func until(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .milliseconds(500)
        while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(ready())
    }
}
