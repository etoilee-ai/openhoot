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
        Set(PracticeAsk.allCases.filter { permissions.status($0.kind) == .granted })
    }

    /// Only a start gesture for the current page requests access. A grant never starts listening.
    static func canPractice(_ flow: OnboardingFlow, _ permissions: SystemPermissions) -> Bool {
        guard permissions.known, !permissions.statuses.values.contains(.asking) else { return false }
        let grants = granted(permissions)
        if flow.isSetUp(granted: grants) { return true }
        if let next = flow.nextAsk(granted: grants) {
            allow(next, flow, permissions)
        }
        return false
    }

    static func allow(_ permission: PracticeAsk, _ flow: OnboardingFlow, _ permissions: SystemPermissions) {
        let kind = permission.kind
        guard !isOn(permission, permissions), !permissions.statuses.values.contains(.asking), flow.ask(permission)
        else { return }
        flow.stopPractice()
        Task {
            // Leave the shortcut handler before activating another app or showing a prompt.
            guard flow.asking == permission else { return }
            defer { if flow.asking == permission { flow.cancelPermissionRequest() } }
            guard !isOn(permission, permissions) else { return }
            await permissions.request(kind, surface: "onboarding", retryWaiting: true) {
                flow.asking == permission
            }
        }
    }
}

/// The list describes the grants. The single action below it requests the next missing one.
struct PracticePermissionList: View {
    let flow: OnboardingFlow
    let permissions: SystemPermissions

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(flow.permissionRows, id: \.self) { permission in
                let granted = permissions.status(permission.kind) == .granted
                HStack(spacing: 12) {
                    Image(systemName: symbol(permission))
                        .font(.system(size: 16)).frame(width: 20)
                        .foregroundStyle(MainTheme.muted).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(permission.kind.title).font(.system(size: 14, weight: .medium))
                            .foregroundStyle(MainTheme.text)
                        Text(detail(permission)).font(.system(size: 12.5))
                            .foregroundStyle(MainTheme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if granted {
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(MainTheme.brandBright)
                            .accessibilityLabel(L10n.text("已开启", "On"))
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.permission.\(permission.kind.rawValue)")
            }
        }
    }

    private func symbol(_ permission: PracticeAsk) -> String {
        switch permission {
        case .microphone: "mic"
        case .accessibility: "accessibility"
        case .screenRecording: "rectangle.dashed.badge.record"
        }
    }

    private func detail(_ permission: PracticeAsk) -> String {
        switch permission {
        case .microphone: L10n.text("听到你说的话", "Hear your voice")
        case .accessibility: L10n.text("在光标处输入文字", "Type at the cursor")
        case .screenRecording:
            L10n.text("让语音助手查看当前窗口", "Let Voice Assistant see the active window")
        }
    }
}
