import OpenHootDesktop
import OpenHootInterface
import SwiftUI

struct HardwareButtonSettings: View {
    let hotkey: HotkeyMonitor
    private var hardware: DictationButtons { hotkey.hardware }

    var body: some View {
        VStack(spacing: 0) {
            SettingsControlRow(
                L10n.text("硬件听写按钮", "Dictation buttons"),
                description: L10n.text(
                    "添加鼠标侧键，或让外接按钮发送 F13–F20。同一键值在所有设备上共用设置，绑定后会替代原功能。",
                    "Add a mouse side button or map a device to F13–F20. This replaces the button’s usual action on all devices sending the same key."
                )
            ) {
                MainMenuButton(title: L10n.text("添加", "Add"), systemImage: "plus", width: 100) {
                    ForEach(DictationButton.allCases, id: \.self) { button in
                        if button == .f13 { Divider() }
                        Button(button.title) { hotkey.configureButton(button, behavior: .standard) }
                            .disabled(hardware.bindings[button] != nil || hotkey.conflictsWithShortcut(button))
                    }
                }
            }
            if !hardware.buttons.isEmpty {
                ForEach(hardware.buttons, id: \.self) { button in
                    SettingsDivider()
                    bindingRow(button)
                }
                SettingsDivider()
                SettingsControlRow(
                    L10n.text("测试按钮", "Test buttons"), description: hint
                ) {
                    Button(hardware.testing ? L10n.text("结束测试", "Done") : L10n.text("测试", "Test")) {
                        hardware.setTesting(!hardware.testing)
                    }.buttonStyle(MainButtonStyle())
                }
            }
        }
        .disabled(hardware.ownsCapture)
        .onDisappear { hardware.setTesting(false) }
    }

    private func bindingRow(_ button: DictationButton) -> some View {
        let problem = hardware.problems[button]
        return SettingsControlRow(button.title, description: problem?.text, warning: problem != nil) {
            HStack(spacing: 12) {
                if problem != nil {
                    Button(L10n.text("重试", "Retry"), action: hotkey.refreshButtons).buttonStyle(MainButtonStyle())
                } else {
                    MainMenuPicker(
                        button.title,
                        options: ButtonBehavior.allCases.map { .init($0, $0.title) },
                        selection: Binding(
                            get: { hardware.bindings[button] ?? .standard },
                            set: { hotkey.configureButton(button, behavior: $0) }),
                        width: 170)
                }
                Button {
                    hotkey.configureButton(button, behavior: nil)
                } label: {
                    Image(systemName: "minus.circle").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("移除 \(button.title)", "Remove \(button.title)"))
            }
        }
    }

    private var hint: String {
        guard hardware.testing else {
            return L10n.text(
                "轻按开始，再按结束。按满设定时长后，松开结束。可不开麦测试按压时长。",
                "Tap to start and tap again to stop. Hold past the threshold to finish on release. Test without recording."
            )
        }
        guard let sample = hardware.sample else {
            return L10n.text("按下已添加的按钮。测试时不会录音。", "Press an added button. The microphone stays off.")
        }
        let name = sample.button.title
        guard let ms = sample.milliseconds else { return L10n.text("\(name) 已按下", "\(name) pressed") }
        return L10n.text("\(name) 已松开，按了 \(ms) 毫秒", "\(name) released after \(ms) ms")
    }
}

extension ButtonBehavior {
    fileprivate var title: String {
        switch self {
        case .toggle: L10n.text("点按切换", "Tap to toggle")
        case .hold: L10n.text("按住说话", "Hold to talk")
        default: L10n.text("点按或长按 · \(rawValue) 毫秒", "Tap or hold · \(rawValue) ms")
        }
    }
}
