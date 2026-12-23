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

    @Test func carbonAndMouseSignalsStayOutOfVoiceAssistant() {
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
        monitor.hotKeyChanged(id: 13, pressed: true, at: 1.2)
        monitor.hotKeyChanged(id: 13, pressed: false, at: 1.3)
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 1.499))
        #expect(actions == [.begin])
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 1.51))
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 1.52))
        #expect(actions == [.begin])
        monitor.hotKeyChanged(id: 13, pressed: true, at: 2)
        monitor.hotKeyChanged(id: 13, pressed: false, at: 2.01)
        #expect(actions == [.begin, .finish])
        #expect(mouse.handle(.otherMouseDown, number: 3, at: 3))
        #expect(mouse.handle(.otherMouseUp, number: 3, at: 3.5))
        #expect(actions == [.begin, .finish, .begin, .finish])
    }

    @Test func timingAndInterruptedPress() {
        let buttons = DictationButtons(defaults: defaults)
        var actions: [DictationButtons.Action] = []
        buttons.perform = {
            actions.append($0)
            return true
        }
        for (index, mode) in ButtonBehavior.allCases.enumerated() {
            actions = []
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
            let bitmap = try renderPreview("buttons-" + name, in: host)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                for line in png.base64EncodedString(options: .lineLength76Characters).split(whereSeparator: {
                    $0.isNewline
                }) {
                    print("OHShot-\(name) \(line)")
                }
            }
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
