import Foundation
import XCTest

@testable import OpenHootConfiguration
@testable import OpenHootExecution

@MainActor
final class ExecutorEnvironmentTests: XCTestCase {
    func testAppDefaultsDoNotBecomeExecutorOverrides() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("openhoot-env-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let models = home.appendingPathComponent("shared-models")
        for port in [47601, 0] {
            let app = OpenHootEnvironment.appEnvironment(
                ["PATH": "/bin", "OPENHOOT_PARENT_PIPE": "1", "GH_TOKEN": "fixture"],
                home: home, modelHome: models, port: port)
            let config = try Configuration(environment: app)
            XCTAssertEqual(config.home.path, home.path)
            XCTAssertEqual(config.modelHome.path, models.path)
            XCTAssertEqual(config.port, port)
            XCTAssertEqual(
                AgentRunner.environment(config.environment),
                ["PATH": "/bin", "GH_TOKEN": "fixture"])
        }
    }

    func testExplicitOverridesSurviveExecutorFiltering() {
        let home = URL(fileURLWithPath: "/tmp/explicit-openhoot-home")
        let overrides = ["OPENHOOT_HOME": home.path, "OPENHOOT_PORT": "40001"]
        let app = OpenHootEnvironment.appEnvironment(overrides, home: home, port: 40001)
        XCTAssertEqual(AgentRunner.environment(app), overrides)
    }

    func testInheritedCredentialsNeverReachAgents() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let overrides = [
            "OPENHOOT_HOME": home.path, "OPENHOOT_PORT": "40001", "OPENHOOT_MODEL_HOME": home.path,
            "GH_TOKEN": "fixture", "SSH_AUTH_SOCK": "/tmp/fixture.sock", "PATH": "/bin",
        ]
        var inherited = overrides
        for prefix in ["OPENHOOT", "VOICE", "ISLAND"] {
            for name in ["GATEWAY_TOKEN", "AUTH_SESSION", "CONTROL_SYNC_SECRET", "CONNECTOR_RUN_TOKEN", "PARENT_PIPE"] {
                inherited["\(prefix)_\(name)"] = "fixture"
            }
        }
        let config = try Configuration(environment: inherited)
        XCTAssertEqual(AgentRunner.environment(config.environment), overrides)
    }

    func testAgentSubprocessCannotInheritReleaseCredentials() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let overrides = [
            "OPENHOOT_HOME": home.path, "OPENHOOT_MODEL_HOME": home.path, "OPENHOOT_PORT": "40001",
            "GH_TOKEN": "fixture", "GITHUB_TOKEN": "fixture", "SSH_AUTH_SOCK": "/tmp/fixture.sock",
        ]
        var inherited = overrides
        for key in [
            "OPENHOOT_SPARKLE_PRIVATE_KEY", "OPENHOOT_R2_ACCESS_KEY_ID", "OPENHOOT_R2_SECRET_ACCESS_KEY",
            "OPENHOOT_LARK_WEBHOOK_URL", "OPENHOOT_LARK_WEBHOOK_SECRET", "OPENHOOT_APPLE_CERTIFICATE_P12_BASE64",
            "OPENHOOT_APPLE_CERTIFICATE_PASSWORD", "OPENHOOT_APPLE_API_KEY_P8_BASE64", "OPENHOOT_APPLE_API_KEY_ID",
            "OPENHOOT_APPLE_API_ISSUER", "OPENHOOT_POSTHOG_PROJECT_740206_TOKEN", "CATCH_APPLE_CERTIFICATE_PASSWORD",
        ] {
            inherited[key] = "fixture"
        }
        try "OPENHOOT_NEW_SIGNING_TOKEN=fixture\n".write(
            to: home.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        let config = try Configuration(environment: inherited)
        XCTAssertNotNil(config.environment["OPENHOOT_NEW_SIGNING_TOKEN"])
        let runner = AgentRunner(config: config, policy: try ProductPolicy.load().execution)
        let launch = ExecutorLaunch(executable: "/bin/sh", node: nil, searchPath: "/usr/bin:/bin")
        let environment = runner.environment(for: launch)
        let process = AgentProcess(wrapper: coreHelperURL())
        let result = try await process.runToEnd(
            [launch.executable, "-c", "/usr/bin/env | /usr/bin/cut -d= -f1"], launch: launch,
            cwd: home, environment: environment, seconds: 3)
        XCTAssertEqual(result.status, 0)
        let names = Set(result.output.split(separator: "\n").map(String.init))
        XCTAssertTrue(names.isSuperset(of: overrides.keys))
        XCTAssertEqual(names.intersection(config.environment.keys), Set(overrides.keys))
    }

    func testOverridesArePreservedIndependentlyAndMarkersNeverEscape() {
        let home = URL(fileURLWithPath: "/tmp/default-openhoot-home")
        let explicitHome = OpenHootEnvironment.appEnvironment(
            ["OPENHOOT_HOME": home.path], home: home, port: 0)
        XCTAssertEqual(AgentRunner.environment(explicitHome), ["OPENHOOT_HOME": home.path])
        var explicitPort = OpenHootEnvironment.appEnvironment(
            ["OPENHOOT_PORT": "40001"], home: home, port: 40001)
        XCTAssertEqual(AgentRunner.environment(explicitPort), ["OPENHOOT_PORT": "40001"])
        // A later user override must not be removed just because the old marker is inherited.
        explicitPort["OPENHOOT_HOME"] = "/tmp/user-selected-home"
        XCTAssertEqual(
            AgentRunner.environment(explicitPort),
            ["OPENHOOT_HOME": "/tmp/user-selected-home", "OPENHOOT_PORT": "40001"])
    }
}
