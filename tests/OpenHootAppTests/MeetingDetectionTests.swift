import AppKit
import OpenHootContracts
import OpenHootInterface
import SwiftUI
import XCTest

@testable import OpenHootDesktop
@testable import OpenHootPresentation
@testable import OpenHootViews

final class MeetingDetectionTests: XCTestCase {
    func testNestedAudioServiceUsesTheOuterApplication() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let contents = home.appendingPathComponent("Browser.app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.google.Chrome", "CFBundlePackageType": "APPL"],
            format: .xml, options: 0)
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        let helper = contents.appendingPathComponent("Frameworks/Helpers/Service.app/Contents/MacOS/Chrome.audio")
        let host = try XCTUnwrap(CallDetector.enclosingApplication(of: helper.path))
        XCTAssertEqual(CallDetector.owner(input: true, bundle: nil, host: host), "com.google.Chrome")
        XCTAssertNil(CallDetector.owner(input: true, bundle: "ai.adastralab.openhoot.dev", host: host))
        XCTAssertNil(CallDetector.enclosingApplication(of: "/usr/bin/recorder"))
    }

    func testBriefInputBurstsDoNotAccumulateAcrossDropouts() {
        var state = MeetingReminder()
        state.sample(["a"], at: 0)
        state.sample([], at: 1.5)
        state.sample(["a"], at: 3)
        XCTAssertNil(state.offer)
        state.sample(["a"], at: 4.5)
        XCTAssertNotNil(state.offer)
        state.sample([], at: 6)
        state.sample(["a"], at: 7.5)
        state.sample(["a"], at: 9)
        XCTAssertNil(state.offer)
    }

    func testOnlyAnActiveInputWithAnEligibleOwnerCounts() {
        for (id, owner) in [
            ("us.zoom.xos", "us.zoom.xos"), ("com.microsoft.teams2", "com.microsoft.teams2"),
            ("com.tinyspeck.slackmacgap.helper", "com.tinyspeck.slackmacgap"),
            ("com.electron.lark.helper.Renderer", "com.electron.lark"),
            ("com.larksuite.larkApp", "com.larksuite.larkApp"),
            ("com.google.Chrome.audio", "com.google.Chrome"),
            ("com.google.Chrome.helper", "com.google.Chrome"),
            ("com.microsoft.edgemac.helper", "com.microsoft.edgemac"),
            ("company.thebrowser.Browser.helper", "company.thebrowser.Browser"),
            ("com.apple.Safari", "com.apple.Safari"), ("org.mozilla.firefox", "org.mozilla.firefox"),
        ] {
            XCTAssertEqual(CallDetector.owner(input: true, bundle: id), owner, id)
            // Playback or an idle client can appear in the process list without running input.
            XCTAssertNil(CallDetector.owner(input: false, bundle: id), id)
        }
        for id in [
            "ai.adastralab.openhoot", "ai.adastralab.openhoot.dev.helper", "OpenHootCore",
            "com.apple.QuickTimePlayerX", "com.obsproject.obs-studio", "com.google.ChromeFake", "com.apple.VoiceMemos",
        ] {
            XCTAssertNil(CallDetector.owner(input: true, bundle: id))
        }
        XCTAssertEqual(
            CallDetector.owner(input: true, bundle: "Chrome.audio", host: "com.google.Chrome"), "com.google.Chrome")
        XCTAssertEqual(
            CallDetector.owner(input: true, bundle: "com.apple.WebKit.GPU", host: "com.apple.Safari"),
            "com.apple.Safari")
        XCTAssertNil(
            CallDetector.owner(input: true, bundle: "com.apple.WebKit.GPU", host: "ai.adastralab.openhoot.preview"))
        XCTAssertNil(CallDetector.owner(input: true, bundle: "com.apple.WebKit.GPU", host: "com.example.recorder"))
        XCTAssertEqual(CallDetector.owner(input: true, bundle: "com.apple.WebKit.GPU"), "com.apple.WebKit")
        XCTAssertEqual(
            CallDetector.owner(input: true, bundle: "Lark Helper", host: "com.electron.lark"), "com.electron.lark")
    }

    func testCountdownPausesAndDismissalSurvivesDeviceSwitch() throws {
        var state = MeetingReminder()
        state.sample(["zoom"], at: 0)
        XCTAssertNil(state.offer)
        state.sample(["zoom"], at: 2)
        let id = try XCTUnwrap(state.offer?.id)
        state.pause(true, id: id, at: 8)
        state.sample(["zoom"], at: 41)
        XCTAssertEqual(state.offer?.remaining(at: 41), 14)
        state.pause(false, id: id, at: 42)
        state.sample(["zoom"], at: 55)
        XCTAssertEqual(state.offer?.id, id)
        state.sample(["zoom"], at: 56)
        XCTAssertNil(state.offer)
        state.sample([], at: 57)
        state.sample(["zoom"], at: 59)
        state.sample(["zoom"], at: 100)
        XCTAssertNil(state.offer)
        state.sample([], at: 101)
        state.sample(["zoom"], at: 110)
        state.sample(["zoom"], at: 112)
        let next = try XCTUnwrap(state.offer?.id)
        XCTAssertNotEqual(next, id)
        state.dismiss(id: id)
        XCTAssertEqual(state.offer?.id, next)
        state.dismiss(id: next)
        state.sample(["zoom"], at: 190)
        XCTAssertNil(state.offer)
    }

    func testSnoozeRequiresSameContinuingInputAndNoOverlappingCards() throws {
        var state = MeetingReminder()
        state.sample(["a"], at: 0)
        state.sample(["a"], at: 2)
        let first = try XCTUnwrap(state.offer?.id)
        state.sample(["b", "a"], at: 4)
        XCTAssertEqual(state.offer?.id, first)
        state.snooze(id: first, at: 5)
        state.sample(["a", "b"], at: 124)
        XCTAssertNil(state.offer)
        state.sample(["a", "b"], at: 125)
        XCTAssertEqual(state.offer?.owner, "a")
        state.snooze(id: try XCTUnwrap(state.offer?.id), at: 126)
        state.sample(["b"], at: 128)
        state.sample(["b"], at: 247)
        XCTAssertNil(state.offer)
        state.sample(["b", "c"], at: 248)
        state.sample(["b", "c"], at: 250)
        XCTAssertEqual(state.offer?.owner, "c")
        state.sample([], at: 251)
        XCTAssertNil(state.offer)
    }

    private func snoozedAWithOfferForB() throws -> MeetingReminder {
        var state = MeetingReminder()
        state.sample(["a"], at: 0)
        state.sample(["a"], at: 1)
        state.snooze(id: try XCTUnwrap(state.offer?.id), at: 2)
        state.sample(["a", "b"], at: 3)
        state.sample(["a", "b"], at: 4)
        XCTAssertEqual(state.offer?.owner, "b")
        return state
    }

    func testDismissalAndExpiryPreserveOnlyExplicitSnoozes() throws {
        for expires in [false, true] {
            var state = try snoozedAWithOfferForB()
            let active: Set<String> = ["a", "b", "c"]
            state.sample(active, at: 5)
            if !expires { state.dismiss(id: try XCTUnwrap(state.offer?.id)) }
            state.sample(active, at: 24)
            XCTAssertNil(state.offer)
            state.sample(active, at: 121)
            XCTAssertNil(state.offer)
            state.sample(active, at: 122)
            XCTAssertEqual(state.offer?.owner, "a")
        }
    }

    func testConcurrentSnoozesKeepTheirOwnDeadlines() throws {
        var state = try snoozedAWithOfferForB()
        state.snooze(id: try XCTUnwrap(state.offer?.id), at: 10)
        state.sample(["a", "b"], at: 122)
        XCTAssertEqual(state.offer?.owner, "a")
        state.dismiss(id: try XCTUnwrap(state.offer?.id))
        state.sample(["a", "b"], at: 129)
        XCTAssertNil(state.offer)
        state.sample(["a", "b"], at: 130)
        XCTAssertEqual(state.offer?.owner, "b")
    }

    func testSleepAndRecordingCancelPendingSnoozes() throws {
        var state = try snoozedAWithOfferForB()
        var sleeping = state
        sleeping.sleep()
        sleeping.sample(["a", "b"], at: 122)
        XCTAssertNil(sleeping.offer)
        state.sample(["a", "b"], at: 5, recording: true)
        state.sample(["a", "b"], at: 122)
        XCTAssertNil(state.offer)
    }

    func testBusyRecordingAndSleep() throws {
        var state = MeetingReminder()
        state.sample(["a"], at: 0, available: false)
        state.sample(["a"], at: 2, available: false)
        XCTAssertNil(state.offer)
        state.sample(["a"], at: 4)
        XCTAssertNotNil(state.offer)
        state.sample(["a"], at: 5, recording: true)
        state.sample(["a"], at: 10)
        XCTAssertNil(state.offer)
        state.sample(["b"], at: 11)
        state.sample(["b"], at: 13)
        XCTAssertNotNil(state.offer)
        state.sleep()
        XCTAssertNil(state.offer)
        state.sample(["b"], at: 16)
        state.sample(["b"], at: 18)
        XCTAssertNil(state.offer)
    }

    func testDetectionDefaultsOnAfterSetupAndRemembersOptOut() throws {
        let suite = "openhoot-call-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(AppPreferences.detectCalls(in: defaults))
        AppPreferences.completeOnboarding(in: defaults)
        XCTAssertTrue(AppPreferences.detectCalls(in: defaults))
        defaults.set(false, forKey: AppPreferences.detectCallsKey)
        XCTAssertFalse(AppPreferences.detectCalls(in: try XCTUnwrap(UserDefaults(suiteName: suite))))
    }
}

