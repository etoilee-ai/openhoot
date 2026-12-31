import AppKit
import OpenHootContracts
import OpenHootInterface
import SwiftUI
import XCTest

@testable import OpenHootDesktop
@testable import OpenHootPresentation
@testable import OpenHootViews

private let zoom = "us.zoom.xos"
private let teams = "com.microsoft.teams2"
private let chrome = "com.google.Chrome"

final class MeetingEndTests: XCTestCase {
    func testAudioHelpersHaveStableDistinctOwners() {
        for (helper, app) in [
            ("com.tencent.tencentmeeting", "com.tencent.tencentmeeting"),
            ("com.microsoft.teams2.modulehost", teams), ("com.microsoft.teams2.modulehost.helper", teams),
            ("com.larksuite.larkapp.Helper", "com.larksuite.larkApp"),
            ("cisco-systems.spark", "cisco-systems.spark"), ("net.whatsapp.WhatsApp", "net.whatsapp.WhatsApp"),
            ("com.hnc.discord.helper.renderer", "com.hnc.Discord"), ("com.gather.gather.helper", "com.gather.gather"),
            ("com.electron.uberconference.helper", "com.electron.uberconference"),
            ("com.electron.dialpad.helper", "com.electron.dialpad"), ("app.tuple.app", "app.tuple.app"),
            ("io.aircall.workspace.helper", "io.aircall.workspace"),
            ("com.clickup.desktop-app.helper", "com.clickup.desktop-app"),
            ("com.google.chrome.helper.audio", chrome), ("com.openai.atlas.web.helper.renderer", "com.openai.atlas"),
            ("com.google.chrome.dev.helper", "com.google.Chrome.dev"),
            ("org.chromium.chromium.helper", "org.chromium.Chromium"),
            ("ai.perplexity.comet.helper", "ai.perplexity.comet"), ("com.openai.atlas.web.helper", "com.openai.atlas"),
            ("com.ardia.browser.helper", "com.ardia.browser"),
        ] {
            XCTAssertEqual(CallDetector.owner(input: true, bundle: helper), app)
            XCTAssertNil(CallDetector.owner(input: false, bundle: helper))
        }
        XCTAssertEqual(
            CallDetector.owner(input: true, bundle: "com.apple.WebKit.GPU", host: "com.apple.WebKit.GPU"),
            "com.apple.WebKit")
        XCTAssertNil(CallDetector.owner(input: true, bundle: chrome, host: "ai.adastralab.openhoot.dev"))
        XCTAssertNil(CallDetector.owner(input: true, bundle: "com.microsoft.teams2.modulehostfake"))
    }

    func testControlHintsAndPriority() {
        XCTAssertEqual(CallControls.match("ZMMTToolbarContentIdentifierLeave", owner: zoom), .live)
        XCTAssertEqual(CallControls.match("zm.meeting.leavemeeting.endMeetingButton", owner: zoom), .live)
        XCTAssertEqual(CallControls.match("prejoin-join-button", owner: teams), .waiting)
        XCTAssertEqual(CallControls.match("hangup-button", owner: teams), .live)
        XCTAssertEqual(CallControls.match("huddle_leave_button", owner: "com.tinyspeck.slackmacgap"), .live)
        XCTAssertNil(CallControls.match("leave", owner: chrome))
        var reminder = MeetingReminder()
        let snapshot = CallSnapshot([chrome, zoom, teams], controls: [teams: .waiting, zoom: .live])
        for t in [0.0, 1] { reminder.sample(snapshot.eligible, at: t, preferred: snapshot.live) }
        XCTAssertEqual(reminder.offer?.owner, zoom)
        XCTAssertFalse(snapshot.eligible.contains(teams))
        XCTAssertTrue(snapshot.eligible.contains(chrome))
    }

