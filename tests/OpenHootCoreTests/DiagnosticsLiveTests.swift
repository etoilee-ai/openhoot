import Foundation
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootSupport

final class DiagnosticsLiveTests: XCTestCase {
    @MainActor
    func testLongPollWaitsForChangeAndObservesJournalWithoutAppConnection() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-live-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = ["OPENHOOT_HOME": home.path]
        let core = try CoreEngine(
            config: Configuration(environment: environment))
        let (status, data, _) = await core.request(
            method: "GET", path: "/api/diagnostics/live", body: Data())
        XCTAssertEqual(status, 200)
        let cursor = try XCTUnwrap(jsonObject(data)["updateCursor"] as? String)
        var finished = false
        let pending = Task { @MainActor in
            let result = await core.request(
                method: "GET", path: "/api/diagnostics/live?after=\(cursor)", body: Data())
            finished = true
            return result
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(
            finished,
            "An unchanged snapshot must wait instead of repeatedly encoding the transcript")
        RequestTrace.record(
            home: home, environment: environment, name: "cloud-model-response",
            payload: ["requestID": "offline-response"])
        let (nextStatus, nextData, _) = await pending.value
        XCTAssertEqual(nextStatus, 200)
        let next = try jsonObject(nextData)
        XCTAssertNotEqual(next["updateCursor"] as? String, cursor)
        XCTAssertEqual((next["runtime"] as? [String: Any])?["clients"] as? Int, 0)
        for query in [
            "after=", "after=a&after=b", "unknown=1", "after=%2Ftmp",
            "after=\(String(repeating: "a", count: 161))",
        ] {
            let (bad, _, _) = await core.request(
                method: "GET", path: "/api/diagnostics/live?\(query)", body: Data())
            XCTAssertEqual(bad, 400)
        }
        await core.shutdown()
    }
}
