import Carbon.HIToolbox
import SwiftUI
import Testing

@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootViews

@MainActor
struct DictationButtonTests {
    private let defaults = UserDefaults(suiteName: UUID().uuidString)!

    @Test func multipleBindingsPersistWithoutReplacingVoiceShortcuts() throws {
        defaults.set(["4": 500, "9": 0, "13": -10], forKey: AppPreferences.dictationButtonsKey)
        let monitor = HotkeyMonitor(defaults: defaults)
        #expect(monitor.hardware.buttons == [.mouse4])
        monitor.configureButton(.f13, behavior: .hold)
        monitor.configureButton(.mouse4, behavior: .slow)
        let restored = HotkeyMonitor(defaults: defaults)
        #expect(restored.hardware.bindings == [.mouse4: .slow, .f13: .hold])
        let f13 = CaptureShortcut.combination(keyCode: UInt16(kVK_F13), modifiers: [])
        for purpose in ShortcutPurpose.allCases {
            #expect(throws: HotkeyError.duplicateBinding) {
                try restored.switchTo(f13.doubleTap, for: purpose)
            }
        }
        #expect(restored.shortcuts == .standard)
        restored.configureButton(.mouse4, behavior: nil)
        #expect(DictationButtons(defaults: defaults).buttons == [.f13])
    }

    @Test func aTaskShortcutCannotAlsoBeAnExternalButton() {
        let f13 = CaptureShortcut.combination(keyCode: UInt16(kVK_F13), modifiers: [])
        defaults.set(f13.doubleTap.storage, forKey: AppPreferences.openHootTaskShortcutKey)
        let monitor = HotkeyMonitor(defaults: defaults)
        monitor.configureButton(.f13, behavior: .hold)
        #expect(monitor.hardware.buttons.isEmpty)
        #expect(monitor.shortcuts.openHootTask == f13.doubleTap)
    }

    private func flushMouseEvents() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func carbonAndMouseSignalsStayOutOfVoiceAssistant() async {
        let monitor = HotkeyMonitor(defaults: defaults)
        let buttons = monitor.hardware
        monitor.configureButton(.mouse4, behavior: .standard)
        monitor.configureButton(.f13, behavior: .hold)
        var actions: [DictationButtons.Action] = []
        monitor.onPress = { _, _ in Issue.record("Reached primary shortcuts") }
        buttons.perform = {
            actions.append($0)
            return true
        }
        let mouse = MouseButtonTap(buttons)
        for number: Int64 in [0, 1, 2, 4, 12] {
            #expect(!mouse.handle(.otherMouseDown, number: number, at: 0))
        }
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 1))
        #expect(mouse.handle(.otherMouseDragged, number: 3, at: 1.1))
        await flushMouseEvents()
        monitor.hotKeyChanged(id: 13, pressed: true, at: 1.2)
        monitor.hotKeyChanged(id: 13, pressed: false, at: 1.3)
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 1.499))
        await flushMouseEvents()
        #expect(actions == [.begin])
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 1.51))
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 1.52))
        await flushMouseEvents()
        #expect(actions == [.begin])
        monitor.hotKeyChanged(id: 13, pressed: true, at: 2)
        monitor.hotKeyChanged(id: 13, pressed: false, at: 2.01)
        #expect(actions == [.begin, .finish])
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 3))
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 3.5))
        await flushMouseEvents()
        #expect(actions == [.begin, .finish, .begin, .finish])
    }

    @Test func editingAndMouseTimeoutCannotDiscardFunctionKeyCapture() async {
        let monitor = HotkeyMonitor(defaults: defaults)
        monitor.configureButton(.f13, behavior: .hold)
        monitor.configureButton(.mouse4, behavior: .hold)
        let buttons = monitor.hardware
        var actions: [DictationButtons.Action] = []
        buttons.perform = {
            actions.append($0)
            return true
        }
        let mouse = MouseButtonTap(buttons)
        monitor.hotKeyChanged(id: 13, pressed: true, at: 1)
        monitor.beginRecording(for: .openHootInput)
        monitor.restoreStandard(for: .openHootTask)
        #expect(!monitor.recording)
        #expect(!mouse.handle(.tapDisabledByTimeout, number: 0, at: 1.5))
        #expect(buttons.ownsCapture)
        monitor.hotKeyChanged(id: 13, pressed: false, at: 2)
        #expect(actions == [.begin, .finish])

        // Drop an undelivered click. Cancel only if the mouse actually started listening.
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 3))
        #expect(!mouse.handle(.tapDisabledByUserInput, number: 0, at: 3.1))
        await flushMouseEvents()
        #expect(!buttons.ownsCapture)
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 4))
        await flushMouseEvents()
        #expect(!mouse.handle(.tapDisabledByTimeout, number: 0, at: 5))
        #expect(actions == [.begin, .finish, .begin, .cancel])
    }

    @Test func timingAndInterruptedPress() {
        let buttons = DictationButtons(defaults: defaults)
        var actions: [DictationButtons.Action] = []
        buttons.perform = {
            actions.append($0)
            return true
        }
        for (index, mode) in ButtonBehavior.allCases.enumerated() {
            buttons.configure(.f20, behavior: mode)
            buttons.receive(.f20, down: true, at: Double(index + 10))
            buttons.receive(.f20, down: true, at: Double(index + 10))
            buttons.receive(.f20, down: false, at: Double(index + 10) + 0.4)
            if mode == .hold || mode == .quick {
                #expect(actions == [.begin, .finish])
            } else {
                #expect(actions == [.begin])
                buttons.interrupt()
                #expect(actions == [.begin, .cancel])
            }
            actions = []
        }
        buttons.configure(.mouse5, behavior: .hold)
        buttons.receive(.mouse5, down: true, at: 1000)
        buttons.interrupt()
        buttons.receive(.mouse5, down: false, at: 1002)
        #expect(actions == [.begin, .cancel])
        buttons.perform = {
            actions.append($0)
            return false
        }
        buttons.receive(.mouse5, down: true, at: 1003)
        buttons.receive(.mouse5, down: false, at: 1004)
        #expect(actions == [.begin, .cancel, .begin])
    }

    @Test func exactThresholdAndMissingRelease() async throws {
        let buttons = DictationButtons(defaults: defaults, holdLimit: .zero)
        var actions: [DictationButtons.Action] = []
        buttons.perform = {
            actions.append($0)
            return true
        }
        for (time, mode) in [(2.0, ButtonBehavior.quick), (4.0, .slow)] {
            buttons.configure(.f13, behavior: mode)
            buttons.receive(.f13, down: true, at: time)
            buttons.receive(.f13, down: false, at: time + Double(mode.rawValue) / 1000)
            #expect(!buttons.ownsCapture)
        }
        buttons.receive(.f13, down: true, at: 6)
        try await Task.sleep(for: .milliseconds(25))
        #expect(actions == [.begin, .finish, .begin, .finish, .begin, .cancel])
        #expect(!buttons.ownsCapture)
    }

    @Test func testClicksCannotEscapeToLiveDictation() async {
        let monitor = HotkeyMonitor(defaults: defaults)
        let buttons = monitor.hardware
        monitor.configureButton(.mouse5, behavior: .standard)
        buttons.perform = { _ in
            Issue.record("Delayed event escaped Test")
            return false
        }
        buttons.setTesting(true)
        let mouse = MouseButtonTap(buttons)
        #expect(mouse.handle(.otherMouseDown, number: 4, at: 1))
        buttons.setTesting(false)
        await flushMouseEvents()
        #expect(buttons.sample == nil)
    }

    @Test func settingsPreviewAndDryRun() throws {
        let monitor = HotkeyMonitor(defaults: defaults)
        let buttons = monitor.hardware
        buttons.perform = { _ in
            Issue.record("Opened the microphone while testing")
            return false
        }
        func preview(_ name: String) throws {
            let view = SettingsSection("Capture") {
                HardwareButtonSettings(hotkey: monitor)
            }.padding(16).frame(width: 534).background(Color.white).environment(\.colorScheme, .light)
            let host = NSHostingView(rootView: view)
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            #expect(host.bounds.width <= 535)
            try renderPreview("buttons-" + name, in: host)
        }
        try preview("empty")
        monitor.configureButton(.mouse4, behavior: .standard)
        monitor.configureButton(.f13, behavior: .hold)
        try preview("configured")
        buttons.setTesting(true)
        monitor.hotKeyChanged(id: 13, pressed: true, at: 1)
        #expect(buttons.sample?.button == .f13)
        monitor.hotKeyChanged(id: 13, pressed: false, at: 3)
        #expect(buttons.sample?.milliseconds == 2000)
        try preview("tested")
        buttons.setTesting(false)
        #expect(buttons.sample == nil)
        buttons.problems[.mouse4] = "Allow Accessibility in System Settings and retry."
        try preview("warning")
    }
}
