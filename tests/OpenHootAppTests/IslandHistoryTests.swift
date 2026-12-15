import Foundation
import Observation
import Synchronization
import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// The island opens on the newest tasks at any time; its ring shows only what needs attention now
/// (owner 2026-12-01, docs/guides/usage.md).
@Suite @MainActor
struct IslandHistoryTests {
    private func model() -> ActivityOverlayModel {
        ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720,
                topY: 900, screenWidth: 1440))
    }

    /// Started a minute before it ended, or before now while it has not ended.
    private static func task(
        _ id: String, seq: Int, _ status: TaskSnapshot.Status, endedSecondsAgo: Double? = nil,
        startedSecondsAgo: Double? = nil
    ) -> TaskSnapshot {
        let now = Date().timeIntervalSince1970 * 1000
        let finished = endedSecondsAgo.map { now - $0 * 1000 }
        let started = startedSecondsAgo.map { now - $0 * 1000 } ?? (finished ?? now) - 60_000
        return TaskSnapshot(
            id: id, seq: seq, origin: .user, kind: .research, title: "任务 \(id)",
            dispatchText: "请求 \(id)", status: status, progress: nil,
            summary: status == .done ? "摘要 \(id)" : nil, detail: nil,
            startedAt: started, finishedAt: finished, revision: 1)
    }

    @Test func aSpokenRequestCanDispatchSeveralTasksAndRetriesDoNotInflateCompletion() {
        let model = model()
        let saved = Self.task("old", seq: 1, .done)
        model.apply(.snapshot(state: .initial, transcript: nil, tasks: [saved]))
        model.apply(.taskArchived(Self.task("archive", seq: 2, .failed)))
        #expect(model.openHootTaskStatistics.isEmpty)

        var first = Self.task("a", seq: 3, .asking)
        var second = Self.task("b", seq: 4, .waiting)
        model.apply(.task(first))
        model.apply(.cue(.dispatch, taskId: first.id, wakeID: "request"))
        model.apply(.cue(.dispatch, taskId: second.id, wakeID: "request"))
        model.apply(.task(second))
        for _ in 0..<2 { model.apply(.openHootTaskEnded(wakeID: "request", dispatched: true)) }
        #expect(model.openHootTaskStatistics.handled == 1)
        #expect(model.openHootTaskStatistics.tasks == 2)
        #expect(model.openHootTaskStatistics.needsReply == 1)
        #expect(model.openHootTaskStatistics.waiting == 1)
        #expect(model.openHootTaskStatistics.resolved == 0)

        first.status = .failed
        model.apply(.task(first))
        #expect(model.openHootTaskStatistics.failed == 1)
        model.apply(.cue(.dispatch, taskId: first.id, wakeID: "retry"))
        first.status = .running
        first.revision = 2
        model.apply(.task(first))
        #expect(model.openHootTaskStatistics.running == 1)
        #expect(model.openHootTaskStatistics.resolved == 0)
        first.status = .done
        first.session = .init(executor: "codex", id: "private")
        second.status = .cancelled
        second.session = .init(executor: "claude", id: "private")
        model.apply(.task(first))
        model.apply(.task(second))
        model.apply(.taskArchived(first))
        model.apply(.tasksCleared(ids: [first.id]))
        model.apply(.snapshot(state: .initial, transcript: nil, tasks: [saved, second]))
        let stats = model.openHootTaskStatistics
        #expect(stats.tasks == 2 && stats.resolved == 1 && stats.done == 1)
        #expect(stats.cancelled == 1 && stats.failed == 0)
        #expect(stats.claude == 1 && stats.codex == 1)
        model.apply(.recordRemoved(id: first.id))
        #expect(model.openHootTaskStatistics.tasks == 1)
        #expect(model.openHootTaskStatistics.codex == 0)
    }

    @Test func aSpokenRequestAndItsTasksCanOnlyUseTheGrantAtWake() {
        let model = model()
        var events: [UsageEvent] = []
        func dispatchAndFinish(_ wake: String, seq: Int) {
            model.apply(.cue(.dispatch, taskId: wake, wakeID: wake))
            model.apply(.openHootTaskEnded(wakeID: wake, dispatched: true))
            model.apply(.task(Self.task(wake, seq: seq, .done)))
        }

        model.apply(.wake(id: "before-opt-in"))
        model.onTaskUsage = { events.append($0) }
        model.apply(.wake(id: "before-opt-in"))
        dispatchAndFinish("before-opt-in", seq: 1)
        model.apply(.wake(id: "revoked"))
        model.apply(.cue(.dispatch, taskId: "pending", wakeID: "revoked"))
        model.onTaskUsage = nil
        model.onTaskUsage = { events.append($0) }
        model.apply(.task(Self.task("pending", seq: 2, .failed)))
        dispatchAndFinish("revoked", seq: 3)
        model.apply(.openHootTaskEnded(wakeID: "unknown", dispatched: false))
        #expect(events.isEmpty)
        #expect(model.openHootTaskStatistics.handled == 2 && model.openHootTaskStatistics.noAction == 1)
        #expect(model.openHootTaskStatistics.done == 2 && model.openHootTaskStatistics.failed == 1)

        model.apply(.wake(id: "one"))
        model.apply(.wake(id: "two", pendingWakeIDs: ["one"]))
        dispatchAndFinish("two", seq: 4)
        for _ in 0..<2 { model.apply(.openHootTaskEnded(wakeID: "one", dispatched: false)) }
        #expect(events == [.request(handled: true), .task(.done, failure: nil), .request(handled: false)])
        #expect(model.openHootTaskStatistics.handled == 3 && model.openHootTaskStatistics.noAction == 2)
    }

    @Test func deferredFollowUpsNeverAcquireANewerGrantAndStandaloneRetriesStillReport() {
        let model = model()
        var events: [UsageEvent] = []
        func finish(_ id: String, wake: String?, seq: Int) {
            model.apply(.cue(.dispatch, taskId: id, wakeID: wake))
            model.apply(.task(Self.task(id, seq: seq, .done)))
        }

        model.apply(.wake(id: "off"))
        model.apply(.openHootTaskEnded(wakeID: "off", dispatched: true))
        model.onTaskUsage = { events.append($0) }
        model.apply(.wake(id: "old", pendingWakeIDs: ["off"]))
        model.apply(.openHootTaskEnded(wakeID: "old", dispatched: true))
        #expect(events == [.request(handled: true)])
        model.onTaskUsage = nil
        model.onTaskUsage = { events.append($0) }
        model.apply(.wake(id: "new", pendingWakeIDs: ["off", "old"]))
        model.apply(.openHootTaskEnded(wakeID: "new", dispatched: true))
        model.apply(.wake(id: "later", pendingWakeIDs: ["off", "old", "new"]))
        finish("t1", wake: "off", seq: 1)
        finish("t2", wake: "old", seq: 2)
        #expect(events == [.request(handled: true), .request(handled: true)])
        finish("t3", wake: "new", seq: 3)
        finish("retry", wake: nil, seq: 4)
        #expect(events.suffix(2) == [.task(.done, failure: nil), .task(.done, failure: nil)])
        #expect(events.count == 4 && model.openHootTaskStatistics.done == 4)
    }

    @Test func overlappingRequestsSurviveToastHistoryButAbandonedOnesAreForgotten() {
        let model = model()
        var events: [UsageEvent] = []
        model.onTaskUsage = { events.append($0) }
        model.apply(.wake(id: "abandoned"))
        model.apply(.wake(id: "slow"))
        for index in 1...20 {
            let id = "fast-\(index)"
            model.apply(.wake(id: id, pendingWakeIDs: ["slow"]))
            model.apply(.openHootTaskEnded(wakeID: id, dispatched: false))
        }
        model.apply(.openHootTaskEnded(wakeID: "slow", dispatched: true))
        model.apply(.openHootTaskEnded(wakeID: "abandoned", dispatched: true))
        #expect(events.count == 21 && events.last == .request(handled: true))
        #expect(model.openHootTaskStatistics.handled == 2 && model.openHootTaskStatistics.noAction == 20)
    }

    @Test func longRunningTasksCanFinishAfterLeavingHomeStatistics() {
        var activity = OpenHootTaskActivity()
        var events: [UsageEvent] = []
        activity.onUsage = { events.append($0) }
        for id in ["long", "revoked"] {
            activity.dispatch(id, live: Self.task(id, seq: 0, .running), archived: nil)
        }
        let recent = (1...OpenHootTaskStatistics.limit).map { Self.task(String($0), seq: $0, .running) }
        for task in recent { activity.dispatch(task.id, live: task, archived: nil) }
        #expect(activity.summary().running == OpenHootTaskStatistics.limit)
        #expect(activity.tracks("long") && activity.tracks("revoked"))
        let done = Self.task("long", seq: 0, .done)
        activity.updateArchive(done)
        #expect(events.isEmpty)
        activity.replaceLive(recent)
        activity.updateLive(done)
        activity.updateArchive(done)
        #expect(events == [.task(.done, failure: nil)])
        #expect(!activity.tracks("long"))
        #expect(activity.summary().done == 0 && activity.summary().tasks == OpenHootTaskStatistics.limit)
        activity.onUsage = nil
        #expect(!activity.tracks("revoked"))
        activity.updateLive(Self.task("revoked", seq: 0, .done))
        #expect(events.count == 1)
    }

    @Test(arguments: ["executor.node_missing", "executor.node_not_found"])
    func missingNodeIsAlwaysASetupFailure(_ code: String) {
        var activity = OpenHootTaskActivity()
        var events: [UsageEvent] = []
        activity.onUsage = { events.append($0) }
        var task = Self.task("node", seq: 1, .running)
        activity.dispatch(task.id, live: task, archived: nil)
        task.status = .failed
        task.summaryProblem = CoreProblem(code, ["path": "private"], text: "private")
        activity.updateLive(task)
        #expect(events == [.task(.failed, failure: .setup)])
    }

    @Test func taskStatisticsIgnoreChangesToUnrelatedHistory() {
        let model = model()
        model.archivedTasks = (1...1_000).map { Self.task("old-\($0)", seq: $0, .failed) }
        let live = Self.task("current", seq: 1_001, .running)
        model.apply(.task(live))
        model.apply(.cue(.dispatch, taskId: live.id, wakeID: "request"))
        let changes = Mutex(0)
        withObservationTracking {
            #expect(model.openHootTaskStatistics.running == 1)
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        model.apply(.taskArchived(Self.task("old-1", seq: 1, .done)))
        model.apply(.task(Self.task("other", seq: 1_002, .done)))
        #expect(changes.withLock { $0 } == 0)
        #expect(model.openHootTaskStatistics.tasks == 1)
        model.apply(.task(Self.task(live.id, seq: live.seq, .done)))
        #expect(changes.withLock { $0 } == 1)
        #expect(model.openHootTaskStatistics.done == 1)
    }

    @Test func liveTaskShadowsAnEarlierArchiveUntilClearedOrMissingOnReconnect() {
        let model = model()
        var archived = Self.task("a", seq: 1, .done)
        archived.session = .init(executor: "codex", id: "private")
        model.apply(.taskArchived(archived))
        var live = Self.task("a", seq: 1, .running)
        model.apply(.snapshot(state: .initial, transcript: nil, tasks: [live]))
        model.apply(.cue(.dispatch, taskId: live.id, wakeID: nil))
        #expect(model.openHootTaskStatistics.running == 1 && model.openHootTaskStatistics.codex == 0)
        model.apply(.tasksCleared(ids: [live.id]))
        #expect(model.openHootTaskStatistics.done == 1 && model.openHootTaskStatistics.codex == 1)

        live.kind = .answer
        model.apply(.snapshot(state: .initial, transcript: nil, tasks: [live]))
        #expect(model.openHootTaskStatistics.isEmpty)
        archived.status = .failed
        model.apply(.taskArchived(archived))
        #expect(model.openHootTaskStatistics.isEmpty)
        model.apply(.snapshot(state: .initial, transcript: nil, tasks: []))
        #expect(model.openHootTaskStatistics.failed == 1 && model.openHootTaskStatistics.codex == 1)
        model.apply(.recordRemoved(id: live.id))
        model.apply(.taskArchived(archived))
        #expect(model.openHootTaskStatistics.isEmpty)
    }

    @Test func immediateResponsesDoNotCountAsCompletedAgentTasks() {
        let model = model()
        var answer = Self.task("answer", seq: 1, .done)
        answer.kind = .answer
        model.apply(.task(answer))
        model.apply(.cue(.done, taskId: answer.id, wakeID: "quick"))
        model.apply(.openHootTaskEnded(wakeID: "quick", dispatched: true))
        model.apply(.openHootTaskInput(wakeID: "input", text: "never retained by the summary"))
        model.apply(.openHootTaskEnded(wakeID: "input", dispatched: true))
        model.apply(.openHootTaskEnded(wakeID: "empty", dispatched: false))
        let stats = model.openHootTaskStatistics
        #expect(stats.handled == 2 && stats.noAction == 1)
        #expect(stats.tasks == 0 && stats.resolved == 0)
    }

    @Test func taskActivityKeepsSeparateWindowsAndResetsOnLaunch() {
        var activity = OpenHootTaskActivity()
        for index in 0...OpenHootTaskStatistics.limit {
            let id = String(index)
            activity.requestEnded(id, handled: index != 0)
            activity.confirmComputerUse(index == 0)
            let task = Self.task(id, seq: index, index == 0 ? .failed : .done)
            activity.dispatch(id, live: task, archived: nil)
        }
        #expect(!activity.tracks("0"))
        activity.updateArchive(Self.task("0", seq: 0, .failed))
        let stats = activity.summary()
        #expect(stats.handled == 100 && stats.noAction == 0)
        #expect(stats.approved == 0 && stats.declined == 100)
        #expect(stats.done == 100 && stats.failed == 0)
        #expect(OpenHootTaskActivity().summary().isEmpty)
    }

    @Test func aTaskThatEndedStaysOnTheRingForItsRetentionOnly() {
        let model = model()
        model.apply(.task(Self.task("fresh", seq: 1, .done, endedSecondsAgo: 2)))
        model.apply(.task(Self.task("old", seq: 2, .failed, endedSecondsAgo: 16)))
        #expect(ActivityOverlayModel.ringRetention == 15)
        #expect(model.ringTasks.map(\.id) == ["fresh"])
        #expect(model.busy)
        #expect(Set(model.islandTasks.map(\.id)) == ["fresh", "old"])
    }

    @Test func runningAndQuestionsStayOnTheRingWhileEndedOnesLeave() {
        let model = model()
        model.apply(.task(Self.task("r", seq: 1, .running)))
        model.apply(.task(Self.task("a", seq: 2, .asking)))
        model.apply(.task(Self.task("c", seq: 3, .cancelled, endedSecondsAgo: 30)))
        #expect(model.ringTasks.map(\.id) == ["r", "a"])
    }

    @Test func nothingToAttendToHidesTheRing() {
        let model = model()
        model.apply(.taskArchived(Self.task("d", seq: 1, .done, endedSecondsAgo: 120)))
        #expect(model.ringTasks.isEmpty)
        #expect(!model.busy)
        #expect(model.layout.width == model.geometry.notchWidth)
    }

    @Test func hoveringOpensTheHistoryWithNothingOnTheRing() {
        let model = model()
        model.apply(.taskArchived(Self.task("d", seq: 1, .done, endedSecondsAgo: 120)))
        model.pointer(inside: true)
        model.click()
        #expect(model.showsDetail)
        #expect(model.detailTask?.id == "d")
    }

    @Test func theListHoldsTheNewestTenWithEveryOpenTaskAmongThem() {
        let model = model()
        // An old waiting task, then twelve that ended after it.
        model.apply(.task(Self.task("w", seq: 0, .waiting, startedSecondsAgo: 3_600)))
        for index in 1...12 {
            model.apply(
                .taskArchived(
                    Self.task("d\(index)", seq: index, .done, endedSecondsAgo: Double(100 - index)))
            )
        }
        let listed = model.islandTasks.map(\.id)
        #expect(ActivityOverlayModel.historyLimit == 10)
        #expect(listed.count == 10)
        #expect(listed.contains("w"))
        #expect(!listed.contains("d1") && !listed.contains("d3"))
        #expect(listed.contains("d4") && listed.last == "d12")
    }
}
