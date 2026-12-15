import Foundation
import Testing

@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation

/// "Launch OpenHoot at login" reads macOS back after every change instead of saving its own state.
@MainActor
struct LaunchAtLoginTests {
    @Test func onboardingResetIsLimitedToRegisteredDevelopmentBuilds() throws {
        let dev = "ai.adastralab.openhoot.dev"
        var removals = 0
        for state in [LoginItem.Status.on, .requiresApproval, .off] {
            try LoginItem.resetForOnboarding(
                bundleID: dev, environment: "development", read: { state }, unregister: { removals += 1 })
        }
        #expect(removals == 2)
        for (id, environment) in [("ai.adastralab.openhoot", "development"), (dev, "preview"), (dev, "production")] {
            #expect(throws: (any Error).self) {
                try LoginItem.resetForOnboarding(
                    bundleID: id, environment: environment, read: { .on }, unregister: { removals += 1 })
            }
        }
        #expect(throws: (any Error).self) {
            try LoginItem.resetForOnboarding(
                bundleID: dev, environment: "development", read: { .unavailable }, unregister: { removals += 1 })
        }
        #expect(removals == 2)
    }

    @Test func newInstallationRegistersOnceAndKeepsTheSwitchOffAcrossPermissionRestarts() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var registered = false
        var writes: [Bool] = []
        let access: LaunchAtLoginModel.Access = (
            read: { registered ? .on : .off },
            write: { enabled in
                writes.append(enabled)
                registered = enabled
            }
        )
        let first = LaunchAtLoginModel(access)
        first.applyFirstLaunchDefault(in: defaults)
        #expect(first.on && writes == [true])
        first.set(false)
        let restarted = LaunchAtLoginModel(access)
        restarted.applyFirstLaunchDefault(in: try #require(UserDefaults(suiteName: suite)))
        #expect(!restarted.on && writes == [true, false])
    }

    @Test(arguments: [LoginItemState.on, .requiresApproval, .unavailable])
    func existingSystemStateIsRespectedEvenIfLaterDisabled(_ initial: LoginItemState) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var state = initial
        let access: LaunchAtLoginModel.Access = (
            read: { state }, write: { _ in Issue.record("Unexpected login change") }
        )
        let first = LaunchAtLoginModel(access)
        first.applyFirstLaunchDefault(in: defaults)
        #expect(first.state == initial)
        state = .off
        first.refresh()
        #expect(!first.on)
        LaunchAtLoginModel(access).applyFirstLaunchDefault(in: defaults)
    }

    @Test(arguments: [true, false])
    func upgradesAndTemporaryOnboardingOverridesLeaveLoginItemsAlone(_ completed: Bool) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = LaunchAtLoginModel((read: { .off }, write: { _ in Issue.record("Unexpected registration") }))
        if completed {
            AppPreferences.completeOnboarding(in: defaults)
        } else {
            defaults.set(false, forKey: AppPreferences.onboardingKey)
        }
        model.applyFirstLaunchDefault(in: defaults)
        #expect(!model.on && !defaults.bool(forKey: "openhoot.launchAtLoginInitialized"))
    }

    @Test func registrationFailureIsVisibleAndIsNotRetriedOnEveryLaunch() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        struct Refused: Error {}
        var attempts = 0
        var state = LoginItemState.off
        let access: LaunchAtLoginModel.Access = (
            read: { state },
            write: { _ in
                attempts += 1
                throw Refused()
            }
        )
        let model = LaunchAtLoginModel(access)
        model.applyFirstLaunchDefault(in: defaults)
        #expect(!model.on && model.failed)
        LaunchAtLoginModel(access).applyFirstLaunchDefault(in: defaults)
        #expect(attempts == 1)
        state = .on
        model.refresh()
        #expect(model.on && !model.failed)
    }

    @Test func theSwitchShowsWhatMacOSReportsAndARefusal() {
        var registered = false
        var refuse = false
        struct Refused: Error {}
        let model = LaunchAtLoginModel(
            (
                read: { registered ? .on : .off },
                write: {
                    if refuse { throw Refused() }
                    registered = $0
                }
            ))
        #expect(model.state == .off && !model.on)
        model.set(true)
        #expect(model.state == .on && model.on && !model.failed)
        refuse = true
        model.set(false)
        #expect(model.state == .on && model.failed, "macOS kept it on")
        refuse = false
        model.set(false)
        #expect(model.state == .off && !model.failed)
    }

    @Test func waitingForApprovalCountsAsOnAndSaysWhereToAllowIt() {
        let model = LaunchAtLoginModel((read: { .requiresApproval }, write: { _ in }))
        #expect(model.on)
        #expect(model.description.contains("Login Items") || model.description.contains("登录项"))
    }

    @Test func withoutAccessTheSwitchIsUnavailable() {
        let model = LaunchAtLoginModel()
        model.set(true)
        #expect(model.state == .unavailable && !model.on && !model.failed)
    }
}
