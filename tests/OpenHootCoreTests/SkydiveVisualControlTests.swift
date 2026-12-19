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
        window: UInt32 = 7, width: Int = 201, captured: Int? = nil
    ) -> SkydiveActionPreview {
        SkydiveActionPreview(
            png: Data([137, 80, 78, 71, 13, 10, 26, 10, content]), context: surface.id, window: window,
            bounds: [-100, 40, 200, 100], frameID: id, pixelBounds: [10, 20, width, 101],
            captureOffsetMS: offset, stableSinceFrameID: previous, changedSinceFrameID: changedFrom,
            capturedUptimeMS: captured)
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
                let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                XCTAssertEqual(brief.stage, "Trace the outline")
                let pixels = try XCTUnwrap(brief.contentPixels)
                XCTAssertEqual([pixels.minX, pixels.minY, pixels.maxX, pixels.maxY], [10, 20, 210, 120])
                XCTAssertEqual(images.current, frame(first).png)
                try append("P 10,20 210,120\n")
                try await until { frames == [first] }
                try append("P 110,70 10,20")
                return "P 10,20 210,120\nP 110,70 10,20"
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
                space(paths: true), stream: { _, _, _, _ in "P 10,20 30,40\nP 40,50 60,70\n" }, permitted: { true },
                execute: { name, _ in
                    calls.append(name)
                    return self.receipt(name == "desktop_snapshot" ? self.frame(self.first) : reply)
                })
            XCTAssertEqual(calls, ["desktop_snapshot", "desktop_drag"])
        }
    }

    func testLateSceneNotificationCannotRetireADecisionBasedOnThatFrame() async throws {
        let control = SkydiveVisualControl(surface: surface)
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        var calls = [String]()
        let result = try await control.run(
            mode, initial: frame(first, captured: 500),
            stream: { _, _, view, _ in
                guard view.current == self.frame(self.first).png else { return "!" }
                for timestamp in [499, 500] {
                    let delta = SkydiveScreenContext.Change(
                        bounds: CGRect(x: -100, y: 40, width: 200, height: 100),
                        changedPercent: 85, capturedUptimeMS: timestamp)
                    control.observe(.init(id: self.surface.id, app: self.surface.app, change: delta))
                }
                return "right 80"
            }, permitted: { true },
            execute: { name, _ in
                calls.append(name)
                return self.receipt(self.frame(self.second, content: 1, changedFrom: self.first, captured: 600))
            })
        XCTAssertFalse(result.failed)
        XCTAssertEqual(calls, ["desktop_hold"])
    }

    private func pointerSpace() throws -> SkydiveControlSpace {
        try XCTUnwrap(
            SkydiveControlSpace(
                data: Data(
                    #"{"mode":"motion","goal":"Inspect","evidence":"Two views","click_scope":"View picker"}"#.utf8)))
    }

    func testScopedPointerUsesCurrentContentPixelsThenReplansFromTheChangedView() async throws {
        let mode = try pointerSpace()
        for changed in [true, false] {
            var decisions = 0
            var calls = [String]()
            let result = try await SkydiveVisualControl(surface: surface).run(
                mode, initial: frame(first),
                stream: { _, goal, _, _ in
                    decisions += 1
                    let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                    XCTAssertEqual(brief.contentPixels?.maxX, 210)
                    if decisions == 1 { return "click 60,95" }
                    XCTAssertEqual(brief.recentInputs, ["click 60,95"])
                    return "!"
                }, permitted: { true },
                execute: { name, data in
                    calls.append(name)
                    XCTAssertEqual(
                        try JSONDecoder().decode([String: String].self, from: data),
                        ["frame_id": self.first, "xy": "60,95"])
                    return self.receipt(
                        changed ? self.frame(self.second, content: 2, changedFrom: self.first) : self.frame(self.first))
                })
            XCTAssertFalse(result.failed)
            XCTAssertEqual(calls, ["desktop_mouse_click"])
            XCTAssertEqual(decisions, changed ? 2 : 1)
        }
    }

    func testClickUsesLatestPixelRangeWhenPreviewResolutionChangesAfterMovement() async throws {
        var calls = [String]()
        let result = try await SkydiveVisualControl(surface: surface).run(
            pointerSpace(), initial: frame(first),
            stream: { _, goal, _, _ in
                let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                XCTAssertEqual(brief.contentPixels?.maxX, calls.isEmpty ? 210 : 1279)
                return calls.isEmpty ? "right 80" : "click 1279,120"
            }, permitted: { true },
            execute: { name, data in
                calls.append(name)
                if name == "desktop_hold" { return self.receipt(self.frame(self.second, content: 2, width: 1270)) }
                XCTAssertEqual(
                    try JSONDecoder().decode([String: String].self, from: data),
                    ["frame_id": self.second, "xy": "1279,120"])
                return self.receipt(nil)
            })
        XCTAssertFalse(result.failed)
        XCTAssertEqual(calls, ["desktop_hold", "desktop_mouse_click"])
    }

    func testRejectsRulerAndOutOfRangePixelsBeforeDispatchingAnyPartOfAGesture() async throws {
        for mode in try [space(paths: true), pointerSpace()] {
            for point in ["9,20", "10,19", "211,120", "210,121"] {
                let result = try await SkydiveVisualControl(surface: surface).run(
                    mode, initial: frame(first),
                    stream: { _, _, _, _ in mode.isPaths ? "P 10,20 \(point) 210,120" : "click \(point)" },
                    permitted: { true },
                    execute: { _, _ in
                        XCTFail("Out-of-range image pixels must never be clamped or projected")
                        return self.receipt(nil)
                    })
                XCTAssertTrue(result.failed)
            }
        }
    }

    func testIneffectiveShortcutRetiresOnlyTheTapAndKeepsSteering() async throws {
        let mode = try XCTUnwrap(
            SkydiveControlSpace(
                data: Data(
                    #"{"mode":"motion","goal":"Navigate","tap_keys":["g"],"evidence":"G toggles the grid"}"#.utf8)))
        var calls = [String]()
        var intents = [String]()
        let result = try await SkydiveVisualControl(surface: surface).run(
            mode, initial: frame(first),
            stream: { _, goal, _, _ in
                if calls.isEmpty { return "tap g\n@ Check grid" }
                if calls.count > 1 { return "!" }
                let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                XCTAssertEqual(brief.recentInputs, ["g"])
                XCTAssertEqual(brief.inputScope, "Timed arrow keys")
                return "up 120"
            }, milestone: { intents.append($0) }, permitted: { true },
            execute: { name, data in
                calls.append(name)
                if name == "desktop_press" {
                    XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: data), ["combo": "g"])
                    return self.receipt(self.frame(self.second))
                }
                return self.receipt(self.frame(self.third, content: 1, changedFrom: self.second))
            })
        XCTAssertFalse(result.failed)
        XCTAssertEqual(calls, ["desktop_press", "desktop_hold"])
        XCTAssertEqual(intents, ["Check grid"])
    }

    func testObserverSharesDatedProgressAndRulesAcrossHandoffWithoutRepeatingItsFinding() async throws {
        let feedback = SkydiveControlFeedback()
        let current = frame(first)
        var resume: CheckedContinuation<Void, Never>?
        let observer = SkydiveObservation(minimumInterval: .zero) { _, _ in
            await withCheckedContinuation { resume = $0 }
            return
                #"{"finding":"Option visible","observedRules":"G toggles the grid","checkpoint":"Two items aligned","impact":"next"}"#
        }
        observer.update(surface)
        defer { observer.reset() }
        feedback.bind(current, corrections: [], observer: observer)
        var brief = SkydiveControlSpace.Brief(finalizedRequest: "Align", laterInstructions: [], stage: "Adjust")
        feedback.watch(observer, brief: brief, frame: current)
        try await until { resume != nil }
        feedback.record("up")
        resume?.resume()
        try await until { feedback.hasFinding(for: current) }
        feedback.invalidateView(observer)
        feedback.bind(frame(second, content: 2), corrections: [], observer: observer)
        feedback.record("desktop_click")
        feedback.share(with: &brief)
        XCTAssertEqual(brief.observedRules, "G toggles the grid")
        XCTAssertEqual(brief.lastCheckpoint, "Two items aligned")
        XCTAssertEqual(brief.inputsSinceCheckpoint, 2)
        XCTAssertNil(feedback.takeFinding(for: current))
        XCTAssertTrue(feedback.ruleSummary.contains("Two items aligned"))
        feedback.bind(current, corrections: ["New goal"], observer: observer)
        feedback.share(with: &brief)
        XCTAssertNil(brief.lastCheckpoint)
        XCTAssertNil(brief.inputsSinceCheckpoint)
        XCTAssertNil(brief.observedRules)
    }

    func testCheckpointTrendUsesCaptureTimesAndIgnoresDuplicateProgress() async throws {
        let feedback = SkydiveControlFeedback()
        var brief = SkydiveControlSpace.Brief(finalizedRequest: "Reduce backlog", laterInstructions: [], stage: "Sort")
        let observer = SkydiveObservation(minimumInterval: .zero) { _, image in
            let count = image?.last == 1 ? 12 : 9
            return #"{"finding":"Changed","checkpoint":"\#(count) pending","impact":"next"}"#
        }
        defer { observer.reset() }
        observer.update(surface)
        let start = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) - 2400
        for (index, id) in [first, second, third].enumerated() {
            let view = frame(id, content: UInt8(index + 1), captured: start + index * 1000)
            feedback.bind(view, corrections: [], observer: observer)
            feedback.watch(observer, brief: brief, frame: view)
            try await until { feedback.hasFinding(for: view) }
            _ = feedback.takeFinding(for: view)
            feedback.record("right")
            feedback.share(with: &brief)
        }
        XCTAssertEqual(brief.previousCheckpoint, "12 pending")
        XCTAssertEqual(brief.lastCheckpoint, "9 pending")
        XCTAssertEqual(brief.inputsSinceCheckpoint, 2)
        XCTAssertEqual(brief.checkpointIntervalMS, 1000)
        XCTAssertTrue(feedback.ruleSummary.contains("1000ms"))
        feedback.bind(frame(first, window: 9), corrections: [], observer: observer)
        feedback.share(with: &brief)
        XCTAssertNil(brief.previousCheckpoint)
        XCTAssertNil(brief.checkpointIntervalMS)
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

    func testControlReceivesCurrentPageHintsWithoutActionableReferences() async throws {
        func page(_ label: String) -> SkydiveScreenContext {
            .init(
                id: surface.id, app: "Browser", focus: "AXWebArea", isBrowser: true,
                webControls: "@web4 button \(label) 256,406")
        }
        let controller = SkydiveVisualControl(surface: page("Open"))
        var actions = 0
        _ = try await controller.run(
            space(paths: false), initial: frame(first),
            stream: { _, goal, _, _ in
                let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                let context = try XCTUnwrap(brief.webContext)
                XCTAssertFalse(context.contains("@web"))
                XCTAssertTrue(context.contains(actions == 0 ? "Open" : "Close"))
                return actions == 0 ? "A" : "!"
            }, permitted: { true },
            execute: { _, _ in
                actions += 1
                controller.observe(page("Close"))
                return self.receipt(self.frame(self.second, content: 1, changedFrom: self.first))
            })
        XCTAssertEqual(actions, 1)
    }

    func testOverlapRequiresMatchingReleaseAndNeverDispatchesDuringHold() async throws {
        let valid = "right 80"
        let queue = "right 80\nup 100\n@ Unused objective"
        for (link, answer) in [
            (second, valid), ("dddddddddddd", valid), (nil, valid), (second, queue), (second, "invalid"),
            (second, "right 80\ninvalid\nright 80"),
        ] {
            let controller = SkydiveVisualControl(surface: surface)
            let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Move"}"#.utf8)))
            let observer = SkydiveObservation { _, _ in #"{"finding":""}"# }
            var held = false
            var startedEarly = false
            var inputs = [String]()
            var events = [SkydiveWorkActivity]()
            let start = frame(first, captured: 1)
            let result = try await controller.run(
                mode, initial: start,
                stream: { instructions, _, images, _ in
                    if inputs.isEmpty { return "up 650" }
                    if held {
                        XCTAssertTrue(instructions.contains("up is still held"))
                        XCTAssertFalse(instructions.contains("second movement"))
                        XCTAssertEqual(images.before, start.png)
                        XCTAssertEqual(images.current.last, 1)
                        startedEarly = true
                        if answer == valid, link == self.second {
                            // A forecast can outlive key-up. Its new reference
                            // must be the accepted release, not the mid-hold view.
                            try await self.until { !held }
                            controller.observe(
                                .init(
                                    id: self.surface.id, app: self.surface.app,
                                    change: .init(
                                        bounds: CGRect(x: -100, y: 40, width: 200, height: 100), changedPercent: 90,
                                        capturedUptimeMS: Int(DispatchTime.now().uptimeNanoseconds / 1_000_000),
                                        motionSinceFrameID: self.third)))
                        }
                        return answer
                    }
                    XCTAssertEqual(images.current.last, 2)
                    return "!"
                }, observer: observer, milestone: { _ in XCTFail("No discarded milestone") },
                report: { events.append($0) }, permitted: { true },
                execute: { name, data in
                    XCTAssertFalse(held)
                    XCTAssertEqual(name, SkydiveKeyHold.name)
                    inputs += try XCTUnwrap(SkydiveKeyHold(data: data)).keys
                    if inputs.count > 1 {
                        XCTAssertFalse(controller.wantsMotionSample)
                        return self.receipt(self.frame("eeeeeeeeeeee", content: 2))
                    }
                    held = true
                    XCTAssertTrue(controller.wantsMotionSample)
                    let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
                    let sample = self.frame(self.second, content: 1, captured: now)
                    controller.anticipate(sample, remainingMS: 100)
                    controller.anticipate(sample, remainingMS: 100)
                    try await self.until { startedEarly }
                    try await Task.sleep(for: .milliseconds(2))
                    XCTAssertEqual(inputs, ["up"])
                    held = false
                    var release = self.frame(self.third, content: 2, changedFrom: self.first, captured: now + 1)
                    release.holdTiming = .init(startedUptimeMS: now, durationMS: 1, interrupted: false)
                    release.continuingMotionID = link
                    return self.receipt(release)
                })
            XCTAssertFalse(result.failed)
            let used = link == second && answer == valid
            XCTAssertEqual(inputs, used ? ["up", "right"] : ["up"])
            if !used { XCTAssertTrue(result.text.contains("returned control")) }
            XCTAssertEqual(events.filter { $0.detail == "anticipating" }.count, 1)
            XCTAssertEqual(events.filter { $0.detail == "anticipated" }.count, used ? 1 : 0)
        }
    }

    func testLateAdvisorySurvivesForecastUntilTheNextDecision() async throws {
        let feedback = SkydiveControlFeedback()
        let controller = SkydiveVisualControl(surface: surface, feedback: feedback)
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        var forecasting = false
        let observer = SkydiveObservation(minimumInterval: .zero) { [self] _, image in
            guard image?.last == 0 else { return #"{"finding":""}"# }
            try await until { forecasting }
            return #"{"finding":"A new route is available","impact":"next"}"#
        }
        defer { observer.reset() }
        observer.update(surface)
        let start = frame(first, captured: Int(DispatchTime.now().uptimeNanoseconds / 1_000_000))
        var keys = [String]()
        var delivered = false
        _ = try await controller.run(
            mode, initial: start,
            stream: { _, goal, images, _ in
                switch images.current.last {
                case 0: return "up 650"
                case 1:
                    forecasting = true
                    XCTAssertFalse(goal.contains("A new route"))
                    return "right 90"
                default:
                    XCTAssertEqual(images.current.last, 3)
                    delivered = goal.contains("A new route is available")
                    return "!"
                }
            }, observer: observer, permitted: { true },
            execute: { _, data in
                keys += try XCTUnwrap(SkydiveKeyHold(data: data)).keys
                if keys.count > 1 { return self.receipt(self.frame("dddddddddddd", content: 3)) }
                let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
                controller.anticipate(self.frame(self.second, content: 1, captured: now), remainingMS: 100)
                try await self.until { feedback.hasFinding(for: start) }
                try await Task.sleep(for: .milliseconds(2))
                var release = self.frame(self.third, content: 2, changedFrom: self.first, captured: now + 1)
                release.holdTiming = .init(startedUptimeMS: now, durationMS: 1, interrupted: false)
                release.continuingMotionID = self.second
                return self.receipt(release)
            })
        XCTAssertEqual(keys, ["up", "right"])
        XCTAssertTrue(delivered)
    }

    func testReleaseObservationReplacesPendingForecastWithBothImages() async throws {
        for scenario in ["future", "changed", "scene"] {
            let sceneChanged = scenario == "scene"
            let feedback = SkydiveControlFeedback()
            let controller = SkydiveVisualControl(surface: surface, feedback: feedback)
            let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
            let change = SkydiveScreenContext(
                id: surface.id, app: surface.app,
                change: .init(bounds: CGRect(x: -90, y: 40, width: 160, height: 100), changedPercent: 80))
            var released = false
            let observer = SkydiveObservation(
                minimumInterval: .zero,
                report: { event in
                    if released && sceneChanged && event.detail == "finding" { controller.observe(change) }
                },
                read: { _, image in
                    if image?.last == 0 && scenario != "future" {
                        return #"{"finding":"","opportunity":{"option":"Original route","trigger":"Path clear"}}"#
                    }
                    guard image?.last == 2 else { return #"{"finding":""}"# }
                    released = true
                    return #"{"finding":"","opportunity":{"option":"Another route","trigger":"Path clear"}}"#
                })
            observer.update(surface)
            defer { observer.reset() }
            let start = frame(first, captured: Int(DispatchTime.now().uptimeNanoseconds / 1_000_000))
            var anticipating = false
            var events = [SkydiveWorkActivity]()
            var dispatched = 0
            var replaced = false
            _ = try await controller.run(
                mode, initial: start,
                stream: { _, goal, images, _ in
                    if images.current == start.png {
                        if scenario != "future" { try await self.until { feedback.opportunityRevision != nil } }
                        return "up 650"
                    }
                    if images.current.last == 1 {
                        anticipating = true
                        if scenario == "future" {
                            try await self.until { feedback.opportunityRevision != nil }
                            return "!"
                        }
                        try await Task.sleep(for: .milliseconds(250))
                        XCTFail("The obsolete forecast ran to completion")
                        return "left 200"
                    }
                    XCTAssertEqual(images.before, sceneChanged ? nil : start.png)
                    XCTAssertEqual(images.current.last, sceneChanged ? 3 : 2)
                    XCTAssertTrue(goal.contains("Another route"))
                    replaced = true
                    return "!"
                }, observer: observer, report: { events.append($0) }, permitted: { true },
                execute: { name, _ in
                    if name == "desktop_snapshot" {
                        XCTAssertTrue(sceneChanged)
                        return self.receipt(self.frame("dddddddddddd", content: 3))
                    }
                    dispatched += 1
                    XCTAssertEqual(name, SkydiveKeyHold.name)
                    guard dispatched == 1 else { throw CancellationError() }
                    let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
                    controller.anticipate(self.frame(self.second, content: 1, captured: now), remainingMS: 100)
                    try await self.until { anticipating }
                    try await Task.sleep(for: .milliseconds(2))
                    var release = self.frame(self.third, content: 2, changedFrom: self.first, captured: now + 1)
                    release.holdTiming = .init(startedUptimeMS: now, durationMS: 1, interrupted: false)
                    release.continuingMotionID = self.second
                    return self.receipt(release)
                })
            XCTAssertEqual(replaced, scenario != "future")
            XCTAssertEqual(dispatched, 1)
            XCTAssertEqual(events.filter { $0.detail == "new_evidence" }.count, scenario == "changed" ? 1 : 0)
        }
    }

    func testInvalidMotionUsesFreshEvidenceWithoutSendingAPrefixOrSpinning() async throws {
        for corrected in [true, false] {
            let controller = SkydiveVisualControl(surface: surface)
            let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
            let start = frame(first)
            var calls = [String]()
            var decisions = 0
            let result = try await controller.run(
                mode, initial: start,
                stream: { instructions, _, images, _ in
                    decisions += 1
                    if decisions == 1 { return corrected ? "left 1500\nup 750\nright 400" : "left 100\nmalformed" }
                    if decisions == 2 {
                        if corrected {
                            XCTAssertTrue(instructions.contains("2650ms"))
                            XCTAssertTrue(instructions.contains("2500ms"))
                        } else {
                            XCTAssertTrue(instructions.contains("invalid syntax"))
                        }
                        XCTAssertEqual(images.before, start.png)
                        XCTAssertEqual(images.current.last, 1)
                        return corrected ? "right 100" : "up 1750\nleft 1850"
                    }
                    XCTAssertFalse(instructions.contains("2650ms"))
                    XCTAssertFalse(instructions.contains("invalid syntax"))
                    return "!"
                }, permitted: { true },
                execute: { name, data in
                    calls.append(name)
                    guard calls.count < 3 else { throw CancellationError() }
                    if name == "desktop_snapshot" { return self.receipt(self.frame(self.second, content: 1)) }
                    XCTAssertEqual(try XCTUnwrap(SkydiveKeyHold(data: data)).keys, ["right"])
                    return self.receipt(self.frame(self.third, content: 2, changedFrom: self.second))
                })
            XCTAssertEqual(calls, corrected ? ["desktop_snapshot", SkydiveKeyHold.name] : ["desktop_snapshot"])
            XCTAssertEqual(result.failed, !corrected)
            if !corrected { XCTAssertEqual(result.frame?.frameID, second) }
            if !corrected { XCTAssertTrue(result.text.contains("3600ms")) }
            XCTAssertEqual(decisions, corrected ? 3 : 2)
        }
    }

    func testMotionExpiryNeedsProgressFromThatReleaseAndOneFreshMatchingView() async throws {
        for scenario in ["progress", "same checkpoint", "resized", "old view", "before release", "interrupted"] {
            let feedback = SkydiveControlFeedback()
            let control = SkydiveVisualControl(surface: surface, feedback: feedback)
            let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
            var learned = [UInt8]()
            let observer = SkydiveObservation(minimumInterval: .zero) { _, image in
                let id = try XCTUnwrap(image?.last)
                learned.append(id)
                let marker = scenario == "same checkpoint" ? 0 : id
                return #"{"finding":"","checkpoint":"Stage \#(marker)"}"#
            }
            observer.update(surface)
            defer { observer.reset() }
            let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
            let start = frame(first, captured: now - 100)
            var release = frame(
                second, content: 1, changedFrom: first, captured: scenario == "before release" ? now - 10 : now - 5)
            release.holdTiming = .init(
                startedUptimeMS: now - 85, durationMS: 80, interrupted: scenario == "interrupted")
            var inputs = [String]()
            var events = [SkydiveWorkActivity]()
            var reads = 0
            _ = try await control.run(
                mode, initial: start,
                stream: { [self] _, goal, images, _ in
                    let id = try XCTUnwrap(images.current.last)
                    try await until { learned.contains(id) }
                    if id == 0 { return "right 100" }
                    if id == 2 {
                        XCTAssertEqual(images.before, release.png)
                        XCTAssertTrue(goal.contains("Stage 1"))
                        return "up 100"
                    }
                    control.observe(surface, now: .now + .seconds(10))
                    return "left 200"
                }, observer: observer, report: { events.append($0) }, permitted: { true },
                execute: { name, data in
                    if name == "desktop_snapshot" {
                        reads += 1
                        guard reads <= 2 else { throw CancellationError() }
                        try await Task.sleep(for: .milliseconds(3))
                        let sample = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
                        return self.receipt(
                            self.frame(
                                self.third, content: 2, width: scenario == "resized" ? 202 : 201,
                                captured: scenario == "old view" ? now - 1 : sample))
                    }
                    inputs += try XCTUnwrap(SkydiveKeyHold(data: data)).keys
                    if inputs.count == 1 { return self.receipt(release) }
                    return self.receipt(self.frame("dddddddddddd", content: 3, changedFrom: self.third))
                })
            XCTAssertEqual(inputs, scenario == "progress" ? ["right", "up"] : ["right"], scenario)
            XCTAssertEqual(
                events.filter { $0.detail == "progress_observed" }.count, scenario == "progress" ? 1 : 0, scenario)
        }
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

    func testOnlyUrgentEvidenceRetiresTheSpeculativeSecondMove() async throws {
        for urgent in [true, false] {
            let expected = urgent ? ["right"] : ["right", "up"]
            let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
            let next = frame(second, content: 1, previous: first, changedFrom: first)
            var inputs = [String]()
            var events = [SkydiveWorkActivity]()
            let observer = SkydiveObservation(
                report: { events.append($0) },
                read: { [self] _, _ in
                    try await until { !inputs.isEmpty }
                    return #"{"finding":"The route is narrowing","impact":"\#(urgent ? "redirect" : "next")"}"#
                })
            observer.update(surface)
            defer { observer.reset() }
            let result = try await SkydiveVisualControl(surface: surface).run(
                mode, initial: frame(first),
                stream: { _, goal, images, _ in
                    if inputs.isEmpty { return "right 180\nup 400" }
                    let brief = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                    XCTAssertEqual(
                        brief.earlierObservation, "Before the last \(expected.count) input(s): The route is narrowing")
                    XCTAssertEqual(brief.recentInputs.count, expected.count)
                    XCTAssertEqual(images.current.last, UInt8(expected.count))
                    return "! Reassess the route"
                }, observer: observer, report: { events.append($0) }, permitted: { true },
                execute: { _, data in
                    inputs += try XCTUnwrap(SkydiveKeyHold(data: data)).keys
                    try await self.until { events.contains { $0.kind == .review && $0.state == .ready } }
                    return self.receipt(
                        inputs.count == 1 ? next : self.frame(self.third, content: 2, changedFrom: self.second))
                })
            XCTAssertEqual(inputs, expected)
            XCTAssertEqual(
                events.filter { $0.kind == .control && $0.state == .used }.compactMap(\.detail), ["input", "reassess"])
            XCTAssertTrue(result.text.contains("Reassess the route"))
        }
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

    func testRouteChecksEachAdjacentPairAndPredictsOnlyFromItsLastSegment() async throws {
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        for stale in [false, true] {
            let observer = SkydiveObservation { _, _ in #"{"finding":""}"# }
            let controller = SkydiveVisualControl(surface: surface)
            var actions = [String]()
            var forecastInputs: [String]?
            var pan = frame(second, content: 1, changedFrom: first, captured: 402)
            pan.holdTiming = .init(startedUptimeMS: 2, durationMS: 400, interrupted: false)
            pan.motionSinceFrameID = first
            let prior = stale ? first : second
            let next = frame(third, content: 2, previous: prior, changedFrom: prior, captured: 904)
            let result = try await controller.run(
                mode, initial: frame(first, captured: 1),
                stream: { instructions, goal, images, _ in
                    if actions.isEmpty { return "right 400\nup 500\nleft 600" }
                    if instructions.contains("still held") {
                        let brief = try JSONDecoder().decode(
                            SkydiveControlSpace.Brief.self, from: Data(goal.utf8))
                        forecastInputs = brief.recentInputs
                        XCTAssertEqual(images.before, next.png)
                    } else {
                        XCTAssertEqual(images.before, stale ? pan.png : next.png)
                    }
                    return "!"
                }, observer: observer, permitted: { true },
                execute: { name, data in
                    XCTAssertEqual(name, SkydiveKeyHold.name)
                    actions += try XCTUnwrap(SkydiveKeyHold(data: data)).keys
                    XCTAssertEqual(controller.wantsMotionSample, actions.count == 3)
                    if actions.count == 1 { return self.receipt(pan) }
                    if actions.count == 2 { return self.receipt(next) }
                    let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
                    controller.anticipate(self.frame("dddddddddddd", content: 3, captured: now), remainingMS: 200)
                    try await self.until { forecastInputs != nil }
                    return self.receipt(self.frame("eeeeeeeeeeee", content: 4, changedFrom: self.third))
                })
            XCTAssertFalse(result.failed)
            XCTAssertEqual(actions, stale ? ["right", "up"] : ["right", "up", "left"])
            XCTAssertEqual(forecastInputs, stale ? nil : ["right 400ms", "up requested 500ms, duration unknown"])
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
            "left 2000\nup 550", "left 2000ms\nup 550 ms", "down 100\n!", "up 500\nup 500\nup 500\nup 500",
            "left 1800\nup 400\nright 301", "up 900\nnot a key",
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

    func testLateObservationRetiresCurrentDecisionAfterOneInterveningAction() async throws {
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        var decidingAgain = false
        var sent = 0
        let observer = SkydiveObservation { [self] _, _ in
            try await until { decidingAgain }
            return #"{"finding":"A new dialog needs another control","impact":"planner"}"#
        }
        defer { observer.reset() }
        observer.update(surface)
        let after = frame(second, content: 1, changedFrom: first)
        let result = try await SkydiveVisualControl(surface: surface).run(
            mode, initial: frame(first),
            stream: { _, _, _, _ in
                if sent == 0 { return "left 100" }
                decidingAgain = true
                try await Task.sleep(for: .milliseconds(350))
                XCTFail("The late finding must interrupt the active decision")
                return "!"
            }, observer: observer, permitted: { true },
            execute: { _, _ in
                sent += 1
                return self.receipt(after)
            })
        XCTAssertTrue(decidingAgain)
        XCTAssertEqual(sent, 1)
        XCTAssertTrue(result.text.contains("new dialog"))
        XCTAssertEqual(result.frame, after)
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
            return #"{"finding":"An additional view is available outside the tab order","impact":"planner"}"#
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
        let observer = SkydiveObservation { _, _ in #"{"finding":"New option","impact":"next"}"# }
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
                    let path = "P 10,20 30,40\n"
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
                try append("P 10,20 15,25\nP 16,26 17,27\ninvalid\n")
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
                        if paths { try append("P 10,20 15,25\nP 16,26 17,27\n") }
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
                    try append("P 10,20 15,25\nP 16,26 17,27\n")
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
                try append("P 10,20 30,40\n")
                try await until { dispatched == 1 }
                control.observe(change)
                try append("P 11,21 12,22\n")
                return "P 10,20 30,40\nP 11,21 12,22\n"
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

    func testUrgentFindingCanReplaceBothTheFirstMovementAndItsReplacementBeforeMidpoint() async throws {
        let feedback = SkydiveControlFeedback()
        let control = SkydiveVisualControl(surface: surface, feedback: feedback)
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Navigate"}"#.utf8)))
        var started = 0
        let observer = SkydiveObservation(minimumInterval: .zero) { [self] _, image in
            switch image?.last {
            case 0:
                try await until { started >= 1 }
                return #"{"finding":"Route blocked","impact":"redirect"}"#
            case 1:
                try await until { started >= 2 }
                return #"{"finding":"Alternate route closed","impact":"redirect"}"#
            default: return #"{"finding":"","impact":"next"}"#
            }
        }
        defer { observer.reset() }
        observer.update(surface)
        var events = [SkydiveWorkActivity]()
        var reads = 0
        let result = try await control.run(
            mode, initial: frame(first),
            stream: { _, goal, images, _ in
                started += 1
                if images.current.last == 2 {
                    XCTAssertTrue(goal.contains("Alternate route closed"))
                    return "!"
                }
                if images.current.last == 1 { XCTAssertTrue(goal.contains("Route blocked")) }
                try await Task.sleep(for: .milliseconds(250))
                return "left 800"
            }, observer: observer, report: { events.append($0) }, permitted: { true },
            execute: { name, _ in
                XCTAssertEqual(name, "desktop_snapshot")
                reads += 1
                return self.receipt(self.frame(reads == 1 ? self.second : self.third, content: UInt8(reads)))
            })
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(events.filter { $0.detail == "new_evidence" }.count, 2)
        XCTAssertFalse(result.failed)
        XCTAssertTrue(result.text.contains("Inputs dispatched: 0"))
    }

    func testSameFindingCanBecomeUrgentWithoutChangingItsText() async throws {
        let feedback = SkydiveControlFeedback()
        let observer = SkydiveObservation(minimumInterval: .zero) { _, image in
            image?.last == 0
                ? #"{"finding":"Path narrowing","impact":"next"}"#
                : #"{"finding":"Path narrowing","impact":"redirect"}"#
        }
        observer.update(surface)
        defer { observer.reset() }
        var brief = SkydiveControlSpace.Brief(finalizedRequest: "Navigate", laterInstructions: [], stage: "Move")
        brief.inputScope = "Motion"
        let a = frame(first)
        let b = frame(second, content: 1)
        feedback.bind(a, corrections: [], observer: observer)
        feedback.watch(observer, brief: brief, frame: a)
        try await until { feedback.hasFinding(for: a) }
        XCTAssertEqual(feedback.takeFinding(for: a), "Path narrowing")
        feedback.watch(observer, brief: brief, frame: b)
        try await until { feedback.hasFinding(for: b) }
        XCTAssertTrue(feedback.redirectsInput(for: b))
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

    func testMeasuredPanPreservesOnlySteeringFromItsExactPublishedFrame() async throws {
        let pointer = try pointerSpace()
        let shortcut = try XCTUnwrap(
            SkydiveControlSpace(
                data: Data(
                    #"{"mode":"motion","goal":"Inspect","tap_keys":["g"],"evidence":"Grid shortcut"}"#.utf8)))
        let bounds = CGRect(x: -100, y: 40, width: 200, height: 100)
        let cases = [
            (pointer, first, "left 120", SkydiveKeyHold.name),
            (pointer, third, "left 120", "desktop_snapshot"),
            (pointer, first, "click 60,95", "desktop_snapshot"),
            (shortcut, first, "tap g", "desktop_snapshot"),
            (try space(paths: false), first, "A", "desktop_snapshot"),
            (try space(paths: true), first, "P 10,20 30,40", "desktop_snapshot"),
        ]
        for (mode, reference, answer, expected) in cases {
            let controller = SkydiveVisualControl(surface: surface)
            var calls = [String]()
            let result = try await controller.run(
                mode, initial: frame(first, captured: 500),
                stream: { [self] _, _, view, _ in
                    guard view.current.last == 0 else { return "!" }
                    for instant in [501, 502] {
                        controller.observe(
                            .init(
                                id: surface.id, app: surface.app,
                                change: .init(
                                    bounds: bounds, changedPercent: 80, capturedUptimeMS: instant,
                                    motionSinceFrameID: reference)))
                    }
                    return answer
                }, permitted: { true },
                execute: { name, _ in
                    calls.append(name)
                    return self.receipt(self.frame(self.second, content: 1, changedFrom: self.first, captured: 640))
                })
            XCTAssertEqual(calls, [expected], answer)
            XCTAssertFalse(result.failed, answer)
            XCTAssertEqual(result.frame?.frameID, second)
        }
    }

    func testMotionLinkRequiresADatedMeasurementAndValidFrameID() throws {
        typealias Change = SkydiveScreenContext.Change
        let bounds = CGRect(x: 0, y: 0, width: 160, height: 100)
        XCTAssertNil(Change(bounds: bounds, changedPercent: 90, motionSinceFrameID: first))
        XCTAssertNil(Change(bounds: bounds, capturedUptimeMS: 1, motionSinceFrameID: first))
        XCTAssertNil(Change(bounds: bounds, changedPercent: 90, capturedUptimeMS: 1, motionSinceFrameID: "invalid"))
        for reference in [nil, first] {
            let change = try XCTUnwrap(
                Change(bounds: bounds, changedPercent: 90, capturedUptimeMS: 1, motionSinceFrameID: reference))
            XCTAssertEqual(try JSONDecoder().decode(Change.self, from: JSONEncoder().encode(change)), change)
        }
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
