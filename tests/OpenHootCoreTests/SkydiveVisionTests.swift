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

    @Test func assessmentIsSingleFlightDropsSupersededResultsAndDoesNotBlockInputs() async throws {
        let brain = SkydiveReflection()
        brain.goal = "Review the panel"
        brain.milestone = "Inspect the list"
        var frames = [Int]()
        var reports = [Int]()
        let (answers, sink) = AsyncStream<String>.makeStream()
        defer {
            sink.finish()
            brain.invalidate()
        }
        brain.check = { text in
            let sample = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            frames.append(try #require(sample?["frame"] as? Int))
            for await answer in answers { return answer }
            throw CancellationError()
        }
        brain.report = { event in
            if case .reflection(_, _, _, _, let frame?) = event { reports.append(frame) }
        }
        let answer = #"{"question":"Which panel?","answer":"Settings","evidence":"Settings title"}"#
        let limit = ContinuousClock.now + .milliseconds(400)
        brain.observe("Label (10,30)", frame: 1)
        brain.observe("Label (20,20)", frame: 2)
        brain.observe("Changed", frame: 3)
        while frames.isEmpty && .now < limit { await Task.yield() }
        #expect(frames == [3])
        brain.advance()
        brain.observe("Intermediate", frame: 4)
        brain.observe("Settings", frame: 5)
        sink.yield(answer)
        sink.yield(answer)
        while reports.isEmpty && .now < limit { await Task.yield() }
        #expect(frames == [3, 5])
        #expect(reports == [5])
        #expect(brain.take()?.contains("#5") == true)
        #expect(brain.take() == nil)
        brain.observe("Other", frame: 6)
        while frames.count < 3 && .now < limit { await Task.yield() }
        brain.invalidate()
        sink.yield(answer)
        await Task.yield()
        #expect(reports == [5] && brain.take() == nil)
    }
}
