import Foundation
import XCTest

@testable import OpenHootContracts

final class PageDeltaTests: XCTestCase {
    func testDeltaUsesUTF8OffsetsAndRejectsMissingOrStaleBase() throws {
        let id = UUID()
        let first = ResultPage(
            taskID: "task", revision: 1, attempt: id, status: .running, html: "<main>武汉", error: nil
        )
        var delta = ResultPage(
            taskID: "task", revision: 1, attempt: id, status: .running, html: "🙂</main>", error: nil
        )
        delta.htmlOffset = first.html.utf8.count
        let decoded = try JSONDecoder().decode(ResultPage.self, from: JSONEncoder().encode(delta))
        let combined = try XCTUnwrap(decoded.resolving(after: first))
        XCTAssertEqual(combined.html, "<main>武汉🙂</main>")
        XCTAssertNil(combined.htmlOffset)
        XCTAssertEqual(decoded.resolving(after: combined), combined)
        XCTAssertNil(decoded.resolving(after: nil))
        let stale = ResultPage(
            taskID: "task", revision: 1, attempt: UUID(), status: .running, html: first.html,
            error: nil)
        XCTAssertNil(decoded.resolving(after: stale))
        delta.htmlOffset = 500
        XCTAssertNil(delta.resolving(after: first))
        XCTAssertEqual(first.resolving(after: combined), first)
    }
}
