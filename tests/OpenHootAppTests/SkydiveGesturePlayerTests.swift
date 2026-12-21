import CoreGraphics
import Foundation
import Testing

@testable import OpenHootDesktop

/// Synthetic event sink. No mouse source, accessibility query, clock wait or display.
@MainActor
struct SkydiveGesturePlayerTests {
    private let bounds = CGRect(x: -300, y: 0, width: 300, height: 300)
    private let a = CGPoint(x: -160, y: 120)
    private let b = CGPoint(x: -160, y: 180)
    private let c = CGPoint(x: -100, y: 180)

    @Test func onlyGestureStartsMustClearTheResizeBorder() {
        let safe = [[-160.0, 120.0], [-299, 150]]
        #expect(SkydiveGesturePlayer.safeStarts([safe], in: bounds))
        for edge in [[-299.0, 150.0], [-2, 50], [-100, 2], [-180, 299]] {
            #expect(!SkydiveGesturePlayer.safeStarts([safe, [edge, [-160, 180]]], in: bounds))
        }
    }

    @MainActor
    private final class Sink {
        var events = [(type: CGEventType, point: CGPoint)]()
        var deadlines = [ContinuousClock.Instant]()
        var time = ContinuousClock.now
        var delay = Duration.zero
        var checks = 0
        var checking: (Int) -> Duration = { _ in .zero }
        var ready = true
        var accepts: (CGEventType) -> Bool = { _ in true }
        var driver: SkydiveGesturePlayer.Driver {
            .init(
                origin: CGPoint(x: 90, y: 100),
                ready: { _ in
                    self.checks += 1
                    self.time += self.checking(self.checks)
                    return self.ready
                },
                post: { type, point in
                    guard self.accepts(type) else { return false }
                    self.events.append((type, point))
                    return true
                },
                release: { self.events.append((.leftMouseUp, $0)) },
                wait: {
                    self.deadlines.append($0)
                    self.time = $0 + self.delay
                },
                now: { self.time })
        }
        func positions(_ type: CGEventType) -> [CGPoint] { events.filter { $0.type == type }.map(\.point) }
    }