    func testManualNeedsOneContinuousNativeOwnerStartingWithinSixMinutes() {
        for candidate in [zoom, teams, "com.cisco.webexmeetingsapp", "cisco-systems.spark", chrome, "com.hnc.Discord"] {
            var end = MeetingEnd(owner: nil, at: 0)
            for second in 0...420 {
                let input: Set<String> = second < 360 ? [candidate, "org.mozilla.firefox"] : [candidate]
                XCTAssertFalse(end.sample(.init(input), activity: .init(), at: Double(second)))
                if second < 420 { XCTAssertNil(end.owner) }
            }
            XCTAssertEqual(end.owner, [chrome, "com.hnc.Discord"].contains(candidate) ? nil : candidate)
        }
        var late = MeetingEnd(owner: nil, at: 0)
        for second in 302...430 {
            let input: CallSnapshot? = second == 360 ? nil : .init([zoom])
            XCTAssertFalse(late.sample(input, activity: .init(), at: Double(second)))
        }
        XCTAssertNil(late.owner)
    }

    func testNoEndBeforeJoiningOrWhileCallControlsRemain() {
        for first in [CallSnapshot([]), .init([zoom], controls: [zoom: .waiting]), .init([zoom])] {
            var end = MeetingEnd(owner: zoom, at: 0)
            for second in 0...60 {
                let sample =
                    second < 20
                    ? first
                    : CallSnapshot(
                        [], controls: first.controls.isEmpty && first.inputs.contains(zoom) ? [zoom: .live] : [:])
                XCTAssertFalse(end.sample(sample, activity: .init(), at: Double(second)))
                XCTAssertNil(end.warning)
            }
        }
    }

    func testDeviceChangeUnknownSleepAndReconnectionWithdrawCountdown() {
        var end = MeetingEnd(owner: zoom, at: 0)
        for tick in 0...130 {
            let now = Double(tick) / 2
            if tick == 82 { end.suspend() }
            let present = tick < 32 || tick == 60 || tick >= 90
            let snapshot = CallSnapshot(present ? [zoom] : [teams], device: tick < 46 ? 1 : 2)
            XCTAssertFalse(end.sample(tick == 74 ? nil : snapshot, activity: .init(), at: now))
            if [44, 58, 72].contains(tick) { XCTAssertNotNil(end.warning) }
            if [46, 60, 74, 82, 90, 130].contains(tick) { XCTAssertNil(end.warning) }
        }
    }

    func testBrowserRequiresRemoteEvidenceAndOnlyAsksOnce() {
        for browser in [chrome, "com.apple.WebKit", "org.mozilla.firefox", "com.openai.atlas"] {
            var end = MeetingEnd(owner: browser, at: 0)
            var activity = MeetingActivity()
            for t in 0...100 {
                if t == 30 {
                    activity.received(
                        [.init(source: .system, startMS: 29_000, endMS: 30_000, text: "Hello")], replacing: [])
                }
                let input: Set<String> = t < 16 || (31...49).contains(t) ? [browser, zoom] : [zoom]
                XCTAssertFalse(end.sample(.init(input), activity: activity, at: Double(t)))
                XCTAssertEqual(end.warning?.kind, (51..<61).contains(t) ? .uncertain : nil)
            }
        }
    }

    func testRemoteSpeechSuspendsAutoStopButOwnSpeechCannotHoldTheCallOpen() {
        var end = MeetingEnd(owner: teams, at: 0)
        var activity = MeetingActivity()
        for t in 0...64 {
            if t == 20 {
                activity.received(
                    [.init(source: .system, startMS: 19_000, endMS: 20_000, text: "Hello")], replacing: [])
            }
            activity.speech += 1
            let snapshot = t < 16 ? CallSnapshot([teams]) : .init([], controls: [teams: .gone])
            let stop = end.sample(snapshot, activity: activity, at: Double(t))
            if (16..<60).contains(t) { XCTAssertEqual(end.warning?.paused, (20..<50).contains(t)) }
            XCTAssertEqual(stop, t == 60)
        }
    }

    func testLateWordsDoNotRestartTheCountdownOrMakeABrowserAutoStop() {
        for owner in [zoom, chrome] {
            var end = MeetingEnd(owner: owner, at: 0)
            var activity = MeetingActivity()
            for t in 0...37 {
                activity.frames += 16_000
                if t == 26 {
                    activity.received(
                        [.init(source: .system, startMS: 15_000, endMS: 15_900, text: "Bye")], replacing: [])
                }
                let stop = end.sample(.init(t < 16 ? [owner] : []), activity: activity, at: Double(t))
                if t == 26 {
                    XCTAssertEqual(end.warning?.remaining(at: 26), owner == zoom ? 1 : 10)
                    XCTAssertEqual(end.warning?.kind, owner == zoom ? .call : .uncertain)
                }
                XCTAssertEqual(stop, owner == zoom && t == 27)
            }
        }
    }

