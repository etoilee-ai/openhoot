import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

final class SkydiveLearningTests: XCTestCase {
    private let snapshot = SkydiveAction(target: "desktop_snapshot")
    private let controls = "@private:e7 button PrivateLabel [xy 30,81]\n@private:e1 group PrivatePerson"
    private let click = SkydiveAction(target: "desktop_click", arguments: Data(#"{"ref_id":"@private:e7"}"#.utf8))

    private func screen(
        _ focus: String = "group", build: String? = "PrivateBuild", bundle: String = "private.App",
        roles: [String] = ["button", "text_field"]
    ) -> SkydiveScreenContext {
        .init(
            id: UUID(), app: "PrivateApp", bundle: bundle, title: "PrivateTitle", focus: focus + " PrivateField",
            controls: roles.map { _ in "PrivateControl" }, controlRoles: roles, appVersion: build)
    }

    private func learn(_ memory: inout SkydiveExperience, build: String? = "PrivateBuild", verified: Bool = true) {
        let start = screen(build: build)
        let focused = screen("text_field", build: build)
        memory.observeControls(controls, in: start)
        memory.record(click, result: .verified("PrivateResult"), before: start, after: focused)
        let type = SkydiveAction(target: "desktop_type", arguments: Data(#"{"text":"PrivateBody"}"#.utf8))
        memory.record(type, result: .delivered(""), before: focused, after: focused)
        memory.record(
            snapshot, result: .inputObserved("@new:e2 text_field PrivateBody"), before: focused, after: focused)
        memory.finish(verified: verified)
    }

    func testOnlyVerifiedSequencesAndSuffixesCanInformSimilarSurfaces() throws {
        var memory = try SkydiveExperience(memory: Data())
        learn(&memory)
        let data = try XCTUnwrap(memory.archive())
        XCTAssertNil(memory.archive())
        let reopened = try SkydiveExperience(memory: data)
        let hint = try XCTUnwrap(reopened.hints(for: screen(roles: ["text_field", "button"])))
        XCTAssertTrue(hint.contains("desktop_click on button"))
        XCTAssertTrue(hint.contains("desktop_type on textfield"))
        XCTAssertTrue(try XCTUnwrap(reopened.hints(for: screen("text_field"))).contains("inputObserved"))
        let content = String(decoding: data, as: UTF8.self) + hint
        for forbidden in ["private", "@", "30,81", "ref_id"] {
            XCTAssertFalse(content.localizedCaseInsensitiveContains(forbidden))
        }
        XCTAssertNil(reopened.hints(for: screen(build: "LaterBuild")))
        XCTAssertNil(reopened.hints(for: screen(bundle: "other.App")))
        XCTAssertNil(reopened.hints(for: screen(roles: ["button"])))
        learn(&memory, build: "LaterBuild")
        let updated = try SkydiveExperience(memory: XCTUnwrap(memory.archive()))
        XCTAssertNil(updated.hints(for: screen()))
        XCTAssertNotNil(updated.hints(for: screen(build: "LaterBuild")))
    }

    func testNoPersistenceWithoutOptInBuildProvenanceOrVerifiedOutcome() throws {
        var disabled = try SkydiveExperience(memory: nil)
        learn(&disabled)
        XCTAssertNil(disabled.archive())
        var memory = try SkydiveExperience(memory: Data())
        learn(&memory, build: nil)
        learn(&memory, verified: false)
        let source = screen()
        memory.observeControls(controls, in: screen())
        memory.record(click, result: .verified(""), before: source, after: screen("text_field"))
        memory.finish(verified: true)
        XCTAssertNil(memory.archive())
        for result: SkydiveOutcome in [.uncertain(""), .delivered(""), .focusOnly(""), .verified("")] {
            memory.observeControls(controls, in: source)
            memory.record(click, result: result, before: source, after: source)
            memory.finish(verified: true)
            XCTAssertNil(memory.archive())
        }
    }

    func testObservationNeedsEvidenceOfChangeAndCorrectionsInvalidatePastRoutes() throws {
        var memory = try SkydiveExperience(memory: Data())
        let start = screen()
        for _ in 0..<3 {
            memory.observeControls(controls, in: start)
            memory.record(click, result: .delivered(""), before: start, after: start)
            memory.record(
                snapshot, result: .verified(controls + "\n@new:e3 dialog Notice"), before: start, after: start)
            memory.finish(verified: true)
        }
        XCTAssertEqual(try SkydiveMemory.decode(XCTUnwrap(memory.archive())).routes.first?.support, 3)
        memory.observeControls(controls, in: start)
        memory.record(click, result: .retryableObservation(""), before: start, after: start)
        let reduced = try XCTUnwrap(memory.archive())
        XCTAssertEqual(try SkydiveMemory.decode(reduced).routes.first?.support, 1)
        memory.observeControls(controls, in: start)
        memory.record(click, result: .delivered(""), before: start, after: start)
        memory.correct(context: start)
        memory.finish(verified: true)
        XCTAssertTrue(try SkydiveMemory.decode(XCTUnwrap(memory.archive())).routes.isEmpty)
        XCTAssertNil(memory.hints(for: start))
    }

    func testLaterRejectionAlsoWeakensThePathThatProducedIt() throws {
        var memory = try SkydiveExperience(memory: Data())
        learn(&memory)
        let start = screen()
        let field = screen("text_field")
        memory.observeControls(controls, in: start)
        memory.record(click, result: .verified(""), before: start, after: field)
        memory.record(.init(target: "desktop_type"), result: .blocked(""), before: field, after: field)
        memory.finish(verified: false)
        XCTAssertTrue(try SkydiveMemory.decode(XCTUnwrap(memory.archive())).routes.isEmpty)
    }

    func testOnlyCurrentBindingsCanSupplyMissingNearbyRoles() throws {
        var memory = try SkydiveExperience(memory: Data())
        let start = screen(roles: [])
        let field = screen("text_field")
        memory.observeControls(controls, in: start)
        memory.record(click, result: .verified(""), before: start, after: field)
        memory.record(.init(target: "desktop_list_windows"), result: .verified(""), before: field, after: field)
        memory.finish(verified: true)
        var reopened = try SkydiveExperience(memory: XCTUnwrap(memory.archive()))
        XCTAssertNil(reopened.hints(for: start))
        reopened.observeControls(controls, in: start)
        XCTAssertNotNil(reopened.hints(for: start))
        XCTAssertNil(reopened.hints(for: screen(roles: [])))
    }

    func testConfidenceDecaysAndEvenStrongEvidenceExpires() throws {
        var memory = try SkydiveExperience(memory: Data())
        learn(&memory)
        var data = try SkydiveMemory.decode(XCTUnwrap(memory.archive()))
        let day = try XCTUnwrap(data.routes.first?.day)
        let stale = try SkydiveLearning(data: data.encoded(), today: { day + 7 })
        XCTAssertNil(stale.hint(for: screen()))
        for i in data.routes.indices { data.routes[i].support = 8 }
        let recent = try SkydiveLearning(data: data.encoded(), today: { day + 29 })
        XCTAssertNotNil(recent.hint(for: screen()))
        var expired = try SkydiveLearning(data: data.encoded(), today: { day + 30 })
        XCTAssertNil(expired.hint(for: screen()))
        expired.finish(verified: false)
        XCTAssertTrue(try SkydiveMemory.decode(XCTUnwrap(expired.archive())).routes.isEmpty)
    }

    func testReadinessNeedsSeparateVerifiedCommandsAndACompatibleSurface() throws {
        let start = screen()
        var memory = try SkydiveExperience(memory: Data())
        func measure(_ ms: Int) {
            memory.recordVerifiedWait(
                tool: "desktop_click", target: "button", next: "text_field", in: start, milliseconds: ms)
        }
        func budget(_ context: SkydiveScreenContext) -> Int? {
            memory.predictedWait(tool: "desktop_click", target: "button", next: "textfield", in: context)
        }
        measure(0)
        measure(115)
        XCTAssertNil(memory.archive())
        memory.finish(verified: true)
        XCTAssertNil(budget(start))
        _ = memory.archive()
        measure(1500)
        memory.finish(verified: false)
        measure(1000)
        memory.correct(context: start)
        memory.finish(verified: true)
        XCTAssertNil(memory.archive())
        XCTAssertNil(budget(start))
        measure(145)
        memory.finish(verified: true)
        let bytes = try XCTUnwrap(memory.archive())
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).localizedCaseInsensitiveContains("private"))
        memory = try SkydiveExperience(memory: bytes)
        XCTAssertEqual(budget(screen(roles: ["text_field", "button"])), 240)
        XCTAssertNil(memory.predictedWait(tool: "desktop_check", target: "button", next: "textfield", in: start))
        XCTAssertNil(memory.predictedWait(tool: "desktop_click", target: "row", next: "textfield", in: start))
        XCTAssertNil(memory.predictedWait(tool: "desktop_click", target: "button", next: "list", in: start))
        XCTAssertNil(budget(screen("window")))
        XCTAssertNil(budget(screen(build: "updated")))
        XCTAssertNil(budget(screen(bundle: "other")))
        XCTAssertNil(budget(screen(roles: [])))
        XCTAssertNil(memory.hints(for: start))
        measure(0)
        memory.finish(verified: true)
        XCTAssertEqual(budget(start), 190)
        measure(2000)
        memory.finish(verified: true)
        XCTAssertEqual(budget(start), 1500)
    }

    func testTimeoutForgetsOnlyThatTransitionIncludingItsPendingMeasurement() throws {
        let start = screen()
        var memory = try SkydiveExperience(memory: Data())
        learn(&memory)
        func measure(_ next: String) {
            memory.recordVerifiedWait(tool: "desktop_click", target: "button", next: next, in: start, milliseconds: 40)
        }
        for _ in 0..<2 {
            measure("textfield")
            measure("dialog")
            memory.finish(verified: true)
        }
        _ = memory.archive()
        memory.invalidateWait(tool: "desktop_click", target: "button", next: "textfield", in: screen(bundle: "other"))
        XCTAssertNil(memory.archive())
        measure("textfield")
        memory.invalidateWait(tool: "desktop_click", target: "button", next: "text_field", in: start)
        memory.finish(verified: true)
        let updated = try XCTUnwrap(memory.archive())
        XCTAssertEqual(try SkydiveMemory.decode(updated).timings?.count, 1)
        let restored = try SkydiveExperience(memory: updated)
        XCTAssertNil(restored.predictedWait(tool: "desktop_click", target: "button", next: "textfield", in: start))
        XCTAssertEqual(restored.predictedWait(tool: "desktop_click", target: "button", next: "dialog", in: start), 100)
        XCTAssertNotNil(restored.hints(for: start))
    }

    func testReadinessArchiveRemainsOptionalBoundedAndCompatible() throws {
        let original = Data(#"{"routes":[],"salt":"DB8CC7CB-8557-484C-9960-02E79FC3FC47","schema":1}"#.utf8)
        XCTAssertEqual(try SkydiveMemory.decode(original).encoded(), original)
        var memory = try SkydiveExperience(memory: nil)
        func measure(_ context: SkydiveScreenContext, next: String = "dialog", milliseconds: Int = 0) {
            memory.recordVerifiedWait(
                tool: "desktop_click", target: "row", next: next, in: context, milliseconds: milliseconds)
            memory.finish(verified: true)
        }
        measure(screen())
        XCTAssertNil(memory.archive())
        memory = try SkydiveExperience(memory: original)
        measure(screen(build: nil))
        measure(screen(), next: "PrivateLabel")
        measure(screen(), milliseconds: -1)
        measure(screen(), milliseconds: 2001)
        XCTAssertNil(memory.archive())
        for i in 0...SkydiveMemory.maximumTimings { measure(screen(bundle: "private.\(i)")) }
        let current = screen(bundle: "private.\(SkydiveMemory.maximumTimings)")
        measure(current)
        XCTAssertEqual(memory.predictedWait(tool: "desktop_click", target: "row", next: "dialog", in: current), 100)
        let data = try XCTUnwrap(memory.archive())
        let entries = try XCTUnwrap(try SkydiveMemory.decode(data).timings)
        XCTAssertEqual(entries.count, SkydiveMemory.maximumTimings)
        let day = try XCTUnwrap(entries.last?.day)
        var expired = try SkydiveLearning(data: data, today: { day + 30 })
        XCTAssertNil(expired.predictedWait(tool: "desktop_click", target: "row", next: "dialog", in: current))
        expired.finish(verified: false)
        XCTAssertEqual(expired.archive(), original)
        for field in [#""ticks":0"#, #""ticks":101"#, #""ticks":1,"text":"PrivateLabel""#] {
            let injected = String(decoding: data, as: UTF8.self).replacingOccurrences(of: #""ticks":1"#, with: field)
            XCTAssertThrowsError(try SkydiveMemory.decode(Data(injected.utf8)))
        }
    }
}
