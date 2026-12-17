import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootExecution

final class SkydiveCodexActivityTests: XCTestCase {
    func testNativeProgressIgnoresCallIdentifiersAndDurationButDistinguishesResults() {
        let result = SkydiveCodexActivity(id: UUID(), tool: .shell, state: .returned)
        var body: [String: Any] = ["command": "inspect", "aggregatedOutput": "2", "id": "first"]
        let first = SkydiveCodexActivityTracker.signature(result, item: body)
        body["id"] = "next"
        body["durationMs"] = 5
        XCTAssertEqual(SkydiveCodexActivityTracker.signature(result, item: body), first)
        body["aggregatedOutput"] = "3"
        XCTAssertNotEqual(SkydiveCodexActivityTracker.signature(result, item: body), first)
        XCTAssertNil(
            SkydiveCodexActivityTracker.signature(.init(id: UUID(), tool: .shell, state: .started), item: body))
    }

    func testMatchingItemsAndOutputRedaction() throws {
        var tracker = SkydiveCodexActivityTracker()
        var shell: [String: Any] = ["id": "private-id", "type": "commandExecution", "command": "private-text"]
        let search = ["id": "other", "type": "webSearch", "query": "private-query"]
        let start = try XCTUnwrap(tracker.observe("item/started", item: shell))
        XCTAssertNil(tracker.observe("item/started", item: shell))
        let lookup = try XCTUnwrap(tracker.observe("item/started", item: search))
        XCTAssertNotEqual(start.id, lookup.id)
        shell["exitCode"] = 1
        shell["status"] = "completed"
        shell["aggregatedOutput"] = "private-output"
        let result = try XCTUnwrap(tracker.observe("item/completed", item: shell))
        XCTAssertEqual(result, .init(id: start.id, tool: .shell, state: .failed))
        XCTAssertEqual(
            tracker.observe("item/completed", item: search),
            .init(id: lookup.id, tool: .search, state: .returned))
        XCTAssertNil(tracker.observe("item/completed", item: shell))
        let data = try JSONEncoder().encode([start, lookup, result])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private"))
    }
}