    func testSilenceRequiresHealthyCaptureAndNewWordsResetIt() {
        var end = MeetingEnd(owner: nil, at: 0)
        var activity = MeetingActivity()
        for second in 0...1880 {
            if second == 610 || second == 1250 { activity.speech += 1 }
            if !(625..<640).contains(second) { activity.frames += 1 }
            let stop = end.sample(.init([]), activity: activity, at: Double(second))
            if second < 1240 || (1250..<1850).contains(second) { XCTAssertNil(end.warning) }
            if second == 1240 || second == 1850 { XCTAssertEqual(end.warning?.kind, .silence) }
            XCTAssertEqual(stop, second == 1880)
        }
    }

    func testZoomPreviewNeedsBothControlsAndLiveEvidenceTakesPriority() {
        var hints = CallControls.Hints(owner: zoom)
        hints.check("Audio")
        XCTAssertNil(hints.result)
        hints.check("Video")
        XCTAssertEqual(hints.result, .waiting)
        hints.check("MeetingTopBarInfoButton")
        XCTAssertEqual(hints.result, .live)
        XCTAssertEqual(CallControls.match("roster-button", owner: teams), .live)
    }

    func testInterleavedAudioAndDraftUpdatesDistinguishLocalAndRemoteActivity() {
        var activity = MeetingActivity()
        let local = [Int16](repeating: 0, count: 3200).enumerated().map { $0.offset.isMultiple(of: 2) ? Int16(500) : 0 }
        let remote = local.reversed()
        activity.received(local.withUnsafeBytes { Data($0) })
        XCTAssertEqual(activity.playbackSamples, 0)
        for _ in 0..<30 { activity.received(Array(remote).withUnsafeBytes { Data($0) }) }
        XCTAssertEqual(activity.playbackSamples, 48_000)
        let draft = MeetingTurn(source: .system, startMS: 0, endMS: 200, text: "Hello", isFinal: false)
        activity.received([draft], replacing: [])
        activity.received([draft], replacing: [draft])
        activity.received([.init(source: .system, startMS: 0, endMS: 300, text: " ")], replacing: [])
        XCTAssertEqual(activity.remoteEndMS, 200)
        XCTAssertEqual(activity.speech, 1)
    }

    func testBriefCallNeedsEvidenceAndOneMissIsReversible() {
        for owner in [zoom, teams, "com.tencent.tencentmeeting"] {
            var end = MeetingEnd(owner: owner, at: 0)
            let active = CallSnapshot([owner])
            let absent = CallSnapshot([])
            let quit = CallSnapshot([], controls: [owner: .gone])
            XCTAssertFalse(end.sample(quit, activity: .init(), at: 0))
            XCTAssertNil(end.warning)
            XCTAssertFalse(end.sample(active, activity: .init(), at: 0.5))
            XCTAssertFalse(end.sample(absent, activity: .init(), at: 1))
            XCTAssertNil(end.warning)
            XCTAssertFalse(end.sample(quit, activity: .init(), at: 1.5))
            XCTAssertEqual(end.warning?.kind, .call)
            XCTAssertFalse(end.sample(.init([owner], controls: [owner: .live]), activity: .init(), at: 2))
            XCTAssertFalse(end.sample(absent, activity: .init(), at: 2.5))
            XCTAssertNil(end.warning)
            XCTAssertFalse(end.sample(active, activity: .init(), at: 3))
            XCTAssertNil(end.warning)
            XCTAssertFalse(end.sample(absent, activity: .init(), at: 3.5))
            XCTAssertFalse(end.sample(absent, activity: .init(), at: 4))
            XCTAssertEqual(end.warning?.kind, .call)
        }
    }

    func testShortInputWithoutJoinDoesNotBecomeAFullCallAfterAReadFailure() {
        var end = MeetingEnd(owner: zoom, at: 0)
        for second in 0...40 {
            let snapshot: CallSnapshot? = second == 18 ? nil : .init(second < 3 ? [zoom] : [])
            XCTAssertFalse(end.sample(snapshot, activity: .init(), at: Double(second)))
            XCTAssertNil(end.warning)
        }
    }

