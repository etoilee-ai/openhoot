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
