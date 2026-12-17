import Foundation
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceWindowEvidenceTests: XCTestCase {
    private let app = RunningApp(pid: 42, name: "Browser", bundleID: "org.example.Browser")
    private let frame = CGRect(x: 219, y: -1050, width: 1728, height: 994)

    func testOnlyNewVisibleEvidenceReleasesTheRead() {
        let initial = VoiceControlReceipt(call: "one")
        initial.unresolved(app: app, frame: frame, document: "page", title: "Title")
        XCTAssertTrue(initial.needsRead(after: nil))
        initial.publish([.init(ref: "e1", kind: "button", label: "Open")])
        XCTAssertFalse(initial.needsRead(after: nil))

        let next = VoiceControlReceipt(call: "two")
        next.unresolved(app: app, frame: frame, document: "page", title: "Title")
        next.publish([.init(ref: "e23", kind: "button", label: "Open")])
        XCTAssertTrue(next.needsRead(after: initial))
        next.publish([.init(ref: "e32", kind: "button", label: "Open", states: ["selected"])])
        XCTAssertFalse(next.needsRead(after: initial))
        next.publish([.init(ref: "e44", kind: "button", label: "Close")])
        XCTAssertFalse(next.needsRead(after: initial))

        next.prepareRead()
        XCTAssertFalse(next.hasControls)
        XCTAssertNil(next.unresolvedApp)
        XCTAssertFalse(next.needsRead(after: initial))
    }

    func testRetryCannotMoveToAnotherWindowOrDocument() throws {
        let receipt = VoiceControlReceipt(call: "one")
        receipt.unresolved(app: app, frame: frame, document: "page", title: "Title")
        receipt.prepareRead()
        try receipt.checkWindow(app: app, frame: frame, document: "page", title: "Title")

        let other = RunningApp(pid: 43, name: app.name, bundleID: app.bundleID)
        XCTAssertThrowsError(try receipt.checkWindow(app: other, frame: frame, document: "page", title: "Title"))
        XCTAssertThrowsError(try receipt.checkWindow(app: app, frame: frame, document: "other", title: "Title"))
        XCTAssertThrowsError(try receipt.checkWindow(app: app, frame: frame, document: "page", title: "Other"))
        XCTAssertThrowsError(try receipt.checkWindow(app: app, frame: .zero, document: "page", title: "Title"))
    }
}
