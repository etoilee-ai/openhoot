import Foundation
import OpenHootPorts
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootDomain
@testable import OpenHootIntelligence
@testable import OpenHootPersistence
@testable import OpenHootSupport
@testable import OpenHootTransport

final class CancellationTests: XCTestCase {
    private struct Case: Decodable {
        let name: String
        let quote: String
        let speech: [String]?
        let unconfirmed: [String]?
        let previous: [String]?
        let paused: Bool?
        let allowed: Bool
    }

    @MainActor
    func testSharedCancellationEvidenceCases() throws {
        let rules = try ProductPolicy.load().cancellation
        let evidence = try CancellationEvidence(
            direct: rules.direct, excluded: rules.excluded,
            clauseBoundary: rules.clauseBoundary, closed: rules.closed)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let cases = try JSONDecoder().decode(
            [Case].self,
            from: Data(contentsOf: root.appendingPathComponent("tests/cancellation-cases.json")))
        for item in cases {
            let reason = evidence.rejection(
                quote: item.quote, speech: item.speech ?? [], unconfirmed: item.unconfirmed ?? [],
                paused: item.paused ?? false, previousQuotes: item.previous ?? [])
            XCTAssertEqual(reason == nil, item.allowed, item.name)
        }
    }

    @MainActor
    func testLateCancellationPreservesTerminalResult() throws {
        for status in ["done", "failed"] {
            let ledger = TaskLedger()
            _ = try ledger.apply(
                TaskUpdate([
                    "action": "create", "id": NSNull(), "key": "fixture", "origin": "user",
                    "kind": "note", "title": "Record decision",
                    "dispatchText": "Recording decision",
                    "instruction": "Record the decision", "quote": "Please record this decision",
                    "repo": NSNull(),
                ]))
            let id = try XCTUnwrap(ledger.tasks.first?.id)
            XCTAssertTrue(
                ledger.finish(id, revision: 1, status: status, text: "SUMMARY: Actual result"))
            let before = ledger.task(id)
            XCTAssertTrue(ledger.cancel(id).isEmpty)
            XCTAssertEqual(ledger.task(id)?.summary, before?.summary)
            XCTAssertEqual(ledger.task(id)?.detail, before?.detail)
            XCTAssertEqual(ledger.task(id)?.finishedAt, before?.finishedAt)
            XCTAssertEqual(ledger.task(id)?.status, status)
            XCTAssertEqual(ledger.task(id)?.revision, 1)
        }
    }
    @MainActor
    func testBlockedWithdrawalClearsBlockerAndPreventsLaterResumeWithoutCancellingAnExecutor()
        throws
    {
        let ledger = TaskLedger()
        let fields: [String: Any] = [
            "action": "create", "id": NSNull(), "key": "fixture", "origin": "user",
            "kind": "note", "title": "Record decision", "dispatchText": "Recording decision",
            "instruction": "Record the decision", "quote": "Please record this decision",
            "repo": NSNull(),
        ]
        _ = try ledger.apply(TaskUpdate(fields), at: 0)
        let id = try XCTUnwrap(ledger.tasks.first?.id)
        XCTAssertTrue(
            ledger.finish(id, revision: 1, status: "failed", text: "BLOCKED: Need a date", at: 1))
        var publishedStatus: String?
        ledger.onTask = { publishedStatus = $0.status }
        var withdrawal = fields
        withdrawal["action"] = "cancel"
        XCTAssertTrue(try ledger.apply(TaskUpdate(withdrawal), at: 2).isEmpty)
        XCTAssertEqual(ledger.task(id)?.status, "cancelled")
        XCTAssertNil(ledger.task(id)?.blocker)
        XCTAssertEqual(ledger.task(id)?.revision, 2)
        XCTAssertEqual(publishedStatus, "cancelled")
        for action in ["resume", "amend"] {
            var update = fields
            update["action"] = action
            update["id"] = id
            update["instruction"] = "Use Friday"
            XCTAssertTrue(try ledger.apply(TaskUpdate(update), at: 3).isEmpty)
        }
        XCTAssertFalse(
            ledger.finish(id, revision: 1, status: "done", text: "SUMMARY: Late result", at: 4))
        XCTAssertTrue(ledger.cancel(id, at: 5).isEmpty)
    }

}
