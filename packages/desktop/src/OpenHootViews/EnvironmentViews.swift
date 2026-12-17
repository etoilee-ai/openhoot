import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

extension PermissionKind {
    var title: String {
        switch self {
        case .microphone: L10n.text("麦克风", "Microphone")
        case .accessibility: L10n.text("辅助功能", "Accessibility")
        case .screenRecording: L10n.text("屏幕与系统录音", "Screen & System Audio Recording")
        }
    }
}

/// Keep the same status in Setup, Home and Settings, including while System Settings is active.
/// A layout-only copy supplies no kinds and performs no probes.
struct PermissionRefresh: ViewModifier {
    let permissions: SystemPermissions
    let kinds: [PermissionKind]

    private func refresh() {
        if !kinds.isEmpty { permissions.refresh(checkForReopen: kinds.contains(.screenRecording)) }
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: kinds, initial: true) { refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refresh()
            }
            .task(id: waitingForSwitch ? permissions.settingsVisit : nil) {
                guard waitingForSwitch else { return }
                // The switch and OpenHoot can be visible side by side. Stop when the grant arrives,
                // the controls disappear or the visit runs long. Returning to the App always rechecks.
                await Self.pollSystemSettings {
                    await permissions.refresh(checkForReopen: false).value
                }
            }
    }

    static func pollSystemSettings(_ check: @MainActor () async -> Void) async {
        for _ in 0..<30 {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == SystemSettingsWindow.bundleIdentifier
            else { continue }
            await check()
        }
    }

    private var waitingForSwitch: Bool {
        kinds.contains { permissions.status($0) == .waiting && !permissions.awaitingReopen.contains($0) }
    }
}

