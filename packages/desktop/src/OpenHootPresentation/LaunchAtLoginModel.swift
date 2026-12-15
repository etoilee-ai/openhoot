import Foundation
import Observation
import OpenHootInterface

/// The “Launch OpenHoot at login” setting reflects the macOS login item. Read its state
/// whenever the settings appear and after each change.
@MainActor @Observable
package final class LaunchAtLoginModel {
    /// Reads and switches the login item; the App passes `SMAppService.mainApp`'s.
    package typealias Access = (read: () -> LoginItemState, write: (Bool) throws -> Void)

    package private(set) var state: LoginItemState = .unavailable
    /// The last change was refused by macOS.
    package private(set) var failed = false
    @ObservationIgnored private let access: Access?

    /// Without access the switch stays unavailable.
    package init(_ access: Access? = nil) {
        self.access = access
        refresh()
    }

    /// Apply the default once, even if setup restarts for permissions. An explicit onboarding
    /// value means an existing installation or a launch that overrides setup for this process.
    /// Remember only that we tried. The actual setting always comes from macOS.
    package func applyFirstLaunchDefault(in defaults: UserDefaults = .standard) {
        let key = "openhoot.launchAtLoginInitialized"
        guard access != nil, defaults.object(forKey: AppPreferences.onboardingKey) == nil,
            !defaults.bool(forKey: key)
        else { return }
        defaults.set(true, forKey: key)
        if state == .off { set(true) }
    }

    /// On while registered, also while macOS waits for the person to allow it.
    package var on: Bool { state == .on || state == .requiresApproval }

    package func set(_ on: Bool) {
        guard let access else { return }
        do {
            try access.write(on)
            failed = false
        } catch {
            failed = true
        }
        refresh()
    }

    package func refresh() {
        let current = access?.read() ?? .unavailable
        if current != state { failed = false }
        state = current
    }

    /// What the switch does, or why it is not on yet.
    package var description: String {
        if failed { return L10n.text("macOS 没有接受这个更改", "macOS didn't accept this change") }
        return switch state {
        case .requiresApproval:
            L10n.text(
                "在 系统设置 › 通用 › 登录项 中允许 OpenHoot",
                "Allow OpenHoot in System Settings › General › Login Items")
        case .unavailable:
            L10n.text("这个版本的 OpenHoot 不能登录时打开", "This build of OpenHoot can't open at login")
        case .on, .off:
            L10n.text("登录这台 Mac 后，OpenHoot 会在后台启动", "Starts OpenHoot in the background when you log in to this Mac")
        }
    }
}

/// The macOS login item as `SMAppService` reports it.
package enum LoginItemState: Equatable, Sendable {
    case off, on
    /// Registered, but the person has to allow it in System Settings › General › Login Items.
    case requiresApproval
    /// This build cannot register a login item.
    case unavailable
}
