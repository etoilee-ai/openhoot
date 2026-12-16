import Foundation
import Testing

@testable import OpenHootClient
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPageRendering
@testable import OpenHootPresentation
@testable import OpenHootViews

struct TaskResultPresentationTests {
    private func task(
        _ id: String = "one", status: TaskSnapshot.Status = .done, finishedAt: Double = 2
    )
        -> TaskSnapshot
    {
        TaskSnapshot(
            id: id, seq: 1, origin: .user, kind: .research, title: "Task", dispatchText: "Working",
            status: status, progress: nil, summary: "Summary", detail: "Result body", startedAt: 1,
            finishedAt: status == .running ? nil : finishedAt, resultMode: .generativeUI)
    }

    @Test func oneLineFailureIsShownOnceAndCanStillBeCopied() {
        var item = task(status: .failed)
        item.detail = item.summary
        #expect(item.islandResultDetail == nil)
        #expect(item.resultText == "Summary")
        item.detail = "A different explanation"
        #expect(item.islandResultDetail == item.detail)
        item.status = .done
        item.detail = item.summary
        #expect(item.islandResultDetail == item.summary)
    }

    @Test func initialHistoryAndRepeatedCuesDoNotGeneratePages() {
        var tracker = TaskResultTracker()
        #expect(
            tracker.receive(.snapshot(state: .initial, transcript: nil, tasks: [task()])).isEmpty)
        #expect(tracker.receive(.task(task())).isEmpty)
        #expect(tracker.receive(.cue(.done, taskId: "one")).isEmpty)
        #expect(
            tracker.receive(.snapshot(state: .initial, transcript: nil, tasks: [task()])).isEmpty)
    }

    @Test func completionsAreDeliveredOnceIncludingMissedReconnectAndNewExecutions() {
        var tracker = TaskResultTracker()
        _ = tracker.receive(
            .snapshot(state: .initial, transcript: nil, tasks: [task(status: .running)]))
        #expect(tracker.receive(.task(task())).map(\.id) == ["one"])
        #expect(tracker.receive(.task(task())).isEmpty)
        #expect(
            tracker.receive(
                .snapshot(state: .initial, transcript: nil, tasks: [task(), task("two")])
            )
            .map(\.id) == ["two"])
        _ = tracker.receive(.task(task(status: .running)))
        #expect(tracker.receive(.task(task(finishedAt: 3))).map(\.id) == ["one"])
        _ = tracker.receive(.tasksCleared(ids: ["one", "two"]))
        #expect(tracker.receive(.task(task(finishedAt: 3))).isEmpty)
    }

    @Test func emptyRunningFailedAndCancelledResultsDoNotTrigger() {
        var tracker = TaskResultTracker()
        for status in [TaskSnapshot.Status.running, .failed, .cancelled] {
            #expect(tracker.receive(.task(task(status: status))).isEmpty)
        }
        var result = task()
        result.detail = " \n"
        result.summary = nil
        #expect(tracker.receive(.task(result)).isEmpty)
        result.summary = "Summary only"
        #expect(result.resultText == "Summary only")
        #expect(tracker.receive(.task(result)).count == 1)
    }

    @Test func distinctTasksAndResultsPreserveTheirText() {
        var tracker = TaskResultTracker()
        #expect(tracker.receive(.task(task("one"))).first?.resultText == "Summary\n\nResult body")
        #expect(tracker.receive(.task(task("two"))).first?.id == "two")
    }

    @Test func anotherDevicesTaskNeverOpensAResultPage() {
        var tracker = TaskResultTracker()
        _ = tracker.receive(.snapshot(state: .initial, transcript: nil, tasks: []))
        var replica = task("00000000-0000-4000-8000-00000000000a:t1")
        replica.source = RecordSource(deviceId: "00000000-0000-4000-8000-00000000000a", deviceName: "iPhone")
        replica.resultMode = .pending
        #expect(tracker.receive(.taskArchived(replica)).isEmpty)
        replica.resultMode = .generativeUI
        #expect(tracker.receive(.taskArchived(replica)).isEmpty)
    }

    @Test func onlyGenerativeDecisionStartsAPageAndArchivedPendingResultCanFinish() {
        var tracker = TaskResultTracker()
        _ = tracker.receive(.snapshot(state: .initial, transcript: nil, tasks: []))
        var text = task("text")
        text.resultMode = .text
        #expect(tracker.receive(.task(text)).isEmpty)
        var legacy = task("legacy")
        legacy.resultMode = nil
        #expect(tracker.receive(.task(legacy)).isEmpty)
        var pending = task("pending")
        pending.resultMode = .pending
        #expect(tracker.receive(.task(pending)).isEmpty)
        _ = tracker.receive(.tasksCleared(ids: [pending.id]))
        pending.resultMode = .generativeUI
        #expect(tracker.receive(.taskArchived(pending)).map(\.id) == [pending.id])
        #expect(tracker.receive(.taskArchived(pending)).isEmpty)
        #expect(tracker.receive(.taskArchived(task("historical"))).isEmpty)
    }

    @Test func freshConnectionTracksArchivedPendingReplayButSuppressesFinishedHistory() {
        var tracker = TaskResultTracker()
        _ = tracker.receive(.snapshot(state: .initial, transcript: nil, tasks: []))
        #expect(tracker.receive(.taskArchived(task("historical"))).isEmpty)
        var result = task("routing")
        result.resultMode = .pending
        #expect(tracker.receive(.taskArchived(result)).isEmpty)
        result.resultMode = .generativeUI
        #expect(tracker.receive(.taskArchived(result)).map(\.id) == [result.id])
        #expect(tracker.receive(.taskArchived(result)).isEmpty)
        #expect(tracker.receive(.taskArchived(task("historical"))).isEmpty)
    }

}
