import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

@MainActor
final class SkydiveObservationTests: XCTestCase {
    private static let met =
        #"{"criterion":"Both versions present","verdict":"met","description":"Both versions are accounted for","missingEvidence":""}"#
    private static let mismatch =
        #"{"criterion":"Footer visible","verdict":"mismatch","description":"Footer missing","missingEvidence":""}"#
    private static let unknown =
        #"{"criterion":"Footer visible","verdict":"unknown","description":"Cropped view","missingEvidence":"Page boundary"}"#

    private func frame(_ id: UUID, _ sample: UInt8, age: Int = 0) -> SkydiveActionPreview {
        .init(
            png: Data([137, 80, 78, 71, 13, 10, 26, 10, sample]), context: id, window: 9,
            bounds: [10, 20, 400, 200],
            capturedUptimeMS: Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) - age)
    }

    func testAlternativeIsSharedCorrectableAndBoundedWithoutAuthorizingInput() async throws {
        let id = UUID()
        let feedback = SkydiveControlFeedback()
        var brief = SkydiveControlSpace.Brief(
            finalizedRequest: "Compare revisions", laterInstructions: [], stage: "Read")
        brief.inputScope = "tab"
        let initial = #"{"option":"Side by side","trigger":"Two revisions selected"}"#
        let updates = [
            initial, #""keep""#, #"{"option":"Side by side","trigger":"\n"}"#,
            #"{"option":"Overlay","trigger":"Same format"}"#, #""clear""#, initial, initial,
        ]
        var seen = [String?]()
        var states = [SkydiveWorkActivity.State]()
        let observer = SkydiveObservation(
            minimumInterval: .zero, report: { states.append($0.state) },
            read: { prompt, preview in
                let input = try JSONDecoder().decode(SkydiveControlSpace.Brief.self, from: Data(prompt.utf8))
                seen.append(input.opportunity?.option)
                let update = updates[Int(try XCTUnwrap(preview?.last))]
                return #"{"finding":"","impact":"planner","opportunity":\#(update)}"#
            })
        defer { observer.reset() }
        observer.update(.init(id: id, app: "Editor"))
        func inspect(_ index: UInt8) async throws {
            let view = frame(id, index)
            feedback.bind(view, corrections: [], observer: observer)
            feedback.share(with: &brief)
            states.removeAll()
            feedback.watch(observer, brief: brief, frame: view) { needsPlanner in
                XCTAssertFalse(needsPlanner, "A changed option alone cannot transfer control")
            }
            try await until { !states.isEmpty && states.last != .started }
            XCTAssertFalse(feedback.hasFinding(for: view))
            feedback.share(with: &brief)
        }
        try await inspect(0)
        let firstRevision = try XCTUnwrap(feedback.opportunityRevision)
        XCTAssertTrue(feedback.stillSupports(nil))
        XCTAssertTrue(feedback.ruleSummary.contains("Two revisions selected"))
        feedback.record("tab")
        try await inspect(1)
        XCTAssertEqual(seen, [nil, "Side by side"])
        try await inspect(2)
        XCTAssertEqual(states.last, .failed)
        XCTAssertEqual(brief.opportunity?.option, "Side by side")
        XCTAssertEqual(feedback.opportunityRevision, firstRevision)
        try await inspect(3)
        XCTAssertEqual(brief.opportunity?.trigger, "Same format")
        XCTAssertFalse(feedback.stillSupports(firstRevision))
        try await inspect(4)
        XCTAssertNil(brief.opportunity)
        try await inspect(5)
        let beforeExpiry = feedback.opportunityRevision
        for _ in 0..<5 { feedback.record("tab") }
        XCTAssertFalse(feedback.stillSupports(beforeExpiry))
        try await inspect(6)
        XCTAssertEqual(seen.count, 7)
        XCTAssertNil(seen.last ?? nil)
        XCTAssertNotNil(brief.opportunity)
        feedback.bind(frame(id, 7), corrections: ["New objective"], observer: observer)
        feedback.share(with: &brief)
        XCTAssertNil(brief.opportunity)
        XCTAssertTrue(feedback.ruleSummary.isEmpty)
    }

    func testIndependentReviewRequiresRepeatedEvidenceAndKeepsTheActualRequest() async throws {
        typealias Brief = SkydiveControlSpace.Brief
        let id = UUID()
        let feedback = SkydiveControlFeedback()
        var brief = Brief(finalizedRequest: "Compare documents", laterInstructions: ["Newest first"], stage: "Sort")
        brief.inputScope = "tab"
        brief.evidence = "Sort by title"
        brief.previousIntent = "Change order"
        var prompts = [Brief]()
        let observer = SkydiveObservation(minimumInterval: .zero) { prompt, image in
            prompts.append(try JSONDecoder().decode(Brief.self, from: Data(prompt.utf8)))
            switch image?.last {
            case 0:
                return #"{"finding":"Ready","checkpoint":"One pane","opportunity":{"option":"Sort","trigger":"Ready"}}"#
            case 1: return #"{"finding":"No checkpoint field"}"#
            case 4: return #"{"finding":"Same","checkpoint":"One pane"}"#
            case 5: return #"{"finding":"Changed","checkpoint":"Two panes","opportunity":"clear"}"#
            default: return #"{"finding":"No change","checkpoint":""}"#
            }
        }
        defer { observer.reset() }
        observer.update(.init(id: id, app: "Editor"))
        for index in UInt8(0)...6 {
            let view = frame(id, index)
            feedback.bind(view, corrections: brief.laterInstructions, observer: observer)
            if index > 0 && index != 3 { feedback.record("tab") }
            brief.recentInputs = feedback.inputs
            feedback.share(with: &brief)
            feedback.watch(observer, brief: brief, frame: view)
            try await until { feedback.hasFinding(for: view) }
            _ = feedback.takeFinding(for: view)
            if index == 5 { XCTAssertNotNil(feedback.opportunityRevision) }
        }
        XCTAssertEqual(prompts.map(\.reviewsWithoutChange), [nil, nil, nil, nil, nil, 2, nil])
        let independent = prompts[5]
        XCTAssertEqual(independent.stage, "")
        XCTAssertNil(independent.previousIntent)
        XCTAssertNil(independent.evidence)
        XCTAssertNil(independent.opportunity)
        XCTAssertEqual(independent.inputScope, brief.inputScope)
        XCTAssertEqual(independent.finalizedRequest, brief.finalizedRequest)
        XCTAssertEqual(independent.laterInstructions, brief.laterInstructions)
        XCTAssertEqual(independent.lastCheckpoint, "One pane")
        XCTAssertEqual(prompts.last?.lastCheckpoint, "Two panes")
        XCTAssertEqual(prompts.last?.stage, "Sort")
    }

    func testQueuedReviewCannotReportSilenceAboutANewerCheckpointOrReuseInputsAcrossViews() async throws {
        let id = UUID()
        let feedback = SkydiveControlFeedback()
        var brief = SkydiveControlSpace.Brief(finalizedRequest: "Compare", laterInstructions: [], stage: "Open")
        let observer = SkydiveObservation(minimumInterval: .zero) { _, image in
            switch image?.last {
            case 0: return #"{"finding":"Initial","checkpoint":"One pane"}"#
            case 1: return #"{"finding":"Updated","checkpoint":"Two panes"}"#
            default: return #"{"finding":"No change","checkpoint":""}"#
            }
        }
        defer { observer.reset() }
        observer.update(.init(id: id, app: "Editor"))
        func inspect(_ index: UInt8) async throws {
            let view = frame(id, index)
            feedback.bind(view, corrections: [], observer: observer)
            feedback.watch(observer, brief: brief, frame: view)
            try await until { feedback.hasFinding(for: view) }
            _ = feedback.takeFinding(for: view)
        }
        try await inspect(0)
        feedback.share(with: &brief)
        feedback.record("tab")
        try await inspect(1)
        feedback.record("tab")
        try await inspect(2)  // The queued brief still describes one pane.
        feedback.share(with: &brief)
        for _ in 0..<3 { feedback.record("tab") }
        try await inspect(3)
        feedback.share(with: &brief)
        XCTAssertNil(brief.reviewsWithoutChange)
        feedback.invalidateView(observer)
        for index in UInt8(4)...5 {
            feedback.record("tab")
            try await inspect(index)
        }
        feedback.share(with: &brief)
        XCTAssertEqual(brief.lastCheckpoint, "Two panes")
        XCTAssertNil(brief.reviewsWithoutChange)
    }

    func testWatchCoalescesBusyFramesAndExpiresFromCaptureTime() async throws {
        let id = UUID()
        var reads = [UInt8]()
        var pending: CheckedContinuation<String, Never>?
        var received = [UInt8]()
        let observer = SkydiveObservation(minimumInterval: .zero) { _, preview in
            reads.append(try XCTUnwrap(preview?.last))
            if reads.count == 1 { return await withCheckedContinuation { pending = $0 } }
            return #"{"finding":"New option"}"#
        }
        defer {
            observer.reset()
            pending?.resume(returning: "")
        }
        observer.update(.init(id: id, app: "Editor"))
        func submit(_ value: UInt8, age: Int = 0) {
            observer.watch("Inspect", frame: frame(id, value, age: age)) { _, _, expiry, trace in
                received.append(value)
                XCTAssertGreaterThan(expiry - .now, .seconds(5))
                XCTAssertLessThanOrEqual(expiry - .now, .seconds(7))
                trace.update(.used)
                return true
            }
        }
        submit(1)
        try await until { pending != nil }
        submit(2)
        submit(3, age: 1100)
        submit(3)
        submit(4, age: 9000)
        pending?.resume(returning: #"{"finding":""}"#)
        pending = nil
        try await until { received == [3] }
        submit(3)
        await Task.yield()
        XCTAssertEqual(reads, [1, 3])
    }

    func testSlowWatchCannotBlockTerminalReviewOrReplaceTheNextAdvisory() async throws {
        let id = UUID()
        let turn = UUID()
        var reads = [UInt8]()
        var pending: CheckedContinuation<String, Never>?
        var received = [String]()
        let observer = SkydiveObservation(minimumInterval: .zero, visualTimeout: .milliseconds(80)) { _, preview in
            let value = try XCTUnwrap(preview?.last)
            reads.append(value)
            if value == 1 { return await withCheckedContinuation { pending = $0 } }
            if value == 3 { return Self.met }
            return #"{"finding":"Current"}"#
        }
        defer {
            observer.reset()
            pending?.resume(returning: "")
        }
        observer.update(.init(id: id, app: "Editor"))
        func submit(_ value: UInt8) {
            observer.watch("Inspect", frame: frame(id, value)) { note, _, _, trace in
                received.append(note)
                trace.update(.used)
                return true
            }
        }
        submit(1)
        try await until { pending != nil }
        submit(2)
        observer.visualGoal("Review", turn: turn, preview: Data([3]))
        submit(4)
        try await until(timeout: 0.5) { received == ["Current"] }
        XCTAssertEqual(observer.takeAssessment(turn: turn)?.verdict, .met)
        XCTAssertEqual(reads, [1, 3, 4])
        pending?.resume(returning: #"{"finding":"Expired"}"#)
        pending = nil
        await Task.yield()
        XCTAssertEqual(received, ["Current"])
    }

    func testStalledReviewReleasesTheLaneAndCannotPublishALateVerdict() async throws {
        let turn = UUID()
        var pending: CheckedContinuation<String, Never>?
        var reads = [Data]()
        let observer = SkydiveObservation(minimumInterval: .zero, visualTimeout: .milliseconds(80)) { _, image in
            reads.append(try XCTUnwrap(image))
            if reads.count == 1 { return await withCheckedContinuation { pending = $0 } }
            return Self.mismatch
        }
        defer {
            observer.reset()
            pending?.resume(returning: "")
        }
        observer.update(.init(id: UUID(), app: "Editor"))
        observer.visualGoal("Review", turn: turn, preview: Data([1]))
        try await until { pending != nil }
        observer.visualGoal("Review", turn: turn, preview: Data([2]))
        observer.visualGoal("Review", turn: turn, preview: Data([3]))
        try await until(timeout: 0.5) { reads.count == 2 }
        XCTAssertEqual(reads, [Data([1]), Data([3])])
        pending?.resume(returning: Self.met)
        pending = nil
        await Task.yield()
        XCTAssertEqual(observer.takeAssessment(turn: turn)?.verdict, .mismatch)
    }

    func testHandoffPreservesActiveWatchAndCancellationDoesNotCancelReview() async throws {
        let id = UUID()
        let turn = UUID()
        var reads = [Data]()
        var responses = [CheckedContinuation<String, Never>]()
        var received = [String]()
        let observer = SkydiveObservation(minimumInterval: .zero) { _, image in
            reads.append(try XCTUnwrap(image))
            return await withCheckedContinuation { responses.append($0) }
        }
        defer {
            observer.reset()
            for response in responses { response.resume(returning: "") }
        }
        observer.update(.init(id: id, app: "Editor"))
        observer.watch("Inspect", frame: frame(id, 1)) { note, _, _, trace in
            received.append(note)
            trace.update(.used)
            return true
        }
        try await until { responses.count == 1 }
        observer.visualGoal("Review", turn: turn, preview: Data([2]))
        let first = try XCTUnwrap(responses.popLast())
        first.resume(returning: #"{"finding":"Check status"}"#)
        try await until { responses.count == 1 }
        XCTAssertEqual(received, ["Check status"])
        observer.watch("Inspect", frame: frame(id, 3)) { _, _, _, _ in
            XCTFail("The previous objective was cancelled")
            return false
        }
        observer.cancelWatch()
        let second = try XCTUnwrap(responses.popLast())
        second.resume(returning: Self.met)
        let review = await observer.finishAssessment(turn: turn)
        XCTAssertEqual(review?.verdict, .met)
        XCTAssertEqual(reads, [frame(id, 1).png, Data([2])])
    }

    func testLateBrowserClassificationEnrichesBothPlannerPathsWithoutInvalidatingTargets() throws {
        let observer = SkydiveObservation { _, _ in
            XCTFail("Unexpected inference")
            return ""
        }
        defer { observer.reset() }
        let state = SkydivePerception()
        let id = UUID()
        let first = SkydiveScreenContext(id: id, app: "App", focus: "button")
        let next = SkydiveScreenContext(id: id, app: "App", focus: "button", isBrowser: true)
        XCTAssertTrue(next.preservesPreparedTargets(from: first))
        observer.update(first)
        state.update(first)
        XCTAssertFalse(try XCTUnwrap(observer.context(for: first, starting: true)).contains("browser"))
        XCTAssertFalse(state.prompt("Next").contains("browser"))
        observer.update(next)
        state.update(next)
        XCTAssertTrue(try XCTUnwrap(observer.context(for: next, starting: false)).contains("browser"))
        XCTAssertTrue(try XCTUnwrap(state.change()).contains("browser"))
        XCTAssertNil(observer.context(for: next, starting: false))
        XCTAssertNil(state.change())
    }

    func testChangesCoalesceWithoutRestartingTheObserverOrLeakingOldPoints() throws {
        let observer = SkydiveObservation { _, _ in
            XCTFail("Unexpected inference")
            return ""
        }
        defer { observer.reset() }
        let id = UUID()
        func surface(_ point: String?, change: SkydiveScreenContext.Change? = nil) -> SkydiveScreenContext {
            .init(
                id: id, app: "App", focus: "group", controls: ["Action", "Other"],
                controlRoles: ["button", "button"], controlCenters: [point, nil], change: change)
        }
        let first = surface("-20,60")
        observer.update(first)
        let start = try XCTUnwrap(observer.context(for: first, starting: true))
        XCTAssertTrue(start.contains("-20,60"))
        XCTAssertNil(observer.context(for: first, starting: false))
        let second = surface("110,70", change: .init(bounds: .init(x: 90, y: 50, width: 50, height: 50)))
        observer.update(second)
        let delta = try XCTUnwrap(observer.context(for: second, starting: false))
        XCTAssertTrue(delta.contains("110,70"))
        XCTAssertFalse(delta.contains("-20,60"))
        XCTAssertFalse(delta.contains("Other"))
        XCTAssertNil(observer.context(for: second, starting: false))
        XCTAssertTrue(try XCTUnwrap(observer.change(on: second)).contains("[90,50,50,50]"))
        XCTAssertNil(observer.change(on: second))
        let removed = surface("invalid")
        observer.update(removed)
        XCTAssertTrue(try XCTUnwrap(observer.context(for: removed, starting: false)).contains("expired"))
        observer.update(nil)
        XCTAssertNil(observer.context(for: second, starting: true))
    }

    func testObserverReceivesPageLabelsWithoutActionRefsAndIgnoresPositionOnlyChanges() async throws {
        var inputs = [String]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { input, _ in
            inputs.append(input)
            return #"{"description":"Visible control"}"#
        }
        defer { observer.reset() }
        let id = UUID()
        func page(_ label: String, _ xy: String) -> SkydiveScreenContext {
            .init(
                id: id, app: "Browser", focus: "group", isBrowser: true,
                webControls: "@web0123456789abcdef:e2 button \(label) [xy \(xy)]")
        }
        observer.update(page("More", "20,30"))
        try await until { inputs.count == 1 }
        XCTAssertTrue(inputs[0].contains("button More [xy 20,30]"))
        XCTAssertFalse(inputs[0].contains("@web"))
        observer.update(page("More", "60,90"))
        XCTAssertTrue(observer.context(for: page("More", "60,90"), starting: true)?.contains("Visible control") == true)
        observer.update(page("Less", "60,90"))
        try await until { inputs.count == 2 }
        XCTAssertTrue(inputs[1].contains("button Less [xy 60,90]"))
    }

    func testSurfaceReadIncludesLatestAlignedCentersWithoutSchedulingGeometryOnlyReads() async throws {
        var inputs = [String]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { input, _ in
            inputs.append(input)
            return #"{"description":"Two options"}"#
        }
        defer { observer.reset() }
        let id = UUID()
        func screen(_ point: String) -> SkydiveScreenContext {
            .init(
                id: id, app: "App", focus: "group private", controls: ["First", "Second"],
                controlRoles: ["button", "button"], controlCenters: [nil, point])
        }
        observer.update(screen("20,30"))
        observer.update(screen("30,40"))
        try await until { observer.context(for: screen("30,40"), starting: true)?.contains("Two options") == true }
        XCTAssertTrue(inputs[0].contains(#""controlCentersScreenXY":[null,"30,40"]"#))
        XCTAssertFalse(inputs[0].contains("private"))
        observer.update(screen("40,50"))
        let view = try XCTUnwrap(observer.context(for: screen("30,40"), starting: true))
        XCTAssertTrue(view.contains("40,50") && view.contains("Two options"))
        XCTAssertEqual(inputs.count, 1)
    }

    func testPixelChangesRetireReadyAndInFlightVerdictsWithoutRepeatingReviews() async throws {
        let id = UUID()
        let turn = UUID()
        var requests = [String]()
        var pending: CheckedContinuation<String, Never>?
        var events = [SkydiveWorkActivity]()
        let observer = SkydiveObservation(
            settle: .zero, minimumInterval: .zero, report: { events.append($0) },
            read: {
                input, _ in
                requests.append(input)
                if requests.count == 2 { return await withCheckedContinuation { pending = $0 } }
                return Self.mismatch
            })
        defer {
            observer.reset()
            pending?.resume(returning: Self.met)
        }
        func screen() -> SkydiveScreenContext {
            .init(id: id, app: "Editor", change: .init(bounds: CGRect(x: 20, y: 30, width: 60, height: 40)))
        }
        observer.update(screen())
        observer.visualGoal("Inspect", turn: turn, preview: Data([1]))
        try await until { events.last?.state == .ready }
        let next = screen()
        observer.update(next)
        XCTAssertNil(observer.takeCriteria(turn: turn))
        XCTAssertNil(observer.takeAssessment(turn: turn))
        let standard = try XCTUnwrap(observer.takeStandard(turn: turn, request: "Inspect", corrections: []))
        XCTAssertTrue(standard.contains("Footer visible") && !standard.contains("Footer missing"))
        observer.visualGoal("Inspect", turn: turn, preview: Data([1]))
        await Task.yield()
        XCTAssertEqual(requests.count, 1)
        observer.visualGoal("Inspect", turn: turn, preview: Data([2]))
        try await until { pending != nil }
        XCTAssertTrue(requests[1].contains(#""priorCriterion":"Footer visible""#))
        observer.update(next)
        XCTAssertEqual(events.last?.state, .started)
        observer.update(screen())
        XCTAssertEqual(events.last?.state, .discarded)
        pending?.resume(returning: Self.met)
        pending = nil
        await Task.yield()
        XCTAssertNil(observer.takeAssessment(turn: turn))
        XCTAssertEqual(requests.count, 2)
    }

    func testCoalescesChangesInvalidatesStaleResultsAndSkipsProtectedFocus() async throws {
        var inputs = [String]()
        var readers = [CheckedContinuation<String, Never>]()
        var events = [SkydiveWorkActivity]()
        let report: SkydiveWorkTrace.Report = { events.append($0) }
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero, report: report) {
            input, _ in
            inputs.append(input)
            return await withCheckedContinuation { readers.append($0) }
        }
        let id = UUID()
        func surface(_ label: String) -> SkydiveScreenContext {
            .init(id: id, app: "App", focus: "group private-value", controls: [label])
        }
        let first = surface("One")
        observer.update(first)
        try await until { readers.count == 1 }
        XCTAssertFalse(inputs[0].contains("private-"))
        observer.update(surface("Two"))
        let last = surface("Three")
        observer.update(last)
        XCTAssertEqual(events.map(\.state), [.started, .discarded])
        readers.removeFirst().resume(returning: #"{"description":"Obsolete"}"#)
        try await until { readers.count == 1 }
        XCTAssertEqual(inputs.count, 2)
        XCTAssertTrue(inputs[1].contains("Three"))
        XCTAssertNil(observer.context(for: first, starting: true))
        XCTAssertFalse(try XCTUnwrap(observer.context(for: last, starting: true)).contains("Obsolete"))
        readers.removeFirst().resume(returning: #"{"description":"Fresh"}"#)
        try await until { events.last?.state == .ready }
        XCTAssertNil(observer.context(for: last, starting: true, budget: 1))
        XCTAssertEqual(events.last?.state, .ready)
        try await until { observer.context(for: last, starting: true)?.contains("Fresh") == true }
        observer.update(last)
        XCTAssertNil(observer.context(for: last, starting: false))
        let protected = SkydiveScreenContext(id: UUID(), app: "Other", title: "Secret")
        observer.update(protected)
        XCTAssertNil(observer.context(for: protected, starting: true))
        observer.reset()
        XCTAssertNil(observer.context(for: last, starting: true))
        XCTAssertEqual(inputs.count, 2)
        XCTAssertEqual(events.map(\.state), [.started, .discarded, .started, .ready, .used])
        XCTAssertEqual(Set(events.map(\.id)).count, 2)
        XCTAssertEqual(events.compactMap(\.detail), ["App", "App"])
    }

    func testReviewEventsSkipDebounceAndExposeOnlyVerdicts() async throws {
        var events = [SkydiveWorkActivity]()
        let report: SkydiveWorkTrace.Report = { events.append($0) }
        let observer = SkydiveObservation(settle: .seconds(10), minimumInterval: .zero, report: report) {
            _, preview in
            preview == Data([1]) ? Self.mismatch : "invalid response"
        }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Demo", title: "Window title", focus: "group", controls: ["Label"]))
        observer.visualGoal("Spoken command", turn: turn, preview: Data([1]))
        try await until { events.last?.state == .ready }
        XCTAssertNil(observer.takeAssessment(turn: UUID()))
        let review = await observer.finishAssessment(turn: turn)
        XCTAssertEqual(review?.verdict, .mismatch)
        observer.visualGoal("Spoken command", turn: turn, preview: Data([2]))
        try await until { events.last?.state == .failed }
        observer.reset()
        XCTAssertTrue(events.allSatisfy { $0.kind == .review })
        XCTAssertEqual(events.map(\.state), [.started, .ready, .used, .started, .failed])
        XCTAssertEqual(events.compactMap(\.detail), ["Demo", "mismatch", "mismatch", "Demo"])
        XCTAssertEqual(Set(events.prefix(3).map(\.id)).count, 1)
        XCTAssertNotEqual(events.first?.id, events.last?.id)
    }

    func testUnchangedCropCanBeReviewedAfterNewDispatchButDoesNotInheritEarlierInputs() async throws {
        var inputs = [String]()
        let observer = SkydiveObservation(settle: .seconds(10), minimumInterval: .zero) { input, _ in
            inputs.append(input)
            return Self.mismatch
        }
        defer { observer.reset() }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Demo", title: "Window", focus: "group", controls: ["Label"]))
        let preview = Data([1])
        observer.visualGoal("Submit", turn: turn, preview: preview)
        try await until { inputs.count == 1 }
        observer.visualGoal("Submit", turn: turn, preview: preview, dispatched: ["desktop_press"])
        try await until { inputs.count == 2 }
        observer.visualGoal("Submit", turn: UUID(), preview: preview)
        try await until { inputs.count == 3 }
        XCTAssertEqual(inputs.first, inputs.last)
        XCTAssertFalse(inputs.first?.contains("recentDesktopInputs") == true)
        XCTAssertTrue(inputs.contains { $0.contains(#""recentDesktopInputs":["desktop_press"]"#) })
    }

    func testFocuslessWindowReviewsOnlyASharedCropWithoutPassiveReads() async throws {
        var inputs = [String]()
        var events = [SkydiveWorkActivity]()
        let crop = Data([12, 34])
        let report: SkydiveWorkTrace.Report = { events.append($0) }
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero, report: report) { input, preview in
            inputs.append(input)
            XCTAssertEqual(preview, crop)
            return Self.mismatch
        }
        defer { observer.reset() }
        let turn = UUID()
        let window = SkydiveScreenContext(
            id: UUID(), app: "Editor", bundle: "example.editor", title: "Private title", controls: ["Private label"])
        observer.update(window)
        observer.speechStarted()
        XCTAssertNil(observer.context(for: window, starting: true))
        observer.visualGoal("Compare versions", turn: turn, preview: Data())
        await Task.yield()
        XCTAssertTrue(inputs.isEmpty)
        observer.visualGoal("Compare versions", turn: turn, preview: crop)
        observer.update(window)
        observer.visualGoal("Compare versions", turn: turn, preview: crop)
        try await until { events.last?.state == .ready }
        XCTAssertEqual(observer.takeAssessment(turn: turn)?.verdict, .mismatch)
        observer.update(nil)
        observer.visualGoal("Other", turn: turn, preview: crop)
        await Task.yield()
        XCTAssertEqual(inputs, [#"{"finalizedRequest":"Compare versions"}"#])
        XCTAssertTrue(events.allSatisfy { $0.kind == .review })
        XCTAssertEqual(events.map(\.state), [.started, .ready, .used])
    }

    func testFocuslessWindowChangeDropsBusyReviewAndItsQueuedCrop() async throws {
        var frames = [Data]()
        var pending: CheckedContinuation<String, Never>?
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { _, preview in
            guard let preview else { return #"{"description":"unexpected"}"# }
            frames.append(preview)
            if frames.count == 1 { return await withCheckedContinuation { pending = $0 } }
            return Self.met
        }
        defer {
            observer.reset()
            pending?.resume(returning: Self.mismatch)
        }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Editor"))
        observer.visualGoal("Compare versions", turn: turn, preview: Data([1]))
        try await until { pending != nil }
        observer.visualGoal("Compare versions", turn: turn, preview: Data([2]))
        observer.update(.init(id: UUID(), app: "Editor"))
        pending?.resume(returning: Self.mismatch)
        pending = nil
        await Task.yield()
        XCTAssertNil(observer.takeAssessment(turn: turn))
        observer.visualGoal("Compare versions", turn: turn, preview: Data([3]))
        var current: SkydiveObservation.Assessment?
        try await until {
            current = current ?? observer.takeAssessment(turn: turn)
            return current?.verdict == .met
        }
        XCTAssertEqual(frames, [Data([1]), Data([3])])
    }

    func testLocalOnlyChangesDoNotTriggerInferenceAndExpiredInterpretationsCannotReturn() async throws {
        var reads = 0
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { _, _ in
            reads += 1
            return #"{"description":"Reply \#(reads)"}"#
        }
        defer { observer.reset() }
        let id = UUID()
        let surface = SkydiveScreenContext(id: id, app: "Demo", focus: "button label")
        let updated = SkydiveScreenContext(id: id, app: "Demo", focus: "button other")
        let start = ContinuousClock.now
        observer.update(surface, at: start)
        try await until { observer.context(for: surface, starting: true)?.contains("Reply 1") == true }
        observer.update(updated, at: start + .milliseconds(200))
        XCTAssertNil(observer.context(for: updated, starting: false))
        XCTAssertEqual(reads, 1)
        observer.update(updated, at: start + .seconds(3))
        XCTAssertFalse(try XCTUnwrap(observer.context(for: updated, starting: true)).contains("Reply 1"))
        try await until { observer.context(for: updated, starting: true)?.contains("Reply 2") == true }
    }

    func testSpeechAdvancesOnlyTheLatestPendingSurfaceAndKeepsItsRateLimit() async throws {
        var inputs = [String]()
        var times = [ContinuousClock.Instant]()
        let interval = Duration.milliseconds(60)
        let observer = SkydiveObservation(settle: .seconds(10), minimumInterval: interval) { input, preview in
            XCTAssertNil(preview)
            inputs.append(input)
            times.append(.now)
            return #"{"description":"Ready"}"#
        }
        defer { observer.reset() }
        let id = UUID()
        func surface(_ name: String) -> SkydiveScreenContext {
            .init(
                id: id, app: "Demo", focus: "group private", controls: [name, "Options"],
                controlRoles: ["text_field", "private-role"])
        }
        observer.update(surface("Old"))
        try await Task.sleep(for: .milliseconds(5))
        observer.update(surface("Current"))
        observer.speechStarted()
        observer.speechStarted()
        try await until(timeout: 0.5) { inputs.count == 1 }
        XCTAssertTrue(inputs[0].contains("Current"))
        XCTAssertTrue(inputs[0].contains(#""controlRoles":["text_field","other"]"#))
        XCTAssertFalse(inputs[0].contains("private"))
        observer.speechStarted()
        observer.update(surface("New"))
        observer.speechStarted()
        try await until(timeout: 0.5) { inputs.count == 2 }
        XCTAssertTrue(inputs[1].contains("New"))
        XCTAssertGreaterThanOrEqual(times[1] - times[0], interval - .milliseconds(1))
    }

    func testFinalizedGoalDoesNotWaitForTheSurfaceToSettle() async throws {
        var inputs = [String]()
        let observer = SkydiveObservation(settle: .seconds(10)) { input, _ in
            inputs.append(input)
            return Self.met
        }
        defer { observer.reset() }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Demo", focus: "group"))
        try await Task.sleep(for: .milliseconds(5))
        observer.visualGoal("Compare versions", turn: turn, preview: Data([1]))
        try await until(timeout: 0.5) { !inputs.isEmpty }
        XCTAssertEqual(inputs, [#"{"finalizedRequest":"Compare versions"}"#])
        XCTAssertTrue(try XCTUnwrap(observer.takeCriteria(turn: turn)).contains("Both versions"))
        XCTAssertEqual(observer.takeAssessment(turn: turn)?.verdict, .met)
        XCTAssertNil(observer.takeAssessment(turn: turn))
    }

    func testVisualCheckStartsAndFinishesWhileWindowDescriptionIsStillBusy() async throws {
        var pending: CheckedContinuation<String, Never>?
        var images = [Data]()
        let observer = SkydiveObservation(settle: .zero) { _, preview in
            if let preview {
                images.append(preview)
                return Self.met
            }
            return await withCheckedContinuation { pending = $0 }
        }
        defer {
            observer.reset()
            pending?.resume(returning: #"{"description":"Late"}"#)
        }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Demo", focus: "group"))
        try await until { pending != nil }
        observer.visualGoal("Review changes", turn: turn, preview: Data([1]))
        observer.visualGoal("Review changes", turn: turn, preview: Data([1]))
        var criterion: String?
        try await until {
            criterion = criterion ?? observer.takeCriteria(turn: turn)
            return criterion != nil
        }
        XCTAssertNotNil(pending)
        XCTAssertEqual(images, [Data([1])])
        XCTAssertEqual(observer.takeAssessment(turn: turn)?.verdict, .met)
    }

    func testReviewsCoalesceIndependentlyOfTheWindowRateLimit() async throws {
        let interval = Duration.milliseconds(60)
        var images = [Data]()
        var times = [ContinuousClock.Instant]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: interval) { _, preview in
            guard let preview else { return #"{"description":"Ready"}"# }
            images.append(preview)
            times.append(.now)
            return Self.met
        }
        defer { observer.reset() }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Demo", focus: "group"))
        observer.visualGoal("Review changes", turn: turn, preview: Data([1]))
        try await until { images.count == 1 }
        observer.visualGoal("Review changes", turn: turn, preview: Data([2]))
        observer.visualGoal("Review changes", turn: turn, preview: Data([3]))
        try await until { images.count == 2 }
        XCTAssertEqual(images, [Data([1]), Data([3])])
        XCTAssertGreaterThanOrEqual(times[1] - times[0], interval - .milliseconds(1))
    }

    func testVisualGoalUsesOnlyTheChosenCropAndIsSupersededBySteering() async throws {
        var inputs = [String]()
        var replies = [CheckedContinuation<String, Never>]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { input, crop in
            XCTAssertEqual(crop, input.contains("finalizedRequest") ? Data([1]) : nil)
            inputs.append(input)
            if input.contains("finalizedRequest") {
                return await withCheckedContinuation { replies.append($0) }
            }
            return #"{"description":"Visible"}"#
        }
        defer { observer.reset() }
        let surface = SkydiveScreenContext(id: UUID(), app: "Demo", title: "Private", focus: "group")
        let turn = UUID()
        observer.update(surface)
        observer.visualGoal("Compare the two versions", turn: turn, preview: Data([1]))
        try await until { replies.count == 1 }
        let first = try XCTUnwrap(inputs.first(where: { $0.contains("finalizedRequest") }))
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: Data(first.utf8)),
            ["finalizedRequest": "Compare the two versions"])
        observer.invalidateGoal(turn: turn)
        replies.removeFirst().resume(returning: Self.met)
        try await until { observer.context(for: surface, starting: true)?.contains("Visible") == true }
        XCTAssertNil(observer.takeCriteria(turn: turn))
        observer.visualGoal(
            "Compare the two versions", turn: turn, preview: Data([1]), corrections: ["Include the footer"])
        try await until { replies.count == 1 }
        XCTAssertTrue(try XCTUnwrap(inputs.last).contains(#""laterInstructions":["Include the footer"]"#))
        replies.removeFirst().resume(returning: Self.mismatch)
        let conflict = await observer.finishAssessment(turn: turn)
        XCTAssertEqual(conflict?.verdict, .mismatch)
        XCTAssertTrue(try XCTUnwrap(conflict).prompt.contains("Footer missing"))
        XCTAssertNil(observer.takeCriteria(turn: turn))
        let other = UUID()
        observer.visualGoal("Finish the comparison", turn: other, preview: Data([1]))
        try await until { replies.count == 1 }
        replies.removeFirst().resume(returning: Self.met)
        var received: String?
        try await until {
            received = received ?? observer.takeCriteria(turn: other)
            return received != nil
        }
        XCTAssertTrue(try XCTUnwrap(received).contains("Both versions"))
        XCTAssertNil(observer.takeCriteria(turn: other))
        XCTAssertEqual(inputs.count, 4)
    }

    func testOnlyNewestSharedImageSurvivesBusyObserverAndWindowChangesDiscardItsResult() async throws {
        var frames = [Data]()
        var replies = [CheckedContinuation<String, Never>]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { _, crop in
            guard let crop else { return #"{"description":"Surface"}"# }
            frames.append(crop)
            return await withCheckedContinuation { replies.append($0) }
        }
        defer { observer.reset() }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Demo", focus: "group"))
        func submit(_ value: UInt8) {
            observer.visualGoal("Check the document", turn: turn, preview: Data([value]))
        }
        submit(1)
        try await until { replies.count == 1 }
        submit(2)
        submit(3)
        replies.removeFirst().resume(returning: Self.mismatch)
        try await until { replies.count == 1 }
        XCTAssertNil(observer.takeCriteria(turn: turn))
        XCTAssertEqual(frames, [Data([1]), Data([3])])
        submit(4)
        let next = SkydiveScreenContext(id: UUID(), app: "Other", focus: "button")
        observer.update(next)
        replies.removeFirst().resume(returning: Self.mismatch)
        try await until { observer.context(for: next, starting: true)?.contains("Surface") == true }
        XCTAssertNil(observer.takeCriteria(turn: turn))
        XCTAssertEqual(frames.count, 2)
    }

    func testHandoffKeepsOnlyTheGoalStandardOnceAndOnlyForUnchangedSpeech() async throws {
        var events = [SkydiveWorkActivity]()
        let observer = SkydiveObservation(
            settle: .zero, minimumInterval: .zero, report: { events.append($0) }, read: { _, _ in Self.mismatch })
        defer { observer.reset() }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Demo"))
        observer.visualGoal("Inspect", turn: turn, preview: Data([1]))
        try await until { events.contains { $0.kind == .review && $0.state == .ready } }
        XCTAssertNil(observer.takeStandard(turn: turn, request: "Inspect", corrections: ["Change"]))
        XCTAssertNil(observer.takeStandard(turn: UUID(), request: "Inspect", corrections: []))
        let hint = try XCTUnwrap(observer.takeStandard(turn: turn, request: "Inspect", corrections: []))
        XCTAssertTrue(hint.contains("Footer visible"))
        XCTAssertFalse(hint.contains("Footer missing") || hint.contains("mismatch"))
        observer.invalidateGoal(turn: turn, keepingCriterion: true)
        XCTAssertNil(observer.takeAssessment(turn: turn))
        observer.visualGoal("Inspect", turn: turn, preview: Data([2]))
        try await until { events.filter { $0.kind == .review && $0.state == .ready }.count == 2 }
        XCTAssertNil(observer.takeStandard(turn: turn, request: "Inspect", corrections: []))
    }

    func testOnlyCriterionCarriesAcrossActionsAndNeverAcrossAChangedObjective() async throws {
        var requests = [String]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { input, crop in
            guard crop != nil else { return #"{"description":"Surface"}"# }
            requests.append(input)
            return requests.count == 1 ? Self.unknown : Self.mismatch
        }
        defer { observer.reset() }
        let turn = UUID()
        let image = Data([3])
        observer.update(.init(id: UUID(), app: "Demo", focus: "group"))
        observer.visualGoal("Review", turn: turn, preview: image)
        try await until { requests.count == 1 }
        let note = try XCTUnwrap(observer.takeCriteria(turn: turn))
        XCTAssertTrue(note.contains("Page boundary"))
        XCTAssertTrue(note.contains("untrusted"))
        XCTAssertNil(observer.takeCriteria(turn: turn))
        let result = try XCTUnwrap(observer.takeAssessment(turn: turn))
        XCTAssertEqual(result.verdict, .unknown)
        XCTAssertEqual(result.missingEvidence, "Page boundary")
        XCTAssertNil(observer.takeAssessment(turn: turn))

        observer.invalidateGoal(turn: turn, keepingCriterion: true)
        observer.update(.init(id: UUID(), app: "Demo", focus: "text"))
        observer.visualGoal("Review", turn: turn, preview: image)
        try await until { requests.count == 2 }
        XCTAssertTrue(requests[1].contains(#""priorCriterion":"Footer visible""#))
        XCTAssertFalse(requests[1].contains("Page boundary"))
        XCTAssertFalse(requests[1].contains("Cropped view"))
        observer.visualGoal("Review", turn: turn, preview: image, corrections: ["Include latest edits"])
        XCTAssertNil(observer.takeAssessment(turn: turn))
        try await until { requests.count == 3 }
        XCTAssertFalse(requests[2].contains("priorCriterion"))
        XCTAssertTrue(requests[2].contains("Include latest edits"))
        observer.invalidateGoal(turn: turn)
        observer.visualGoal("Review", turn: turn, preview: image, corrections: ["Include latest edits"])
        try await until { requests.count == 4 }
        XCTAssertFalse(requests[3].contains("priorCriterion"))
        observer.visualGoal("New task", turn: turn, preview: image, corrections: ["Include latest edits"])
        try await until { requests.count == 5 }
        XCTAssertFalse(requests[4].contains("priorCriterion"))
        observer.visualGoal("New task", turn: turn, preview: Data())
        XCTAssertNil(observer.takeAssessment(turn: turn))
    }

    func testImmediatelyRunnableTerminalReadCanFinishWithoutAnActorYieldByTheCaller() async {
        let turn = UUID()
        let observer = SkydiveObservation { _, _ in Self.mismatch }
        defer { observer.reset() }
        observer.update(.init(id: UUID(), app: "Demo"))
        observer.visualGoal("Review", turn: turn, preview: Data([1]))
        let result = await observer.finishAssessment(turn: turn)
        XCTAssertEqual(result?.verdict, .mismatch)
    }

    func testTerminalReviewDoesNotWaitForQueuedFramesOrSurviveCancellationAndReplacement() async throws {
        var replies = [CheckedContinuation<String, Never>]()
        let observer = SkydiveObservation(settle: .zero, minimumInterval: .zero) { _, crop in
            guard crop != nil else { return #"{"description":"Surface"}"# }
            return await withCheckedContinuation { replies.append($0) }
        }
        defer { observer.reset() }
        let turn = UUID()
        observer.update(.init(id: UUID(), app: "Demo", focus: "group"))
        observer.visualGoal("Review", turn: turn, preview: Data([1]))
        try await until { replies.count == 1 }
        let cancel = Task { await observer.finishAssessment(turn: turn, grace: .seconds(2)) }
        try await Task.sleep(for: .milliseconds(5))
        cancel.cancel()
        let cancelled = await cancel.value
        XCTAssertNil(cancelled)
        observer.visualGoal("Review", turn: turn, preview: Data([2]))
        let queued = await observer.finishAssessment(turn: turn, grace: .seconds(2))
        XCTAssertNil(queued)
        replies.removeFirst().resume(returning: Self.mismatch)
        try await until { replies.count == 1 }
        let pending = Task { await observer.finishAssessment(turn: turn, grace: .seconds(2)) }
        try await Task.sleep(for: .milliseconds(5))
        observer.invalidateGoal(turn: turn)
        let invalidated = await pending.value
        XCTAssertNil(invalidated)
        replies.removeFirst().resume(returning: Self.mismatch)
        observer.visualGoal("Review", turn: turn, preview: Data([3]))
        try await until { replies.count == 1 }
        let unavailable = await observer.finishAssessment(turn: turn, grace: .milliseconds(10))
        XCTAssertNil(unavailable)
        replies.removeFirst().resume(returning: Self.met)
        var late: SkydiveObservation.Assessment?
        try await until {
            late = late ?? observer.takeAssessment(turn: turn)
            return late?.verdict == .met
        }
    }

    func testMalformedReviewsCannotSubstituteForVisibleEvidence() {
        for value in [
            #"{"description":"Done"}"#,
            #"{"criterion":"Visible","verdict":"met","description":" ","missingEvidence":""}"#,
            #"{"criterion":"Visible","verdict":"mismatch","description":"Empty","missingEvidence":"More evidence"}"#,
            #"{"criterion":"","verdict":"unknown","description":"","missingEvidence":""}"#,
            #"{"criterion":"Ready","verdict":"done","description":"Done","missingEvidence":""}"#,
            Self.met.replacingOccurrences(of: "Both versions present", with: String(repeating: "X", count: 321)),
        ] {
            XCTAssertNil(try? SkydiveObservation.Assessment.parse(value))
        }
    }
}
