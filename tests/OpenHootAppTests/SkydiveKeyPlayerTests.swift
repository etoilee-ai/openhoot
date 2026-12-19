import AppKit
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

/// Synthetic time, focus and key delivery. No event reaches the desktop.
@MainActor
struct SkydiveKeyPlayerTests {
    @Test func earlyReleaseAllowsReassessmentOnlyInTheSameTurnAndWindow() {
        for turn in [true, false] {
            for window in [true, false] {
                let outcome = SkydiveKeyPlayer.interruption(sameTurn: turn, sameWindow: window)
                switch outcome {
                case .delivered: #expect(turn && window)
                case .uncertain: #expect(!turn || !window)
                default: Issue.record("Unexpected key release result")
                }
            }
        }
    }

    @Test func staleGlobalKeyStateDoesNotDisableLaterHolds() {
        #expect(!SkydiveKeyPlayer.competingInput(down: false, secondsSinceKeyDown: 0))
        #expect(SkydiveKeyPlayer.competingInput(down: true, secondsSinceKeyDown: 0.1))
        #expect(!SkydiveKeyPlayer.competingInput(down: true, secondsSinceKeyDown: 30))
    }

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

    @Test func previewsOnlyAcceptPlausibleCompletedHoldTimes() throws {
        var preview = SkydiveActionPreview(
            png: Data([137, 80, 78, 71, 13, 10, 26, 10]), context: UUID(), window: 1, bounds: [0, 0, 100, 100])
        #expect(preview.valid)
        let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
        for (start, duration) in [(-1, 1), (now + 60_000, 0), (now, 29_000), (0, -1), (0, 60_000), (Int.max, 99)] {
            preview.holdTiming = .init(startedUptimeMS: start, durationMS: duration, interrupted: false)
            #expect(!preview.valid)
        }
        preview.holdTiming = .init(startedUptimeMS: now, durationMS: 0, interrupted: true)
        #expect(preview.valid)
        preview.holdTiming = .init(startedUptimeMS: now - 3_000, durationMS: 2_521, interrupted: false)
        #expect(preview.valid)
        let data = try JSONEncoder().encode(preview)
        #expect(try JSONDecoder().decode(SkydiveActionPreview.self, from: data) == preview)
    }

