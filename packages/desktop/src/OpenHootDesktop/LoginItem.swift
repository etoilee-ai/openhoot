import ServiceManagement

/// This App's macOS login item, behind "Launch OpenHoot at login" (`LaunchAtLoginModel`): macOS keeps
/// the state, so nothing is saved here.
package enum LoginItem {
    package enum Status: Equatable, Sendable { case off, on, requiresApproval, unavailable }

    package static var status: Status {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .requiresApproval
        // macOS also says notFound for an App it has not registered yet (seen with local builds);
        // registering may still work, and a refusal shows on the switch.
        case .notRegistered, .notFound: .off
        @unknown default: .unavailable
        }
    }

    package static func set(_ on: Bool) throws {
        if on {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    /// macOS owns this registration separately from the app's defaults and privacy decisions.
    package static func resetForOnboarding(
        bundleID: String?, environment: String?, read: () -> Status, unregister: () throws -> Void
    ) throws {
        enum Failure: Error { case notDevelopment, statusUnavailable }
        guard bundleID == "ai.adastralab.openhoot.dev", environment == "development" else {
            throw Failure.notDevelopment
        }
        switch read() {
        case .on, .requiresApproval: try unregister()
        case .off: break
        case .unavailable: throw Failure.statusUnavailable
        }
    }
}