    @Test func denseMovementSharesOnlyCurrentFramePreflightAndChecksEveryPress() async {
        let permission = SkydiveGesturePlayer.PostAccess()
        let start = ContinuousClock.now
        var calls = 0
        func check(_ type: CGEventType, _ ms: Int, allowed: Bool = true) async -> Bool {
            await permission.allows(type, now: start + .milliseconds(ms)) {
                calls += 1
                return allowed
            }
        }
        #expect(await check(.mouseMoved, 0))
        #expect(await check(.mouseMoved, 1))
        #expect(calls == 1)
        #expect(await check(.leftMouseDown, 2))
        for index in 3...17 { #expect(await check(.leftMouseDragged, index)) }
        #expect(calls == 2)
        #expect(await check(.leftMouseDragged, 18))
        #expect(calls == 3)
        #expect(!(await check(.leftMouseDown, 19, allowed: false)))
        #expect(!(await check(.mouseMoved, 20, allowed: false)))
        #expect(calls == 5)
    }

    @Test func movesThroughEachCornerWithoutReleasingTheButton() async {
        let sink = Sink()
        var positions = [CGPoint]()
        let result = await SkydiveGesturePlayer.play(
            [[a, b, c], [c, a]], durationMS: 80, bounds: bounds,
            pointer: { if let point = $0.point { positions.append(point) } }, driver: sink.driver)
        #expect(result == .delivered(2))
        #expect(sink.positions(.leftMouseDown) == [a, c])
        #expect(sink.positions(.leftMouseUp) == [c, a])
        #expect(sink.positions(.mouseMoved).count > 2)
        let drag = sink.positions(.leftMouseDragged)
        #expect(drag.count > 3 && drag.contains(b) && drag.contains(c) && drag.last == a)
        #expect(positions == sink.events.filter { $0.type == .mouseMoved || $0.type == .leftMouseDragged }.map(\.point))
    }

    @Test func oneDurationCoversAllPathsIncludingApproaches() async throws {
        let sink = Sink()
        let result = await SkydiveGesturePlayer.play(
            [[a, b], [b, c], [a, c]], durationMS: 400, bounds: bounds, driver: sink.driver)
        #expect(result == .delivered(3))
        let first = try #require(sink.deadlines.first)
        let last = try #require(sink.deadlines.last)
        #expect((Duration.milliseconds(389)...Duration.milliseconds(401)).contains(last - first))
        #expect(sink.deadlines == sink.deadlines.sorted())
    }

    @Test func groupedPathsAccelerateByDefaultAndRespectAnExplicitDuration() async {
        let sink = Sink()
        let paths = Array(repeating: [a, b, c], count: 16)
        let start = sink.time
        let result = await SkydiveGesturePlayer.play(paths, durationMS: nil, bounds: bounds, driver: sink.driver)
        #expect(result == .delivered(16))
        #expect(sink.time - start < .milliseconds(400))
        #expect(sink.positions(.leftMouseDown) == Array(repeating: a, count: 16))
        #expect(sink.positions(.leftMouseUp) == Array(repeating: c, count: 16))
        let explicit = sink.time
        let paced = await SkydiveGesturePlayer.play(paths, durationMS: 1700, bounds: bounds, driver: sink.driver)
        #expect(paced == .delivered(16))
        #expect((Duration.milliseconds(1699)...Duration.milliseconds(1701)).contains(sink.time - explicit))
        let automatic = sink.time
        let bounded = await SkydiveGesturePlayer.play(
            paths, durationMS: 1700, adaptive: true, bounds: bounds, driver: sink.driver)
        #expect(bounded == .delivered(16))
        #expect(sink.time - automatic < .milliseconds(400))
    }

    @Test func lateFramesDropInterpolationButKeepEveryVertexAndForegroundCheck() async {
        let sink = Sink()
        sink.delay = .milliseconds(500)
        let result = await SkydiveGesturePlayer.play(
            [[a, b, c], [c, b, a]], durationMS: 300, bounds: bounds, driver: sink.driver)
        #expect(result == .delivered(2))
        #expect(sink.positions(.mouseMoved) == [a, c])
        #expect(sink.positions(.leftMouseDown) == [a, c])
        #expect(sink.positions(.leftMouseDragged) == [b, c, b, a])
        #expect(sink.positions(.leftMouseUp) == [c, a])
        #expect(sink.checks == 8)
        #expect(sink.deadlines.count == 1)
    }

    @Test func aSlowPermissionCheckPostsOnlyTheLatestDueSampleAndNeverSkipsCorners() async {
        let sink = Sink()
        sink.checking = { check in check == 1 ? .milliseconds(300) : .zero }
        let result = await SkydiveGesturePlayer.play(
            [[a, b, c]], durationMS: 200, bounds: bounds, driver: sink.driver)
        #expect(result == .delivered(1))
        #expect(sink.positions(.mouseMoved) == [a])
        #expect(sink.positions(.leftMouseDragged) == [b, c])
        #expect(sink.positions(.leftMouseUp) == [c])
        #expect(sink.checks == 4)
    }

    @Test func aDeadlineOrCancellationDuringPreflightCannotLeakAnotherInput() async {
        for cancel in [false, true] {
            let sink = Sink()
            sink.checking = { check in
                guard check == 3 else { return .zero }
                if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                return cancel ? .zero : .seconds(33)
            }
            let task = Task { @MainActor in
                await SkydiveGesturePlayer.play([[a, b]], durationMS: 0, bounds: bounds, driver: sink.driver)
            }
            let outcome = await task.value
            #expect(outcome == .interrupted(completed: 0, started: 1))
            #expect(sink.positions(.leftMouseDown) == [a])
            #expect(sink.positions(.leftMouseDragged).isEmpty)
            #expect(sink.positions(.leftMouseUp) == [a])
        }
    }

    @Test func invalidLaterPathRejectsAllInputBeforeApproach() async {
        let sink = Sink()
        for path in [[a], [a, a], [a, CGPoint(x: 0, y: 16)], [b, CGPoint(x: CGFloat.nan, y: 10)]] {
            let result = await SkydiveGesturePlayer.play(
                [[a, b], path], durationMS: nil, bounds: bounds, driver: sink.driver)
            #expect(result == .rejected)
        }
        let overBudget = await SkydiveGesturePlayer.play(
            [[a, b], [b, c]], durationMS: 30_001, bounds: bounds, driver: sink.driver)
        #expect(overBudget == .rejected)
        sink.ready = false
        let inactive = await SkydiveGesturePlayer.play([[a, b]], durationMS: 100, bounds: bounds, driver: sink.driver)
        #expect(inactive == .rejected)
        #expect(sink.events.isEmpty)
    }

    @Test func changedWindowReleasesAtLastDeliveredPointAndSkipsRemainingPaths() async {
        let sink = Sink()
        var overlay = [SkydivePointerEvent]()
        sink.accepts = { [weak sink] type in
            if type == .leftMouseDragged, sink?.positions(.leftMouseDown).count == 2 { sink?.ready = false }
            return true
        }
        let result = await SkydiveGesturePlayer.play(
            [[a, b], [b, c, a], [c, b]], durationMS: 0, bounds: bounds,
            pointer: { overlay.append($0) }, driver: sink.driver)
        #expect(result == .interrupted(completed: 1, started: 2))
        #expect(sink.positions(.leftMouseDown) == [a, b])
        #expect(sink.positions(.leftMouseDragged) == [b, c])
        #expect(sink.positions(.leftMouseUp) == [b, c])
        #expect(
            overlay.compactMap(\.mouse) == [
                .down(.left), .dragging(.left), .up(.left), .down(.left), .dragging(.left), .up(.left),
            ])
    }

