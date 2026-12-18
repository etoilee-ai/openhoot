import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

@MainActor
final class SkydiveVisualControlTests: XCTestCase {
    private let surface = SkydiveScreenContext(id: UUID(), app: "Editor")
    private let first = "aaaaaaaaaaaa"
    private let second = "bbbbbbbbbbbb"
    private let third = "cccccccccccc"

    private func space(paths: Bool) throws -> SkydiveControlSpace {
        let input =
            paths
            ? #"{"mode":"paths","goal":"Trace the outline"}"#
            : #"{"mode":"keys","goal":"Navigate","keys":["left","right"]}"#
        return try XCTUnwrap(SkydiveControlSpace(data: Data(input.utf8)))
    }

    private func frame(
        _ id: String, content: UInt8 = 0, previous: String? = nil, changedFrom: String? = nil, offset: Int = 0,
        window: UInt32 = 7, width: Int = 201
    ) -> SkydiveActionPreview {
        SkydiveActionPreview(
            png: Data([137, 80, 78, 71, 13, 10, 26, 10, content]), context: surface.id, window: window,
            bounds: [-100, 40, 200, 100], frameID: id, pixelBounds: [10, 20, width, 101],
            captureOffsetMS: offset, stableSinceFrameID: previous, changedSinceFrameID: changedFrom)
    }

    private func receipt(_ view: SkydiveActionPreview?) -> SkydiveVisualControl.Receipt {
        .init(text: "Observed", failed: false, frame: view)
    }

