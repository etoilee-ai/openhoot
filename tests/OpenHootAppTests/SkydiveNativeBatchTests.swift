import AppKit
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct SkydiveNativeBatchTests {
    private typealias Row = [String: Any]
    private let window = SkydiveLiveFrames.Window(
        pid: getpid() + 1, id: 7, bounds: CGRect(x: 20, y: 40, width: 300, height: 200))
    private var press: Row { ["command": "press", "args": ["combo": "Return", "window_id": "w-7"]] }
    private var click: Row { ["command": "mouse-click", "args": ["xy": "60,100"]] }

    private func plan(_ entries: [Row], stop: Bool = true, literal: String? = nil) -> SkydiveNativeBatch? {
        SkydiveNativeBatch(
            entries, fields: ["stop_on_error": stop, "timeout_ms": 500], in: window,
            literal: literal, firstKey: nil)
    }

    @Test func resolveTheEntireBatchBeforeDispatch() throws {
        let type: Row = ["command": "type", "args": ["ref_id": "@s:e1", "text": "文档"]]
        #expect(plan([click, press])?.steps.count == 2)
        #expect(plan([type, press], literal: "文档")?.steps.count == 2)
        #expect(plan([type, press]) == nil)
        #expect(plan([click, type], literal: "文档") == nil)
        #expect(plan([click, ["command": "wait", "args": ["ms": 10]], press]) == nil)
        #expect(plan([click, ["command": "press", "args": ["combo": "return", "window_id": "w-8"]]]) == nil)
        #expect(plan([click, ["command": "press", "args": ["combo": "cmd+q"]]]) == nil)
        #expect(plan([click, ["command": "snapshot"]]) == nil)
        #expect(plan([click, press], stop: false) == nil)
    }

    @Test func batchForwardsOnlyPostedPointerActions() async throws {
        let middle: Row = ["command": "mouse-click", "args": ["xy": "60,100", "button": "middle"]]
        let wheel: Row = ["command": "mouse-wheel", "args": ["x": 60, "y": 100]]
        let batch = try #require(plan([middle, wheel, click]))
        var overlay = [SkydivePointerEvent]()
        var posted = [CGEventType]()
        _ = await batch.run(
            valid: { posted.last != .scrollWheel },
            dispatch: { input, _ in
                guard case .pointer(let pointer) = input else { return .retryableObservation("Unexpected input") }
                return await pointer.dispatch(
                    pointer: { overlay.append($0) }, valid: { true }, post: { posted.append($0.type) })
            })
        #expect(posted == [.mouseMoved, .otherMouseDown, .otherMouseUp, .mouseMoved, .scrollWheel])
        #expect(
            overlay.compactMap(\.mouse) == [.down(.middle), .up(.middle), .click(.middle, 1), .wheel(dx: 0, dy: 3)])
    }

    @Test func onlyAnEntirelyPostedBatchCanDeferObservation() async throws {
        let batch = try #require(plan([click, press, press]))
        for limit in 0...3 {
            var posted = 0
            var complete = false
            let result = await batch.run(
                valid: { posted < limit }, completed: { complete = true },
                dispatch: { _, _ in
                    posted += 1
                    return .delivered("posted")
                })
            #expect(complete == (limit == 3))
            #expect(posted == limit)
            if limit == 0 {
                guard case .retryableObservation = result else {
                    Issue.record("No input should be posted.")
                    return
                }
                continue
            }
            guard case .delivered(let summary) = result else {
                Issue.record("Missing receipt.")
                return
            }
            let report = try #require(JSONSerialization.jsonObject(with: Data(summary.utf8)) as? Row)
            #expect(report["not_started"] as? Int == 3 - limit)
            #expect(report["status"] as? String == (limit == 3 ? "dispatched" : "partial"))
        }
    }

    @Test func releasedDragReportsOnlyThePostedPrefixAndInterruptedStep() async throws {
        let drag: Row = ["command": "drag", "args": ["from_xy": "60,100", "to_xy": "80,140"]]
        for prefix in [[Row](), [click]] {
            let batch = try #require(plan(prefix + [drag, click]))
            var calls = 0
            var complete = false
            let result = await batch.run(
                valid: { true }, completed: { complete = true },
                dispatch: { _, _ in
                    calls += 1
                    if calls <= prefix.count { return .delivered("posted") }
                    return .partialGesture(completed: 0, started: 1, total: 1)
                })
            #expect(result == .interruptedBatch(completed: prefix.count, total: prefix.count + 2))
            #expect(calls == prefix.count + 1)
            #expect(!complete)
        }
    }

    @Test func missingReleaseReceiptCannotBecomeARecoverableInterruption() async throws {
        let drag: Row = ["command": "drag", "args": ["from_xy": "60,100", "to_xy": "80,140"]]
        let batch = try #require(plan([click, drag, press]))
        var calls = 0
        let result = await batch.run(
            valid: { true },
            dispatch: { _, _ in
                calls += 1
                return calls == 1 ? .delivered("posted") : .uncertain("Window changed during drag")
            })
        #expect(calls == 2)
        guard case .uncertain = result else {
            Issue.record("A missing mouse-up receipt must remain uncertain.")
            return
        }
    }

    @Test func onlyTheImmediateSpeechSuccessorMayInspectAReleasedInput() {
        let server = SkydiveDesktopServer()
        let initial = server.input
        server.speechBegan()
        server.inputSettled(changed: true)
        #expect(initial.canReportRelease(to: server.input))
        #expect(!initial.allowsInput)
        server.speechBegan()
        server.inputSettled(changed: true)
        #expect(!initial.canReportRelease(to: server.input))
        let retired = server.input
        server.speechBegan()
        server.resetTurn()
        #expect(!retired.canReportRelease(to: server.input))
    }

    @Test func stoppingAfterAPartialWriteNeverMakesThePrefixRetryable() async throws {
        let batch = try #require(plan([click, press, press]))
        var calls = 0
        let result = await batch.run(
            valid: { true },
            dispatch: { _, _ in
                calls += 1
                return calls == 1 ? .delivered("posted") : .retryableObservation("changed")
            })
        guard case .delivered(let text) = result else {
            Issue.record("Lost prefix.")
            return
        }
        #expect(calls == 2)
        let report = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? Row)
        #expect(report["status"] as? String == "partial")
        #expect(report["failed"] as? Int == 1)
        #expect(report["not_started"] as? Int == 1)
    }
}
