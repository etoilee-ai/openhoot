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

@MainActor
final class RuntimeDiagnosticsTests: XCTestCase {

    func testExecutionEvidenceKeepsTheOriginRequestAndRevisionThroughCompletion() throws {
        let ledger = TaskLedger()
        _ = try ledger.apply(
            .init(
                action: "create", id: nil, key: "decision", origin: "user", kind: "note",
                title: "Decision", dispatchText: "Recording", instruction: "Record decision",
                quote: "Record decision", repo: nil))
        let task = try XCTUnwrap(ledger.tasks.first)
        let diagnostics = RuntimeDiagnostics()
        let request = UUID()
        var evidence: [[String: Any]] = []
        diagnostics.onExecution = { evidence.append($0) }
        diagnostics.queued(
            task,
            timing: .init(
                requestID: UUID(), transcriptAt: 1, requestedAt: 2, providerRequestID: request))
        diagnostics.started(task)
        diagnostics.finished(task, state: "done")
        XCTAssertEqual(
            evidence.compactMap { $0["state"] as? String }, ["queued", "running", "done"])
        for row in evidence {
            XCTAssertEqual(row["requestId"] as? String, request.uuidString)
            XCTAssertEqual(row["taskId"] as? String, task.id)
            XCTAssertEqual(row["revision"] as? Int, task.revision)
        }
        XCTAssertNotNil(evidence.last?["startedAt"])
        XCTAssertNotNil(evidence.last?["finishedAt"])
    }

    func testMetricsDistinguishMissingUsageAndReportedCachedTokens() throws {
        let details: [String: Any] = ["inputTokens": 100.0, "cachedInputTokens": 80.0]
        let diagnostics = RuntimeDiagnostics()
        var measured = details
        measured.merge(["state": "answered", "costUsd": 0.01, "responseMs": 120.0, "sentAt": 1.0]) {
            _, value in value
        }
        let metrics = diagnostics.metrics(attempts: [
            measured, ["state": "failed", "responseMs": 200.0, "sentAt": 1.0], ["state": "skipped"],
        ])
        XCTAssertEqual(metrics["cacheHitRatio"] as? Double, 0.8)
        XCTAssertEqual(metrics["responseMedianMs"] as? Double, 160)
        XCTAssertEqual(metrics["unknownCostAttempts"] as? Int, 1)
        XCTAssertEqual(metrics["skippedAttempts"] as? Int, 1)
        XCTAssertEqual(metrics["cacheUnknown"] as? Int, 1)
        XCTAssertTrue(diagnostics.metrics(attempts: [])["responseMedianMs"] is NSNull)
    }
}
