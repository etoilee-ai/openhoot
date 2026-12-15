import Foundation
import XCTest

@testable import OpenHootSupport

final class RequestJournalTests: XCTestCase {
    func testTracingRequiresExplicitOptInWhenDisabledByDefault() {
        for defaultValue in [false, true] {
            XCTAssertEqual(RequestTrace.enabled([:], defaultValue: defaultValue), defaultValue)
            XCTAssertTrue(RequestTrace.enabled(["OPENHOOT_TRACE_REQUESTS": "1"], defaultValue: defaultValue))
            for value in ["0", "", "invalid"] {
                XCTAssertFalse(RequestTrace.enabled(["OPENHOOT_TRACE_REQUESTS": value], defaultValue: defaultValue))
            }
        }
    }

    private func home() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-journal-\(UUID())")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    private func file(_ home: URL, run: String) throws -> URL {
        let folder = home.appendingPathComponent("runs/requests/\(run)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("events.jsonl")
    }

    private func line(_ index: Int, event: String = "cloud-model-request", payload: [String: Any] = [:]) throws -> Data
    {
        var data = try jsonData([
            "schemaVersion": 1, "eventID": "event-\(index)", "sequence": index,
            "at": 1_000 + index, "event": event, "payload": payload,
        ])
        data.append(10)
        return data
    }

    func testPagesAreBoundedAndAppendCursorDoesNotConsumePartialLines() async throws {
        let home = try home()
        let run = UUID().uuidString.lowercased()
        let reader = RequestJournal()
        let file = try file(home, run: run)
        var journal = Data()
        for n in 1...450 { journal.append(try line(n)) }
        try journal.write(to: file)
        let (status, page) = await reader.response(
            home: home, components: [run, "events"], query: [:])
        XCTAssertEqual(status, 200)
        let latest = try jsonObject(page)
        let events = try XCTUnwrap(latest["events"] as? [[String: Any]])
        XCTAssertEqual(events.count, 200)
        XCTAssertEqual(events.first?["sequence"] as? Int, 251)
        let (_, forwardPage) = await reader.response(
            home: home, components: [run, "events"], query: ["after": "0"])
        XCTAssertEqual(try jsonObject(forwardPage)["partialTail"] as? Bool, false)
        XCTAssertEqual(try jsonObject(forwardPage)["hasLater"] as? Bool, true)
        let cursor = try XCTUnwrap(latest["nextCursor"] as? Int)
        XCTAssertEqual(cursor, journal.count)
        let (_, earlier) = await reader.response(
            home: home, components: [run, "events"],
            query: ["before": String(latest["previousCursor"] as! Int)])
        let older = try XCTUnwrap(jsonObject(earlier)["events"] as? [[String: Any]])
        XCTAssertEqual(older.first?["sequence"] as? Int, 51)
        XCTAssertEqual(older.last?["sequence"] as? Int, 250)
        let extra = try line(451)
        journal.append(extra.dropLast())
        try journal.write(to: file)
        let (_, partial) = await reader.response(
            home: home, components: [run, "events"], query: ["after": String(cursor)])
        XCTAssertEqual(try jsonObject(partial)["nextCursor"] as? Int, cursor)
        XCTAssertEqual(try jsonObject(partial)["partialTail"] as? Bool, true)
        journal.append(10)
        try journal.write(to: file)
        let (_, completed) = await reader.response(
            home: home, components: [run, "events"], query: ["after": String(cursor)])
        XCTAssertEqual(
            (try jsonObject(completed)["events"] as? [[String: Any]])?.first?["sequence"] as? Int,
            451)
    }