    @Test func failureBetweenPathsDoesNotConsumeTheNextPress() async {
        let sink = Sink()
        var overlay = [SkydivePointerEvent]()
        sink.accepts = { [weak sink] type in
            type != .leftMouseDown || sink?.positions(.leftMouseDown).isEmpty == true
        }
        let result = await SkydiveGesturePlayer.play(
            [[a, b], [b, c]], durationMS: 0, bounds: bounds, pointer: { overlay.append($0) }, driver: sink.driver)
        #expect(result == .interrupted(completed: 1, started: 1))
        #expect(sink.positions(.leftMouseUp) == [b])
        #expect(overlay.compactMap(\.mouse) == [.down(.left), .dragging(.left), .up(.left)])
    }

    @Test func failedDragEventReleasesEvenBeforeAnyMotion() async {
        let sink = Sink()
        sink.accepts = { $0 != .leftMouseDragged }
        let result = await SkydiveGesturePlayer.play([[a, b, c]], durationMS: nil, bounds: bounds, driver: sink.driver)
        #expect(result == .interrupted(completed: 0, started: 1))
        #expect(sink.positions(.leftMouseUp) == [a])
        #expect(sink.events.last?.type == .leftMouseUp)
    }

    @Test func cancellationDoesNotPreventMouseUp() async {
        let sink = Sink()
        sink.accepts = { type in
            if type == .leftMouseDown { withUnsafeCurrentTask { $0?.cancel() } }
            return true
        }
        let task = Task { @MainActor in
            await SkydiveGesturePlayer.play([[a, b, c]], durationMS: nil, bounds: bounds, driver: sink.driver)
        }
        let result = await task.value
        #expect(result == .interrupted(completed: 0, started: 1))
        #expect(sink.positions(.leftMouseDragged).isEmpty)
        #expect(sink.positions(.leftMouseUp) == [a])
    }
}
