import AppKit
import Testing

@testable import OpenHootDesktop

/// Exercise the recorder and the event tap callback without intercepting real clicks.
@MainActor
private final class OffscreenMouseTap: MouseButtonTap {
    var available = true
    var down = false
    override func start() -> Bool { available }
    override func physicallyDown(_ button: Int) -> Bool { down }
}

@MainActor
struct MouseShortcutTests {
    private let defaults = UserDefaults(suiteName: UUID().uuidString)!
    private let mouse = OffscreenMouseTap()

    private func flushClicks() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func recordReplaceAndResetOnlyTheSelectedShortcut() {
        let monitor = HotkeyMonitor(defaults: defaults, mouse: mouse)
        monitor.start()
        let task = monitor.shortcuts.openHootTask
        monitor.onPress = { _, _ in Issue.record("Recording a shortcut must not trigger it") }
        for index in 3...7 {
            monitor.beginRecording(for: .openHootInput)
            for other in [0, 1, 2, 8] {
                #expect(!monitor.recordMouse(.otherMouseDown, number: other, at: 1))
            }
            #expect(monitor.recordMouse(.otherMouseDown, number: index, at: 1))
            #expect(monitor.recordMouse(.otherMouseUp, number: index, at: 1.1))
            monitor.commitSingleRecording()
            #expect(monitor.shortcuts.openHootInput == .mouseButton(index + 1))
            #expect(monitor.shortcuts.openHootTask == task)
            #expect(CaptureShortcuts.saved(in: defaults) == monitor.shortcuts)
            #expect(!mouse.handle(.otherMouseDown, number: Int64(index - 1), at: 2))
        }
        monitor.beginRecording(for: .openHootInput)
        #expect(monitor.recordMouse(.otherMouseDown, number: 4, at: 3))
        monitor.cancelRecording()
        #expect(!monitor.recordMouse(.otherMouseUp, number: 4, at: 3.1))
        #expect(monitor.shortcuts.openHootInput == .mouseButton(8))
        monitor.restoreStandard(for: .openHootInput)
        #expect(CaptureShortcuts.saved(in: defaults) == .standard)
        #expect(!mouse.handle(.otherMouseDown, number: 7, at: 4))
    }

    @Test func doubleClickRecordingUsesTheSharedGesture() async throws {
        let monitor = HotkeyMonitor(defaults: defaults, mouse: mouse)
        monitor.start()
        try monitor.switchTo(.mouseButton(4), for: .openHootInput)
        monitor.beginRecording(for: .openHootTask)
        for time in [1.0, 1.25] {
            #expect(monitor.recordMouse(.otherMouseDown, number: 3, at: time))
            #expect(monitor.recordMouse(.otherMouseUp, number: 3, at: time + 0.1))
        }
        #expect(!monitor.recording)
        #expect(monitor.shortcuts.openHootTask == .mouseDoubleTap(4))
        var capture = ShortcutCapture<Int>()
        var actions: [ShortcutGesture.Use] = []
        monitor.onPress = { press, trigger in
            #expect(trigger == .shared)
            let listening: ShortcutGesture.Listening? = actions.isEmpty ? nil : .openHootInput
            if let use = capture.use(press, listening: listening, trigger: trigger, current: { 1 }) {
                actions.append(use.0)
            }
        }
        for time in [2.0, 2.25] {
            #expect(mouse.handle(.otherMouseDown, number: 3, at: time))
            #expect(mouse.handle(.otherMouseUp, number: 3, at: time + 0.1))
        }
        await flushClicks()
        #expect(actions == [.startOpenHootInput, .upgradeToOpenHootTask])
    }

    @Test func recorderIgnoresTheSameSwitchBounceAsPlayback() {
        let monitor = HotkeyMonitor(defaults: defaults, mouse: mouse)
        monitor.start()
        monitor.beginRecording(for: .openHootInput)
        #expect(monitor.recordMouse(.otherMouseDown, number: 3, at: 1))
        #expect(monitor.recordMouse(.otherMouseUp, number: 3, at: 1.1))
        #expect(monitor.recordMouse(.otherMouseDown, number: 3, at: 1.15))
        #expect(monitor.recordMouse(.otherMouseUp, number: 3, at: 1.16))
        #expect(monitor.recording)
        monitor.commitSingleRecording()
        #expect(monitor.shortcuts.openHootInput == .mouseButton(4))
    }