/// The macOS permissions OpenHoot uses, each explained before macOS asks.
package struct PermissionsSection: View {
    package let permissions: SystemPermissions
    /// The screen hosting the permission controls.
    package let surface: String
    /// Draws every row as not asked yet, whatever its status: a stable size to lay out against.
    package let resting: Bool
    /// The rows shown, in this order.
    package let kinds: [PermissionKind]
    private let forSkydive: Bool

    package static let all = PermissionKind.allCases

    package init(
        permissions: SystemPermissions, surface: String, resting: Bool = false,
        kinds: [PermissionKind] = PermissionsSection.all, forSkydive: Bool = false
    ) {
        self.permissions = permissions
        self.surface = surface
        self.resting = resting
        self.kinds = kinds
        self.forSkydive = forSkydive
    }

    package var body: some View {
        VStack(spacing: 0) {
            ForEach(kinds) { kind in
                if kind != kinds.first { Divider().padding(.leading, 72) }
                row(kind)
            }
            if forSkydive {
                if !kinds.isEmpty { Divider().padding(.leading, 72) }
                SkydiveDiskAccessRow(permissions: permissions, resting: resting)
            }
        }.mainCard()
            .modifier(PermissionRefresh(permissions: permissions, kinds: resting ? [] : kinds))
    }

    @ViewBuilder private func row(_ kind: PermissionKind) -> some View {
        switch kind {
        case .microphone: microphone
        case .accessibility: accessibility
        case .screenRecording: screenRecording
        }
    }

    private var app: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "OpenHoot"
    }

    private var microphone: some View {
        let status = resting ? .notAsked : permissions.status(.microphone)
        return PermissionRow(
            symbol: "mic", title: PermissionKind.microphone.title,
            description: forSkydive
                ? L10n.text("只在你开启监听后接收语音指令。", "Hear commands only after you start listening.")
                : L10n.text(
                    "语音输入和语音助手都需要使用麦克风。",
                    "Dictation and Voice Assistant both use the microphone."),
            fix: status == .denied || status == .waiting
                ? L10n.text(
                    "在「系统设置 › 隐私与安全性 › 麦克风」中打开 OpenHoot，授权后这里会自动更新。",
                    "Turn on OpenHoot in System Settings › Privacy & Security › Microphone. This status updates automatically."
                ) : nil
        ) {
            switch status {
            case .granted: GrantedLabel()
            case .asking: WaitingLabel(text: WaitingLabel.prompt)
            case .waiting: SettingsWait { permissions.openSettings(.microphone) }
            case .denied:
                Button(L10n.text("打开系统设置", "Open System Settings")) {
                    permissions.openSettings(.microphone)
                }.buttonStyle(MainButtonStyle())
            default:
                Button(L10n.text("允许使用麦克风", "Allow microphone")) {
                    Task { await permissions.request(.microphone, surface: surface) }
                }.buttonStyle(MainButtonStyle(primary: true))
            }
        }
    }

    private var accessibility: some View {
        let status = resting ? .notAsked : permissions.status(.accessibility)
        return PermissionRow(
            symbol: "accessibility", title: PermissionKind.accessibility.title,
            description: forSkydive
                ? L10n.text("让 Skydive 读取和操作应用中的控件。", "Let Skydive read and use controls in other apps.")
                : L10n.text(
                    "用于在光标处输入文字，也让语音助手能操作其他应用。",
                    "Lets OpenHoot type at the cursor and Voice Assistant control other apps."),
            fix: status == .waiting
                ? L10n.text(
                    "在「辅助功能」中打开 OpenHoot。如果找不到它，把系统设置旁的 \(app) 拖进列表。",
                    "Turn on OpenHoot in Accessibility. If it’s missing, drag \(app) from beside System Settings into the list."
                ) : nil
        ) {
            switch status {
            case .granted: GrantedLabel()
            case .waiting: SettingsWait { permissions.openSettings(.accessibility) }
            default:
                Button(L10n.text("打开系统设置", "Open System Settings")) {
                    Task { await permissions.request(.accessibility, surface: surface) }
                }.buttonStyle(MainButtonStyle(primary: true))
            }
        }
    }

    private var screenRecording: some View {
        let status = resting ? .notAsked : permissions.status(.screenRecording)
        // On in System Settings; macOS gives it to OpenHoot only once it opens again.
        let onUntilReopen =
            status == .waiting && permissions.awaitingReopen.contains(.screenRecording)
        return PermissionRow(
            symbol: "rectangle.dashed.badge.record",
            title: PermissionKind.screenRecording.title,
            description: forSkydive
                ? L10n.text(
                    "让 Skydive 在本机识别窗口文字和分析截图，不录制视频。",
                    "Let Skydive read window text and screenshots on this Mac. No video is recorded.")
                : L10n.text(
                    "允许语音助手截取当前窗口。语音输入时也可录制系统音频。",
                    "Lets Voice Assistant capture the active window. You can also include system audio in dictation."
                ),
            fix: status == .waiting && !onUntilReopen
                ? Self.screenRecordingHelp(for: permissions.screenRecordingRepairFailure, app: app) : nil
        ) {
            switch status {
            case .granted: GrantedLabel()
            case .asking: WaitingLabel(text: L10n.text("正在检查录屏权限…", "Checking screen recording access…"))
            case .waiting where onUntilReopen:
                VStack(alignment: .trailing, spacing: 6) {
                    Label(
                        L10n.text("已打开，重新打开 \(app) 后生效", "On. Reopen \(app) to use it"),
                        systemImage: "checkmark"
                    )
                    .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
                    Button(L10n.text("重新打开 \(app)", "Reopen \(app)")) { permissions.reopen() }
                        .buttonStyle(MainButtonStyle(primary: true))
                }
            case .waiting:
                VStack(alignment: .trailing, spacing: 8) {
                    SettingsWait { permissions.openSettings(.screenRecording) }
                    ScreenRecordingRepairPrompt(permissions: permissions) { title, confirm in
                        Button(title, action: confirm)
                            .buttonStyle(.link)
                            .accessibilityIdentifier("permissions.screenRecording.repair")
                    }
                }
            default:
                Button(L10n.text("打开系统设置", "Open System Settings")) {
                    Task { await permissions.request(.screenRecording, surface: surface) }
                }.buttonStyle(MainButtonStyle(primary: true))
                    .accessibilityIdentifier(
                        forSkydive ? "skydive.vision.permission" : "permissions.screenRecording.settings")
            }
        }
    }

    static func screenRecordingHelp(
        for failure: ScreenRecordingRepair.Failure?,
        app: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "OpenHoot"
    ) -> String {
        switch failure {
        case .unavailable:
            return L10n.text(
                "暂时无法确认录屏权限，未做重置。请稍后重试，或重新打开 \(app)。",
                "Couldn’t check screen recording access. Nothing was reset. Try again later or reopen \(app).")
        case .resetFailed:
            return L10n.text(
                "无法重置录屏权限。请在「屏幕与系统录音」中移除 OpenHoot，再把旁边的 \(app) 拖入列表并打开。",
                "Couldn’t reset screen recording access. Remove OpenHoot from Screen & System Audio Recording, then drag \(app) back in and turn it on."
            )
        case nil:
            return L10n.text(
                "在上方的录屏列表中打开 OpenHoot。找不到时，把旁边的 \(app) 拖进列表。开关已打开却仍无效时，选择「重新申请权限」。",
                "Turn on OpenHoot in the top list. If missing, drag \(app) into the list. If the switch is already on and access still fails, choose Request again."
            )
        }
    }
}

