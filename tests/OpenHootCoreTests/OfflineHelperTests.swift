import Foundation
import XCTest

final class OfflineHelperTests: XCTestCase {
    func testAgentWrapperRejectsMissingCommand() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let helper = Process()
        helper.executableURL = coreHelperURL()
        helper.environment = ["OPENHOOT_HOME": home.path, "PATH": "/usr/bin:/bin"]
        helper.arguments = ["--run-agent"]
        helper.standardInput = FileHandle.nullDevice
        let stopped = expectation(description: "helper rejected an empty agent command")
        helper.terminationHandler = { _ in stopped.fulfill() }
        try helper.run()
        defer { if helper.isRunning { helper.terminate() } }
        wait(for: [stopped], timeout: 3)
        guard !helper.isRunning else { return }
        XCTAssertEqual(helper.terminationStatus, 64)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
    }
}
