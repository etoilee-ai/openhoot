import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication

@MainActor
struct SkydiveVisionTests {
    private func header(_ size: UInt8) -> Data {
        var data = Data(repeating: 0, count: 24)
        data[19] = size
        data[23] = size
        return data
    }

    @Test func waitForANewCueWhenAProgressiveReportOnlyRepeatsPreviousNavigation() throws {
        let eye = SkydiveVision()
        let surface = UUID()
        let first = eye.record(header(100), id: "0123456789ab", surface: surface)
        let chrome = "Back (5,8)\nNext (70,12)"
        _ = eye.annotate(chrome + "\nIndexing 12% (52,47)", on: first, survey: true)
        let initial = try #require(eye.layoutSignature(on: surface))
        let second = eye.record(header(100), id: "bbbbbbbbbbbb", surface: surface)
        #expect(eye.earlyTargets(chrome, on: second) == nil)
        #expect(eye.earlyTargets(chrome + "\n> Guide (15,30)", on: second)?.contains("informationEntry") == true)
        #expect(eye.earlyTargets(chrome + "\nDetails (10,35)", on: second)?.contains("Details") == true)
        _ = eye.annotate(chrome + "\nIndexing 53% (51,45)", on: second, survey: true)
        #expect(eye.layoutSignature(on: surface) == initial)
    }

    @Test func mixedDragNeedsOneEndpointPerSideAndAnExactFrame() throws {
        let eye = SkydiveVision()
        let scope = UUID()
        let frame = eye.record(header(100), id: "012345abcdef", surface: scope)
        _ = eye.annotate("Panel (20,35)", on: frame, survey: true)
        func resolve(_ text: String) -> Data? { eye.resolve(Data(text.utf8), surface: scope, drag: true) }
        let mixed = try #require(resolve(#"{"from_id":"v1.1","to_xy":"10,20","frame_id":"012345abcdef"}"#))
        let wire = try JSONDecoder().decode([String: String].self, from: mixed)
        #expect(wire == ["from_xy": "20,35", "to_xy": "10,20", "frame_id": "012345abcdef"])
        #expect(resolve(#"{"from_id":"v1.1","to_xy":"10,20"}"#) == nil)
        #expect(resolve(#"{"from_id":"v1.1","to_xy":"10,20","frame_id":"bbbbbbbbbbbb"}"#) == nil)
        #expect(resolve(#"{"from_id":"v1.1","from_xy":"5,5","to_xy":"10,20","frame_id":"012345abcdef"}"#) == nil)
    }

