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

    func testPreviewsUseOnlyMatchingCommandAndQueryFields() throws {
        var tracker = SkydiveCodexActivityTracker()
        var shell = [
            "id": "a", "type": "commandExecution", "command": "/bin/zsh -lc 'git status --short'",
            "query": "unrelated", "aggregatedOutput": "unrelated", "cwd": "unrelated",
        ]
        let start = try XCTUnwrap(tracker.observe("item/started", item: shell))
        let command = try XCTUnwrap(start.arguments)
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: Data(command.utf8)),
            [
                "command": "git status --short"
            ])
        shell["command"] = nil
        let end = try XCTUnwrap(tracker.observe("item/completed", item: shell))
        XCTAssertEqual(end.id, start.id)
        XCTAssertNil(end.arguments)
        var search = ["id": "b", "type": "webSearch", "command": "unrelated"]
        XCTAssertNil(try XCTUnwrap(tracker.observe("item/started", item: search)).arguments)
        search["query"] = "查询本地天气"
        let query = try XCTUnwrap(tracker.observe("item/completed", item: search)?.arguments)
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: Data(query.utf8)),
            [
                "query": "查询本地天气"
            ])
    }

    func testNeverPreviewShellSecretsOrComplexScripts() throws {
        let commands = [
            "curl -u user:leak https://example.org", "curl -H 'Authorization: Bearer leak' https://example.org",
            "API_KEY=leak pwd", "git -c http.extraHeader=leak status", "echo leak | sudo -S true",
            "/bin/zsh -lc 'ls; echo leak'", "ls -l\\ncat leak", "cat sk-proj-leak12345", "git log --password leak",
            "security find-generic-password -w -s leak", "sshpass -p leak ssh server", "mysql -pleak",
        ]
        for command in commands {
            var tracker = SkydiveCodexActivityTracker()
            let item = ["id": "a", "type": "commandExecution", "command": command]
            XCTAssertNil(try XCTUnwrap(tracker.observe("item/started", item: item)).arguments)
            XCTAssertNil(try XCTUnwrap(tracker.observe("item/completed", item: item)).arguments)
        }
        var tracker = SkydiveCodexActivityTracker()
        let item = ["id": "b", "type": "webSearch", "query": "https://example.org/?key=leak"]
        XCTAssertNil(try XCTUnwrap(tracker.observe("item/started", item: item)).arguments)
    }

    func testOlderActivityDecodesWithoutArguments() throws {
        let old = #"{"id":"00000000-0000-0000-0000-000000000000","state":"returned","tool":"Shell"}"#
        XCTAssertNil(try JSONDecoder().decode(SkydiveCodexActivity.self, from: Data(old.utf8)).arguments)
    }
}