    @Test func endingCaptureWithoutAnUpUnlocksEditingAndIgnoresLateRelease() async throws {
        let monitor = HotkeyMonitor(defaults: defaults, mouse: mouse)
        monitor.start()
        try monitor.switchTo(.mouseButton(4), for: .openHootInput)
        var events: [ShortcutPress] = []
        monitor.onPress = { press, _ in events.append(press) }
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 1))
        await flushClicks()
        #expect(mouse.isPressed)
        monitor.captureEnded()
        #expect(!mouse.isPressed)
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 2))
        await flushClicks()
        #expect(events == [.down(second: false)])
        monitor.beginRecording(for: .openHootInput)
        #expect(monitor.recording)
        monitor.cancelRecording()
        monitor.restoreStandard(for: .openHootInput)
        #expect(monitor.shortcuts == .standard)
    }

    @Test func missingFirstReleaseWithoutCaptureDoesNotBlockChangeOrReset() async throws {
        let monitor = HotkeyMonitor(defaults: defaults, mouse: mouse)
        monitor.start()
        try monitor.switchTo(.mouseDoubleTap(4), for: .openHootTask)
        var gesture = ShortcutGesture()
        monitor.onPress = { press, trigger in
            let action = gesture.use(press, listening: nil, trigger: trigger)
            #expect(action == nil)
        }
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 1))
        await flushClicks()
        #expect(mouse.isPressed)
        monitor.beginRecording(for: .openHootTask)
        #expect(monitor.recording)
        #expect(!mouse.isPressed)
        monitor.cancelRecording()
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 2))
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 3))
        await flushClicks()
        #expect(mouse.isPressed)
        monitor.restoreStandard(for: .openHootTask)
        #expect(!mouse.isPressed)
        #expect(CaptureShortcuts.saved(in: defaults) == .standard)
    }

    @Test func failedRegistrationAndDuplicateKeepThePreviousBindings() throws {
        let monitor = HotkeyMonitor(defaults: defaults, mouse: mouse)
        mouse.available = false
        #expect(throws: HotkeyError.mouseUnavailable) {
            try monitor.switchTo(.mouseButton(4), for: .openHootInput)
        }
        #expect(CaptureShortcuts.saved(in: defaults) == .standard)
        mouse.available = true
        try monitor.switchTo(.mouseButton(5), for: .openHootTask)
        #expect(throws: HotkeyError.duplicateBinding) {
            try monitor.switchTo(.mouseButton(5), for: .openHootInput)
        }
        #expect(monitor.shortcuts.openHootInput == .standard)
        #expect(monitor.shortcuts.openHootTask == .mouseButton(5))
        #expect(CaptureShortcuts.saved(in: defaults) == monitor.shortcuts)
    }

    @Test func onlyBoundClicksEmitAndLongHoldsFinishOnRelease() async throws {
        let monitor = HotkeyMonitor(defaults: defaults, mouse: mouse)
        try monitor.switchTo(.mouseButton(4), for: .openHootInput)
        var events: [ShortcutPress] = []
        monitor.onPress = { press, trigger in
            #expect(trigger == .openHootInput)
            events.append(press)
        }
        for index: Int64 in [0, 1, 2, 4, 7, 8] {
            #expect(!mouse.handle(.otherMouseDown, number: index, at: 1))
        }
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 2))
        #expect(mouse.handle(.otherMouseDragged, number: 3, at: 2.1))
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 2.2))
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 2.21))
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 2.22))
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 3))
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 75))
        await flushClicks()
        #expect(
            events == [
                .down(second: false), .up(long: false, alone: true),
                .down(second: false), .up(long: true, alone: true),
            ])
    }

    @Test func interruptionDropsQueuedClicksAndDiscardsOnlyAnActivePress() async throws {
        let monitor = HotkeyMonitor(defaults: defaults, mouse: mouse)
        monitor.start()
        try monitor.switchTo(.mouseButton(4), for: .openHootInput)
        var events: [ShortcutPress] = []
        monitor.onPress = { press, _ in events.append(press) }
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 1))
        #expect(!mouse.handle(.tapDisabledByTimeout, number: 0, at: 1.1))
        await flushClicks()
        #expect(events.isEmpty)
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 2))
        await flushClicks()
        monitor.hasCapture = { true }
        monitor.beginRecording(for: .openHootInput)
        monitor.restoreStandard(for: .openHootInput)
        #expect(!monitor.recording)
        #expect(mouse.isPressed)
        #expect(!mouse.handle(.tapDisabledByUserInput, number: 0, at: 2.2))
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 2.3))
        await flushClicks()
        #expect(events == [.down(second: false), .joined])
        #expect(!mouse.isPressed)
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 3))
        monitor.restoreStandard(for: .openHootInput)
        await flushClicks()
        #expect(events == [.down(second: false), .joined])
    }

    @Test func lostReleaseCancelsWithoutImposingALimitOnRealHolds() async throws {
        let monitor = HotkeyMonitor(defaults: defaults, mouse: mouse)
        try monitor.switchTo(.mouseButton(5), for: .openHootInput)
        var events: [ShortcutPress] = []
        monitor.onPress = { press, _ in events.append(press) }
        mouse.down = true
        #expect(mouse.handle(.otherMouseDown, number: 4, at: 1))
        await flushClicks()
        for _ in 0..<300 { mouse.checkForLostRelease() }
        mouse.down = false
        mouse.checkForLostRelease()
        #expect(mouse.isPressed)
        mouse.checkForLostRelease()
        #expect(!mouse.isPressed)
        #expect(mouse.handle(.otherMouseUp, number: 4, at: 80))
        await flushClicks()
        #expect(events == [.down(second: false), .joined])
        // A driver sending only synthetic events never reports a physical press.
        #expect(mouse.handle(.otherMouseDown, number: 4, at: 81))
        await flushClicks()
        for _ in 0..<300 { mouse.checkForLostRelease() }
        #expect(mouse.isPressed)
        #expect(mouse.handle(.otherMouseDown, number: 4, at: 90))
        #expect(mouse.handle(.otherMouseUp, number: 4, at: 91))
        await flushClicks()
        #expect(!mouse.isPressed)
        #expect(events.last == .joined)
    }

    @Test func interruptionBetweenClicksCannotConfirmASingleTapTask() async throws {
        let monitor = HotkeyMonitor(defaults: defaults, mouse: mouse)
        try monitor.switchTo(.mouseDoubleTap(4), for: .openHootInput)
        try monitor.switchTo(.mouseButton(4), for: .openHootTask)
        var events: [ShortcutPress] = []
        monitor.onPress = { press, trigger in
            #expect(trigger == .sharedTaskSingle)
            events.append(press)
        }
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 1))
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 1.1))
        await flushClicks()
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 1.25))
        #expect(!mouse.handle(.tapDisabledByTimeout, number: 0, at: 1.26))
        try await Task.sleep(for: .seconds(ShortcutTiming.doubleTap + 0.05))
        #expect(events == [.down(second: false), .up(long: false, alone: true)])
    }
}