    func testMetadataOmitsPayloadAndDetailReadsExactRecord() async throws {
        let home = try home()
        let run = UUID().uuidString.lowercased()
        let reader = RequestJournal()
        let file = try file(home, run: run)
        let payload: [String: Any] = [
            "requestID": "request-1", "captureID": "capture-1", "rawBody": "private transcript",
            "body": [
                "purpose": "detect", "messages": ["private input"], "model": "test-model",
                "usage": ["prompt_tokens": 23, "completion_tokens": 7, "cost": 0.05],
            ],
        ]
        try line(1, payload: payload).write(to: file)
        let (_, data) = await reader.response(home: home, components: [run, "events"], query: [:])
        let metadata = try XCTUnwrap(
            (jsonObject(data)["events"] as? [[String: Any]])?.first?["payload"] as? [String: Any])
        XCTAssertNil(metadata["rawBody"])
        XCTAssertNil(metadata["body"])
        XCTAssertEqual(metadata["purpose"] as? String, "detect")
        XCTAssertEqual(metadata["inputTokens"] as? Int, 23)
        XCTAssertEqual(metadata["costUsd"] as? Double, 0.05)
        XCTAssertEqual(metadata["inputPreview"] as? String, "private input")
        let (status, detail) = await reader.response(
            home: home, components: [run, "events", "0"], query: [:])
        XCTAssertEqual(status, 200)
        XCTAssertEqual(
            (try jsonObject(detail)["payload"] as? [String: Any])?["rawBody"] as? String,
            "private transcript")
        let (bad, _) = await reader.response(
            home: home, components: [run, "events", "1"], query: [:])
        XCTAssertEqual(bad, 400)
    }

    func testRunIndexPagesThroughEveryJournal() async throws {
        let home = try home()
        let reader = RequestJournal()
        for n in 1...103 {
            try line(n).write(to: file(home, run: UUID().uuidString.lowercased()))
        }
        let (_, first) = await reader.response(home: home, components: [], query: [:])
        let index = try jsonObject(first)
        let runs = try XCTUnwrap(index["runs"] as? [[String: Any]])
        XCTAssertEqual(runs.count, 100)
        XCTAssertEqual(index["total"] as? Int, 103)
        XCTAssertEqual(index["truncated"] as? Bool, true)
        let (_, second) = await reader.response(
            home: home, components: [], query: ["offset": "100"])
        let end = try jsonObject(second)
        let remaining = try XCTUnwrap(end["runs"] as? [[String: Any]])
        XCTAssertEqual(remaining.count, 3)
        XCTAssertEqual(end["truncated"] as? Bool, false)
        XCTAssertEqual(Set((runs + remaining).compactMap { $0["id"] as? String }).count, 103)
    }

    func testRejectedOutputHasPreviewAndExactRawEvidenceButNoTaskDecision() async throws {
        let home = try home()
        let run = UUID().uuidString.lowercased()
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(
                "fixtures/detector-truncated-response.json")
        let body = try jsonObject(Data(contentsOf: fixture))
        try line(1, payload: ["requestID": "synthetic", "body": body]).write(
            to: file(home, run: run))
        let reader = RequestJournal()
        let (_, page) = await reader.response(home: home, components: [run, "events"], query: [:])
        let meta = try XCTUnwrap(
            (jsonObject(page)["events"] as? [[String: Any]])?.first?["payload"] as? [String: Any])
        XCTAssertEqual(meta["state"] as? String, "failed")
        XCTAssertEqual(meta["reason"] as? String, "max_output_tokens")
        XCTAssertEqual(meta["outputMode"] as? String, "rejected")
        XCTAssertEqual(meta["costUsd"] as? Double, 0.0045)
        XCTAssertTrue((meta["outputPreview"] as? String)?.contains("Inspect the request.") == true)
        XCTAssertNil(meta["decision"])
        let (_, raw) = await reader.response(
            home: home, components: [run, "events", "0"], query: [:])
        let saved = try XCTUnwrap(
            (jsonObject(raw)["payload"] as? [String: Any])?["body"] as? [String: Any])
        XCTAssertEqual(try jsonData(saved), try jsonData(body))
    }

    func testRetainedSummaryCountsOnceAndShowsItsFinalOutput() async throws {
        let home = try home()
        let run = UUID().uuidString.lowercased()
        let reader = RequestJournal()
        let file = try file(home, run: run)
        var journal = try line(1, event: "meeting-summary-request", payload: ["requestID": "saved"])
        journal.append(
            try line(
                2, event: "meeting-summary-end",
                payload: ["requestID": "saved", "usage": ["cost": 0.125], "text": "## Decisions"]))
        try journal.write(to: file)

        let (_, cost) = await reader.response(home: home, components: [run, "cost"], query: [:])
        let total = try jsonObject(cost)
        XCTAssertEqual(total["calls"] as? Int, 1)
        XCTAssertEqual(total["pricedCalls"] as? Int, 1)
        XCTAssertEqual(total["knownCostUsd"] as? Double, 0.125)
        XCTAssertEqual(total["complete"] as? Bool, true)
        let (_, data) = await reader.response(home: home, components: [run, "events"], query: [:])
        let events = try XCTUnwrap(jsonObject(data)["events"] as? [[String: Any]])
        let summary = try XCTUnwrap(events.last?["payload"] as? [String: Any])
        XCTAssertEqual(summary["outputPreview"] as? String, "## Decisions")
        XCTAssertEqual(summary["outputMode"] as? String, "final")
        XCTAssertNil(summary["text"])
        XCTAssertEqual(try Data(contentsOf: file), journal)
    }

