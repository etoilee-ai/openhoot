import Darwin
import Foundation
import XCTest

@testable import OpenHootConfiguration

final class RuntimeLeaseTests: XCTestCase {
    func testExclusiveLeaseAndCrashSafeStaleMetadata() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        var lease: RuntimeLease? = try RuntimeLease(home: home, name: "app")
        XCTAssertTrue(lease!.owner.isRunning)
        XCTAssertThrowsError(try RuntimeLease(home: home, name: "app")) { error in
            guard case RuntimeLease.Failure.busy(let owner) = error else {
                return XCTFail("Wrong error")
            }
            XCTAssertEqual(owner?.pid, getpid())
        }
        let core = try RuntimeLease(home: home, name: "core")
        XCTAssertThrowsError(try RuntimeLease.check(home: home, name: "core"))
        lease = nil
        try RuntimeLease.check(home: home, name: "app")
        // Old owner metadata remains but must never prevent acquiring a released kernel lock.
        let replacement = try RuntimeLease(home: home, name: "app")
        withExtendedLifetime((core, replacement)) {}
    }

    func testSymlinkCannotRedirectLeaseWrites() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".runtime")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = home.appendingPathComponent("preserve.txt")
        try Data("preserve".utf8).write(to: original)
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("app.lock"), withDestinationURL: original)
        XCTAssertThrowsError(try RuntimeLease(home: home, name: "app"))
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "preserve")
    }
}
