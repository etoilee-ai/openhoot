import Foundation
import XCTest

@testable import OpenHootConfiguration

final class OpenHootEnvironmentTests: XCTestCase {
    func testProcessOverridesUserFileAndDefaultHomeIsLocal() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try "OPENHOOT_PORT=40001\nOPENHOOT_MAX_EXECUTORS=2\n".write(
            to: home.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        let bundled = home.appendingPathComponent("bundle.env")
        try "OPENHOOT_PORT=40002\nOPENHOOT_MAX_EXECUTORS=4\n".write(
            to: bundled, atomically: true, encoding: .utf8)
        let config = try Configuration(
            environment: ["OPENHOOT_HOME": home.path, "OPENHOOT_PORT": "40000", "OPENROUTER_API_KEY": "fixture"])
        XCTAssertEqual(config.home.path, home.path)
        XCTAssertEqual(config.port, 40000)
        XCTAssertEqual(config.maxExecutors, 2)
        XCTAssertEqual(config.environment["OPENROUTER_API_KEY"], "fixture")
        XCTAssertEqual(
            OpenHootEnvironment.home(environment: [:], userHome: home),
            home.appendingPathComponent(".openhoot"))
    }
}