    @Test func controlReportsStayBoundToOneImageAndWindow() throws {
        let eye = SkydiveVision()
        let scope = UUID()
        let first = eye.record(header(100), id: "012345abcdef", surface: scope)
        let facts = "?A (20,35)\nB（10，20）\nC (40,40)\nEdge (101,101)"
        let report = eye.annotate(facts, on: first, survey: true)
        #expect(report.contains("v1.2"))
        #expect(report.contains(#""hoverCandidate":true"#))
        #expect(!report.contains("v1.4"))
        let args = Data(#"{"point_id":"v1.2"}"#.utf8)
        let bound = try #require(eye.resolve(args, surface: scope))
        let wire = try JSONDecoder().decode([String: String].self, from: bound)
        #expect(wire == ["xy": "10,20", "frame_id": "012345abcdef"])
        let drag = Data(#"{"from_id":"v1.1","to_id":"v1.2"}"#.utf8)
        let input = try #require(eye.resolve(drag, surface: scope, drag: true))
        let endpoints = try JSONDecoder().decode([String: String].self, from: input)
        #expect(endpoints == ["from_xy": "20,35", "to_xy": "10,20", "frame_id": "012345abcdef"])
        #expect(eye.resolve(drag, surface: scope) == nil)
        #expect(eye.resolve(Data(#"{"from_id":"v1.1","to_id":"v2.2"}"#.utf8), surface: scope, drag: true) == nil)
        #expect(eye.resolve(args, surface: UUID()) == nil)
        #expect(eye.resolve(Data(#"{"point_id":"v1.2","xy":"10,20"}"#.utf8), surface: scope) == nil)
        let details = eye.annotate("Tool (30,20) → Destination (60,40)", on: first)
        #expect(details.contains("[v1.4]") && details.contains("[v1.5]"))
        let precise = Data(#"{"from_id":"v1.4","to_id":"v1.5"}"#.utf8)
        #expect(eye.resolve(precise, surface: scope, drag: true) != nil)
        let second = eye.record(header(200), id: "ffffffffff12", surface: scope)
        #expect(eye.resolve(precise, surface: scope, drag: true) == nil)
        let changes = eye.annotate("A (40,70)\nB (40,90)\nD (120,150)", on: second, survey: true)
        #expect(changes.contains(#""moved":["B"]"#))
        #expect(changes.contains(#""newlyReported":["D"]"#))
        #expect(changes.contains(#""notReported":["C"]"#))
        #expect(eye.resolve(args, surface: scope) == nil)
        #expect(eye.annotate(facts, on: first) == facts)
        #expect(eye.frame("#1", surface: scope)?.number == 1)
        #expect(eye.frame("#1", surface: scope, now: first.received + .seconds(61)) == nil)
        let third = eye.record(header(100), id: "abcdabcd1234", surface: scope)
        let returned = eye.annotate(facts, on: third, survey: true)
        #expect(returned.contains(#""similarLayoutTo":1"#))
        let other = eye.record(header(100), id: "eeeeee123456", surface: UUID())
        #expect(!eye.annotate("A (99,99)", on: other, survey: true).contains("since"))
        #expect(eye.frame("#1", surface: scope) == nil)
    }

    @Test func partialReportsRequireDistinctCompleteTargetsAndCannotHideLaterChoices() throws {
        let vision = SkydiveVision()
        let scope = UUID()
        let frame = vision.record(header(100), id: "123456abcdef", surface: scope)
        #expect(vision.earlyTargets("A (10,20)\nDuplicate (10,20)\nOutside (10,102)", on: frame) == nil)
        let rows = "Panel\nA (10,20)\n?B (25,40)"
        let draft = try #require(vision.earlyTargets(rows, on: frame))
        #expect(draft.contains("v1.2") && draft.contains("hoverCandidate"))
        #expect(vision.binding(pointID: "v1.1", surface: scope) == nil)
        let full = vision.annotate(rows + "\nC (15,90)", on: frame, survey: true)
        #expect(full.contains("v1.2") && full.contains("v1.3") && !full.contains("since"))
        #expect(vision.binding(label: "A", surface: scope)?.pointID == "v1.1")
        #expect(vision.binding(label: "B", surface: scope) == nil)
    }

    @Test func onlyCompleteCurrentSurveysDescribeTheNamesOfAllReportedTargets() throws {
        let eye = SkydiveVision()
        let scope = UUID()
        let first = eye.record(header(100), id: "111111111111", surface: scope)
        let rows = "Time 10:02\nChoice (10,20)\nChoice (10,40)\n?Hint (50,30)"
        _ = eye.annotate("Choice (10,20)", on: first)
        #expect(eye.contains(label: "Choice", surface: scope) == nil)
        #expect(eye.earlyTargets(rows, on: first) != nil)
        #expect(eye.contains(label: "Hint", surface: scope) == nil)
        #expect(eye.layoutSignature(on: scope) == nil)
        _ = eye.annotate(rows, on: first, survey: true)
        let signature = try #require(eye.layoutSignature(on: scope))
        for label in ["Choice", "Hint"] {
            #expect(eye.contains(label: label, surface: scope) == true)
            #expect(eye.binding(label: label, surface: scope) == nil)
        }
        #expect(eye.contains(label: "Time 10:02", surface: scope) == false)
        #expect(eye.contains(label: "Choice", surface: UUID()) == nil)
        let second = eye.record(header(200), id: "222222222222", surface: scope)
        #expect(eye.contains(label: "Choice", surface: scope) == nil)
        _ = eye.annotate("Time 10:35\nHint (155,70)\nChoice (20,20)", on: second, survey: true)
        #expect(eye.layoutSignature(on: scope) == signature)
        let third = eye.record(header(100), id: "333333333333", surface: scope)
        _ = eye.annotate("No controls", on: third, survey: true)
        #expect(eye.contains(label: "Choice", surface: scope) == false)
        #expect(eye.layoutSignature(on: scope) != signature)
        _ = eye.record(header(100), id: nil, surface: scope, evidenceOnly: true)
        #expect(eye.contains(label: "Choice", surface: scope) == nil)
        #expect(eye.layoutSignature(on: scope) == nil)
    }

    @Test func earlyTargetIDsStayStableWhenTheFullReportAddsNewCues() throws {
        let eye = SkydiveVision()
        let scope = UUID()
        let first = eye.record(header(100), id: "111111111111", surface: scope)
        let rows = "> Guide (10,20)\n?Badge (10,40)"
        let extra = "Apply (20,80)\n! Shortcut F2"
        let partial = try #require(eye.earlyTargets(rows, on: first))
        #expect(!partial.contains("opportunities"))
        #expect(partial.contains(#""informationEntry":true"#))
        #expect(partial.contains(#""hoverCandidate":true"#))
        let full = eye.annotate(rows + "\n" + extra, on: first, survey: true)
        let delta = #"{"opportunities":{"detail":"Shortcut F2","entry":"v1.1","hover":"v1.2"}}"#
        #expect(full.hasSuffix(delta))
        let tail = eye.additionalObservations(extra, on: first)
        #expect(tail == "Apply (20,80) [v1.3]\n" + delta)
        let original = try #require(eye.binding(label: "Guide", surface: scope))
        #expect(original.pointID == "v1.1")
        #expect(eye.binding(label: "Badge", surface: scope) == nil)

        let next = eye.record(header(200), id: "222222222222", surface: scope)
        #expect(eye.additionalObservations(extra, on: first).isEmpty)
        let renamed = "?Badge (21,80)\n> Guide (21,40)\nApply (40,160)"
        let repeated = eye.annotate(renamed + "\n! Shortcut F2", on: next, survey: true)
        #expect(!repeated.contains("opportunities"))
        #expect(eye.rebind(original, surface: scope)?.pointID == "v2.2")

        let changed = eye.record(header(200), id: "333333333333", surface: scope)
        let update = eye.annotate(renamed + "\n! Shortcut F3", on: changed, survey: true)
        #expect(update.hasSuffix(#"{"opportunities":{"detail":"Shortcut F3"}}"#))
        eye.resetOpportunities()
        let corrected = eye.record(header(200), id: "444444444444", surface: scope)
        let fresh = eye.annotate(renamed, on: corrected, survey: true)
        #expect(fresh.hasSuffix(#"{"opportunities":{"entry":"v4.2","hover":"v4.1"}}"#))
        #expect(eye.rebind(original, surface: scope)?.pointID == "v4.2")
        let other = eye.record(header(100), id: "555555555555", surface: UUID())
        #expect(eye.annotate(rows, on: other, survey: true).contains("opportunities"))
    }

    @Test func aTrackedTargetRequiresANewPointFromTheSameSurface() throws {
        let eye = SkydiveVision()
        let surface = UUID()
        let first = eye.record(header(100), id: "111111111111", surface: surface)
        _ = eye.annotate("Options (10,20)\nClose (80,50)", on: first, survey: true)
        let binding = try #require(eye.binding(pointID: "v1.1", surface: surface))
        #expect(binding.label == "Options" && binding.position == CGPoint(x: 0.1, y: 0.2))
        #expect(eye.binding(xy: "10, 20", frameID: "111111111111", surface: surface)?.identity == binding.identity)
        #expect(eye.binding(xy: "10.1,20", frameID: "111111111111", surface: surface) == nil)
        #expect(eye.rebind(binding, surface: surface) == nil)

        let second = eye.record(header(200), id: "222222222222", surface: surface)
        _ = eye.annotate("Options (21,42)", on: second)
        #expect(eye.rebind(binding, surface: surface) == nil)
        _ = eye.annotate("Close (160,100)\nOptions (22,42)", on: second, survey: true)
        let updated = try #require(eye.rebind(binding, surface: surface))
        #expect(updated.frame == 2 && updated.pointID == "v2.3" && updated.identity == binding.identity)
        #expect(eye.binding(xy: "22,42", frameID: "111111111111", surface: surface) == nil)
        #expect(eye.binding(pointID: "v1.1", surface: surface) == nil)
        #expect(eye.binding(pointID: "v2.1", surface: surface) == nil)
        #expect(eye.rebind(binding, surface: UUID()) == nil)
        let data = try JSONEncoder().encode(["point_id": updated.pointID])
        let resolved = try #require(eye.resolve(data, surface: surface))
        let wire = try JSONDecoder().decode([String: String].self, from: resolved)
        #expect(wire == ["frame_id": "222222222222", "xy": "22,42"])
    }

    @Test func changedOrAmbiguousControlsBreakTrackingEvenWhenTheOriginalReturns() throws {
        let surface = UUID()
        let original = "Options (10,20)"
        for replacement in [
            "Options (10,20)\nOptions (80,20)", "Options (10,20)\nClose (10,20)", "Options (82,20)",
            "Close (10,20)", "Panel", "?Options (10,20)",
        ] {
            let eye = SkydiveVision()
            func observe(_ text: String, id: String) {
                let frame = eye.record(header(100), id: id, surface: surface)
                _ = eye.annotate(text, on: frame, survey: true)
            }
            observe(original, id: "111111111111")
            let before = try #require(eye.binding(label: "Options", surface: surface))
            observe(replacement, id: "222222222222")
            #expect(eye.rebind(before, surface: surface) == nil)
            observe(original, id: "333333333333")
            #expect(eye.rebind(before, surface: surface) == nil)
            #expect(eye.binding(label: "Options", surface: surface)?.pointID == "v3.1")
        }
    }

    @Test func oldCapturesAndNewReadOnlyEvidenceCannotAuthorizeAPlan() throws {
        let eye = SkydiveVision()
        let scope = UUID()
        let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
        let facts = "Option (10,20)"
        func observe(_ id: String, _ stamp: Int, surface: UUID) {
            let frame = eye.record(header(100), id: id, surface: surface, capturedUptimeMS: stamp)
            _ = eye.annotate(facts, on: frame, survey: true)
        }
        observe("111111111111", now - 12_001, surface: scope)
        #expect(eye.binding(label: "Option", surface: scope) == nil)
        #expect(eye.contains(label: "Option", surface: scope) == nil)
        #expect(eye.layoutSignature(on: scope) == nil)
        observe("222222222222", now - 20, surface: scope)
        let point = try #require(eye.binding(label: "Option", surface: scope))
        observe("333333333333", now - 30, surface: scope)
        #expect(eye.rebind(point, surface: scope) == nil)
        #expect(eye.binding(label: "Option", surface: scope) == nil)
        observe("444444444444", now - 15, surface: scope)
        let prior = try #require(eye.binding(label: "Option", surface: scope))
        _ = eye.record(header(120), id: nil, surface: scope, evidenceOnly: true)
        #expect(eye.binding(label: "Option", surface: scope) == nil)
        observe("555555555555", now - 10, surface: scope)
        #expect(eye.rebind(prior, surface: scope) == nil)
        let latest = try #require(eye.binding(label: "Option", surface: scope))
        let other = UUID()
        observe("666666666666", now, surface: other)
        #expect(eye.rebind(latest, surface: other) == nil)
    }

    @Test func backgroundFactsWaitForAnOrdinaryDecisionUnlessTheStateChanges() async throws {
        let eye = SkydiveEye()
        let prior = "Items: 2\nOne (10,20)\nTwo (10,40)"
        eye.supplement {
            .init(
                tag: "#2", facts: "List moved", raw: "Items: 2\nTwo (40,80)\nOne (20,40)\n! Shortcut F2",
                comparedWith: prior)
        }
        await eye.finish()
        #expect(eye.takeForGap() == nil)
        #expect(eye.take()?.contains("List moved") == true)
        eye.reset()
        eye.supplement {
            .init(tag: "#3", facts: "Items changed", raw: "Items: 3\nOne (10,20)\nTwo (10,40)", comparedWith: prior)
        }
        await eye.finish()
        #expect(eye.takeForGap()?.contains("Items changed") == true)
        #expect(eye.take() == nil)
    }

    @Test func delayedDetailsAreHistoryWithoutCoordinatesAfterInput() async throws {
        let eye = SkydiveEye()
        eye.supplement {
            .init(tag: "h1 #3", facts: "Target [v3.2]", raw: "Details (10,20)\nShortcut Z")
        }
        await eye.finish()
        eye.dispatched()
        #expect(eye.takeForGap() == nil)
        let note = try #require(eye.take())
        #expect(note.contains("Earlier view") && note.contains("Shortcut Z") && note.contains("h1 #3"))
        #expect(!note.contains("v3.2") && !note.contains("(10,20)"))
        #expect(eye.take() == nil)
    }

    @Test func liveEvidenceCannotRebindCurrentPointsAndCanBeReusedOnIdenticalPixels() throws {
        let vision = SkydiveVision()
        let scope = UUID()
        let anchor = vision.record(header(100), id: "123456abcdef", surface: scope)
        _ = vision.annotate("Option (10,20)", on: anchor, survey: true)
        let note = vision.record(header(120), id: "111111111111", surface: scope, evidenceOnly: true)
        let raw = "Another (30,40)"
        vision.remember(raw, for: note, previous: nil, question: SkydiveVision.survey)
        #expect(vision.latest?.number == anchor.number)
        #expect(note.id == nil && vision.frame("#2", surface: scope)?.png == note.png)
        #expect(vision.annotate(raw, on: note, survey: true) == raw)
        #expect(vision.resolve(Data(#"{"point_id":"v1.1"}"#.utf8), surface: scope) != nil)
        #expect(vision.resolve(Data(#"{"point_id":"v2.1"}"#.utf8), surface: scope) == nil)
        let verified = vision.record(note.png, id: "234567abcdef", surface: scope)
        #expect(vision.answer(for: verified, previous: nil, question: SkydiveVision.survey) == raw)
        #expect(vision.annotate(raw, on: verified, survey: true).contains("v3.1"))
    }

    @Test func changingInstructionDropsInFlightUpdatesEvenIfReaderIgnoresCancellation() async throws {
        let signals = SkydiveSignals()
        signals.begin(UUID(), on: .init(id: UUID(), app: "Viewer"))
        let (started, start) = AsyncStream<Void>.makeStream()
        let (done, end) = AsyncStream<Void>.makeStream()
        signals.eye.supplement {
            start.yield()
            defer { end.yield() }
            try? await Task.sleep(for: .seconds(2))
            return .init(tag: "#1", facts: "Old panel", raw: "Old panel")
        }
        for await _ in started { break }
        signals.correct("Different goal")
        for await _ in done { break }
        #expect(signals.take() == nil)
    }

    @Test func eyeCombinesUnconsumedUpdatesAndExpiresThemOnSwitch() throws {
        let signals = SkydiveSignals()
        let first = SkydiveScreenContext(id: UUID(), app: "Browser", focus: "window", isBrowser: true)
        signals.begin(UUID(), on: first)
        signals.push(controls: "Refresh", page: "List 1")
        signals.push(controls: nil, page: "List 2")
        let report = try #require(signals.take())
        #expect(report.contains("Refresh") && report.contains("List 2"))
        #expect(!report.contains("List 1"))
        #expect(signals.take() == nil)
        signals.push(controls: "Old", page: "Old")
        let oldScope = signals.memoryScope
        signals.update(.init(id: UUID(), app: "Browser", focus: "window", isBrowser: true))
        #expect(signals.memoryScope != oldScope)
        #expect(signals.take() == nil)
        signals.end()
        #expect(signals.memoryScope == nil)
    }

    @Test func oldCleanupAndOutOfOrderLocalFramesDoNotCrossCommands() throws {
        let signals = SkydiveSignals()
        let old = UUID()
        let new = UUID()
        let app = SkydiveScreenContext(id: UUID(), app: "Viewer", bundle: "test.viewer")
        signals.begin(old, on: app)
        signals.begin(new, on: app)
        let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) - 50
        signals.observed(through: now)
        let bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        func change(_ time: Int, _ percent: Int) -> SkydiveScreenContext.Change? {
            .init(bounds: bounds, changedPercent: percent, capturedUptimeMS: time)
        }
        signals.push(change: change(now - 10, 30))
        #expect(signals.take() == nil)
        signals.push(change: change(now + 20, 20))
        signals.push(change: change(now + 10, 40))
        signals.end(ifOwner: old)
        let report = try #require(signals.take())
        #expect(report.contains("20%") && report.contains("u1 h0") && !report.contains("40%"))
        #expect(!signals.superseded(now))
        signals.push(change: change(now + 30, 45))
        #expect(signals.superseded(now + 20))
        #expect(!signals.superseded(now + 30))
        #expect(!signals.superseded(nil))
        signals.observed(through: now + 40)
        #expect(!signals.superseded(now))
        #expect(signals.take() == nil)
        signals.push(controls: "stale", page: "stale")
        signals.sendingInput()
        signals.correct("Choose another")
        #expect(signals.take() == nil)
        #expect(signals.tag("ear").contains("u2 h1"))
        signals.end(ifOwner: new)
        #expect(signals.memoryScope == nil)
    }
}
