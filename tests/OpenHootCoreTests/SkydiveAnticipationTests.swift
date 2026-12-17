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

    private func until(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .milliseconds(500)
        while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(ready())
    }
}
