import Foundation
import XCTest

@testable import OpenHootDomain

/// `tests/task-result-cases.json` is shared with the App's copy tests: these cases pin how the core
/// splits an executor's answer, and the App tests check that copying rebuilds the same answer.
final class TaskResultCasesTests: XCTestCase {
    private struct Case: Decodable {
        let name: String
        let status: String
        let text: String
        let taskStatus: String
        let summary: String
        let detail: String
    }

    @MainActor
    func testSharedCasesMatchTheLedgerSplit() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
        let cases = try JSONDecoder().decode(
            [Case].self,
            from: Data(contentsOf: root.appendingPathComponent("task-result-cases.json")))
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let result = TaskLedger.result(status: item.status, text: item.text)
            XCTAssertEqual(result.status, item.taskStatus, item.name)
            XCTAssertEqual(result.summary, item.summary, item.name)
            XCTAssertEqual(result.detail, item.detail, item.name)
        }
    }
}