/// Keep confirmation on the host view so closing the setup context menu cannot dismiss it.
struct ScreenRecordingRepairPrompt<Control: View>: View {
    let permissions: SystemPermissions
    @ViewBuilder let control: (String, @escaping () -> Void) -> Control
    @State private var confirmingRepair = false
    private var app: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "OpenHoot"
    }

    var body: some View {
        control(L10n.text("重新申请权限…", "Request again…")) { confirmingRepair = true }
            .alert(
                L10n.text("重新申请录屏权限？", "Request screen recording again?"),
                isPresented: $confirmingRepair
            ) {
                Button(L10n.text("重置并申请", "Reset & request"), role: .destructive) {
                    Task { await permissions.repairScreenRecording() }
                }
                Button(L10n.text("取消", "Cancel"), role: .cancel) {}
            } message: {
                Text(
                    L10n.text(
                        "仅重置 \(app) 的录屏授权，再请 macOS 重新询问。麦克风、辅助功能和其他应用的授权不变。",
                        "This resets only \(app)’s screen recording permission and asks macOS to prompt again. Microphone, Accessibility and other apps are unaffected."
                    ))
            }
    }
}

private struct SkydiveDiskAccessRow: View {
    let permissions: SystemPermissions
    let resting: Bool
    @State private var access: PermissionProbe.DiskAccess?
    @State private var failedToOpen = false
    @State private var visit = 0
    @State private var refresh = 0

    private var fix: String? {
        if resting || access == .granted { return nil }
        if failedToOpen {
            return L10n.text(
                "无法打开设置。请前往「系统设置 › 隐私与安全性 › 完全磁盘访问权限」。",
                "Couldn’t open settings. Go to System Settings › Privacy & Security › Full Disk Access.")
        }
        if access == .unknown {
            return L10n.text("无法确认当前权限，请在系统设置中检查。", "Couldn’t verify access. Check System Settings.")
        }
        if visit > 0 {
            return L10n.text(
                "如果已打开此权限，请退出并重新打开 OpenHoot。",
                "If access is already on, quit and reopen OpenHoot.")
        }
        return nil
    }

    var body: some View {
        PermissionRow(
            symbol: "internaldrive", title: L10n.text("完全磁盘访问权限", "Full Disk Access"),
            description: L10n.text(
                "允许 Skydive 在监听期间访问受保护的文件。",
                "Let Skydive access protected files while listening."
            ),
            fix: fix
        ) {
            if !resting && access == .granted {
                GrantedLabel().accessibilityIdentifier("skydive.disk.granted")
            } else if !resting && access == nil {
                WaitingLabel(text: L10n.text("检查中", "Checking"))
            } else {
                Button(L10n.text("打开系统设置", "Open System Settings")) {
                    failedToOpen = !permissions.openFullDiskAccessSettings()
                    if !failedToOpen { visit += 1 }
                }
                .buttonStyle(MainButtonStyle(primary: true))
                .accessibilityIdentifier("skydive.disk.settings")
            }
        }
        .task(id: resting ? nil : refresh) {
            guard !resting else { return }
            let result = await permissions.fullDiskAccess()
            guard !Task.isCancelled else { return }
            access = result
            if result == .granted {
                visit = 0
                failedToOpen = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !resting { refresh += 1 }
        }
        .task(id: resting ? nil : visit) {
            guard !resting, visit > 0 else { return }
            await PermissionRefresh.pollSystemSettings { refresh += 1 }
        }
    }
}

private struct PermissionRow<Control: View>: View {
    let symbol: String
    let title: String
    let description: String
    let fix: String?
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(MainTheme.muted)
                .frame(width: 36, height: 36)
                .background(MainTheme.soft, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(description).font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                if let fix {
                    Text(fix).font(.system(size: 12.5)).foregroundStyle(MainTheme.danger)
                        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            control().fixedSize()
        }.padding(.horizontal, 20).padding(.vertical, 18)
    }
}

private struct GrantedLabel: View {
    var text = L10n.text("已开启", "On")
    var body: some View {
        Label(text, systemImage: "checkmark").font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(MainTheme.text)
    }
}

/// Waiting for a switch in System Settings, which can be opened again if it was closed without one.
private struct SettingsWait: View {
    let open: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            WaitingLabel()
            Button(L10n.text("打开系统设置", "Open System Settings"), action: open)
                .buttonStyle(MainButtonStyle())
        }
    }
}

private struct WaitingLabel: View {
    /// While a macOS prompt is on screen; nothing was refused yet.
    static var prompt: String { L10n.text("等你在弹窗里选择", "Waiting for your answer") }
    var text = L10n.text("等你在系统设置里打开", "Waiting for System Settings")
    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text)
        }.font(.system(size: 12.5)).foregroundStyle(MainTheme.running)
    }
}

/// A section's name, with at most one quiet action at its trailing edge.
package struct EnvironmentHeading<Action: View>: View {
    package let title: String
    @ViewBuilder package let action: () -> Action

    package init(title: String, @ViewBuilder action: @escaping () -> Action) {
        self.title = title
        self.action = action
    }

    package var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Spacer(minLength: 12)
            action()
        }
    }
}

extension EnvironmentHeading where Action == EmptyView {
    package init(title: String) { self.init(title: title) { EmptyView() } }
}