@MainActor
final class MeetingReminderTests: XCTestCase {
    func testDetectionSwitchWritesThePreferenceItDisplays() async throws {
        _ = NSApplication.shared
        let suite = "openhoot-call-switch-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        AppPreferences.completeOnboarding(in: defaults)
        let host = NSHostingView(
            rootView: MeetingDetectionSetting().frame(width: 650)
                .defaultAppStorage(defaults).environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let control = try XCTUnwrap(accessibilityNode("meeting-detection", in: host))
        XCTAssertEqual(control.accessibilityLabel?(), L10n.text("自动检测通话", "Automatically detect any call"))
        XCTAssertEqual(control.accessibilityRole?(), .checkBox)
        XCTAssertTrue(AppPreferences.detectCalls(in: defaults))
        XCTAssertEqual(control.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host, timeout: .milliseconds(180)) { !AppPreferences.detectCalls(in: defaults) }
        XCTAssertFalse(AppPreferences.detectCalls(in: try XCTUnwrap(UserDefaults(suiteName: suite))))
    }

    func testDictationOrManualStartWithdrawsAnInvitation() async throws {
        let run = try MeetingFixture(home: meetingHome())
        let overlay = ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32,
                topInset: 6, centerX: 720, topY: 900, screenWidth: 1440))
        let dictation = DictationModel()
        let available = { MeetingReminder.canShow(overlay: overlay, dictation: dictation) }
        XCTAssertFalse(available())
        overlay.setConnected(true)
        XCTAssertFalse(available())
        var core = CoreState.initial
        core.supportsMeeting = true
        for capture in [CoreState.Capture.starting, .on, .stopping, .off] {
            core.capture = capture
            overlay.apply(.state(core))
            XCTAssertEqual(available(), capture == .off)
        }
        let reminder = MeetingReminderController(
            windows: run.windows, available: available,
            settings: { XCTFail() }, present: { _ in })
        let now = ProcessInfo.processInfo.systemUptime
        reminder.sample(["browser"], at: now - 2)
        reminder.sample(["browser"], at: now)
        let panel = try XCTUnwrap(reminder.panel)
        let lateStart = try XCTUnwrap(panel.action)
        dictation.begin()
        XCTAssertFalse(available())
        try await waitForLayout(in: try XCTUnwrap(panel.contentView), timeout: .milliseconds(180)) {
            reminder.panel == nil
        }
        dictation.handling()
        XCTAssertFalse(available())
        dictation.hide()
        lateStart(.start)
        XCTAssertTrue(run.sent.isEmpty)
        reminder.sample(["zoom"], at: now + 1)
        reminder.sample(["zoom"], at: now + 3)
        let second = try XCTUnwrap(reminder.panel)
        run.windows.start()
        second.action?(.start)
        XCTAssertNil(reminder.panel)
        XCTAssertEqual(run.starts, 1)
        XCTAssertTrue(MainWindowView.captureBusy(overlay, meetings: run.windows))
        run.windows.session?.stop()
        XCTAssertTrue(MainWindowView.captureBusy(overlay, meetings: run.windows))
        run.end()
        XCTAssertFalse(MainWindowView.captureBusy(overlay, meetings: run.windows))
    }

    func testHoverPausesAndEscapeDisableOrExpiryDismissTheCard() throws {
        let run = try MeetingFixture(home: meetingHome())
        let reminder = MeetingReminderController(
            windows: run.windows, available: { true },
            settings: { XCTFail() }, present: { _ in })
        let now = ProcessInfo.processInfo.systemUptime
        reminder.sample(["browser"], at: now - 2)
        reminder.sample(["browser"], at: now)
        let panel = try XCTUnwrap(reminder.panel)
        let event = try XCTUnwrap(
            NSEvent.enterExitEvent(
                with: .mouseEntered, location: .zero,
                modifierFlags: [], timestamp: now, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 1, trackingNumber: 1, userData: nil))
        panel.mouseEntered(with: event)
        XCTAssertTrue(panel.offer.paused)
        panel.mouseExited(with: event)
        XCTAssertFalse(panel.offer.paused)
        panel.cancelOperation(nil)
        XCTAssertNil(reminder.panel)
        reminder.sample(["browser"], at: now + 1)
        XCTAssertNil(reminder.panel)
        reminder.sample(["zoom"], at: now + 2)
        reminder.sample(["zoom"], at: now + 4)
        let stale = try XCTUnwrap(reminder.panel?.action)
        reminder.disable()
        stale(.start)
        XCTAssertNil(reminder.panel)
        reminder.sample(["browser"], at: now + 5)
        reminder.sample(["browser"], at: now + 7)
        XCTAssertNotNil(reminder.panel)
        reminder.sample(["browser"], at: now + 27)
        XCTAssertNil(reminder.panel)
        XCTAssertTrue(run.sent.isEmpty)
    }

    func testReminderMovesOnlyForAnOverlappingDictationBarInEitherOrder() throws {
        let run = try MeetingFixture(home: meetingHome())
        let reminder = MeetingReminderController(
            windows: run.windows, available: { true }, settings: { XCTFail() }, present: { _ in })
        let now = ProcessInfo.processInfo.systemUptime
        reminder.sample(["browser"], at: now - 2)
        reminder.sample(["browser"], at: now)
        let panel = try XCTUnwrap(reminder.panel)
        let area = try XCTUnwrap(panel.screen?.visibleFrame)
        let bar = CGRect(x: area.midX - 46, y: area.minY + 18, width: 92, height: 36)
        XCTAssertEqual(panel.frame.minY, area.minY + 18)
        reminder.dictationBarFrame = bar
        XCTAssertEqual(panel.frame.minY, bar.maxY + 6)
        reminder.dictationBarFrame = nil
        XCTAssertEqual(panel.frame.minY, area.minY + 18)
        reminder.dictationBarFrame = bar.offsetBy(dx: area.width, dy: 0)
        XCTAssertEqual(panel.frame.minY, area.minY + 18)
        XCTAssertTrue(reminder.panel === panel)
        reminder.disable()

        reminder.dictationBarFrame = bar
        reminder.sample(["browser"], at: now + 1)
        reminder.sample(["browser"], at: now + 3)
        let next = try XCTUnwrap(reminder.panel)
        XCTAssertEqual(next.frame.minY, bar.maxY + 6)
        reminder.dictationBarFrame = nil
        XCTAssertEqual(next.frame.minY, area.minY + 18)
        XCTAssertTrue(run.sent.isEmpty)
    }

    func testOffscreenCardAtDoubleResolution() throws {
        _ = NSApplication.shared
        let area = CGRect(x: -500, y: 30, width: 500, height: 800)
        let frame = MeetingReminderPanel.placement(in: area)
        XCTAssertEqual(frame.midX, area.midX)
        XCTAssertEqual(frame.size, CGSize(width: 432, height: 96))
        XCTAssertEqual(frame.minY - area.minY, 18)
        for (name, language, width, agent, paused) in [
            ("meeting-detected-en", AppLanguage.english, 432, ExecutorsSnapshot.ID.codex, false),
            ("meeting-detected-claude", .english, 432, .claude, false),
            ("meeting-detected-zh", .chinese, 432, .claude, true),
            ("meeting-detected-compact", .english, 340, .claude, true),
            ("meeting-detected-minimum", .english, 336, .claude, false),
            ("meeting-detected-minimum-zh", .chinese, 336, .claude, false),
            ("meeting-detected-stacked", .english, 282, .claude, false),
            ("meeting-detected-stacked-zh", .chinese, 282, .codex, false),
            ("meeting-detected-small", .english, 200, .claude, false),
            ("meeting-detected-narrow", .english, 282, nil, true),
            ("meeting-detected-local-zh", .chinese, 432, nil, false),
        ] {
            var state = MeetingReminder()
            let start = ProcessInfo.processInfo.systemUptime - (paused ? 30 : 7)
            state.sample(["browser"], at: start - 2)
            state.sample(["browser"], at: start)
            if paused { state.pause(true, id: try XCTUnwrap(state.offer?.id), at: start + 15) }
            let offer = try XCTUnwrap(state.offer)
            let bounds = CGRect(x: 0, y: 0, width: width, height: 700)
            let rect = MeetingReminderPanel.placement(in: bounds)
            XCTAssertEqual(rect.height, width < 336 ? 136 : 96)
            XCTAssertTrue(bounds.contains(rect))
            XCTAssertEqual(rect.midX, bounds.midX)
            XCTAssertEqual(rect.minY - bounds.minY, 18)
            var actions: [MeetingReminderCard.Action] = []
            let card = MeetingReminderCard(
                offer: offer, icon: nil, language: language, agent: agent,
                action: { actions.append($0) }, focusChanged: { _ in }
            )
            .frame(width: rect.width, height: rect.height)
            // ImageRenderer omits native accessibility focus views. Draw the hosted controls.
            let window = RetinaPanel(
                contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            let host = NSHostingView(
                rootView: card.environment(\.displayScale, 2).environment(\.accessibilityEnabled, true))
            window.contentView = host
            host.layer?.contentsScale = 2
            host.layoutSubtreeIfNeeded()
            try checkStatus(in: host, agent: agent, language: language)
            let controls = ["meeting-reminder-start", "meeting-reminder-menu"]
            for id in controls + (paused ? ["meeting-reminder-close"] : []) {
                let button = try XCTUnwrap(accessibilityNode(id, in: host), id)
                XCTAssertEqual(button.accessibilityRole?(), .button)
                XCTAssertFalse(button.accessibilityLabel?()?.isEmpty ?? true)
                XCTAssertEqual(button.accessibilityPerformPress?(), true)
            }
            XCTAssertEqual(actions, paused ? [.start, .menu, .close] : [.start, .menu])
            XCTAssertEqual(accessibilityNode("meeting-reminder-close", in: host) != nil, paused)
            XCTAssertNil(accessibilityNode("meeting-reminder-sharing", in: host))
            let button = try XCTUnwrap(accessibilityNode("meeting-reminder-start", in: host))
            let help = try XCTUnwrap(button.accessibilityHelp?())
            XCTAssertTrue(help.contains(L10n.text("同意", "consent", language: language)))
            XCTAssertEqual(help.contains(L10n.text("云端", "cloud", language: language)), agent != nil)
            XCTAssertEqual(help.contains("Codex"), agent == .codex)
            XCTAssertEqual(help.contains("Claude Code"), agent == .claude)
            let bitmap = try XCTUnwrap(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: width * 2, pixelsHigh: Int(rect.height) * 2,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = rect.size
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let buttonFrame = window.convertFromScreen(try XCTUnwrap(button.accessibilityFrame?()))
            try checkCountdown(in: bitmap, button: buttonFrame, paused: paused)
            if width == 432 {
                // Sample just inside both edges of the centered 28 pt camera badge.
                for x in [50, 101] {
                    let badge = try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
                    XCTAssertGreaterThan(badge.blueComponent - badge.redComponent, 0.5)
                }
            }
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 5000)
            if let output = ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] {
                let directory = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try png.write(to: directory.appendingPathComponent(name + "@2x.png"))
            }
        }
    }

    private func checkStatus(in host: NSView, agent: ExecutorsSnapshot.ID?, language: AppLanguage) throws {
        // Read the status before any interaction. Button help alone must not satisfy the disclosure.
        let status = try XCTUnwrap(accessibilityNode("meeting-reminder-status", in: host))
        let value: Any? = status.accessibilityValue?()
        let visible = try XCTUnwrap(value as? String)
        let frame = try XCTUnwrap(status.accessibilityFrame?())
        let button = try XCTUnwrap(accessibilityNode("meeting-reminder-start", in: host))
        XCTAssertTrue(try XCTUnwrap(host.window).frame.insetBy(dx: 8, dy: 8).contains(frame))
        XCTAssertFalse(frame.intersects(try XCTUnwrap(button.accessibilityFrame?())))
        XCTAssertEqual(visible.contains(L10n.text("现在", "Now", language: language)), agent == nil, visible)
        XCTAssertEqual(visible.contains("Codex"), agent == .codex, visible)
        XCTAssertEqual(visible.contains("Claude Code"), agent == .claude, visible)
        XCTAssertEqual(visible.contains(L10n.text("可能", "may", language: language)), agent != nil, visible)
        XCTAssertEqual(visible.contains(L10n.text("会议文字", "meeting text", language: language)), agent != nil, visible)
        XCTAssertEqual(visible.contains(L10n.text("云端", "cloud", language: language)), agent != nil, visible)
    }

    private func checkCountdown(in bitmap: NSBitmapImageRep, button: NSRect, paused: Bool) throws {
        // Sample the @2x image above and below the foreground label, including the menu.
        let left = Int(button.minX * 2)
        let width = Int(button.width * 2)
        let top = bitmap.pixelsHigh - Int(button.maxY * 2)
        let bottom = bitmap.pixelsHigh - Int(button.minY * 2)
        for y in [top + 10, bottom - 10] {
            let edge = (left..<bitmap.pixelsWide).filter { x in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.greenComponent > 0.55 && color.blueComponent < 0.55
            }
            XCTAssertEqual(edge.count, 4, accuracy: 1)
            let progress = Double(try XCTUnwrap(edge.first) - left) / Double(width - 4)
            XCTAssertEqual(progress, paused ? 0.75 : 0.35, accuracy: paused ? 0.01 : 0.05)
            let fill = try XCTUnwrap(bitmap.colorAt(x: left + 30, y: y)?.usingColorSpace(.sRGB))
            let rest = try XCTUnwrap(bitmap.colorAt(x: left + width - 30, y: y)?.usingColorSpace(.sRGB))
            XCTAssertLessThan(fill.blueComponent, rest.blueComponent - 0.07)
        }
    }

    private final class RetinaPanel: NSPanel {
        override var backingScaleFactor: CGFloat { 2 }
    }

    private func snoozedAWithOfferForB(in run: MeetingFixture) throws -> MeetingReminderController {
        let reminder = MeetingReminderController(
            windows: run.windows, available: { true },
            settings: { XCTFail() }, present: { _ in })
        let now = ProcessInfo.processInfo.systemUptime
        reminder.sample(["a"], at: now - 4)
        reminder.sample(["a"], at: now - 2)
        try XCTUnwrap(reminder.panel?.action)(.snooze)
        reminder.sample(["a", "b"], at: now - 1)
        reminder.sample(["a", "b"], at: now)
        XCTAssertEqual(reminder.panel?.offer.owner, "b")
        return reminder
    }

    func testRecordingBetweenPollsCancelsOtherOwnersSnoozes() throws {
        enum Start { case invitation, manual, retry }
        for start in [Start.invitation, .manual, .retry] {
            let run = try MeetingFixture(home: meetingHome())
            let reminder = try snoozedAWithOfferForB(in: run)
            if start == .manual {
                run.windows.start()
            } else {
                if start == .retry { run.blocked = "Permission required" }
                try XCTUnwrap(reminder.panel?.action)(.start)
            }
            let session = try XCTUnwrap(run.windows.session)
            if start == .retry {
                XCTAssertEqual(session.phase, .blocked)
                run.blocked = nil
                session.retry()
            }
            XCTAssertEqual(session.phase, .recording)
            session.stop()
            run.end()
            XCTAssertEqual(session.phase, .ended)
            reminder.sample(["a", "b"], at: ProcessInfo.processInfo.systemUptime + 121)
            XCTAssertNil(reminder.panel?.offer.owner, "\(start)")
        }
    }

    func testBlockedStartPreservesOtherOwnersSnoozes() throws {
        for blockedBeforeStart in [true, false] {
            let run = try MeetingFixture(home: meetingHome())
            let reminder = try snoozedAWithOfferForB(in: run)
            run.acknowledge = false
            if blockedBeforeStart { run.blocked = "Permission required" }
            try XCTUnwrap(reminder.panel?.action)(.start)
            let session = try XCTUnwrap(run.windows.session)
            if !blockedBeforeStart {
                XCTAssertEqual(session.phase, .starting)
                reminder.sample(["a", "b"])
                session.audioFailed("Permission required")
                run.end()
            }
            XCTAssertEqual(session.phase, .blocked)
            run.windows.review(MeetingNote())
            reminder.sample(["a", "b"], at: ProcessInfo.processInfo.systemUptime + 121)
            XCTAssertEqual(reminder.panel?.offer.owner, "a")
        }
    }

    func testAgentChangeWhileReminderIsOpenCannotRedirectText() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.agent.id = .codex
        let reminder = MeetingReminderController(
            windows: run.windows, available: { true }, settings: { XCTFail() }, present: { _ in })
        let now = ProcessInfo.processInfo.systemUptime
        reminder.sample(["browser"], at: now - 2)
        reminder.sample(["browser"], at: now)
        let panel = try XCTUnwrap(reminder.panel)
        run.agent.id = .claude
        panel.action?(.start)
        run.hear("Brief call", final: true)
        run.windows.session?.stop()
        run.end()
        XCTAssertTrue(run.requests.isEmpty)
    }

    func testKeyboardStartUsesOnlyTheAgentShownBeforeHover() throws {
        for (key, code, changeAgent) in [("\r", UInt16(36), false), (" ", 49, true)] {
            let run = try MeetingFixture(home: meetingHome(), openHub: false)
            run.agent.id = .claude
            let reminder = MeetingReminderController(
                windows: run.windows, available: { true }, settings: { XCTFail() }, present: { _ in })
            let now = ProcessInfo.processInfo.systemUptime
            reminder.sample(["browser"], at: now - 2)
            reminder.sample(["browser"], at: now)
            let panel = try XCTUnwrap(reminder.panel)
            let host = try XCTUnwrap(panel.contentView as? NSHostingView<AnyView>)
            host.rootView = AnyView(host.rootView.environment(\.accessibilityEnabled, true))
            host.layoutSubtreeIfNeeded()
            if changeAgent { run.agent.id = .codex }
            try checkStatus(in: host, agent: .claude, language: AppPreferences.language())
            XCTAssertTrue(run.sent.isEmpty)
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: now,
                    windowNumber: panel.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                    isARepeat: false, keyCode: code))
            panel.keyDown(with: event)
            XCTAssertEqual(run.starts, 1)
            run.hear("Brief call", final: true)
            run.windows.session?.stop()
            run.end()
            XCTAssertEqual(run.requests.map(\.agent), changeAgent ? [] : [.claude])
        }
    }

    func testPermissionFailureAndRetryUseNormalMeetingSession() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.blocked = AppText(verbatim: "Permission required")
        let reminder = MeetingReminderController(
            windows: run.windows, available: { true },
            settings: { XCTFail() }, present: { _ in })
        let now = ProcessInfo.processInfo.systemUptime
        reminder.sample(["browser"], at: now - 2)
        reminder.sample(["browser"], at: now)
        let panel = try XCTUnwrap(reminder.panel)
        let enter = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: now, windowNumber: panel.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        panel.keyDown(with: enter)
        let session = try XCTUnwrap(run.windows.session)
        XCTAssertEqual(session.phase, .blocked)
        XCTAssertEqual(session.problem, "Permission required")
        XCTAssertTrue(run.sent.isEmpty)
        XCTAssertNil(reminder.panel)
        run.blocked = nil
        run.agent.id = .codex
        session.retry()
        XCTAssertEqual(run.starts, 1)
        XCTAssertEqual(session.phase, .recording)
        run.hear("Brief call", final: true)
        reminder.sample([], at: now + 3)
        XCTAssertEqual(run.stops, 0)
        session.stop()
        run.end()
        XCTAssertTrue(run.requests.isEmpty, "No agent was disclosed before Start")
    }

    func testMenuSettingsSnoozeAndExpiredActions() throws {
        let run = try MeetingFixture(home: meetingHome())
        let navigation = MainWindowState()
        let reminder = MeetingReminderController(
            windows: run.windows, available: { true },
            settings: { navigation.showSettings(.meetingReminders) }, present: { _ in })
        let now = ProcessInfo.processInfo.systemUptime
        reminder.sample(["browser"], at: now - 2)
        reminder.sample(["browser"], at: now)
        let panel = try XCTUnwrap(reminder.panel)
        let menu = panel.options()
        XCTAssertEqual(menu.items.count, 3)
        XCTAssertEqual(menu.items[0].title, L10n.text("2 分钟后提醒我", "Snooze for 2 min"))
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        XCTAssertEqual(menu.items[2].title, L10n.text("通知设置", "Notification settings"))
        let stale = try XCTUnwrap(panel.action)
        menu.performActionForItem(at: 0)
        XCTAssertNil(reminder.panel)
        reminder.sample(["browser"], at: now + 119)
        XCTAssertNil(reminder.panel)
        reminder.sample(["browser"], at: now + 121)
        let second = try XCTUnwrap(reminder.panel)
        stale(.start)
        XCTAssertTrue(second === reminder.panel)
        second.options().performActionForItem(at: 2)
        XCTAssertEqual(navigation.selection, .settings)
        XCTAssertEqual(navigation.revealSettings, .meetingReminders)
        XCTAssertNil(reminder.panel)
        XCTAssertTrue(run.sent.isEmpty)
    }

    func testReminderButtonStartsIndependentNoteOnlyOnce() throws {
        let run = try MeetingFixture(home: meetingHome(), openHub: false)
        let folder = MeetingFolder(id: UUID(), name: "Workshop", noteIDs: [])
        try MeetingFiles(home: run.home).saveFolders([folder])
        run.agent.id = .codex
        var shown: NSPanel?
        let reminder = MeetingReminderController(
            windows: run.windows, available: { true },
            settings: { XCTFail() },
            present: { panel in
                if let host = panel.contentView as? NSHostingView<AnyView> {
                    host.rootView = AnyView(host.rootView.environment(\.accessibilityEnabled, true))
                }
                shown = panel
            })
        let now = ProcessInfo.processInfo.systemUptime
        reminder.sample(["browser"], at: now - 2)
        reminder.sample(["browser"], at: now)
        let panel = try XCTUnwrap(shown)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(run.sent.isEmpty)
        let host = try XCTUnwrap(panel.contentView)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.frame.height, 96)
        try checkStatus(in: host, agent: .codex, language: AppPreferences.language())
        XCTAssertNil(accessibilityNode("meeting-reminder-sharing", in: host))
        let button = try XCTUnwrap(accessibilityNode("meeting-reminder-start", in: host))
        let notice = try XCTUnwrap(button.accessibilityHelp?())
        XCTAssertTrue(notice.contains(L10n.text("同意", "consent")))
        XCTAssertTrue(notice.contains("Codex"))
        XCTAssertTrue(notice.contains(L10n.text("云端", "cloud")))
        try run.press("meeting-reminder-start", in: panel)
        XCTAssertEqual(run.windows.folders.items, [folder])
        XCTAssertNoThrow(try run.windows.folders.create("Design"))
        run.hear("Brief call", final: true)
        XCTAssertNil(reminder.panel)
        XCTAssertEqual(run.starts, 1)
        XCTAssertEqual(run.windows.session?.phase, .recording)
        XCTAssertEqual(run.windows.noteWindow?.frame.width, 518)
        XCTAssertTrue(run.windows.noteWindow !== run.main)
        XCTAssertEqual(run.hubReturns, 0)
        reminder.sample(["browser", "zoom"], at: now + 3)
        reminder.sample(["browser", "zoom"], at: now + 6)
        XCTAssertNil(reminder.panel)
        XCTAssertEqual(run.starts, 1)
        run.windows.session?.stop()
        run.end()
        XCTAssertEqual(run.requests.first?.agent, .codex)
        XCTAssertEqual(run.requests.first?.title, true)
        XCTAssertEqual(run.requests.first?.summary, false)
    }
}
