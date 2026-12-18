import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

/// No windows, AX permission, MCP processes or external calls.
@MainActor
final class SkydiveWorldStateTests: XCTestCase {
    func testWakeOnlyTriggersAProbeAndNeverSuppliesAnAction() async {
        let signal = SkydiveWorldState.Signal()
        var probes = 0
        var notifications = 0
        signal.changed = { notifications += 1 }
        let elapsed = await signal.wait(until: .now + .milliseconds(500), subscribed: true) {
            probes += 1
            if probes == 1 {
                signal.wake()  // A notification arrived before the first probe completed.
                return .pending
            }
            if probes == 2 {
                Task { signal.wake() }
                return .pending
            }
            return .ready
        }
        XCTAssertEqual(probes, 3)
        XCTAssertTrue(elapsed != nil)
        XCTAssertEqual(notifications, 2)
        signal.changed = nil
        signal.wake()
        XCTAssertEqual(notifications, 2)
    }

    func testContinuouslyChangingLayoutCannotKeepTheWaitAliveOrAuthorizeAControl() async {
        let signal = SkydiveWorldState.Signal()
        var probes = 0
        let elapsed = await signal.wait(until: .now + .milliseconds(28), subscribed: true) {
            probes += 1
            signal.wake()
            return .pending
        }
        XCTAssertTrue(probes <= 4)
        XCTAssertTrue(elapsed == nil)
    }

    func testImmediateSuccessUnavailableAndExpiredWaitsAvoidPolling() async {
        let signal = SkydiveWorldState.Signal()
        var probes = 0
        let ready = await signal.wait(until: .now + .milliseconds(500), subscribed: false) {
            probes += 1
            return .ready
        }
        XCTAssertEqual(ready, 0)
        let unavailable = await signal.wait(until: .now + .milliseconds(500), subscribed: true) {
            probes += 1
            return .unavailable
        }
        let expired = await signal.wait(until: .now, subscribed: true) {
            probes += 1
            return .ready
        }
        XCTAssertTrue(unavailable == nil && expired == nil && probes == 2)
    }

    func testMissingNotificationsStillAllowAQuietControlToBecomeReady() async {
        let signal = SkydiveWorldState.Signal()
        var probes = 0
        let elapsed = await signal.wait(until: .now + .milliseconds(500), subscribed: false) {
            probes += 1
            return probes < 3 ? .pending : .ready
        }
        XCTAssertTrue(elapsed != nil && probes == 3)
    }

    func testDelayedEditorWakeCannotVerifyAnOldOrPopulatedEditor() async throws {
        let before = SkydivePlanPage(
            text: "before", controls: [.init(ref: "old", role: "textarea", label: "", states: ["focused", "empty"])],
            complete: true)
        let hint = try XCTUnwrap(SkydivePlanWait(editorRole: "", after: before, timeoutMilliseconds: 500))
        let signal = SkydiveWorldState.Signal()
        var probes = 0
        let elapsed = await signal.wait(until: .now + .milliseconds(500), subscribed: true) {
            probes += 1
            if probes == 1 { signal.wake() }
            return hint.matchesEditor(role: probes == 1 ? "textarea" : "textfield", label: "") ? .ready : .pending
        }
        XCTAssertEqual(probes, 2)
        XCTAssertNotNil(elapsed)
        XCTAssertNil(before.verifiedWait(hint, elapsed: elapsed))
        let occupied = SkydivePlanPage(
            text: "after", controls: [.init(ref: "new", role: "textfield", label: "", states: ["focused"])],
            complete: true)
        XCTAssertNil(occupied.verifiedWait(hint, elapsed: elapsed))
    }

    func testCancellationInvalidatesEvenAReadyControl() async {
        let signal = SkydiveWorldState.Signal()
        let task = Task {
            await signal.wait(until: .now + .milliseconds(500), subscribed: true) {
                withUnsafeCurrentTask { $0?.cancel() }
                return .ready
            }
        }
        let result = await task.value
        XCTAssertNil(result)
    }

    func testLearningNeedsAUniqueMatchingControlAndStateInTheFreshSnapshot() {
        let condition = SkydivePlanWait(role: "button", label: "Detail", state: "selected", timeoutMilliseconds: 500)
        typealias Control = SkydivePlanPage.Control
        func confirmed(_ controls: [Control], elapsed: Int? = 47) -> Int? {
            SkydivePlanPage(text: "", controls: controls, complete: true)
                .verifiedWait(condition, elapsed: elapsed)
        }
        let ready = Control(ref: "a", role: "button", label: "Detail", states: ["selected"])
        XCTAssertTrue(confirmed([ready]) == 47)
        XCTAssertTrue(confirmed([ready], elapsed: 0) == 0)
        XCTAssertTrue(confirmed([ready], elapsed: nil) == nil)
        XCTAssertTrue(confirmed([ready, ready]) == nil)
        XCTAssertTrue(confirmed([Control(ref: "b", role: "button", label: "Detail")]) == nil)
        XCTAssertTrue(confirmed([Control(ref: "b", role: "button", label: "Other", states: ["selected"])]) == nil)
        XCTAssertTrue(confirmed([Control(ref: "b", role: "row", label: "Detail", states: ["selected"])]) == nil)
        XCTAssertTrue(
            confirmed([Control(ref: "b", role: "button", label: "Detail", states: ["selected", "ambiguous"])]) == nil)
    }
}
