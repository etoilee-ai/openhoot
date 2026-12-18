import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

final class SkydiveExperienceTests: XCTestCase {
    private func screen(page: String?, focus: String = "group") -> SkydiveScreenContext {
        .init(
            id: UUID(), app: "Editor", bundle: "test.editor", title: "Panel", focus: focus,
            appVersion: "1",
            knowledge: page.map {
                .init(scope: SkydiveSurfaceInfo.digest("app"), name: "Editor", page: $0, revision: "1", kind: .desktop)
            })
    }

    private func sample(_ experience: inout SkydiveExperience, on source: SkydiveScreenContext) {
        let controls = "@panel:e1 button Tools"
        experience.observeControls(controls, in: source)
        experience.record(
            .init(target: "desktop_snapshot"), result: .verified(controls), before: source, after: source)
        experience.record(
            .init(target: "desktop_click", arguments: Data(#"{"ref_id":"@panel:e1"}"#.utf8)),
            result: .verified("ok"), before: source, after: screen(page: "panel", focus: "text_field"))
        experience.recordVerifiedWait(
            tool: "desktop_click", target: "button", next: "text_field", in: source, milliseconds: 80)
        experience.finish(verified: true)
    }

    private func wait(_ experience: SkydiveExperience, on source: SkydiveScreenContext) -> Int? {
        experience.predictedWait(tool: "desktop_click", target: "button", next: "text_field", in: source)
    }

    func testDisabledLearningNeverRanksToolsOrBuildsTimingsEvenWithinOneSession() throws {
        var off = try SkydiveExperience(memory: nil)
        for page in [nil, "panel"] {
            let source = screen(page: page)
            sample(&off, on: source)
            sample(&off, on: source)
            XCTAssertNil(off.hints(for: source))
            XCTAssertNil(wait(off, on: source))
            XCTAssertNil(off.archive())
        }
    }

    func testGuideSessionsRetainOnlyVerifiedWaitsForTheSamePage() throws {
        var enabled = try SkydiveExperience(memory: Data(), scoped: true)
        let source = screen(page: "panel")
        sample(&enabled, on: screen(page: nil))
        XCTAssertNil(enabled.archive())
        sample(&enabled, on: source)
        sample(&enabled, on: source)
        let data = try XCTUnwrap(enabled.archive())
        XCTAssertTrue(try SkydiveMemory.decode(data).routes.isEmpty)
        let reopened = try SkydiveExperience(memory: data, scoped: true)
        XCTAssertNotNil(wait(reopened, on: source))
        XCTAssertNil(wait(reopened, on: screen(page: "other")))
        XCTAssertNil(wait(reopened, on: screen(page: nil)))
        XCTAssertNil(reopened.hints(for: source))
    }
}