    func testShortCallReconnectionStartsANewPresenceInterval() {
        var end = MeetingEnd(owner: teams, at: 0)
        for second in 0...90 {
            // Neither ten-second input interval establishes a call, even across a long absence.
            let present = second < 10 || (40..<50).contains(second)
            XCTAssertFalse(end.sample(.init(present ? [teams] : []), activity: .init(), at: Double(second)))
            XCTAssertNil(end.warning)
        }
    }

    func testAudioAfterAShortMicTestCannotEstablishACall() {
        for owner in [zoom, chrome] {
            var end = MeetingEnd(owner: owner, at: 0)
            var activity = MeetingActivity()
            for tick in 0...40 {
                activity.frames += 8000
                if tick >= 8 { activity.playbackSamples += 8000 }
                if tick == 5 {
                    activity.received(
                        [.init(source: .system, startMS: 2600, endMS: 3000, text: "Video")], replacing: [])
                }
                XCTAssertFalse(end.sample(.init(tick < 4 ? [owner] : []), activity: activity, at: Double(tick) / 2))
                XCTAssertNil(end.warning)
            }
        }
    }

    func testPlaybackAndHoverPauseIndependently() {
        var end = MeetingEnd(owner: teams, at: 0)
        var activity = MeetingActivity()
        for t in 0...37 {
            if t == 18 || t == 23 { activity.playbackSamples += 1600 }
            if t == 19 || t == 24 { end.pause(true, at: Double(t)) }
            if t == 20 || t == 27 { end.pause(false, at: Double(t)) }
            let stop = end.sample(.init(t < 16 ? [teams] : []), activity: activity, at: Double(t))
            if (17..<37).contains(t) {
                XCTAssertEqual(end.warning?.paused, (18..<21).contains(t) || (23..<27).contains(t))
            }
            XCTAssertEqual(stop, t == 37)
        }
    }

    func testPlaybackGuardsAndEvidenceWindows() {
        for app in [zoom, "com.hnc.Discord", chrome] {
            var end = MeetingEnd(owner: app, at: 0)
            var activity = MeetingActivity()
            // Sufficient playback from before the loss, no new playback during confirmation.
            activity.playbackSamples = 48_000
            for tick in 0...52 {
                let t = Double(tick) / 2
                XCTAssertFalse(end.sample(.init(t < 20 ? [app] : []), activity: activity, at: t))
                XCTAssertEqual(end.warning != nil, t >= 20.5)
            }
            let id = end.warning?.id
            for tick in 53...121 {
                let t = Double(tick) / 2
                activity.playbackSamples += 1600
                let stop = end.sample(.init([]), activity: activity, at: t)
                if app == chrome {
                    XCTAssertFalse(stop)
                    XCTAssertEqual(end.warning?.kind, t < 30.5 ? .uncertain : nil)
                } else {
                    if t < 60 {
                        XCTAssertEqual(end.warning?.id, id)
                        XCTAssertEqual(end.warning?.paused, t < 50)
                    }
                    XCTAssertEqual(stop, t == 60)
                }
            }
        }
    }
}

@MainActor
final class MeetingEndWindowTests: XCTestCase {
    private var now = ProcessInfo.processInfo.systemUptime
    private func controller(
        _ run: MeetingFixture, onEndPanel: @escaping (TimeInterval) -> Void = { _ in }
    ) -> MeetingReminderController {
        MeetingReminderController(
            windows: run.windows, available: { true }, settings: { XCTFail() },
            clock: { [unowned self] in self.now },
            present: { [unowned self] panel in
                if panel is MeetingEndPanel { onEndPanel(now) }
                if let host = panel.contentView as? NSHostingView<AnyView> {
                    host.rootView = AnyView(host.rootView.environment(\.accessibilityEnabled, true))
                }
            })
    }

    private func advance(_ controller: MeetingReminderController, _ snapshot: CallSnapshot?, seconds: Int) {
        for _ in 0..<(seconds * 2) {
            now += 0.5
            controller.observe(snapshot, at: now)
        }
    }

