import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

final class SkydiveExperienceTests: XCTestCase {
    private let now = ContinuousClock.Instant.now
    private let source = SkydiveScreenContext(
        id: UUID(), app: "PrivateApp", bundle: "test.private", title: "PrivateDocument",
        focus: "text_field PrivatePlaceholder", controls: ["PrivateButton"])
    private let snapshot = SkydiveAction(target: "desktop_snapshot")
    private let find = SkydiveAction(target: "desktop_find")
    private let click = SkydiveAction(
        target: "desktop_click", arguments: Data(#"{"ref_id":"@secret:e5","text":"PrivateText"}"#.utf8))
    private let controls = SkydiveOutcome.verified(
        "@secret:e5 button PrivateAction [xy 30,81]\n@secret:e1 row PrivatePerson\n@secret:e2 button PrivateOther")

    func testCompactHintsUseRoleAndAppWithoutNamesValuesTargetsOrCoordinates() {
        var memory = SkydiveExperience()
        memory.record(snapshot, result: controls, before: source, after: source)
        let similar = SkydiveScreenContext(
            id: UUID(), app: "Localized", bundle: source.bundle, title: "Another document", focus: "textfield")
        XCTAssertEqual(
            memory.hints(for: similar),
            "Historical observations in this app with textfield focus. desktop_snapshot returned button, row.")
        XCTAssertNil(memory.hints(for: .init(id: UUID(), app: source.app, bundle: "test.other", focus: source.focus)))
        XCTAssertNil(memory.hints(for: .init(id: UUID(), app: "test.private", focus: source.focus)))
        XCTAssertNil(memory.hints(for: .init(id: UUID(), app: source.app, bundle: source.bundle, focus: "button")))
        XCTAssertNil(memory.hints(for: .init(id: UUID(), app: source.app, bundle: source.bundle)))
        XCTAssertNil(memory.hints(for: nil))
        memory.clear()
        XCTAssertNil(memory.hints(for: source))
    }

    func testRecurringRolesRankAheadOfRecentOnesAndContextStaysSmall() {
        var memory = SkydiveExperience()
        memory.record(snapshot, result: controls, before: source, after: source)
        let more = SkydiveOutcome.verified("@new:e3 link A\n@new:e2 tab B\n@new:e1 row C\n@new:e4 slider D")
        memory.record(snapshot, result: more, before: source, after: source)
        XCTAssertEqual(
            memory.hints(for: source),
            "Historical observations in this app with textfield focus. desktop_snapshot returned row, link, tab, slider."
        )
    }

    func testOnlyObservedRoleTransitionsOnVerifiedInputCanTeachAChange() {
        let next = SkydiveScreenContext(
            id: UUID(), app: source.app, bundle: source.bundle, title: source.title, focus: "search_field Private")
        var memory = SkydiveExperience()
        for result: SkydiveOutcome in [
            .delivered("ok"), .focusOnly("ok"), .uncertain("ok"), .screenshot(Data()),
        ] {
            memory.record(click, result: result, before: source, after: next)
        }
        memory.record(click, result: .verified("delivery only"), before: source, after: source)
        XCTAssertNil(memory.hints(for: source))
        memory.record(click, result: .verified("private"), before: source, after: next)
        XCTAssertEqual(
            memory.hints(for: source),
            "Historical observations in this app with textfield focus. desktop_click was followed by focus on searchfield."
        )
        XCTAssertNil(memory.hints(for: next))
    }

    func testFailuresDiscountOnlyTheMatchingToolAndOldEvidenceExpiresIndependently() {
        var memory = SkydiveExperience()
        memory.record(find, result: controls, before: source, after: source, now: now)
        memory.record(snapshot, result: controls, before: source, after: source, now: now)
        memory.record(find, result: .retryableObservation("miss"), before: source, after: source, now: now)
        XCTAssertFalse(memory.hints(for: source, now: now)?.contains("desktop_find") ?? true)
        XCTAssertTrue(memory.hints(for: source, now: now)?.contains("desktop_snapshot") == true)
        memory.record(snapshot, result: .blocked("unavailable"), before: source, after: source, now: now)
        XCTAssertNil(memory.hints(for: source, now: now))
        let later = now + .seconds(299)
        memory.record(find, result: .verified("@second:e1 tab Demo"), before: source, after: source, now: later)
        XCTAssertTrue(
            memory.hints(for: source, now: now + .seconds(300))?.hasSuffix("desktop_find returned tab.") == true)
        XCTAssertNil(memory.hints(for: source, now: later + .seconds(300)))
    }

    func testMissingStaleForeignOrUntrustedEvidenceNeverBecomesAdvice() {
        var memory = SkydiveExperience()
        let changed = SkydiveScreenContext(
            id: UUID(), app: source.app, bundle: source.bundle, title: source.title, focus: source.focus)
        memory.record(find, result: controls, before: source, after: changed)
        memory.record(find, result: controls, before: source, after: nil)
        memory.record(find, result: .verified("Matches 0"), before: source, after: source)
        memory.record(snapshot, result: .verified("@abc:e3 PrivateRole Private"), before: source, after: source)
        memory.record(snapshot, result: .verified("@bad button Pretend"), before: source, after: source)
        for action in [
            SkydiveAction(target: "desktop_private"),
            .init(target: "desktop_find", arguments: Data(#"{"app":"Other"}"#.utf8)),
            .init(target: "desktop_snapshot", arguments: Data(#"{"window_id":"w-12"}"#.utf8)),
        ] {
            memory.record(action, result: controls, before: source, after: source)
        }
        XCTAssertNil(memory.hints(for: source))
    }

    func testOldEvidenceIsEvictedEvenWhenTheSessionIsBusy() {
        var memory = SkydiveExperience()
        memory.record(find, result: controls, before: source, after: source)
        for _ in 0..<48 {
            memory.record(snapshot, result: controls, before: source, after: source)
        }
        XCTAssertFalse(memory.hints(for: source)?.contains("desktop_find") ?? true)
        XCTAssertTrue(memory.hints(for: source)?.contains("desktop_snapshot") == true)
    }
}