    @Test func chordReleasesExactlyOnceAtDeadline() async throws {
        let hold = try #require(SkydiveKeyHold(keys: ["right", "up"], durationMS: 45))
        let permit = SkydiveInputPermit()
        let start = ContinuousClock.now
        var time = start
        var uptime = 1_000
        var readings = [SkydiveHoldTiming]()
        var events = [String]()
        let result = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { true },
            post: { events.append(($1 ? "+" : "-") + String($0)) },
            pointer: { event in
                #expect(event.kind == .key && event.held)
                events.append(event.keys.isEmpty ? "released" : event.keys.joined())
            },
            timing: { readings.append($0) }, uptimeMS: { uptime },
            now: { time },
            wait: {
                time = $0
                if time >= start + .milliseconds(45) { uptime = 1_052 }
            })
        permit.resolve(unchanged: false)
        #expect(readings == [.init(startedUptimeMS: 1_000, durationMS: 52, interrupted: false)])
        #expect(result == .delivered)
        #expect(time - start == .milliseconds(45))
        #expect(events == ["+0", "+1", "→↑", "-1", "-0", "released"])
    }

    @Test func lookAheadLearnsOnlyFromTheCurrentSurfaceAndObservedLead() {
        var timing = SkydiveKeyPlayer.LookAhead()
        let surface = UUID()
        let initial = timing.lead(on: surface)
        timing.record(on: surface, duration: 450, matched: true)
        #expect(timing.lead(on: surface) == initial)
        timing.record(on: surface, duration: 900, matched: true)
        #expect(timing.lead(on: surface) > initial)
        timing.record(on: surface, duration: 900, matched: false)
        #expect(timing.lead(on: surface) < initial)
        #expect(timing.lead(on: UUID()) == initial)
        for _ in 0..<20 { timing.record(on: surface, duration: 1200, matched: true) }
        #expect(timing.lead(on: surface) == 900)
        #expect(SkydiveKeyPlayer.LookAhead.overlap(700, lead: 640) == 500)
        for _ in 0..<20 { timing.record(on: surface, duration: 1200, matched: false) }
        #expect(timing.lead(on: surface) == 320)
    }

    @Test(arguments: [(449, false), (450, false), (1_000, false), (1_000, true)])
    func samplingOverlapsOnlyLongHoldsAndNeverDelaysKeyUp(duration: Int, interrupt: Bool) async throws {
        let hold = try #require(SkydiveKeyHold(keys: ["left"], durationMS: duration))
        let permit = SkydiveInputPermit()
        let start = ContinuousClock.now
        let expected = duration == 450 ? 200 : 600
        var time = start
        var down = false
        var samples = [Int]()
        var cancelled = false
        let result = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { true }, post: { _, value in down = value },
            sample: { began in
                #expect(down)
                samples.append(Int((time - began) / .milliseconds(1)))
                // Simulate a read slower than the remaining hold.
                try? await Task.sleep(for: .seconds(1))
                cancelled = Task.isCancelled
            },
            now: { time },
            wait: { tick in
                if duration < 450 {
                    await Task.yield()
                } else if samples.isEmpty, time >= start + .milliseconds(expected) {
                    let deadline = ContinuousClock.now + .milliseconds(200)
                    while samples.isEmpty && .now < deadline { await Task.yield() }
                    try #require(!samples.isEmpty)
                    if interrupt { permit.hold() }
                }
                time = tick
            })
        #expect(result == (interrupt ? .releasedForSpeech : .delivered))
        #expect(!down)
        if !interrupt { #expect(time == start + .milliseconds(duration)) }
        if duration < 450 {
            #expect(samples.isEmpty)
        } else {
            #expect(samples.count == 1)
            let elapsed = try #require(samples.first)
            #expect((expected..<(expected + 16)).contains(elapsed))
            let deadline = ContinuousClock.now + .milliseconds(200)
            while !cancelled && .now < deadline { await Task.yield() }
            #expect(cancelled)
        }
    }

    @Test func focusLossReleasesBeforeDeadlineAndRejectsTheNextHold() async throws {
        let hold = try #require(SkydiveKeyHold(keys: ["down"], durationMS: 2500))
        let permit = SkydiveInputPermit()
        var focused = true
        var readings = [SkydiveHoldTiming]()
        var events = [Bool]()
        var hints = [[String]]()
        var time = ContinuousClock.now
        let result = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { focused }, post: { _, down in events.append(down) },
            pointer: { hints.append($0.keys) },
            timing: { readings.append($0) }, uptimeMS: { focused ? 900 : 919 },
            now: { time },
            wait: {
                time = $0
                focused = false
            })
        #expect(result == .interrupted)
        let next = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { focused }, post: { _, down in events.append(down) },
            pointer: { hints.append($0.keys) },
            timing: { readings.append($0) },
            now: { time }, wait: { time = $0 })
        #expect(next == .rejected)
        #expect(readings == [.init(startedUptimeMS: 900, durationMS: 19, interrupted: true)])
        #expect(events == [true, false])
        #expect(hints == [["↓"], []])
    }

    @Test func speechReleasesImmediatelyEvenIfIntentSettlesUnchanged() async throws {
        let hold = try #require(SkydiveKeyHold(keys: ["down"], durationMS: 500))
        let permit = SkydiveInputPermit()
        var events = [Bool]()
        var hints = [[String]]()
        var time = ContinuousClock.now
        var uptime = 2_000
        var reading: SkydiveHoldTiming?
        let result = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { true }, post: { _, down in events.append(down) },
            pointer: { hints.append($0.keys) },
            timing: { reading = $0 }, uptimeMS: { uptime },
            now: { time },
            wait: {
                time = $0
                uptime += 11
                permit.hold()
                uptime += 90
                #expect(events == [true, false])
                #expect(hints == [["↓"], []])
                permit.resolve(unchanged: true)
            })
        #expect(result == .releasedForSpeech)
        #expect(permit.acceptsKeyRelease(current: permit, isCurrent: true, speechBegan: true))
        #expect(reading == SkydiveHoldTiming(startedUptimeMS: 2_000, durationMS: 11, interrupted: true))
        #expect(events == [true, false])
        #expect(hints == [["↓"], []])
    }

    @Test(arguments: [false, true])
    func speechReleasesBeforeOrDuringPermitReplacement(settled: Bool) async throws {
        let hold = try #require(SkydiveKeyHold(keys: ["up", "right"], durationMS: 500))
        let server = SkydiveDesktopServer()
        let permit = server.input
        var events = [String]()
        let result = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { true },
            post: { events.append(($1 ? "+" : "-") + String($0)) },
            wait: { _ in
                server.speechBegan()
                #expect(events == ["+0", "+1", "-1", "-0"])
                if settled { server.inputSettled(changed: true) }
            })
        #expect(result == .releasedForSpeech)
        let current = permit.acceptsKeyRelease(
            current: server.input, isCurrent: permit === server.input, speechBegan: result == .releasedForSpeech)
        guard case .delivered(let note) = SkydiveKeyPlayer.interruption(sameTurn: current, sameWindow: true) else {
            Issue.record("A spoken correction made the paired key-up uncertain")
            return
        }
        #expect(note.contains("released early"))
        #expect(!permit.acceptsKeyRelease(current: server.input, isCurrent: !settled, speechBegan: false))
        if !settled { server.inputSettled(changed: true) }
        #expect(!permit.allowsInput && server.input.allowsInput)
        let repeatHold = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { true }, post: { _, _ in Issue.record("Retired key writer ran") })
        #expect(repeatHold == .rejected)
        #expect(events == ["+0", "+1", "-1", "-0"])
        server.resetTurn()
        #expect(!permit.acceptsKeyRelease(current: server.input, isCurrent: false, speechBegan: true))
    }

    @Test func cancellingAPausedTurnCannotTransferItsKeyReceipt() async throws {
        let hold = try #require(SkydiveKeyHold(keys: ["down"], durationMS: 500))
        let server = SkydiveDesktopServer()
        let permit = server.input
        var events = [Bool]()
        let result = await SkydiveKeyPlayer.play(
            hold, permit: permit, ready: { true }, post: { _, down in events.append(down) },
            wait: { _ in
                server.speechBegan()
                server.resetTurn()
            })
        #expect(result == .releasedForSpeech)
        #expect(!permit.acceptsKeyRelease(current: server.input, isCurrent: false, speechBegan: true))
        #expect(!permit.allowsInput)
        #expect(events == [true, false])
    }

    @Test func taskCancellationReleasesBothKeys() async throws {
        let hold = try #require(SkydiveKeyHold(keys: ["up", "left"], durationMS: 500))
        let task = Task { @MainActor in
            var events = [String]()
            let result = await SkydiveKeyPlayer.play(
                hold, permit: SkydiveInputPermit(), ready: { true },
                post: { events.append(($1 ? "+" : "-") + String($0)) },
                pointer: { event in
                    #expect(event.kind == .key && event.held)
                    events.append(event.keys.isEmpty ? "released" : event.keys.joined())
                },
                wait: { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    try Task.checkCancellation()
                })
            #expect(result == .interrupted)
            #expect(events == ["+0", "+1", "↑←", "-1", "-0", "released"])
        }
        await task.value
    }
}
