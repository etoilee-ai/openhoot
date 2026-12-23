import OpenHootDesktop
import OpenHootInterface
import SwiftUI

/// Presentation of each independently configurable voice shortcut.
extension ShortcutPurpose {
    package var title: String {
        self == .openHootInput ? L10n.text("语音输入", "Dictation") : L10n.text("语音助手", "Voice Assistant")
    }

    package func menuTitle(shortcut: AppText?) -> String {
        guard let shortcut else { return title }
        return L10n.text("\(title)（\(shortcut.text)）", "\(title) (\(shortcut.text))")
    }

    @MainActor package func keys(_ hotkey: HotkeyMonitor) -> [String]? {
        let title = hotkey.title(for: self).text
        return hotkey.shortcuts[self].isDoubleTap
            ? [L10n.text("双击", "Double-tap"), title] : [title]
    }

    /// What to press while this use records, why a shortcut was not taken, or what this use does.
    @MainActor package func description(_ hotkey: HotkeyMonitor, recordingHere: Bool)
        -> (text: String, warns: Bool)
    {
        if recordingHere {
            return (
                CaptureShortcutText.description(hotkey, for: self), hotkey.notice(for: self) != nil
            )
        }
        if !hotkey.recording, let message = hotkey.notice(for: self) ?? hotkey.problem(for: self) {
            return (message.text, true)
        }
        switch self {
        case .openHootInput where hotkey.shortcuts[self].isDoubleTap:
            return (
                L10n.text(
                    "双击开始说话，再按一下结束，文字写进光标所在处",
                    "Double-tap to talk, then tap again to finish and type at the cursor"), false
            )
        case .openHootInput:
            // Onboarding teaches the tap alone; here both ways are named (owner 2026-12-07).
            return (CaptureShortcutText.dictationHint, false)
        case .openHootTask:
            return (
                L10n.text(
                    "试着说「帮我查一下明天的日程」",
                    "Try “Check tomorrow’s schedule”"),
                false
            )
        }
    }
}

/// Records or resets only the binding on this row.
package struct CaptureShortcutButton: View {
    package let hotkey: HotkeyMonitor
    package let use: ShortcutPurpose

    package init(hotkey: HotkeyMonitor, use: ShortcutPurpose) {
        self.hotkey = hotkey
        self.use = use
    }

    private var recordingHere: Bool { hotkey.recordingPurpose == use }

    package var body: some View {
        HStack(spacing: 8) {
            if !hotkey.recording,
                hotkey.shortcuts[use] != CaptureShortcuts.standard[use]
                    || hotkey.problem(for: use) != nil
            {
                Button(L10n.text("恢复默认", "Reset"), action: { hotkey.restoreStandard(for: use) })
                    .buttonStyle(MainButtonStyle())
            }
            Button {
                if recordingHere {
                    hotkey.cancelRecording()
                } else {
                    hotkey.beginRecording(for: use)
                }
            } label: {
                Text(
                    recordingHere
                        ? L10n.text("请按快捷键…", "Press a shortcut…")
                        : use.keys(hotkey)?.joined(separator: " ") ?? L10n.text("未设置", "Not set")
                )
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(
                    recordingHere
                        ? MainTheme.accent
                        : use.keys(hotkey) == nil ? MainTheme.muted : MainTheme.text
                )
                .padding(.horizontal, 12).frame(minWidth: 120).frame(height: 30)
                .background(
                    recordingHere ? MainTheme.accentSoft : .clear,
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8).strokeBorder(
                        recordingHere ? MainTheme.accent : MainTheme.strongLine)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .help(CaptureShortcutText.help(for: hotkey.shortcuts[use]))
            .accessibilityLabel(
                L10n.text("\(use.title)快捷键：", "\(use.title) shortcut: ")
                    + (use.keys(hotkey)?.joined(separator: " ") ?? L10n.text("未设置", "Not set")))
        }
        .disabled(hotkey.hardware.ownsCapture)
        .onDisappear(perform: hotkey.cancelRecording)
    }
}

package enum CaptureShortcutText {
    static var dictationHint: String {
        L10n.text("短按或按住快捷键说话，文字会输入到光标处", "Tap or hold to dictate at the cursor")
    }

    @MainActor static func help(for binding: CaptureShortcut) -> String {
        if binding.physical == .modifierTap(keyCode: FunctionKey.code) {
            return L10n.text(
                "点按可更换快捷键。如果 Fn 同时触发系统操作，可在「系统设置 › 键盘」调整地球键的动作。",
                "Click to change the shortcut. If Fn also triggers a system action, change the Globe key action in System Settings › Keyboard."
            )
        }
        return L10n.text("点击后按下新的快捷键", "Click, then press a new shortcut")
    }

    @MainActor package static func description(
        _ hotkey: HotkeyMonitor, for purpose: ShortcutPurpose
    )
        -> String
    {
        if hotkey.recordingPurpose == purpose {
            return L10n.text(
                "按一次绑定单击，连按两次绑定双击。Fn 可单独绑定。普通键和组合键即使绑定双击，OpenHoot 也会接管单击。Esc 取消",
                "Press once or twice. Fn works on its own. OpenHoot captures single presses of regular keys and chords even for a double-tap binding. Esc cancels."
            )
        }
        if let message = hotkey.notice(for: purpose) ?? hotkey.problem(for: purpose) {
            return message.text
        }
        return purpose == .openHootInput ? dictationHint : hotkey.openHootTaskGesture.text
    }

    @MainActor package static func warns(_ hotkey: HotkeyMonitor, for purpose: ShortcutPurpose)
        -> Bool
    {
        !hotkey.recording && (hotkey.notice(for: purpose) ?? hotkey.problem(for: purpose)) != nil
    }
}
