import Foundation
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

    @Test func aSpokenRequestCanDispatchSeveralTasksAndReportEachAttemptOnce() {
        let model = model()
        var events: [UsageEvent] = []
        model.onTaskUsage = { events.append($0) }
        let saved = Self.task("old", seq: 1, .done)
        model.apply(.snapshot(state: .initial, transcript: nil, tasks: [saved]))
        model.apply(.taskArchived(Self.task("archive", seq: 2, .failed)))
        #expect(events.isEmpty)

        var first = Self.task("a", seq: 3, .asking)
        var second = Self.task("b", seq: 4, .waiting)
        model.apply(.wake(id: "request"))
        model.apply(.task(first))
        model.apply(.cue(.dispatch, taskId: first.id, wakeID: "request"))
        model.apply(.cue(.dispatch, taskId: second.id, wakeID: "request"))
        model.apply(.task(second))
        for _ in 0..<2 { model.apply(.openHootTaskEnded(wakeID: "request", dispatched: true)) }
        #expect(events == [.request(handled: true)])

        first.status = .failed
        model.apply(.task(first))
        #expect(!model.openHootTaskActivity.tracks(first.id))
        model.apply(.cue(.dispatch, taskId: first.id, wakeID: nil))
        model.apply(.task(first))
        first.status = .running
        first.revision = 2
        model.apply(.task(first))
        #expect(events == [.request(handled: true), .task(.failed, failure: .other)])
        first.status = .done
        first.session = .init(executor: "codex", id: "private")
        second.status = .cancelled
        second.session = .init(executor: "claude", id: "private")
        model.apply(.task(first))
        model.apply(.task(second))
        model.apply(.taskArchived(first))
        model.apply(.tasksCleared(ids: [first.id]))
        model.apply(.snapshot(state: .initial, transcript: nil, tasks: [saved, second]))
        #expect(
            events == [
                .request(handled: true), .task(.failed, failure: .other),
                .task(.done, failure: nil), .task(.cancelled, failure: nil),
            ])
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

        model.apply(.wake(id: "one"))
        model.apply(.wake(id: "two", pendingWakeIDs: ["one"]))
        dispatchAndFinish("two", seq: 4)
        for _ in 0..<2 { model.apply(.openHootTaskEnded(wakeID: "one", dispatched: false)) }
        #expect(events == [.request(handled: true), .task(.done, failure: nil), .request(handled: false)])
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
        #expect(events.count == 4)
    }

    @Test func replyCardsKeepOnlyTheOriginalTaskGrant() {
        let model = model()
        var events: [UsageEvent] = []
        func enable() { model.onTaskUsage = { events.append($0) } }
        func ask(_ id: String, seq: Int) {
            model.apply(.wake(id: id))
            model.apply(.task(Self.task(id, seq: seq, .running)))
            model.apply(.cue(.dispatch, taskId: id, wakeID: id))
            model.apply(.task(Self.task(id, seq: seq, .asking)))
        }
        func replyAndFinish(_ id: String, seq: Int, beforeDispatch: () -> Void = {}) {
            var reply = Self.task(id, seq: seq, .running)
            reply.revision = 2
            reply.clarificationAnswer = "Family"
            model.apply(.task(reply))
            beforeDispatch()
            model.apply(.cue(.dispatch, taskId: id))
            reply.clarificationAnswer = nil
            reply.status = .done
            model.apply(.task(reply))
            model.apply(.taskArchived(reply))
        }

        ask("off", seq: 1)
        enable()
        replyAndFinish("off", seq: 1)
        #expect(events.isEmpty)

        ask("revoked", seq: 2)
        model.onTaskUsage = nil
        enable()
        replyAndFinish("revoked", seq: 2)
        #expect(events.isEmpty)

        ask("delayed", seq: 3)
        replyAndFinish("delayed", seq: 3) {
            model.onTaskUsage = nil
            enable()
        }
        #expect(events.isEmpty)

        ask("eligible", seq: 4)
        model.apply(.wake(id: "unrelated"))
        replyAndFinish("eligible", seq: 4)
        #expect(events == [.task(.done, failure: nil)])
    }

    @Test func overlappingRequestsSurviveToastHistoryButAbandonedOnesAreForgotten() {
        let model = model()
        var events: [UsageEvent] = []
        model.onTaskUsage = { events.append($0) }
        model.apply(.wake(id: "abandoned"))
        model.apply(.wake(id: "slow"))
        model.apply(.wake(id: "follow-up", pendingWakeIDs: ["slow"]))
        model.apply(.openHootTaskEnded(wakeID: "follow-up", dispatched: true))
        for index in 1...20 {
            let id = "fast-\(index)"
            model.apply(.wake(id: id, pendingWakeIDs: ["slow", "follow-up"]))
            model.apply(.openHootTaskEnded(wakeID: id, dispatched: false))
        }
        // A repeated wake outside the toast history must not report the same end twice.
        model.apply(.wake(id: "follow-up", pendingWakeIDs: ["slow"]))
        model.apply(.openHootTaskEnded(wakeID: "follow-up", dispatched: true))
        model.apply(.openHootTaskEnded(wakeID: "slow", dispatched: true))
        model.apply(.openHootTaskEnded(wakeID: "abandoned", dispatched: true))
        #expect(events.count == 22)
        #expect(events.first == .request(handled: true) && events.last == .request(handled: true))
        #expect(events.dropFirst().dropLast().allSatisfy { $0 == .request(handled: false) })
    }

    @Test func longRunningTasksStillReportOnceAfterManyNewDispatches() {
        var activity = OpenHootTaskActivity()
        var events: [UsageEvent] = []
        activity.onUsage = { events.append($0) }
        for id in ["long", "revoked"] {
            activity.dispatch(id, live: Self.task(id, seq: 0, .running), archived: nil)
        }
        let recent = (1...100).map { Self.task(String($0), seq: $0, .running) }
        for task in recent { activity.dispatch(task.id, live: task, archived: nil) }
        #expect(activity.tracks("long") && activity.tracks("revoked"))
        let done = Self.task("long", seq: 0, .done)
        activity.updateArchive(done)
        #expect(events.isEmpty)
        activity.replaceLive(recent)
        activity.updateLive(done)
        activity.updateArchive(done)
        #expect(events == [.task(.done, failure: nil)])
        #expect(!activity.tracks("long"))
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

    @Test func taskUsageIgnoresChangesToUnrelatedHistory() {
        let model = model()
        var events: [UsageEvent] = []
        model.onTaskUsage = { events.append($0) }
        model.archivedTasks = (1...1_000).map { Self.task("old-\($0)", seq: $0, .failed) }
        let live = Self.task("current", seq: 1_001, .running)
        model.apply(.task(live))
        model.apply(.cue(.dispatch, taskId: live.id, wakeID: nil))
        model.apply(.taskArchived(Self.task("old-1", seq: 1, .done)))
        model.apply(.task(Self.task("other", seq: 1_002, .done)))
        #expect(events.isEmpty)
        model.apply(.task(Self.task(live.id, seq: live.seq, .done)))
        #expect(events == [.task(.done, failure: nil)])
    }

    @Test(arguments: [true, false])
    func liveTaskShadowsAnEarlierArchiveUntilClearedOrMissingOnReconnect(_ reconnect: Bool) {
        let model = model()
        var events: [UsageEvent] = []
        model.onTaskUsage = { events.append($0) }
        let archived = Self.task("a", seq: 1, .done)
        model.apply(.taskArchived(archived))
        let live = Self.task("a", seq: 1, .running)
        model.apply(.snapshot(state: .initial, transcript: nil, tasks: [live]))
        model.apply(.cue(.dispatch, taskId: live.id, wakeID: nil))
        #expect(events.isEmpty)
        if reconnect {
            model.apply(.snapshot(state: .initial, transcript: nil, tasks: []))
        } else {
            model.apply(.tasksCleared(ids: [live.id]))
        }
        model.apply(.taskArchived(archived))
        #expect(events == [.task(.done, failure: nil)])
    }

    @Test func removingARecordDropsItsPendingReport() {
        let model = model()
        var events: [UsageEvent] = []
        model.onTaskUsage = { events.append($0) }
        model.apply(.cue(.dispatch, taskId: "a", wakeID: nil))
        model.apply(.task(Self.task("a", seq: 1, .running)))
        model.apply(.recordRemoved(id: "a"))
        #expect(!model.openHootTaskActivity.tracks("a"))
        model.apply(.taskArchived(Self.task("a", seq: 1, .done)))
        #expect(events.isEmpty)
    }

    @Test func immediateResponsesReportRequestsWithoutTaskOutcomes() {
        let model = model()
        var events: [UsageEvent] = []
        model.onTaskUsage = { events.append($0) }
        var answer = Self.task("answer", seq: 1, .done)
        answer.kind = .answer
        model.apply(.wake(id: "quick"))
        model.apply(.task(answer))
        model.apply(.cue(.done, taskId: answer.id, wakeID: "quick"))
        model.apply(.openHootTaskEnded(wakeID: "quick", dispatched: true))
        model.apply(.wake(id: "input"))
        model.apply(.openHootTaskInput(wakeID: "input", text: "private"))
        model.apply(.openHootTaskEnded(wakeID: "input", dispatched: true))
        model.apply(.wake(id: "empty"))
        model.apply(.openHootTaskEnded(wakeID: "empty", dispatched: false))
        #expect(events == [.request(handled: true), .request(handled: true), .request(handled: false)])
    }

    @Test func onlyEligibleDispatchesKeepPendingOutcomes() {
        var activity = OpenHootTaskActivity()
        let task = Self.task("a", seq: 1, .running)
        activity.requestStarted("before", pendingWakeIDs: [])
        activity.dispatch(task.id, live: task, archived: nil)
        #expect(!activity.tracks(task.id))
        var events: [UsageEvent] = []
        activity.onUsage = { events.append($0) }
        activity.dispatch(task.id, live: task, archived: nil)
        #expect(activity.tracks(task.id))
        // A late follow-up from before sharing cannot complete the pending standalone attempt.
        activity.dispatch(task.id, live: task, archived: nil, wakeID: "before")
        #expect(!activity.tracks(task.id))
        activity.updateLive(Self.task(task.id, seq: 1, .done))
        #expect(events.isEmpty)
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
