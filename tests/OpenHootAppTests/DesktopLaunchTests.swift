import Foundation
import Testing

@testable import OpenHootConfiguration
@testable import OpenHootDesktop

struct DesktopLaunchTests {
    private let userHome = URL(fileURLWithPath: "/Users/fixture")
    private let app = URL(fileURLWithPath: "/work/one/output/OpenHoot.app")

    @Test func developmentUsesPerCheckoutHomesAndSystemAllocatedPorts() throws {
        let first = try DesktopLaunch(
            environment: [:], development: true, appURL: app, userHome: userHome)
        let second = try DesktopLaunch(
            environment: [:], development: true,
            appURL: URL(fileURLWithPath: "/work/two/output/OpenHoot.app"),
            userHome: userHome)
        #expect(first.home.path.hasPrefix("/Users/fixture/.openhoot-dev/"))
        #expect(first.home != second.home)
        #expect(first.port == 0 && second.port == 0)
        #expect(first.environment["OPENHOOT_APP_DEFAULT_HOME"] == first.home.path)
        #expect(first.environment["OPENHOOT_APP_DEFAULT_PORT"] == "0")
        #expect(
            try DesktopLaunch(environment: [:], development: true, appURL: app, userHome: userHome)
                .home == first.home)
    }

    /// A development App at a new path finds the speech models another one downloaded; shipping
    /// Apps and an explicit `OPENHOOT_HOME` keep them in their own home.
    @Test func developmentAppsShareTheDownloadedSpeechModels() throws {
        let shared = "/Users/fixture/.openhoot-dev"
        let first = try DesktopLaunch(
            environment: [:], development: true, appURL: app, userHome: userHome)
        let second = try DesktopLaunch(
            environment: [:], development: true,
            appURL: URL(fileURLWithPath: "/work/two/output/OpenHoot.app"), userHome: userHome)
        for launch in [first, second] {
            #expect(launch.environment["OPENHOOT_MODEL_HOME"] == shared)
            #expect(launch.environment["OPENHOOT_APP_DEFAULT_MODEL_HOME"] == shared)
            let home = URL(fileURLWithPath: launch.environment["OPENHOOT_HOME"]!)
            #expect(OpenHootEnvironment.modelHome(launch.environment, home: home).path == shared)
        }
        // Agents an App runs do not inherit its default.
        #expect(OpenHootEnvironment.withoutAppDefaults(first.environment)["OPENHOOT_MODEL_HOME"] == nil)
        let shipping = try DesktopLaunch(
            environment: [:], development: false, appURL: app, userHome: userHome)
        #expect(shipping.environment["OPENHOOT_MODEL_HOME"] == nil)
        let explicit = try DesktopLaunch(
            environment: ["OPENHOOT_HOME": "/tmp/openhoot-fixture"], development: true, appURL: app,
            userHome: userHome)
        #expect(explicit.environment["OPENHOOT_MODEL_HOME"] == nil)
        #expect(
            OpenHootEnvironment.modelHome(explicit.environment, home: explicit.home).path
                == "/tmp/openhoot-fixture")
        let chosen = try DesktopLaunch(
            environment: ["OPENHOOT_MODEL_HOME": "/tmp/models"], development: true, appURL: app,
            userHome: userHome)
        #expect(chosen.environment["OPENHOOT_MODEL_HOME"] == "/tmp/models")
        #expect(chosen.environment["OPENHOOT_APP_DEFAULT_MODEL_HOME"] == nil)
    }

    @Test func shippingDefaultsAndExplicitOverridesArePreserved() throws {
        let shipping = try DesktopLaunch(
            environment: [:], development: false, appURL: app, userHome: userHome)
        #expect(shipping.home.path == "/Users/fixture/.openhoot")
        #expect(shipping.port == 47601)
        #expect(shipping.environment["OPENHOOT_APP_DEFAULT_HOME"] == shipping.home.path)
        #expect(shipping.environment["OPENHOOT_APP_DEFAULT_PORT"] == "47601")
        let explicit = try DesktopLaunch(
            environment: ["OPENHOOT_HOME": "/tmp/openhoot-fixture", "OPENHOOT_PORT": "40001"],
            development: true, appURL: app, userHome: userHome)
        #expect(explicit.home.path == "/tmp/openhoot-fixture")
        #expect(explicit.port == 40001)
        #expect(explicit.environment["OPENHOOT_APP_DEFAULT_HOME"] == nil)
        #expect(explicit.environment["OPENHOOT_APP_DEFAULT_PORT"] == nil)
        let attached = try DesktopLaunch(
            environment: ["OPENHOOT_CORE_PORT": "40002", "OPENHOOT_PORT": "40001"],
            development: true, appURL: app, userHome: userHome)
        #expect(attached.port == 40002 && attached.attachOnly)
        #expect(attached.environment["OPENHOOT_PORT"] == "40001")
        #expect(attached.environment["OPENHOOT_APP_DEFAULT_PORT"] == nil)
    }

    @Test func invalidConfigurationFailsRatherThanUsingAnotherScope() {
        for environment in [
            ["OPENHOOT_PORT": "bad"], ["OPENHOOT_PORT": "65536"], ["OPENHOOT_CORE_PORT": "0"],
            ["OPENHOOT_HOME": ""],
        ] {
            #expect(throws: (any Error).self) {
                try DesktopLaunch(
                    environment: environment, development: true, appURL: app, userHome: userHome)
            }
        }
    }
}
