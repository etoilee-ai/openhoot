import CoreGraphics
import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct SkydiveNativePointerTests {
    private let window = SkydiveLiveFrames.Window(
        pid: 101, id: 15, bounds: CGRect(x: -300, y: 50, width: 300, height: 400))

    @Test func onlySupportedCompleteOperationsAreClaimed() {
        func accepts(_ tool: String, _ args: [String: Any]) -> Bool {
            SkydiveNativePointer("desktop_" + tool, fields: args, in: window) != nil
        }
        #expect(accepts("drag", ["from_xy": "-20,90", "to_xy": "-60,200", "duration": 250]))
        #expect(!accepts("drag", ["from_xy": "-20,90", "to_xy": "10,200"]))
        #expect(!accepts("drag", ["from_xy": "-20,90", "to_xy": "-60,200", "drop_delay": 100]))
        #expect(!accepts("mouse_click", ["xy": "-10,90", "count": true]))
        #expect(accepts("mouse_click", ["xy": "-10,90", "count": 100]))
        #expect(!accepts("mouse_click", ["xy": "-10,90", "count": 101]))
        #expect(!accepts("mouse_click", ["xy": "-10,90", "button": "unknown"]))
        #expect(!accepts("mouse_click", ["xy": "-10,90", "modifiers": ["unsupported"]]))
        #expect(!accepts("mouse_click", ["xy": "-10,90", "timeout_ms": 1000]))
        #expect(!accepts("mouse_click", ["window_xy": "15,50", "window_id": "w-15"]))
        #expect(!accepts("hover", ["ref_id": "@abc:e12"]))
        #expect(accepts("hover", ["xy": "-20,90", "duration": 0]))
        #expect(!accepts("hover", ["xy": "-20,90", "duration": 50]))
        #expect(!accepts("mouse_move", ["xy": "nan,90"]))
        #expect(!accepts("mouse_move", ["xy": "0,90"]))
        #expect(!accepts("mouse_wheel", ["x": -10, "y": 90, "dy": 0]))
        #expect(!accepts("mouse_wheel", ["x": -10, "y": 90, "dy": 1_001]))
    }

    @Test func movementAndOverlayUseGlobalCoordinates() async throws {
        for tool in ["desktop_mouse_move", "desktop_hover"] {
            let action = try #require(SkydiveNativePointer(tool, fields: ["xy": "-15.5,90"], in: window))
            var posted = [CGEvent]()
            var overlay = [SkydivePointerEvent]()
            let outcome = await action.dispatch(
                pointer: { overlay.append($0) }, valid: { true }, post: { posted.append($0) })
            guard case .delivered = outcome else {
                Issue.record("Expected a dispatched move")
                return
            }
            #expect(action.point == CGPoint(x: -15.5, y: 90))
            #expect(posted.map(\.type) == [.mouseMoved])
            #expect(posted.first?.location == action.point)
            #expect(overlay.map(\.point) == [action.point])
        }
    }

    @Test func clickPairsCarryClickStateAndModifiers() async throws {
        let action = try #require(
            SkydiveNativePointer(
                "desktop_mouse_click",
                fields: [
                    "xy": "-12,80", "button": "right", "count": 2, "modifiers": ["cmd", "shift"],
                ], in: window))
        var events = [CGEvent]()
        var overlay = [SkydivePointerEvent]()
        var postedCounts = [Int]()
        let result = await action.dispatch(
            pointer: {
                overlay.append($0)
                postedCounts.append(events.count)
            }, valid: { true }, post: { events.append($0) })
        guard case .delivered = result else {
            Issue.record("Expected a dispatched click")
            return
        }
        #expect(events.map(\.type) == [.mouseMoved, .rightMouseDown, .rightMouseUp, .rightMouseDown, .rightMouseUp])
        #expect(events.allSatisfy { $0.flags == [.maskCommand, .maskShift] })
        #expect(events.dropFirst().map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1, 2, 2])
        #expect(postedCounts == [2, 3, 4, 5, 5])
        #expect(overlay.map(\.kind) == [.mouse, .mouse, .mouse, .mouse, .click])
        #expect(
            overlay.compactMap(\.mouse) == [.down(.right), .up(.right), .down(.right), .up(.right), .click(.right, 2)])
        #expect(overlay.last?.clickCount == 2)
    }

    @Test func cancellationReleasesTheButtonAndPreventsTheNextClick() async throws {
        let action = try #require(
            SkydiveNativePointer("desktop_mouse_click", fields: ["xy": "-12,80", "count": 2], in: window))
        var events = [CGEventType]()
        var overlay = [SkydivePointerEvent]()
        let permit = SkydiveInputPermit()
        let result = await action.dispatch(
            pointer: { overlay.append($0) }, valid: { permit.allowsInput },
            post: { event in
                events.append(event.type)
                if event.type == .leftMouseDown { permit.hold() }
            })
        guard case .uncertain = result else {
            Issue.record("A partial click sequence must not be replayed")
            return
        }
        #expect(events == [.mouseMoved, .leftMouseDown, .leftMouseUp])
        #expect(overlay.compactMap(\.mouse) == [.down(.left), .up(.left)])
        let next = await action.dispatch(
            pointer: { _ in Issue.record("Stale indicator") }, valid: { permit.allowsInput },
            post: { _ in Issue.record("Stale input") })
        guard case .retryableObservation = next else {
            Issue.record("Expected no input")
            return
        }
    }

    @Test func aNewRevisionCancelsAnActiveDragAndReleasesAtTheLastPostedPosition() async {
        let start = CGPoint(x: -20, y: 90)
        var current = true
        var released: CGPoint?
        let driver = SkydiveGesturePlayer.Driver(
            origin: start, ready: { _ in true },
            post: { type, _ in
                if type == .leftMouseDown { current = false }
                return true
            },
            release: { released = $0 }, wait: { _ in })
        let outcome = await SkydiveGesturePlayer.play(
            [[start, CGPoint(x: -50, y: 90)]], durationMS: 0, bounds: window.bounds, driver: driver, valid: { current })
        #expect(outcome == .interrupted(completed: 0, started: 1))
        #expect(released == start)
    }

    @Test func wheelKeepsTheRequestedSignAndBothAxes() async throws {
        let action = try #require(
            SkydiveNativePointer("desktop_mouse_wheel", fields: ["x": -22, "y": 90, "dx": 12, "dy": -25], in: window))
        var posted = [CGEvent]()
        var overlay = [SkydivePointerEvent]()
        _ = await action.dispatch(pointer: { overlay.append($0) }, valid: { true }, post: { posted.append($0) })
        #expect(overlay.map(\.kind) == [.scroll])
        #expect(overlay.first?.mouse == .wheel(dx: 12, dy: 25))
        #expect(posted.map(\.type) == [.mouseMoved, .scrollWheel, .scrollWheel, .scrollWheel])
        #expect(posted.dropFirst().map { $0.getIntegerValueField(.scrollWheelEventDeltaAxis1) } == [-10, -10, -5])
        #expect(posted.dropFirst().map { $0.getIntegerValueField(.scrollWheelEventDeltaAxis2) } == [10, 2, 0])
    }
}