    private func startFromCard(_ run: MeetingFixture, _ controller: MeetingReminderController) throws {
        advance(controller, .init([chrome, zoom]), seconds: 2)
        let panel = try XCTUnwrap(controller.panel)
        XCTAssertEqual(panel.offer.owner, zoom)
        XCTAssertEqual(run.starts, 0)
        try run.press("meeting-reminder-start", in: panel)
    }

    func testZoomRelease() throws { try checkEndPanel("Zoom", owner: zoom) }
    func testRecentSpeech() throws { try checkEndPanel("recent-speech", owner: teams) }
    func testRecentPlayback() throws { try checkEndPanel("recent-playback", owner: "com.tencent.tencentmeeting") }
    func testConfirmedQuit() throws { try checkEndPanel("process-quit", owner: teams) }
    func testDelayedFinal() throws { try checkEndPanel("delayed-final", owner: zoom) }

    private func checkEndPanel(_ name: String, owner: String) throws {
        // The injected clock advances at the active polling cadence. Zero is the first
        // snapshot without input, not the user's click in a third-party application.
        let run = try MeetingFixture(home: meetingHome(), openHub: false)
        var presented: [TimeInterval] = []
        let controller = controller(run) { presented.append($0) }
        let active = CallSnapshot([owner])
        advance(controller, active, seconds: 2)
        try run.press("meeting-reminder-start", in: XCTUnwrap(controller.panel))
        let session = try XCTUnwrap(run.windows.session)
        let id = try XCTUnwrap(run.request)
        let goodbye = MeetingTurn(source: .system, startMS: 19_200, endMS: 19_950, text: "Bye")
        let silence = Data(count: 32_000)
        for tick in 1...40 {
            if name == "recent-playback", tick > 34 {
                session.audio(Data(repeating: 4, count: silence.count), level: 0)
            } else {
                session.audio(silence, level: 0)
            }
            if name == "recent-speech", tick == 40 { session.receive(.init(id: id, turns: [goodbye])) }
            now += 0.5
            controller.observe(active, at: now)
        }
        let absent = CallSnapshot([], controls: name == "process-quit" ? [owner: .gone] : [:])
        let firstMissing = now + 0.5
        for tick in 0...70 {
            now += 0.5
            session.audio(silence, level: 0)
            if name == "delayed-final", tick == 1 { session.receive(.init(id: id, turns: [goodbye])) }
            controller.observe(absent, at: now)
            if !presented.isEmpty { break }
        }
        let delay = try XCTUnwrap(presented.first, name) - firstMissing
        print("END-LATENCY \(name) first-missing-to-present=\(delay)s simulated")
        XCTAssertEqual(delay, name == "process-quit" ? 0 : 0.5, name)
        let panel = try XCTUnwrap(controller.endPanel, name)
        XCTAssertEqual(panel.warning.remaining(at: now), 10, name)
        XCTAssertFalse(panel.warning.paused, name)
        XCTAssertEqual(run.stops, 0)
        try run.press("meeting-end-stop", in: panel)
        XCTAssertEqual(run.stops, 1)
        let tail = MeetingTurn(source: .system, startMS: 20_000, endMS: 20_400, text: "Saved during drain")
        session.receive(.init(id: id, turns: [tail]))
        run.end()
        let stored = try MeetingFiles(home: run.home).load(MeetingNote.self).notes
        XCTAssertEqual(stored.first?.turns.last?.text, "Saved during drain")
    }

    func testNewRemoteSpeechHoldsOnlyTheTimer() throws {
        let run = try MeetingFixture(home: meetingHome(), openHub: false)
        var presentations = 0
        let controller = controller(run) { _ in presentations += 1 }
        try startFromCard(run, controller)
        let session = try XCTUnwrap(run.windows.session)
        advance(controller, .init([zoom]), seconds: 16)
        advance(controller, .init([]), seconds: 1)
        let panel = try XCTUnwrap(controller.endPanel)
        session.audio(Data(count: 32_000), level: 0)
        run.hear("Still here", final: true, source: .system)
        advance(controller, .init([]), seconds: 12)
        session.audio(Data(count: 32_000), level: 0)
        let reply = MeetingTurn(source: .system, startMS: 600, endMS: 950, text: "Me too")
        session.receive(.init(id: try XCTUnwrap(run.request), turns: [reply]))
        advance(controller, .init([]), seconds: 22)
        XCTAssertTrue(panel.warning.paused)
        XCTAssertEqual(run.stops, 0)
        XCTAssertTrue(controller.endPanel === panel)
        XCTAssertEqual(presentations, 1)
        // Refreshing the timer replaced the offscreen root view. Expose its controls again.
        let host = try XCTUnwrap(panel.host)
        host.rootView = AnyView(host.rootView.environment(\.accessibilityEnabled, true))
        try run.press("meeting-end-stop", in: panel)
        XCTAssertEqual(run.stops, 1)
        run.end()
    }

