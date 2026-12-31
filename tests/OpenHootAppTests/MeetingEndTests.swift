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
                if t == 30 { activity.remote += 1 }
                let input: Set<String> = t < 16 || (31...49).contains(t) ? [browser, zoom] : [zoom]
                XCTAssertFalse(end.sample(.init(input), activity: activity, at: Double(t)))
                if t < 30 || t > 80 { XCTAssertNil(end.warning) }
                if t == 59 { XCTAssertNil(end.warning) }
                if t == 60 { XCTAssertEqual(end.warning?.kind, .uncertain) }
            }
        }
    }

    func testRemoteSpeechCancelsButOwnSpeechCannotHoldTheCallOpen() {
        var end = MeetingEnd(owner: teams, at: 0)
        var activity = MeetingActivity()
        for t in 0...64 {
            if t == 20 { activity.remote += 1 }
            activity.speech += 1
            let snapshot = t < 16 ? CallSnapshot([teams]) : .init([], controls: [teams: .gone])
            let stop = end.sample(snapshot, activity: activity, at: Double(t))
            if t == 18 { XCTAssertNotNil(end.warning) }
            if (20..<50).contains(t) { XCTAssertNil(end.warning) }
            XCTAssertEqual(stop, t == 60)
        }
    }

    func testSilenceRequiresHealthyCaptureAndNewWordsResetIt() {
        var end = MeetingEnd(owner: nil, at: 0)
        var activity = MeetingActivity()
        for second in 0...1880 {
            if second == 610 || second == 1250 { activity.speech += 1 }
            if !(625..<640).contains(second) { activity.packets += 1 }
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
        XCTAssertEqual(activity.remote, 1)
        XCTAssertEqual(activity.speech, 1)
    }

    func testShortInputWithoutJoinDoesNotBecomeAFullCallAfterAReadFailure() {
        var end = MeetingEnd(owner: zoom, at: 0)
        for second in 0...40 {
            let snapshot: CallSnapshot? = second == 18 ? nil : .init(second < 3 ? [zoom] : [])
            XCTAssertFalse(end.sample(snapshot, activity: .init(), at: Double(second)))
            XCTAssertNil(end.warning)
        }
    }

    func testPlaybackGuardsAndEvidenceWindows() {
        for (app, delay) in [(zoom, 3.5), ("com.hnc.Discord", 2.0), (chrome, 5.5)] {
            var end = MeetingEnd(owner: app, at: 0)
            var activity = MeetingActivity()
            // Sufficient playback from before the loss, no new playback during confirmation.
            activity.playbackSamples = 48_000
            for tick in 0...52 {
                let t = Double(tick) / 2
                XCTAssertFalse(end.sample(.init(t < 20 ? [app] : []), activity: activity, at: t))
                XCTAssertEqual(end.warning != nil, t >= 20 + delay)
            }
            activity.playbackSamples += 1600
            XCTAssertFalse(end.sample(.init([]), activity: activity, at: 27))
            XCTAssertNil(end.warning)
            for second in 28...50 {
                activity.playbackSamples += 1600
                XCTAssertFalse(end.sample(.init([]), activity: activity, at: Double(second)))
                XCTAssertEqual(end.warning != nil, second == 50)
            }
        }
    }
}

@MainActor
final class MeetingEndWindowTests: XCTestCase {
    private var now = ProcessInfo.processInfo.systemUptime
    private func controller(_ run: MeetingFixture) -> MeetingReminderController {
        MeetingReminderController(
            windows: run.windows, available: { true }, settings: { XCTFail() },
            clock: { [unowned self] in self.now },
            present: { panel in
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
        advance(controller, .init([chrome]), seconds: 6)
        let panel = try XCTUnwrap(controller.endPanel)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertEqual(run.stops, 0)
        let stale = try XCTUnwrap(panel.action)
        advance(controller, .init([chrome]), seconds: 12)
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