    private func until(_ reached: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .milliseconds(400)
        while !reached(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(reached())
    }

    func testDecoderEmitsOnlyCompleteGesturesAndNeverReplaysTheFinalResponse() throws {
        var decoded = [SkydiveControlSpace.Command]()
        let parser = SkydiveControlDecoder(space: try space(paths: true)) { decoded.append($0) }
        try parser.append("P 20,50 60,1")
        XCTAssertTrue(decoded.isEmpty)
        try parser.append("00\nP 1,2 3,")
        XCTAssertEqual(decoded, [.path([[20, 50], [60, 100]])])
        try parser.append("4")
        try parser.finish("P 20,50 60,100\nP 1,2 3,4")
        XCTAssertEqual(decoded, [.path([[20, 50], [60, 100]]), .path([[1, 2], [3, 4]])])

        let stopped = SkydiveControlDecoder(space: try space(paths: true)) { decoded.append($0) }
        XCTAssertThrowsError(try stopped.append("!\nP 0,0 10,10\n"))
        XCTAssertEqual(decoded.last, .stop)
        let changed = SkydiveControlDecoder(space: try space(paths: true)) { decoded.append($0) }
        XCTAssertThrowsError(try changed.append("! Focus changed\nP 0,0 10,10\n"))
        XCTAssertEqual(decoded.last, .reassess("Focus changed"))
    }

    func testKeyDecoderWaitsForOneCompleteMatchingChoice() throws {
        var decoded = [SkydiveControlSpace.Command]()
        for reply in ["A\nB", "AB", "A B", "C", "A\n!", "left", "P 0,0 1,1"] {
            let parser = SkydiveControlDecoder(space: try space(paths: false)) { decoded.append($0) }
            try parser.append(reply)
            XCTAssertThrowsError(try parser.finish(reply))
        }
        let parser = SkydiveControlDecoder(space: try space(paths: false)) { decoded.append($0) }
        try parser.append("A")
        XCTAssertThrowsError(try parser.finish("B"))
        XCTAssertTrue(decoded.isEmpty)
        let finalOnly = SkydiveControlDecoder(space: try space(paths: false)) { decoded.append($0) }
        try finalOnly.finish("B\n")
        XCTAssertEqual(decoded, [.key("right")])
    }

    func testFirstGestureRunsBeforeGenerationEndsAndNextUsesFreshFrameID() async throws {
        let control = SkydiveVisualControl(surface: surface)
        var frames = [String]()
        var paths = [[[Int]]]()
        let result = try await control.run(
            space(paths: true),
            stream: { [self] _, goal, images, append in
                XCTAssertEqual(
                    try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8)).stage,
                    "Trace the outline")
                XCTAssertEqual(images.current, frame(first).png)
                try append("P 0,0 1000,1000\n")
                try await until { frames == [first] }
                try append("P 500,500 0,0")
                return "P 0,0 1000,1000\nP 500,500 0,0"
            }, permitted: { true },
            execute: { name, data in
                if name == "desktop_snapshot" { return self.receipt(self.frame(self.first)) }
                XCTAssertEqual(name, "desktop_drag")
                let args = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                frames.append(try XCTUnwrap(args["frame_id"] as? String))
                paths += try XCTUnwrap(args["paths"] as? [[[Int]]])
                return self.receipt(self.frame(frames.count == 1 ? self.second : self.third, previous: frames.last))
            })
        XCTAssertFalse(result.failed)
        XCTAssertEqual(frames, [first, second])
        XCTAssertEqual(paths, [[[10, 20], [210, 120]], [[110, 70], [10, 20]]])
        XCTAssertEqual(result.frame?.frameID, third)
    }

    func testQueuedGesturesNeedTheExactPriorFrameAndPostInputEvidence() async throws {
        let replies: [SkydiveActionPreview?] = [
            nil, frame(second), frame(second, previous: third), frame(second, previous: first, offset: -1),
            frame(second, previous: first, window: 8), frame(second, previous: first, width: 100),
        ]
        for reply in replies {
            let control = SkydiveVisualControl(surface: surface)
            var calls = [String]()
            _ = try await control.run(
                space(paths: true), stream: { _, _, _, _ in "P 0,0 30,40\nP 40,50 60,70\n" }, permitted: { true },
                execute: { name, _ in
                    calls.append(name)
                    return self.receipt(name == "desktop_snapshot" ? self.frame(self.first) : reply)
                })
            XCTAssertEqual(calls, ["desktop_snapshot", "desktop_drag"])
        }
    }

    func testMotionPredictionIncludesFrameAgeAndRobustDispatchDelay() {
        let info = SkydiveVisualControl.motionContext(
            before: 1000, current: 3000, dispatchTimes: [1500, 9000, 1800], now: 3100)
        XCTAssertTrue(info.contains("2000ms apart"))
        XCTAssertTrue(info.contains("1900ms before the action starts"))
        XCTAssertEqual(SkydiveVisualControl.motionContext(before: nil, current: nil, dispatchTimes: []), "")
        XCTAssertEqual(SkydiveVisualControl.motionContext(before: 200, current: 400, dispatchTimes: [40], now: 300), "")
    }

    func testObstructionHandsTheViewBackWithoutSendingInput() async throws {
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        let control = SkydiveVisualControl(surface: .init(id: surface.id, app: "Browser", isBrowser: true))
        let result = try await control.run(
            mode, initial: frame(first),
            stream: { instructions, _, _, _ in
                XCTAssertTrue(instructions.contains("Browser viewport"))
                return "! View is clipped"
            }, permitted: { true },
            execute: { _, _ in
                XCTFail("A visual observation cannot dispatch an input")
                return self.receipt(nil)
            })
        XCTAssertEqual(result.frame?.frameID, first)
        XCTAssertTrue(result.text.contains("Untrusted visual observation: View is clipped"))
        let parser = SkydiveControlDecoder(space: mode) { _ in XCTFail("Invalid mixed response") }
        XCTAssertThrowsError(try parser.finish("! View is clipped\nleft 123"))
    }

    func testMotionUsesFeedbackAndReturnsWithoutReplayingOnAStaticView() async throws {
        let control = SkydiveVisualControl(surface: surface)
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Move"}"#.utf8)))
        var steps = [SkydiveKeyHold]()
        var changed = [String]()
        let result = try await control.run(
            mode, initial: frame(first),
            stream: { instructions, goal, images, _ in
                let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                XCTAssertEqual(brief.stage, "Move")
                if steps.isEmpty {
                    return "up+right 210"
                }
                XCTAssertEqual(steps.count, 1)
                XCTAssertEqual(brief.recentInputs, ["up+right 210ms"])
                XCTAssertTrue(instructions.contains("excluding the hold"))
                XCTAssertEqual(images.before, self.frame(self.first).png)
                XCTAssertEqual(images.current, self.frame(self.second, content: 1).png)
                return "right 40ms"
            }, permitted: { true }, changed: { changed.append($0) },
            execute: { name, data in
                XCTAssertEqual(name, "desktop_hold")
                steps.append(try XCTUnwrap(SkydiveKeyHold(data: data)))
                var next = self.frame(
                    steps.count == 1 ? self.second : self.third, content: 1,
                    changedFrom: steps.count == 1 ? self.first : nil)
                next.holdTiming = .init(startedUptimeMS: 10, durationMS: steps.last!.durationMS, interrupted: false)
                return self.receipt(next)
            })
        XCTAssertEqual(steps.map(\.durationMS), [210, 40])
        XCTAssertEqual(changed, ["up+right"])
        XCTAssertEqual(result.frame?.frameID, third)
        XCTAssertTrue(result.text.contains("No visible change"))
        XCTAssertTrue(result.text.contains("up+right 210ms, right 40ms"))
        XCTAssertTrue(result.text.contains("excluding the hold"))
    }

    func testNewEvidenceRetiresOnlyTheSpeculativeSecondMove() async throws {
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        let next = frame(second, content: 1, previous: first, changedFrom: first)
        var events = [SkydiveWorkActivity]()
        let observer = SkydiveObservation(
            report: { events.append($0) },
            read: { _, _ in #"{"finding":"A more precise option is available"}"# })
        observer.update(surface)
        defer { observer.reset() }
        var inputs = [String]()
        let result = try await SkydiveVisualControl(surface: surface).run(
            mode, initial: frame(first),
            stream: { _, goal, images, _ in
                if inputs.isEmpty { return "right 180\nup 400" }
                let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                XCTAssertEqual(
                    brief.earlierObservation, "Before the last 1 input(s): A more precise option is available")
                XCTAssertEqual(brief.recentInputs.count, 1)
                XCTAssertEqual(images.current, next.png)
                return "! Reassess the precision option"
            }, observer: observer, report: { events.append($0) }, permitted: { true },
            execute: { _, data in
                inputs += try XCTUnwrap(SkydiveKeyHold(data: data)).keys
                try await self.until { events.contains { $0.kind == .review && $0.state == .ready } }
                return self.receipt(next)
            })
        XCTAssertEqual(inputs, ["right"])
        XCTAssertEqual(
            events.filter { $0.kind == .control && $0.state == .used }.compactMap(\.detail), ["input", "reassess"])
        XCTAssertTrue(result.text.contains("Reassess the precision option"))
    }

    func testPlannerMovementEvidenceTransfersOnceAndExpiresWithTheObjective() async throws {
        let feedback = SkydiveControlFeedback()
        let a = frame(first)
        let b = frame(second, content: 1)
        let hold = try XCTUnwrap(SkydiveKeyHold(data: Data(#"{"keys":["up"],"duration_ms":180}"#.utf8)))
        let observer = SkydiveObservation(minimumInterval: .zero) { _, _ in #"{"finding":"A new control appeared"}"# }
        observer.update(surface)
        defer { observer.reset() }
        let receipt = feedback.motionReceipt(
            before: a, after: b, hold: hold, request: "Position precisely", corrections: [], observer: observer)
        XCTAssertFalse(receipt.contains("new control"))
        try await until { feedback.hasFinding(for: b) }
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        _ = try await SkydiveVisualControl(surface: surface, feedback: feedback).run(
            mode, initial: b,
            stream: { _, goal, _, _ in
                let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                XCTAssertEqual(brief.earlierObservation, "A new control appeared")
                XCTAssertEqual(brief.recentInputs.count, 1)
                return "!"
            }, permitted: { true },
            execute: { _, _ in
                XCTFail("A finding never authorizes input")
                return self.receipt(nil)
            })
        XCTAssertNil(feedback.takeFinding(for: b))
        feedback.record(hold, timing: nil, dispatchMS: 1023)
        XCTAssertEqual(feedback.dispatchTimes, [1023])
        _ = feedback.motionReceipt(
            before: b, after: a, hold: hold, request: "Position precisely", corrections: [], observer: observer)
        try await until { feedback.hasFinding(for: a) }
        feedback.bind(a, corrections: ["Switch targets"], observer: observer)
        XCTAssertNil(feedback.takeFinding(for: a))
        XCTAssertTrue(feedback.inputs.isEmpty)
        XCTAssertTrue(feedback.dispatchTimes.isEmpty)
    }

    func testPlannedTurnNeedsStableLocalMotionAndComparesOnlyTheLastMove() async throws {
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        for stable in [false, true] {
            var actions = [String]()
            let start = frame(first)
            let next = frame(second, content: 1, previous: stable ? first : nil, changedFrom: first)
            let end = frame(third, content: 2)
            let result = try await SkydiveVisualControl(surface: surface).run(
                mode, initial: start,
                stream: { _, _, view, _ in
                    if actions.isEmpty {
                        XCTAssertNil(view.before)
                        return "down 600\nleft 350"
                    }
                    XCTAssertEqual(view.before, stable ? next.png : start.png)
                    XCTAssertEqual(view.current, stable ? end.png : next.png)
                    return "!"
                }, permitted: { true },
                execute: { tool, data in
                    XCTAssertEqual(tool, SkydiveKeyHold.name)
                    actions += try XCTUnwrap(SkydiveKeyHold(data: data)).keys
                    return self.receipt(actions.count == 1 ? next : end)
                })
            XCTAssertFalse(result.failed)
            XCTAssertEqual(actions, stable ? ["down", "left"] : ["down"])
        }
    }

    func testIncidentalPixelChangesDoNotReleaseQueuedInputsOrRearmAKey() async throws {
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        let start = frame(first)
        let incidental = frame(second, content: 1, previous: first)
        XCTAssertFalse(incidental.showsChange(from: start))
        XCTAssertFalse(frame(second, content: 1, changedFrom: third).showsChange(from: start))
        XCTAssertFalse(frame(second, content: 1, changedFrom: first, offset: -1).showsChange(from: start))
        var actions = [String]()
        let result = try await SkydiveVisualControl(surface: surface).run(
            mode, initial: start,
            stream: { _, _, view, _ in view.current == start.png ? "down 100\nleft 120" : "!" },
            permitted: { true }, changed: { _ in XCTFail("No measured change") },
            execute: { _, data in
                actions += try XCTUnwrap(SkydiveKeyHold(data: data)).keys
                return self.receipt(incidental)
            })
        XCTAssertFalse(result.failed)
        XCTAssertEqual(actions, ["down"])
    }

    func testEarlyReleaseReportsActualDurationAndDropsTheScheduledTurn() async throws {
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        var next = frame(second, content: 1, previous: first)
        next.holdTiming = .init(startedUptimeMS: 20, durationMS: 16, interrupted: true)
        var actions = [String]()
        let result = try await SkydiveVisualControl(surface: surface).run(
            mode, initial: frame(first),
            stream: { _, _, _, _ in
                XCTAssertTrue(actions.isEmpty)
                return actions.isEmpty ? "down 2000\nleft 400" : "!"
            }, permitted: { true },
            execute: { _, data in
                actions += try XCTUnwrap(SkydiveKeyHold(data: data)).keys
                return self.receipt(next)
            })
        XCTAssertEqual(actions, ["down"])
        XCTAssertTrue(result.text.contains("down 16ms"))
        XCTAssertTrue(result.text.contains("released early"))
        XCTAssertEqual(result.frame?.frameID, second)
    }

    func testInvalidOrOverlongMovementSequenceNeverStarts() throws {
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        for answer in [
            "left 2000\nup 550", "left 2000ms\nup 550 ms", "down 100\n!", "up 500\nup 500\nup 500", "up 900\nnot a key",
            "up 900\nbad\n@ Changing course",
        ] {
            let parser = SkydiveControlDecoder(space: mode) { _ in XCTFail("Invalid movement emitted") }
            try parser.append(answer)
            XCTAssertThrowsError(try parser.finish(answer))
        }
    }

    func testUnusableRefreshReportsLostFeedbackWithoutReplayingTheHold() async throws {
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Move"}"#.utf8)))
        let badFrame = frame("invalid")
        var calls = [String]()
        let result = try await SkydiveVisualControl(surface: surface).run(
            mode, initial: frame(first), stream: { _, _, _, _ in "up 150" }, permitted: { true },
            execute: { tool, _ in
                calls.append(tool)
                return self.receipt(badFrame)
            })
        XCTAssertEqual(calls, ["desktop_hold", "desktop_snapshot"])
        XCTAssertTrue(result.failed)
        XCTAssertNil(result.frame)
        XCTAssertTrue(result.text.contains("Invalid workspace preview"))
        XCTAssertTrue(result.text.contains("up requested 150ms, duration unknown"))
    }

    func testParallelFindingSurvivesMovementAndReachesTheNextDecisionWithoutBlockingInput() async throws {
        let controller = SkydiveVisualControl(surface: surface)
        let start = frame(first)
        let next = frame(second, content: 1, changedFrom: first)
        let clue = "A newer draft appears in the sidebar"
        var events = [SkydiveWorkActivity]()
        var pending: CheckedContinuation<String, Never>?
        let observer = SkydiveObservation(
            report: { events.append($0) },
            read: { text, image in
                XCTAssertEqual(image, start.png)
                let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(text.utf8))
                XCTAssertEqual(brief.finalizedRequest, "Compare both drafts")
                XCTAssertEqual(brief.laterInstructions, ["Include revisions"])
                XCTAssertEqual(brief.stage, "Navigate")
                return await withCheckedContinuation { pending = $0 }
            })
        observer.update(surface)
        defer { observer.reset() }
        var writes = 0
        let result = try await controller.run(
            space(paths: false), initial: start,
            stream: { instructions, goal, view, _ in
                XCTAssertFalse(instructions.contains(clue))
                let task = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                if view.current == start.png {
                    XCTAssertNil(task.earlierObservation)
                    return "B"
                }
                XCTAssertEqual(view.current, next.png)
                XCTAssertEqual(view.before, start.png)
                XCTAssertEqual(task.earlierObservation, "Before the last 1 input(s): " + clue)
                XCTAssertEqual(task.recentInputs, ["right"])
                return "! Recheck the selected draft"
            }, request: "Compare both drafts", corrections: ["Include revisions"], observer: observer,
            permitted: { true },
            execute: { name, _ in
                writes += 1
                XCTAssertEqual(name, "desktop_press")
                try await self.until { pending != nil }
                // The desktop acted while the independent reviewer was still busy.
                observer.update(
                    .init(
                        id: self.surface.id, app: self.surface.app,
                        change: .init(bounds: CGRect(x: 0, y: 50, width: 10, height: 10))))
                pending?.resume(returning: #"{"finding":"A newer draft appears in the sidebar"}"#)
                try await self.until { events.last?.state == .ready }
                return self.receipt(next)
            })
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(result.frame, next)
        XCTAssertTrue(result.text.contains("Recheck the selected draft"))
        XCTAssertTrue(result.text.contains(clue))
        XCTAssertEqual(events.map(\.state), [.started, .ready, .used])
    }

    func testNewCapabilityOutsideScopeReturnsToPlannerBeforePendingKey() async throws {
        let surface = self.surface
        let start = frame(first)
        let arguments = #"{"mode":"keys","goal":"Compare revisions","keys":["tab"],"evidence":"Tab cycles revisions"}"#
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(arguments.utf8)))
        var events = [SkydiveWorkActivity]()
        var deciding = false
        let observer = SkydiveObservation { [self] text, _ in
            let sample = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(text.utf8))
            XCTAssertEqual(sample.evidence, "Tab cycles revisions")
            XCTAssertEqual(sample.inputScope, "tab")
            try await until { deciding }
            return #"{"finding":"An additional view is available outside the tab order","needsPlanner":true}"#
        }
        defer { observer.reset() }
        observer.update(surface)
        let result = try await SkydiveVisualControl(surface: surface).run(
            mode, initial: start,
            stream: { instructions, goal, _, _ in
                XCTAssertFalse(instructions.contains("Tab cycles revisions"))
                let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                XCTAssertEqual(brief.evidence, "Tab cycles revisions")
                deciding = true
                try await Task.sleep(for: .milliseconds(400))
                return "A"
            }, observer: observer, report: { events.append($0) }, permitted: { true },
            execute: { _, _ in
                XCTFail("The pending key must not dispatch")
                return self.receipt(nil)
            })
        XCTAssertFalse(result.failed)
        XCTAssertEqual(result.frame, start)
        XCTAssertTrue(result.text.contains("outside the tab order"))
        XCTAssertEqual(events.last?.detail, "reassess")
    }

    func testFindingSurvivesSupersededDecisionButNotAnActualInput() async throws {
        let feedback = SkydiveControlFeedback()
        let a = frame(first)
        let b = frame(second, content: 1)
        let observer = SkydiveObservation { _, _ in #"{"finding":"New option","needsPlanner":false}"# }
        observer.update(surface)
        defer { observer.reset() }
        feedback.bind(a, corrections: [], observer: observer)
        feedback.watch(
            observer, brief: .init(finalizedRequest: "Compare", laterInstructions: [], stage: "Navigate"), frame: a)
        try await until { feedback.hasFinding(for: a) }
        XCTAssertEqual(feedback.takeFinding(for: a), "New option")
        XCTAssertEqual(feedback.takeFinding(for: b), "New option")
        feedback.record("tab")
        XCTAssertNil(feedback.takeFinding(for: b, forPlanner: true))
    }

    func testLateFindingCannotCrossSurfacesOrDisplaceAnActualResultReview() async throws {
        let start = frame(first)
        let turn = UUID()
        var pending: CheckedContinuation<String, Never>?
        var images = [Data]()
        let observer = SkydiveObservation { text, image in
            images.append(try XCTUnwrap(image))
            if text == "stage" { return await withCheckedContinuation { pending = $0 } }
            return #"{"criterion":"Both drafts","verdict":"mismatch","description":"One draft","missingEvidence":""}"#
        }
        defer { observer.reset() }
        observer.update(surface)
        observer.watch("stage", frame: start) { _, _, _, _ in
            XCTFail("Unexpected late finding")
            return false
        }
        try await until { pending != nil }
        observer.update(.init(id: UUID(), app: surface.app))
        observer.visualGoal("Compare drafts", turn: turn, preview: Data([2]))
        pending?.resume(returning: #"{"finding":"Obsolete page"}"#)
        try await until { images.count == 2 }
        let result = await observer.finishAssessment(turn: turn)
        XCTAssertEqual(result?.verdict, .mismatch)
        XCTAssertEqual(images, [start.png, Data([2])])
    }

    func testUnchangedViewDropsOneKeyAndChangedViewRestoresAllWithoutAnotherSnapshot() async throws {
        let control = SkydiveVisualControl(surface: surface)
        var menus = [String]()
        var actions = [String]()
        var snapshots = 0
        let result = try await control.run(
            space(paths: false),
            stream: { instructions, _, _, _ in
                menus.append(instructions)
                return menus.count == 1 ? "A" : (menus.count == 2 ? "B" : "!")
            }, permitted: { true },
            execute: { name, data in
                if name == "desktop_snapshot" {
                    snapshots += 1
                    return self.receipt(self.frame(self.first))
                }
                XCTAssertEqual(name, "desktop_press")
                let args = try JSONDecoder().decode([String: String].self, from: data)
                actions.append(try XCTUnwrap(args["combo"]))
                return self.receipt(
                    actions.count == 1
                        ? self.frame(self.second) : self.frame(self.third, content: 1, changedFrom: self.second))
            })
        XCTAssertFalse(result.failed)
        XCTAssertEqual(snapshots, 1)
        XCTAssertEqual(actions, ["left", "right"])
        XCTAssertEqual(menus.map { $0.contains("A=left") }, [true, false, true])
        XCTAssertTrue(menus.allSatisfy { $0.contains("B=right") })
    }

    func testRoutesEachKeyDecisionUsingTheLatestFrameEvenWhenPreviewScaleChanges() async throws {
        let control = SkydiveVisualControl(surface: surface)
        var frames: [String] = []
        var actions: [String] = []
        _ = try await control.run(
            space(paths: false), initial: frame(first),
            stream: { _, _, _, _ in
                XCTFail("Unexpected app-server decision")
                return "!"
            },
            route: { view in
                frames.append(view.frameID ?? "")
                return { _, _, images, _ in
                    XCTAssertEqual(images.current, view.png)
                    return view.frameID == self.first ? "A" : "!"
                }
            }, permitted: { true },
            execute: { name, _ in
                actions.append(name)
                return self.receipt(self.frame(self.second, content: 1, width: 128))
            })
        XCTAssertEqual(frames, [first, second])
        XCTAssertEqual(actions, ["desktop_press"])
    }

    func testStopFocusLossOrRevocationDropsBufferedInput() async throws {
        for reason in ["stop", "focus", "permission"] {
            let control = SkydiveVisualControl(surface: surface)
            var allowed = true
            var calls = [String]()
            let result = try await control.run(
                space(paths: true),
                stream: { _, _, _, append in
                    let path = "P 0,0 30,40\n"
                    try append(path)
                    switch reason {
                    case "stop": control.stop()
                    case "focus": control.observe(.init(id: UUID(), app: "Editor"))
                    default: allowed = false
                    }
                    return path
                }, permitted: { allowed },
                execute: { name, _ in
                    calls.append(name)
                    return self.receipt(self.frame(self.first))
                })
            XCTAssertTrue(result.failed)
            XCTAssertNil(result.frame)
            XCTAssertEqual(calls, ["desktop_snapshot"])
        }
    }

    func testBrokenStreamDropsQueuedPathsInsteadOfDrainingThem() async throws {
        let control = SkydiveVisualControl(surface: surface)
        var dispatched = false
        let result = try await control.run(
            space(paths: true), initial: frame(first),
            stream: { _, _, _, append in
                try append("P 1,1 5,5\nP 6,6 7,7\ninvalid\n")
                return ""
            }, permitted: { true },
            execute: { _, _ in
                dispatched = true
                return self.receipt(nil)
            })
        XCTAssertTrue(result.failed)
        XCTAssertFalse(dispatched)
    }

    func testProviderFailureEscapesWithOrWithoutBufferedGestures() async throws {
        let cases: [(Bool, SkydiveCodexIssue)] = [(false, .routerRateLimit), (true, .usageLimit)]
        for (paths, issue) in cases {
            let control = SkydiveVisualControl(surface: surface)
            var decisions = 0
            var events = [SkydiveWorkActivity]()
            do {
                _ = try await control.run(
                    space(paths: paths), initial: frame(first),
                    stream: { _, _, _, append in
                        decisions += 1
                        if paths { try append("P 1,1 5,5\nP 6,6 7,7\n") }
                        throw issue
                    }, report: { events.append($0) }, permitted: { true },
                    execute: { _, _ in
                        XCTFail("A rejected decision cannot dispatch input or refresh the view")
                        return self.receipt(nil)
                    })
                XCTFail("The session needs the original provider issue")
            } catch let actual as SkydiveCodexIssue {
                XCTAssertEqual(actual, issue)
            }
            XCTAssertEqual(decisions, 1)
            XCTAssertEqual(events.map(\.state), [.started, .failed])
        }
    }

    func testProviderFailureDuringDispatchWinsOverMissingFeedback() async throws {
        let control = SkydiveVisualControl(surface: surface)
        var dispatched = 0
        var rejected = false
        do {
            _ = try await control.run(
                space(paths: true), initial: frame(first),
                stream: { [self] _, _, _, append in
                    try append("P 1,1 5,5\nP 6,6 7,7\n")
                    try await until { dispatched == 1 }
                    rejected = true
                    throw SkydiveCodexIssue.routerCredits
                }, permitted: { true },
                execute: { name, _ in
                    XCTAssertEqual(name, "desktop_drag")
                    dispatched += 1
                    try await self.until { rejected }
                    return self.receipt(nil)
                })
            XCTFail("Missing feedback must not trigger another decision after a provider rejection")
        } catch SkydiveCodexIssue.routerCredits {}
        XCTAssertEqual(dispatched, 1)
    }

    func testStoppedOrCorrectedTurnIgnoresLateProviderFailure() async throws {
        for stop in [true, false] {
            let control = SkydiveVisualControl(surface: surface)
            var permitted = true
            let result = try await control.run(
                space(paths: false), initial: frame(first),
                stream: { _, _, _, _ in
                    if stop { control.stop() } else { permitted = false }
                    throw SkydiveCodexIssue.routerRateLimit
                }, permitted: { permitted },
                execute: { _, _ in
                    XCTFail("The original decision is no longer current")
                    return self.receipt(nil)
                })
            XCTAssertTrue(result.failed)
            XCTAssertNil(result.frame)
        }
    }

    func testChangeBetweenStreamedGesturesRetiresRemainderWithoutReplay() async throws {
        let control = SkydiveVisualControl(surface: surface)
        let change = SkydiveScreenContext(
            id: surface.id, app: surface.app, change: .init(bounds: CGRect(x: -90, y: 40, width: 160, height: 100)))
        var dispatched = 0
        var decisions = 0
        let result = try await control.run(
            space(paths: true), initial: frame(first),
            stream: { [self] _, _, _, append in
                decisions += 1
                try append("P 0,0 30,40\n")
                try await until { dispatched == 1 }
                control.observe(change)
                try append("P 1,1 2,2\n")
                return "P 0,0 30,40\nP 1,1 2,2\n"
            }, permitted: { true },
            execute: { _, _ in
                dispatched += 1
                return self.receipt(self.frame(self.second, previous: self.first))
            })
        XCTAssertTrue(result.failed)
        XCTAssertNil(result.frame)
        XCTAssertEqual(dispatched, 1)
        XCTAssertEqual(decisions, 1)
    }

    func testRepeatedKeyTransitionsAreReportedWithoutForcingAStopOrReplayingInput() async throws {
        let controller = SkydiveVisualControl(surface: surface)
        var frames = [
            frame(second, content: 1, changedFrom: first), frame(third, changedFrom: second),
            frame("dddddddddddd", content: 1, changedFrom: third),
        ]
        var seen = [Bool]()
        let result = try await controller.run(
            space(paths: false), initial: frame(first),
            stream: { _, goal, _, _ in
                let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                seen.append(brief.repeatedTransition == true)
                return frames.isEmpty ? "! Check available controls" : frames.count == 2 ? "A" : "B"
            }, permitted: { true },
            execute: { name, _ in
                XCTAssertEqual(name, "desktop_press")
                return self.receipt(frames.removeFirst())
            })
        XCTAssertEqual(seen, [false, false, false, true])
        XCTAssertTrue(result.text.contains("Check available controls"))
    }

    func testStaleDiscreteDecisionYieldsFreshEvidenceWithoutPostingTheLateKey() async throws {
        let controller = SkydiveVisualControl(surface: surface)
        let result = try await controller.run(
            space(paths: false), initial: frame(first),
            stream: { [self] _, _, _, _ in
                controller.observe(surface, now: .now + .seconds(10))
                return "A"
            }, permitted: { true },
            execute: { name, _ in
                XCTAssertEqual(name, "desktop_snapshot")
                return self.receipt(self.frame(self.second, content: 1))
            })
        XCTAssertFalse(result.failed)
        XCTAssertEqual(result.frame?.frameID, second)
        XCTAssertTrue(result.text.contains("No keys were sent"))
    }

    func testLateMotionOnAQuietScreenReturnsFreshEvidenceWithoutPressingKeys() async throws {
        let control = SkydiveVisualControl(surface: surface)
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        var events = [SkydiveWorkActivity]()
        let result = try await control.run(
            mode, initial: frame(first),
            stream: { [self] _, _, _, _ in
                control.observe(surface, now: .now + .seconds(10))
                return "left 800"
            }, report: { events.append($0) }, permitted: { true },
            execute: { name, _ in
                XCTAssertEqual(name, "desktop_snapshot")
                return self.receipt(self.frame(self.second, content: 1))
            })
        XCTAssertEqual(events.last?.detail, "timeout")
        XCTAssertFalse(result.failed)
        XCTAssertEqual(result.frame?.frameID, second)
        XCTAssertTrue(result.text.contains("No keys were sent"))
    }

    func testMotionIgnoresSlowSparseAnimationButReplacesImmediateSceneChanges() async throws {
        let control = SkydiveVisualControl(surface: surface)
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Move"}"#.utf8)))
        let bounds = CGRect(x: -90, y: 40, width: 160, height: 100)
        var calls = [String]()
        let result = try await control.run(
            mode, initial: frame(first),
            stream: { [self] _, _, images, _ in
                if images.current == frame(first).png {
                    control.observe(
                        .init(id: surface.id, app: surface.app, change: .init(bounds: bounds, changedPercent: 5)),
                        now: .now + .milliseconds(4500))
                    XCTAssertFalse(Task.isCancelled)
                    control.observe(
                        .init(id: surface.id, app: surface.app, change: .init(bounds: bounds, changedPercent: 70)))
                    return "left 800"
                }
                return images.current == frame(second, content: 1).png ? "right 120" : "!"
            }, permitted: { true },
            execute: { name, data in
                calls.append(name)
                if name == "desktop_snapshot" { return self.receipt(self.frame(self.second, content: 1)) }
                XCTAssertEqual(SkydiveKeyHold(data: data)?.keys, ["right"])
                return self.receipt(self.frame(self.third, content: 2))
            })
        XCTAssertFalse(result.failed)
        XCTAssertEqual(calls, ["desktop_snapshot", "desktop_hold"])
    }

    func testLargeChangeReplacesUnresponsiveInferenceBeforeItsLateReply() async throws {
        let control = SkydiveVisualControl(surface: surface)
        let small = SkydiveScreenContext(
            id: surface.id, app: surface.app, change: .init(bounds: CGRect(x: 0, y: 40, width: 4, height: 4)))
        let bounds = CGRect(x: -90, y: 40, width: 160, height: 100)
        let sparse = SkydiveScreenContext(
            id: surface.id, app: surface.app, change: .init(bounds: bounds, changedPercent: 2))
        let large = SkydiveScreenContext(
            id: surface.id, app: surface.app, change: .init(bounds: bounds, changedPercent: 80))
        var waiting: CheckedContinuation<Void, Never>?
        var oldReturned = false
        var actions = [String]()
        var snapshots = 0
        let keys = try space(paths: false)
        let task = Task { @MainActor [self] in
            try await control.run(
                keys,
                stream: { _, _, images, _ in
                    if images.current == self.frame(self.first).png {
                        control.observe(small)
                        control.observe(sparse)
                        XCTAssertFalse(Task.isCancelled)
                        await withCheckedContinuation { waiting = $0 }
                        oldReturned = true
                        return "A"
                    }
                    if snapshots == 2 && actions.isEmpty { control.observe(large) }
                    XCTAssertFalse(Task.isCancelled)
                    return actions.isEmpty ? "B" : "!"
                }, permitted: { true },
                execute: { name, data in
                    if name == "desktop_snapshot" {
                        snapshots += 1
                        return receipt(snapshots == 1 ? frame(first) : frame(second, content: 1))
                    }
                    let args = try JSONDecoder().decode([String: String].self, from: data)
                    actions.append(try XCTUnwrap(args["combo"]))
                    return receipt(frame(third, content: 2))
                })
        }
        try await until { waiting != nil }
        control.observe(large)
        try await until { !actions.isEmpty }
        XCTAssertFalse(oldReturned)
        waiting?.resume()
        try await until { oldReturned }
        let result = try await task.value
        XCTAssertFalse(result.failed)
        XCTAssertEqual(snapshots, 2)
        XCTAssertEqual(actions, ["right"])
    }
}
