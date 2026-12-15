import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

extension PracticeAsk {
    var kind: PermissionKind {
        switch self {
        case .microphone: .microphone
        case .accessibility: .accessibility
        case .screenRecording: .screenRecording
        }
    }
}

@MainActor
enum PracticePermissions {
    static func isOn(_ permission: PracticeAsk, _ permissions: SystemPermissions) -> Bool {
        permissions.status(permission.kind) == .granted || permissions.awaitingReopen.contains(permission.kind)
    }

    static func granted(_ permissions: SystemPermissions) -> Set<PracticeAsk> {
        Set(PracticeAsk.allCases.filter { isOn($0, permissions) })
    }

    /// Consume a shortcut while checking access or showing a prompt. A denial or a pending
    /// Settings visit never opens System Settings again without a click.
    static func ask(_ flow: OnboardingFlow, _ permissions: SystemPermissions) -> Bool {
        guard permissions.known, !permissions.statuses.values.contains(.asking) else { return true }
        guard let next = flow.nextAsk(granted: granted(permissions)) else { return false }
        prompt(next, flow, permissions)
        return true
    }

    /// Once the requested grant arrives, continue with the next permission on this step.
    static func advance(_ flow: OnboardingFlow, _ permissions: SystemPermissions) {
        guard let next = flow.resolveAsk(granted: granted(permissions)) else { return }
        prompt(next, flow, permissions)
    }

    private static func prompt(_ next: PracticeAsk, _ flow: OnboardingFlow, _ permissions: SystemPermissions) {
        if permissions.status(next.kind) == .notAsked {
            allow(next, flow, permissions)
        } else {
            flow.ask(next)
        }
    }

    static func allow(_ permission: PracticeAsk, _ flow: OnboardingFlow, _ permissions: SystemPermissions) {
        let kind = permission.kind
        guard !isOn(permission, permissions), !permissions.statuses.values.contains(.asking), flow.ask(permission)
        else { return }
        flow.stopPractice()
        if permissions.status(kind) == .waiting {
            permissions.openSettings(kind)
        } else {
            Task {
                guard flow.asking == permission, !isOn(permission, permissions) else { return }
                await permissions.request(kind, surface: "onboarding") { flow.asking == permission }
            }
        }
    }

    static func instruction(_ flow: OnboardingFlow, _ permissions: SystemPermissions) -> String? {
        guard let asked = flow.asking, !isOn(asked, permissions) else { return nil }
        if asked == .microphone, permissions.status(asked.kind) == .asking {
            return L10n.text("在系统弹窗里点「允许」。", "Click Allow in the system prompt.")
        }
        switch asked {
        case .microphone:
            return L10n.text(
                "在系统设置里允许 OpenHoot 使用麦克风，再回到这里。",
                "Allow OpenHoot to use the microphone in System Settings, then come back.")
        case .accessibility:
            return L10n.text(
                "在系统设置的辅助功能里允许 OpenHoot，再回到这里。",
                "Allow OpenHoot under Accessibility in System Settings, then come back.")
        case .screenRecording:
            return L10n.text(
                "如需让语音助手使用窗口截图，请在系统设置中允许录屏。",
                "To let Voice Assistant use window snapshots, allow screen recording in System Settings.")
        }
    }
}

struct PracticePermissionList: View {
    let flow: OnboardingFlow
    let permissions: SystemPermissions

    var body: some View {
        let rows = flow.permissionRows
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.self) { permission in
                if permission != rows.first { Rectangle().fill(.white.opacity(0.07)).frame(height: 1) }
                HStack(spacing: 10) {
                    Text(title(permission)).font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(MainTheme.text).lineLimit(2).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    control(permission)
                        .accessibilityIdentifier("onboarding.permission.\(permission.kind.rawValue)")
                }
                .frame(minHeight: 40)
                .accessibilityElement(children: .contain)
            }
        }
        .modifier(PermissionRefresh(permissions: permissions, kinds: rows.map(\.kind)))
    }

    private func title(_ permission: PracticeAsk) -> String {
        switch permission {
        case .microphone: L10n.text("允许 OpenHoot 使用麦克风", "Allow OpenHoot to use your microphone")
        case .accessibility: L10n.text("允许 OpenHoot 在光标处输入文字", "Allow OpenHoot to type at the cursor")
        case .screenRecording:
            L10n.text("允许语音助手截取当前窗口（可选）", "Allow Voice Assistant to capture the current window (optional)")
        }
    }

    @ViewBuilder private func control(_ permission: PracticeAsk) -> some View {
        if permissions.awaitingReopen.contains(permission.kind) {
            Button(L10n.text("重新打开以生效", "Reopen to apply")) { permissions.reopen() }
                .buttonStyle(.link)
        } else if PracticePermissions.isOn(permission, permissions) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 17))
                .foregroundStyle(MainTheme.brandBright)
                .accessibilityLabel(L10n.text("已开启", "On"))
        } else if permissions.status(permission.kind) == .asking {
            ProgressView().controlSize(.small)
        } else {
            let settings = permission != .microphone || permissions.status(permission.kind) != .notAsked
            Button(settings ? L10n.text("打开系统设置", "Open Settings") : L10n.text("允许", "Allow")) {
                PracticePermissions.allow(permission, flow, permissions)
            }
            .buttonStyle(.plain).font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(MainTheme.brandBright).contentShape(Rectangle())
            .disabled(permissions.statuses.values.contains(.asking))
        }
    }
}