    func testShortCallWaitsForDelayedSpeechOrConfirmedExit() throws {
        for quit in [false, true] {
            let run = try MeetingFixture(home: meetingHome(), openHub: false)
            let controller = controller(run)
            try startFromCard(run, controller)
            let session = try XCTUnwrap(run.windows.session)
            session.audio(Data(repeating: 4, count: 64_000), level: 0)  // One second of playback.
            advance(controller, .init([zoom]), seconds: 4)
            advance(controller, .init([]), seconds: 2)
            XCTAssertNil(controller.endPanel)

            if !quit { run.hear("Goodbye", final: true, source: .system) }
            now += 0.5
            controller.observe(.init([], controls: quit ? [zoom: .gone] : [:]), at: now)
            let warning = controller.endPanel?.warning
            XCTAssertEqual(warning?.kind, .call, quit ? "Delayed exit" : "Delayed transcript")
            XCTAssertEqual(warning?.remaining(at: now), 10)
            XCTAssertEqual(run.stops, 0)
            session.stop()
            run.end()
        }
    }

    func testPermissionRetryBackgroundTimeoutDrainsTailAndReopens() throws {
        let run = try MeetingFixture(home: meetingHome())
        let controller = controller(run)
        run.agent.id = .codex
        run.blocked = "Permission required"
        try startFromCard(run, controller)
        let session = try XCTUnwrap(run.windows.session)
        XCTAssertEqual(session.phase, .blocked)
        advance(controller, .init([]), seconds: 30)
        XCTAssertNil(controller.endPanel)
        run.blocked = nil
        session.retry()
        XCTAssertEqual(controller.trackingOwner, zoom)
        run.windows.noteWindow?.performClose(nil)
        XCTAssertNotNil(run.windows.pill)
        advance(controller, .init([chrome, zoom]), seconds: 20)
        advance(controller, .init([chrome]), seconds: 1)
        let panel = try XCTUnwrap(controller.endPanel)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertEqual(run.stops, 0)
        let stale = try XCTUnwrap(panel.action)
        advance(controller, .init([chrome]), seconds: 9)
        XCTAssertEqual(run.stops, 0)
        advance(controller, .init([chrome]), seconds: 1)
        XCTAssertEqual(run.stops, 1)
        advance(controller, .init([chrome]), seconds: 2)
        XCTAssertEqual(session.phase, .stopping)
        XCTAssertEqual(run.sent, ["start", "audio", "tail", "stop"])
        XCTAssertTrue(run.requests.isEmpty)
        XCTAssertNil(controller.endPanel)
        run.hear("Last sentence.", final: true, source: .system)
        run.end()
        XCTAssertEqual(run.requests.map(\.agent), [.codex])
        XCTAssertEqual(MeetingFixture(home: run.home).windows.history.first?.turns.last?.text, "Last sentence.")
        run.windows.start()
        stale(.stop)
        XCTAssertEqual(run.stops, 1)
        XCTAssertEqual(run.windows.session?.phase, .recording)
    }

