import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootSupport

/// Wakes tasks on their timers and checks for questions when the person returns to this Mac.
/// It never judges a task's condition; it only tells the agent what happened.
@MainActor
final class TaskWakeups {
    enum Checkpoint: String {
        case woke
        case captureStarted = "capture.started"
    }

    private let ledger: TaskLedger
    private let now: () -> Double
    /// Milliseconds; replaced in tests.
    private let sleep: (Double) async throws -> Void
    private let handle: ([TaskEffect]) -> Void
    /// A task now asks the person a question OpenHoot put at a checkpoint.
    private let asked: (String) -> Void
    private var timer: Task<Void, Never>?
    private var armedFor: Double?
    private var sweepQueued = false
    private var closing = false
    /// A live voice session has exclusive use of the installed executor, even between utterances.
    var suspended = false {
        didSet {
            if suspended {
                timer?.cancel()
                timer = nil
                armedFor = nil
            } else {
                changed()
            }
        }
    }

    init(
        ledger: TaskLedger, now: @escaping () -> Double = nowMS,
        sleep: @escaping (Double) async throws -> Void = {
            try await Task.sleep(for: .milliseconds(max(0, $0)))
        },
        handle: @escaping ([TaskEffect]) -> Void,
        asked: @escaping (String) -> Void = { _ in }
    ) {
        self.asked = asked
        self.ledger = ledger
        self.now = now
        self.sleep = sleep
        self.handle = handle
    }

    func shutdown() {
        closing = true
        timer?.cancel()
        timer = nil
    }

    /// A task changed. The sweep runs on the next turn of the main actor, never inside
    /// the ledger change that called this.
    func changed() {
        guard !closing, !suspended, !sweepQueued else { return }
        sweepQueued = true
        Task { [weak self] in
            guard let self else { return }
            self.sweepQueued = false
            self.sweep()
        }
    }

    /// The person is back: due checkpoint questions are put, a week-long wait is confirmed, and
    /// timers that came due while the Mac slept fire now.
    func checkpoint(_ kind: Checkpoint) {
        guard !closing, !suspended else { return }
        let time = now()
        for task in ledger.tasks where task.status == TaskRecord.waiting {
            let since = max(task.waitingSince ?? time, task.keptAt ?? 0)
            let note = task.wait?.note ?? task.title
            let put =
                time - since >= TaskLedger.keepAliveAfter
                ? ledger.askToKeepWaiting(
                    task.id,
                    question: CoreProblem(
                        "task.keep_waiting", ["note": note], text: "这个任务已经等了 7 天（\(note)），还要继续等吗？"),
                    at: time)
                : ledger.askAtCheckpoint(task.id, at: time)
            if put { asked(task.id) }
        }
        sweep()
    }

    private func sweep() {
        guard !closing, !suspended else { return }
        let time = now()
        for task in ledger.tasks where task.deferred {
            guard let wait = task.wait else { continue }
            guard task.timerRuns, let wakeAt = wait.wakeAt, Self.due(task, wakeAt, at: time) <= time
            else { continue }
            let recent = Self.recentTimerTurns(task, at: time)
            guard recent < TaskLedger.timerTurnsPerDay else {
                // A task asking its agent's checkpoint question stays with that question.
                if task.status == TaskRecord.waiting,
                    ledger.askToKeepWaiting(
                        task.id,
                        question: CoreProblem(
                            "task.keep_waiting_turns", ["note": wait.note, "count": "\(recent)"],
                            text: "这个任务今天已经被定时叫醒 \(recent) 次（\(wait.note)），还要继续等吗？"),
                        at: time)
                {
                    asked(task.id)
                }
                continue
            }
            handle(
                ledger.wake(
                    task.id, reason: .timer, text: Self.timerText(wakeAt, at: time), at: time))
        }
        arm()
    }

    /// The earliest timer is the only one with a sleeping task.
    private func arm() {
        guard !closing, !suspended else { return }
        let time = now()
        let next = ledger.tasks.compactMap { task -> Double? in
            guard task.timerRuns, let wakeAt = task.wait?.wakeAt else { return nil }
            return Self.due(task, wakeAt, at: time)
        }.min()
        guard next != armedFor || timer == nil else { return }
        timer?.cancel()
        timer = nil
        armedFor = next
        guard let next else { return }
        let delay = next - now()
        timer = Task { [weak self, sleep] in
            do { try await sleep(delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.timer = nil
            self.armedFor = nil
            self.sweep()
        }
    }

    private static func recentTimerTurns(_ task: TaskRecord, at time: Double) -> Int {
        (task.timerTurns ?? []).filter { time - $0 < TaskLedger.day }.count
    }

    /// A timer turn comes no sooner than `TaskLedger.timerSpacing` after the task's previous one.
    /// A task that used up its day while its agent's checkpoint question is open keeps the question
    /// and runs its timer once a counted turn leaves the day; a waiting one is asked at once.
    private static func due(_ task: TaskRecord, _ wakeAt: Double, at time: Double) -> Double {
        let recent = (task.timerTurns ?? []).filter { time - $0 < TaskLedger.day }.sorted()
        var due = max(wakeAt, (recent.last ?? -.infinity) + TaskLedger.timerSpacing)
        if task.status != TaskRecord.waiting, recent.count >= TaskLedger.timerTurnsPerDay {
            due = max(due, recent[recent.count - TaskLedger.timerTurnsPerDay] + TaskLedger.day)
        }
        return due
    }

    /// Late by more than ten minutes: OpenHoot was not running or the Mac was asleep.
    static let lateAfter = 600_000.0

    static func timerText(_ wakeAt: Double, at time: Double) -> String {
        let set = AgentClock.local(wakeAt)
        let late = time - wakeAt
        guard late > lateAfter else { return "The time you set has come (\(set))." }
        let minutes = Int((late / 60_000).rounded())
        return
            "The time you set (\(set)) passed \(minutes) minutes ago while OpenHoot was not running or the Mac was asleep. Decide whether the work still makes sense now, and ASK before a step with outside effects that no tool will confirm."
    }
}