    func testCostScanIsIncrementalDeduplicatedAndPreservesUnknownUsage() async throws {
        let home = try home()
        let run = UUID().uuidString.lowercased()
        let reader = RequestJournal()
        let file = try file(home, run: run)
        var journal = Data()
        for n in 0..<240 {
            journal.append(
                try line(n, payload: ["requestID": "request-\(n % 120)", "costUsd": 0.01]))
        }
        journal.append(
            try line(241, payload: ["requestID": "unpriced", "prompt": "private content"]))
        try journal.write(to: file)
        let (_, first) = await reader.response(home: home, components: [run, "cost"], query: [:])
        XCTAssertEqual(try jsonObject(first)["hasMore"] as? Bool, true)
        XCTAssertEqual(try jsonObject(first)["complete"] as? Bool, false)
        let (_, second) = await reader.response(home: home, components: [run, "cost"], query: [:])
        let total = try jsonObject(second)
        XCTAssertEqual(total["knownCostUsd"] as? Double ?? -1, 1.2, accuracy: 0.000001)
        XCTAssertEqual(total["calls"] as? Int, 121)
        XCTAssertEqual(total["pricedCalls"] as? Int, 120)
        XCTAssertEqual(total["complete"] as? Bool, true)
        XCTAssertFalse(String(decoding: second, as: UTF8.self).contains("private content"))
        journal.append(try line(242, payload: ["requestID": "unpriced", "costUsd": 0.2]))
        try journal.write(to: file)
        let (_, appended) = await reader.response(
            home: home, components: [run, "cost"], query: [:])
        XCTAssertEqual(
            try jsonObject(appended)["knownCostUsd"] as? Double ?? -1, 1.4, accuracy: 0.000001)
        XCTAssertEqual(try jsonObject(appended)["pricedCalls"] as? Int, 121)
        try line(1, payload: ["requestID": "new", "costUsd": 0.3]).write(to: file, options: .atomic)
        let (_, replaced) = await reader.response(
            home: home, components: [run, "cost"], query: [:])
        XCTAssertEqual(try jsonObject(replaced)["knownCostUsd"] as? Double, 0.3)
        let partial = try line(2, payload: ["requestID": "partial", "costUsd": 0.4])
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: partial.dropLast())
        let (_, tail) = await reader.response(home: home, components: [run, "cost"], query: [:])
        XCTAssertEqual(try jsonObject(tail)["complete"] as? Bool, false)
        XCTAssertEqual(try jsonObject(tail)["hasMore"] as? Bool, false)
        try handle.write(contentsOf: Data([10]))
        try handle.close()
        let (_, finished) = await reader.response(
            home: home, components: [run, "cost"], query: [:])
        XCTAssertEqual(
            try jsonObject(finished)["knownCostUsd"] as? Double ?? -1, 0.7, accuracy: 0.000001)
        XCTAssertEqual(try jsonObject(finished)["complete"] as? Bool, true)
    }

    func testWindowBoundaryContinuesCostScanningAndRecentScansSurviveEviction() async throws {
        let home = try home()
        let run = "00000000-0000-0000-0000-000000000001"
        let reader = RequestJournal()
        var journal = Data()
        for n in 1...3 {
            journal.append(
                try line(
                    n,
                    payload: [
                        "requestID": "large-\(n)", "costUsd": Double(n) / 100,
                        "prompt": String(repeating: "x", count: 900_000),
                    ]))
        }
        try journal.write(to: file(home, run: run))
        let (_, firstPage) = await reader.response(
            home: home, components: [run, "events"], query: ["after": "0"])
        XCTAssertEqual((try jsonObject(firstPage)["events"] as? [Any])?.count, 2)
        XCTAssertEqual(try jsonObject(firstPage)["partialTail"] as? Bool, false)
        let (_, firstCost) = await reader.response(
            home: home, components: [run, "cost"], query: [:])
        XCTAssertEqual(try jsonObject(firstCost)["hasMore"] as? Bool, true)
        for n in 1...63 {
            let id = UUID().uuidString.lowercased()
            try line(n).write(to: file(home, run: id))
            _ = await reader.response(home: home, components: [id, "cost"], query: [:])
        }
        let (_, complete) = await reader.response(
            home: home, components: [run, "cost"], query: [:])
        XCTAssertEqual(
            try jsonObject(complete)["knownCostUsd"] as? Double ?? -1, 0.06, accuracy: 0.000001)
        XCTAssertEqual(try jsonObject(complete)["complete"] as? Bool, true)
        let overflow = UUID().uuidString.lowercased()
        try line(65).write(to: file(home, run: overflow))
        _ = await reader.response(home: home, components: [overflow, "cost"], query: [:])
        let (_, retained) = await reader.response(
            home: home, components: [run, "cost"], query: [:])
        XCTAssertEqual(try jsonObject(retained)["complete"] as? Bool, true)
        XCTAssertEqual(
            try jsonObject(retained)["knownCostUsd"] as? Double ?? -1, 0.06, accuracy: 0.000001)
    }

    func testOutputPreviewsIncludeModelTextToolCallsSummaryAndResponseStream() async throws {
        let home = try home()
        let run = UUID().uuidString.lowercased()
        let reader = RequestJournal()
        let samples: [(String, [String: Any], String, String)] = [
            (
                "cloud-model-response",
                ["body": ["choices": [["message": ["content": "model answer"]]]]], "model answer",
                "final"
            ),
            (
                "cloud-model-response",
                [
                    "body": [
                        "choices": [
                            [
                                "message": [
                                    "content": NSNull(),
                                    "tool_calls": [
                                        ["function": ["arguments": "{\"mode\":\"summary\"}"]]
                                    ],
                                ]
                            ]
                        ]
                    ]
                ], "{\"mode\":\"summary\"}", "final"
            ),
            (
                "connector-tool-call", ["toolInput": "search repository", "toolOutput": #"{"issues":[17]}"#],
                #"{"issues":[17]}"#, "final"
            ),
            ("intent-response", ["text": "## Decisions"], "## Decisions", "final"),
            (
                "cloud-model-response",
                [
                    "body": [
                        "choices": [
                            [
                                "message": [
                                    "content": "Routing result",
                                    "tool_calls": [
                                        ["function": ["arguments": "{\"mode\":\"summary\"}"]]
                                    ],
                                ]
                            ]
                        ]
                    ]
                ], "Routing result\n{\"mode\":\"summary\"}", "final"
            ),
            (
                "result-page-response-line",
                ["rawBody": "data: {\"choices\":[{\"delta\":{\"content\":\"part\"}}]}"], "part",
                "delta"
            ),
            (
                "result-page-response-event",
                [
                    "body": [
                        "type": "response.completed",
                        "response": [
                            "output": [
                                [
                                    "content": [
                                        ["type": "output_text", "text": "<html>safe text</html>"]
                                    ]
                                ]
                            ]
                        ],
                    ]
                ], "<html>safe text</html>", "final"
            ),
            (
                "result-page-response-event",
                ["body": ["type": "response.output_text.delta", "delta": "<div>"]], "<div>", "delta"
            ),
        ]
        var data = Data()
        for (index, sample) in samples.enumerated() {
            data.append(
                try jsonData(["eventID": "output-\(index)", "event": sample.0, "payload": sample.1])
            )
            data.append(10)
        }
        try data.write(to: file(home, run: run))
        let (_, page) = await reader.response(home: home, components: [run, "events"], query: [:])
        let rows = try XCTUnwrap(jsonObject(page)["events"] as? [[String: Any]])
        XCTAssertEqual(rows.count, samples.count)
        for (row, sample) in zip(rows, samples) {
            let payload = try XCTUnwrap(row["payload"] as? [String: Any])
            XCTAssertEqual(payload["outputPreview"] as? String, sample.2)
            XCTAssertEqual(payload["outputMode"] as? String, sample.3)
            XCTAssertNil(payload["body"])
        }
    }

    func testDecisionsAreStructuredEvenWhenTheOutputPreviewIsTruncated() async throws {
        let home = try home()
        let run = UUID().uuidString.lowercased()
        let reader = RequestJournal()
        let output = String(
            decoding: try jsonData([
                "updates": [
                    [
                        "action": "create", "title": "Check weather", "kind": "research",
                        "instruction": String(repeating: "Long requested context. ", count: 100),
                    ]
                ]
            ]), as: UTF8.self)
        let bodies: [[String: Any]] = [
            ["choices": [["message": ["content": "{\"updates\":[]}"]]]],
            ["choices": [["message": ["content": output]]]],
            [
                "choices": [
                    [
                        "message": [
                            "tool_calls": [
                                [
                                    "function": [
                                        "name": "show_task_text",
                                        "arguments": "{\"taskID\":\"task\",\"revision\":1}",
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ],
        ]
        var journal = Data()
        for (index, body) in bodies.enumerated() {
            journal.append(try line(index, payload: ["body": body]))
        }
        try journal.write(to: file(home, run: run))
        let (_, page) = await reader.response(home: home, components: [run, "events"], query: [:])
        let rows = try XCTUnwrap(jsonObject(page)["events"] as? [[String: Any]])
        let payloads = rows.compactMap { $0["payload"] as? [String: Any] }
        let empty = try XCTUnwrap(payloads[0]["decision"] as? [String: Any])
        XCTAssertEqual((empty["updates"] as? [Any])?.count, 0)
        let created = try XCTUnwrap(payloads[1]["decision"] as? [String: Any])
        let update = try XCTUnwrap((created["updates"] as? [[String: Any]])?.first)
        XCTAssertEqual(update["action"] as? String, "create")
        XCTAssertEqual(update["title"] as? String, "Check weather")
        XCTAssertNil(update["instruction"])
        XCTAssertEqual(payloads[1]["outputTruncated"] as? Bool, true)
        XCTAssertEqual((payloads[2]["decision"] as? [String: Any])?["mode"] as? String, "text")
    }

    func testMalformedAndOversizedEvidenceIsExplicitAndOriginalsStayIntact() async throws {
        let home = try home()
        let run = UUID().uuidString.lowercased()
        let reader = RequestJournal()
        let file = try file(home, run: run)
        let huge = try line(1, payload: ["rawBody": String(repeating: "x", count: 9 * 1024 * 1024)])
        var journal = huge
        journal.append(Data("not json\n".utf8))
        journal.append(try line(2))
        try journal.write(to: file)
        let (_, page) = await reader.response(home: home, components: [run, "events"], query: [:])
        let value = try jsonObject(page)
        XCTAssertEqual(value["bounded"] as? Bool, true)
        XCTAssertEqual(value["malformedLines"] as? Int, 1)
        XCTAssertEqual((value["events"] as? [[String: Any]])?.count, 1)
        let (oversized, _) = await reader.response(
            home: home, components: [run, "events", "0"], query: [:])
        XCTAssertEqual(oversized, 413)
        XCTAssertEqual(try Data(contentsOf: file), journal)
    }

    func testMissingRunsAndPathConfinement() async throws {
        let home = try home()
        let run = UUID().uuidString.lowercased()
        let reader = RequestJournal()
        let (_, empty) = await reader.response(home: home, components: [], query: [:])
        XCTAssertEqual((try jsonObject(empty)["runs"] as? [Any])?.count, 0)
        let outside = home.appendingPathComponent("unrelated.jsonl")
        try line(1).write(to: outside)
        let file = try file(home, run: run)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        let (denied, _) = await reader.response(
            home: home, components: [run, "events"], query: [:])
        XCTAssertEqual(denied, 404)
        let (traversal, _) = await reader.response(
            home: home, components: ["../unrelated", "events"], query: [:])
        XCTAssertEqual(traversal, 400)
        let (_, list) = await reader.response(home: home, components: [], query: [:])
        XCTAssertEqual((try jsonObject(list)["runs"] as? [Any])?.count, 0)
        XCTAssertEqual(try Data(contentsOf: outside), try line(1))
    }

    func testCaptureContextIsRecordedWithoutChangingPayloadOrOptOut() async throws {
        let home = try home()
        let token = UUID().uuidString
        let environment = ["OPENHOOT_TEST_API_KEY": token]
        RequestTrace.$captureID.withValue("capture-context") {
            RequestTrace.$taskID.withValue("task-context") {
                RequestTrace.$taskRevision.withValue(4) {
                    RequestTrace.record(
                        home: home, environment: environment, name: "test",
                        payload: ["requestID": "r", "body": token])
                }
            }
        }
        let reader = RequestJournal()
        let (_, detail) = await reader.response(
            home: home, components: [RequestTrace.runID, "events", "0"], query: [:])
        let payload = try XCTUnwrap(jsonObject(detail)["payload"] as? [String: Any])
        XCTAssertEqual(payload["captureID"] as? String, "capture-context")
        XCTAssertEqual(payload["taskID"] as? String, "task-context")
        XCTAssertEqual(payload["revision"] as? Int, 4)
        XCTAssertEqual(payload["body"] as? String, "[redacted]")
        let disabled = try self.home()
        RequestTrace.record(
            home: disabled, environment: ["OPENHOOT_TRACE_REQUESTS": "0"], name: "test", payload: [:])
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: disabled.appendingPathComponent("runs").path))
    }

    private func recordedRawBody(_ rawBody: String, event: String, home: URL) throws -> String {
        let environment = ["FIXTURE_TOKEN": "123", "FIXTURE_API_KEY": "p7"]
        let path = try XCTUnwrap(
            RequestTrace.write(
                home: home, environment: environment, name: event, payload: ["rawBody": rawBody]))
        let snapshot = try jsonObject(Data(contentsOf: URL(fileURLWithPath: path)))
        let raw = try XCTUnwrap(snapshot["rawBody"] as? String)
        let journal = home.appendingPathComponent("runs/requests/\(RequestTrace.runID)/events.jsonl")
        let last = try XCTUnwrap(String(contentsOf: journal, encoding: .utf8).split(separator: "\n").last)
        let payload = try XCTUnwrap(jsonObject(Data(last.utf8))["payload"] as? [String: Any])
        XCTAssertEqual(payload["rawBody"] as? String, raw)
        return raw
    }

    func testRawProtocolMessagesRedactUsingDecodedStringBoundaries() throws {
        let home = try home()
        let frame =
            #" { "text":"line\n123\tp7\r\u0031\u0032\u0033\u0020word123 /p7_file 91234 literal\\n123", "args":"{\"q\":\"line\\n123\"}", "count":123 }"#
        let events = [("claude-receive", ""), ("codex-receive", ""), ("result-page-response-line", "data: ")]
        for (event, prefix) in events {
            let raw = try recordedRawBody(prefix + frame, event: event, home: home)
            XCTAssertTrue(raw.hasPrefix(prefix))
            let body = try jsonObject(Data(raw.dropFirst(prefix.count).utf8))
            XCTAssertEqual(
                body["text"] as? String,
                "line\n[redacted]\t[redacted]\r[redacted] word123 /p7_file 91234 literal\\n123")
            let arguments = try XCTUnwrap(body["args"] as? String)
            XCTAssertEqual(try jsonObject(Data(arguments.utf8))["q"] as? String, "line\n[redacted]")
            XCTAssertEqual(body["count"] as? Int, 123)
        }
        let unchanged = #" { "path" : "\/tmp\/p7_file", "count" : 91234 } "#
        XCTAssertEqual(try recordedRawBody(unchanged, event: "codex-receive", home: home), unchanged)
    }

    func testTruncatedRawFrameRetainsItsStructureAroundRedactedFields() throws {
        let home = try home()
        let frame = #"{ "path" : "\/tmp\/p7_file", "\u0031\u0032\u0033": "ok", "error": "line\tp7\n123"#
        let expected = #"{ "path" : "\/tmp\/p7_file", "[redacted]": "ok", "error": "line\t[redacted]\n[redacted]"#
        XCTAssertEqual(try recordedRawBody(frame, event: "claude-receive", home: home), expected)
        let plain = #"[error] C:\work\p7_file, code 123"#
        XCTAssertEqual(
            try recordedRawBody(plain, event: "codex-receive", home: home),
            #"[error] C:\work\p7_file, code [redacted]"#)
    }
}
