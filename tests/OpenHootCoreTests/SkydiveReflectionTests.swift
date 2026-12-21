import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication

@MainActor
struct SkydiveReflectionTests {
    private let answer = """
        {"question":"Is the filter available here?","answer":"The toolbar offers a different entry.",\
        "evidence":"The current list has no filter control."}
        """

    private func until(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .milliseconds(400)
        while !ready() && .now < deadline { await Task.yield() }
        try #require(ready())
    }

    @Test func ordinaryViewsDoNotAskForChecksAndOnlyProgressRearmsAnObstacle() async throws {
        let brain = SkydiveReflection()
        defer { brain.invalidate() }
        brain.goal = "Review the panel"
        brain.milestone = "Inspect the list"
        var requests = [String]()
        brain.check = { text in
            requests.append(text)
            return answer
        }
        brain.observe("Label (10,30)", frame: 1)
        brain.observe("Label (20,20)", frame: 2)
        brain.observe("Changed", frame: 3)
        await Task.yield()
        #expect(requests.isEmpty)
        brain.dispatched()
        brain.rejected()
        brain.observe("Toolbar (18, 32)", frame: 4)
        let receipt = "No matching item in the list."
        brain.challenge(.stalled, key: "local-only-key", evidence: receipt, frame: 4)
        try await until { requests.count == 1 }
        let packet = try #require(JSONSerialization.jsonObject(with: Data(requests[0].utf8)) as? [String: Any])
        #expect(packet["trigger"] as? String == "stalled")
        #expect(packet["receipt"] as? String == receipt)
        #expect(packet["earlier"] as? String == "Changed")
        #expect(packet["observation"] as? String == "Toolbar")
        #expect(!requests[0].contains("local-only-key"))
        #expect(brain.take()?.contains("different entry") == true)
        #expect(brain.take() == nil)
        brain.dispatched()
        brain.observe("Another view", frame: 5)
        brain.challenge(.stalled, key: "local-only-key", evidence: receipt, frame: 5)
        await Task.yield()
        #expect(requests.count == 1)
        brain.advanced()
        brain.challenge(.stalled, key: "local-only-key", evidence: receipt, frame: 5)
        try await until { requests.count == 2 }
        #expect(brain.take()?.contains("#5") == true)
    }

    @Test func assessmentIsSingleFlightDropsSupersededResultsAndDoesNotBlockInputs() async throws {
        let brain = SkydiveReflection()
        brain.goal = "Review the panel"
        var frames = [Int]()
        var reports = [Int]()
        var first: CheckedContinuation<String, Never>?
        defer {
            brain.invalidate()
            first?.resume(returning: answer)
        }
        brain.check = { text in
            let sample = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            frames.append(try #require(sample?["frame"] as? Int))
            if frames.count == 1 {
                let result = await withCheckedContinuation { first = $0 }
                #expect(Task.isCancelled)
                return result
            }
            return answer
        }
        brain.report = { event in
            if case .reflection(_, _, _, _, let frame?) = event { reports.append(frame) }
        }
        brain.challenge(.failed, key: "search", evidence: "Search unavailable.", frame: 3)
        try await until { first != nil }
        brain.dispatched()
        brain.challenge(.stalled, key: "scroll", evidence: "The list did not scroll.", frame: 4)
        brain.challenge(.contradiction, key: "filter", evidence: "The filter is missing.", frame: 5)
        brain.observe("Remaining items from this view", frame: 5)
        await Task.yield()
        #expect(brain.take() == nil && frames == [3])
        first?.resume(returning: answer)
        first = nil
        try await until { !reports.isEmpty }
        #expect(frames == [3, 5] && reports == [5])
        brain.rejected()
        #expect(brain.take() == nil)
    }

    @Test func correctionsDropOldEvidenceAndUnsafeRepliesStayPrivate() async throws {
        let brain = SkydiveReflection()
        defer { brain.invalidate() }
        brain.goal = "Find options"
        var calls = [String]()
        brain.check = { text in
            calls.append(text)
            return #"{"question":"Where?","answer":"desktop_mouse_click","evidence":"Point (10,20)"}"#
        }
        brain.report = { _ in Issue.record("Unexpected strategy check") }
        brain.observe("Obsolete", frame: 7)
        brain.challenge(.failed, key: "item", evidence: "Item unavailable.", frame: 6)
        brain.challenge(.failed, key: "input", evidence: "Unbound (10,20)", frame: 7)
        await Task.yield()
        #expect(calls.isEmpty)
        brain.invalidate()
        brain.challenge(.failed, key: "item", evidence: "Item unavailable.")
        try await until { !calls.isEmpty }
        #expect(!calls[0].contains("Obsolete"))
        #expect(brain.take() == nil)
    }
}
