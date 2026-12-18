import AppKit
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

/// Synthetic time, focus and key delivery. No event reaches the desktop.
@MainActor
struct SkydiveKeyPlayerTests {
    @Test func onlyTheCurrentObservedWindowAcceptsAHold() throws {
        let now = ContinuousClock.now
        let window = SkydiveLiveFrames.Window(
            pid: 77, id: 10, bounds: CGRect(x: 15, y: 40, width: 400, height: 300))
        let surface = SkydiveScreenContext(id: UUID(), app: "Canvas")
        let target = try #require(
            SkydiveFrameTarget(
                id: "ab00112233ff", window: window, context: surface.id, screen: window.bounds,
                pixels: [0, 0, 400, 300], now: now))
        var action = SkydiveAction(
            target: SkydiveKeyHold.name,
            arguments: Data(#"{"keys":["left","up"],"duration_ms":45}"#.utf8))
        action.prefersWorkspace = true
        action.expectedSurface = surface.id
        func bound(
            _ front: SkydiveLiveFrames.Window?, at time: ContinuousClock.Instant,
            focus: String? = nil
        ) -> Bool {
            SkydiveKeyPlayer.binding(
                action, surface: .init(id: surface.id, app: surface.app, focus: focus),
                target: target, front: front, now: time) != nil
        }
        #expect(bound(window, at: now))
        #expect(bound(window, at: now, focus: "webarea"))
        #expect(!bound(window, at: now, focus: "search_field Query"))
        #expect(!bound(window, at: now + .seconds(12)))
        #expect(!bound(nil, at: now))
        let other = SkydiveLiveFrames.Window(pid: window.pid, id: 11, bounds: window.bounds)
        #expect(!bound(other, at: now))
        action.expectedSurface = UUID()
        #expect(!bound(window, at: now))
        action.expectedSurface = nil
        #expect(!bound(window, at: now))
    }

    @Test func chordReleasesExactlyOnceAtDeadline() async throws {
        let hold = try #require(SkydiveKeyHold(keys: ["right", "up"], durationMS: 45))
        let permit = SkydiveInputPermit()
        let start = ContinuousClock.now
        var time = start
        var events = [String]()
        let result = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { true },
            post: { events.append(($1 ? "+" : "-") + String($0)) },
            now: { time }, wait: { time = $0 })
        permit.resolve(unchanged: false)
        #expect(result == .delivered)
        #expect(time - start == .milliseconds(45))
        #expect(events == ["+0", "+1", "-1", "-0"])
    }

    @Test func focusLossReleasesBeforeDeadlineAndRejectsTheNextHold() async throws {
        let hold = try #require(SkydiveKeyHold(keys: ["down"], durationMS: 2500))
        let permit = SkydiveInputPermit()
        var focused = true
        var events = [Bool]()
        var time = ContinuousClock.now
        let result = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { focused }, post: { _, down in events.append(down) },
            now: { time },
            wait: {
                time = $0
                focused = false
            })
        #expect(result == .interrupted)
        let next = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { focused }, post: { _, down in events.append(down) },
            now: { time }, wait: { time = $0 })
        #expect(next == .rejected)
        #expect(events == [true, false])
    }

    @Test func speechReleasesImmediatelyEvenIfIntentSettlesUnchanged() async throws {
        let hold = try #require(SkydiveKeyHold(keys: ["down"], durationMS: 500))
        let permit = SkydiveInputPermit()
        var events = [Bool]()
        var time = ContinuousClock.now
        let result = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { true }, post: { _, down in events.append(down) },
            now: { time },
            wait: {
                time = $0
                permit.hold()
                #expect(events == [true, false])
                permit.resolve(unchanged: true)
            })
        #expect(result == .interrupted)
        #expect(events == [true, false])
    }

    @Test func taskCancellationReleasesBothKeys() async throws {
        let hold = try #require(SkydiveKeyHold(keys: ["up", "left"], durationMS: 500))
        let task = Task { @MainActor in
            var events = [String]()
            let result = await SkydiveKeyPlayer.play(
                hold, permit: SkydiveInputPermit(), ready: { true },
                post: { events.append(($1 ? "+" : "-") + String($0)) },
                wait: { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    try Task.checkCancellation()
                })
            #expect(result == .interrupted)
            #expect(events == ["+0", "+1", "-1", "-0"])
        }
        await task.value
    }
}
