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
        _ id: String, content: UInt8 = 0, previous: String? = nil, offset: Int = 0, window: UInt32 = 7, width: Int = 201
    ) -> SkydiveActionPreview {
        SkydiveActionPreview(
            png: Data([137, 80, 78, 71, 13, 10, 26, 10, content]), context: surface.id, window: window,
            bounds: [-100, 40, 200, 100], frameID: id, pixelBounds: [10, 20, width, 101],
            captureOffsetMS: offset, stableSinceFrameID: previous)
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
            stream: { [self] _, goal, png, append in
                XCTAssertEqual(goal, "Trace the outline")
                XCTAssertEqual(png, frame(first).png)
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

    func testMotionUsesFeedbackAndReturnsWithoutReplayingOnAStaticView() async throws {
        let control = SkydiveVisualControl(surface: surface)
        let mode = try XCTUnwrap(SkydiveControlSpace(data: Data(#"{"mode":"motion","goal":"Move"}"#.utf8)))
        var steps = [SkydiveKeyHold]()
        var changed = [String]()
        let result = try await control.run(
            mode, initial: frame(first),
            stream: { instructions, goal, png, _ in
                XCTAssertEqual(goal, "Move")
                if steps.isEmpty {
                    return "up+right 210"
                }
                XCTAssertEqual(steps.count, 1)
                XCTAssertTrue(instructions.contains("up+right 210ms"))
                XCTAssertEqual(png, self.frame(self.second, content: 1).png)
                return "right 40"
            }, permitted: { true }, changed: { changed.append($0) },
            execute: { name, data in
                XCTAssertEqual(name, "desktop_hold")
                steps.append(try XCTUnwrap(SkydiveKeyHold(data: data)))
                return self.receipt(self.frame(steps.count == 1 ? self.second : self.third, content: 1))
            })
        XCTAssertEqual(steps.map(\.durationMS), [210, 40])
        XCTAssertEqual(changed, ["up+right"])
        XCTAssertEqual(result.frame?.frameID, third)
        XCTAssertTrue(result.text.contains("No visible change"))
        XCTAssertTrue(result.text.contains("up+right 210ms, right 40ms"))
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
        XCTAssertTrue(result.text.contains("up 150ms"))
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
                return self.receipt(actions.count == 1 ? self.frame(self.second) : self.frame(self.third, content: 1))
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
                return { _, _, png, _ in
                    XCTAssertEqual(png, view.png)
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
                stream: { _, _, png, _ in
                    if png == self.frame(self.first).png {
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