    func testManualStartHoverEscapeDisableAndImmediateStop() throws {
        let run = try MeetingFixture(home: meetingHome())
        let controller = controller(run)
        controller.configure(invitations: false, autoEnd: true)
        XCTAssertFalse(controller.needsObservations)
        try run.press("meeting-start", in: run.main)
        XCTAssertTrue(controller.needsObservations)
        advance(controller, .init([teams]), seconds: 62)
        XCTAssertEqual(controller.trackingOwner, teams)
        let gone = CallSnapshot([], controls: [teams: .gone])
        advance(controller, gone, seconds: 3)
        let panel = try XCTUnwrap(controller.endPanel)
        let event = try XCTUnwrap(
            NSEvent.enterExitEvent(
                with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: now,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        panel.mouseEntered(with: event)
        XCTAssertTrue(panel.warning.paused)
        advance(controller, gone, seconds: 18)
        XCTAssertEqual(run.stops, 0)
        panel.mouseExited(with: event)
        XCTAssertFalse(panel.warning.paused)
        panel.cancelOperation(nil)
        advance(controller, gone, seconds: 20)
        XCTAssertNil(controller.endPanel)
        advance(controller, .init([teams]), seconds: 20)
        advance(controller, gone, seconds: 3)
        let stale = try XCTUnwrap(controller.endPanel?.action)
        controller.configure(invitations: false, autoEnd: false)
        XCTAssertFalse(controller.needsObservations)
        XCTAssertNil(controller.endPanel)
        stale(.stop)
        XCTAssertEqual(run.stops, 0)
        controller.configure(invitations: false, autoEnd: true)
        advance(controller, .init([teams]), seconds: 20)
        advance(controller, gone, seconds: 3)
        try run.press("meeting-end-stop", in: XCTUnwrap(controller.endPanel))
        XCTAssertEqual(run.stops, 1)
        run.end()
        XCTAssertFalse(controller.needsObservations)
        XCTAssertTrue(MeetingFixture(home: run.home).windows.history.isEmpty)
        XCTAssertTrue(run.requests.isEmpty)
    }

    func testSilenceUsesRecordingPacketsAndRealUpdates() throws {
        let run = try MeetingFixture(home: meetingHome())
        let controller = controller(run)
        run.windows.start()
        let session = try XCTUnwrap(run.windows.session)
        run.hear("First", final: true)
        for _ in 0...601 {
            session.audio(Data([1, 0, 0, 0]), level: 0)
            now += 1
            controller.observe(.init([]), at: now)
        }
        XCTAssertEqual(controller.endPanel?.warning.kind, .silence)
        run.hear("Still here", final: false)
        advance(controller, .init([]), seconds: 1)
        XCTAssertNil(controller.endPanel)
        XCTAssertEqual(run.stops, 0)
    }
    func testPrejoinAtLaunchAndStaleKeysAfterSleep() throws {
        let run = try MeetingFixture(home: meetingHome())
        let controller = controller(run)
        let input = CallSnapshot([teams])
        advance(controller, .init([teams], controls: [teams: .waiting]), seconds: 8)
        XCTAssertNil(controller.panel)
        advance(controller, input, seconds: 2)
        try run.press("meeting-reminder-start", in: XCTUnwrap(controller.panel))
        advance(controller, input, seconds: 16)
        advance(controller, .init([]), seconds: 6)
        let panel = try XCTUnwrap(controller.endPanel)
        let key = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: now, windowNumber: panel.windowNumber, context: nil, characters: " ",
                charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        controller.sleep()
        XCTAssertNil(controller.endPanel)
        panel.keyDown(with: key)
        advance(controller, .init([]), seconds: 30)
        XCTAssertNil(controller.endPanel)
        advance(controller, input, seconds: 16)
        advance(controller, .init([]), seconds: 6)
        try XCTUnwrap(controller.endPanel).keyDown(with: key)
        XCTAssertNil(controller.endPanel)
        XCTAssertEqual(run.stops, 0)
        run.windows.session?.disconnected()
        XCTAssertFalse(controller.tracking)
        XCTAssertNil(controller.endPanel)
    }

    func testUnknownSamplesCannotVerifyAnInvitationOrCreateDuplicates() throws {
        let run = try MeetingFixture(home: meetingHome())
        let controller = controller(run)
        let active = CallSnapshot([zoom])
        advance(controller, active, seconds: 1)
        advance(controller, nil, seconds: 6)
        advance(controller, active, seconds: 1)
        XCTAssertNil(controller.panel)
        advance(controller, active, seconds: 1)
        let offer = try XCTUnwrap(controller.panel)
        offer.cancelOperation(nil)
        advance(controller, .init([]), seconds: 1)
        advance(controller, nil, seconds: 10)
        advance(controller, active, seconds: 2)
        XCTAssertNil(controller.panel)
        XCTAssertEqual(run.starts, 0)
    }

    func testBrowserRecoveryAndExplicitKeepCancelTheCurrentQuestion() throws {
        let run = try MeetingFixture(home: meetingHome())
        let controller = controller(run)
        advance(controller, .init([chrome]), seconds: 2)
        try run.press("meeting-reminder-start", in: XCTUnwrap(controller.panel))
        run.hear("Remote", final: true, source: .system)
        advance(controller, .init([chrome]), seconds: 35)
        advance(controller, .init([]), seconds: 6)
        let first = try XCTUnwrap(controller.endPanel)
        XCTAssertEqual(first.warning.kind, .uncertain)
        let stale = try XCTUnwrap(first.action)
        advance(controller, .init([chrome, "com.apple.Safari"]), seconds: 2)
        stale(.stop)
        XCTAssertNil(controller.endPanel)
        advance(controller, .init(["com.apple.Safari"]), seconds: 6)
        try run.press("meeting-end-keep", in: XCTUnwrap(controller.endPanel))
        advance(controller, .init([]), seconds: 30)
        XCTAssertNil(controller.endPanel)
        XCTAssertEqual(run.stops, 0)
        run.windows.session?.stop()
        run.end()
    }
    func testBilingualCardsAndIndependentSettings() async throws {
        _ = NSApplication.shared
        for language in [AppLanguage.english, .chinese] {
            let code = language == .english ? "en" : "zh"
            let suite = "meeting-end-\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            AppPreferences.completeOnboarding(in: defaults)
            let settings = SettingsSection(L10n.text("采集", "Capture", language: language)) {
                MeetingDetectionSetting(language: language)
            }.padding(20).frame(width: 800).background(MainTheme.panel).defaultAppStorage(defaults)
            let panel = try preview(settings, "meeting-settings-\(code)")
            let host = try XCTUnwrap(panel.contentView)
            let toggle = try XCTUnwrap(accessibilityNode("meeting-auto-end", in: host))
            XCTAssertEqual(toggle.accessibilityRole?(), .checkBox)
            XCTAssertTrue(AppPreferences.autoEndMeetings(in: defaults))
            XCTAssertEqual(toggle.accessibilityPerformPress?(), true)
            try await waitForLayout(in: host, timeout: .milliseconds(200)) {
                !AppPreferences.autoEndMeetings(in: defaults)
            }
            XCTAssertTrue(AppPreferences.detectCalls(in: defaults))
            XCTAssertFalse(AppPreferences.autoEndMeetings(in: try XCTUnwrap(UserDefaults(suiteName: suite))))
            for (kind, width) in [(MeetingEnd.Warning.Kind.call, 432), (.silence, 336), (.uncertain, 300)] {
                let warning = MeetingEnd.Warning(kind, at: 0)
                var actions: [MeetingEndPanel.Action] = []
                let view = MeetingEndCard(
                    warning: warning, language: language, clock: { 3 },
                    selection: nil, action: { actions.append($0) }, focus: {}, focusChanged: { _ in }
                )
                .frame(width: CGFloat(width), height: width < 336 ? 136 : 96)
                let window = try preview(view, "meeting-end-\(kind)-\(code)")
                let content = try XCTUnwrap(window.contentView)
                for id in ["meeting-end-keep", "meeting-end-stop"] {
                    let control = try XCTUnwrap(accessibilityNode(id, in: content))
                    XCTAssertTrue(window.frame.contains(try XCTUnwrap(control.accessibilityFrame?())))
                    XCTAssertEqual(control.accessibilityPerformPress?(), true)
                }
                XCTAssertEqual(actions, [.keep, .stop])
            }
        }
    }

    private final class RetinaWindow: NSPanel {
        override var backingScaleFactor: CGFloat { 2 }
    }

    private func preview(_ view: some View, _ name: String) throws -> NSPanel {
        let host = NSHostingView(
            rootView: view.environment(\.displayScale, 2).environment(\.accessibilityEnabled, true))
        let window = RetinaWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        host.layer?.contentsScale = 2
        host.layoutSubtreeIfNeeded()
        let bitmap = try renderPreview(name + "@2x", in: host)
        XCTAssertEqual(bitmap.pixelsWide, Int(host.bounds.width * 2))
        return window
    }
}
