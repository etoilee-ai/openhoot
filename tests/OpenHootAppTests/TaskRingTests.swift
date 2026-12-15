import XCTest

@testable import OpenHootClient
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPageRendering
@testable import OpenHootPresentation
@testable import OpenHootViews

final class TaskRingTests: XCTestCase {
    private func task(
        _ seq: Int, _ status: TaskSnapshot.Status, resultMode: TaskSnapshot.ResultMode? = nil
    ) -> TaskSnapshot {
        TaskSnapshot(
            id: "t\(seq)", seq: seq, origin: .user, kind: .research, title: "任务 \(seq)",
            dispatchText: "",
            status: status, progress: nil, summary: nil, detail: nil, startedAt: Double(seq),
            finishedAt: nil, resultMode: resultMode)
    }

    private func segment(_ seq: Int, _ status: TaskSnapshot.Status) -> TaskRing.Segment {
        TaskRing.Segment(id: "t\(seq)", status: status)
    }

    func testTheRingKeepsTheThreeLatestTasksInDispatchOrder() {
        let tasks = [
            task(1, .done), task(2, .failed), task(3, .cancelled), task(4, .running),
            task(5, .done),
        ]
        XCTAssertEqual(
            TaskRing.latest(tasks),
            [segment(3, .cancelled), segment(4, .running), segment(5, .done)])
        XCTAssertEqual(
            TaskRing.latest(Array(tasks.prefix(2))), [segment(1, .done), segment(2, .failed)])
    }

    func testResultPresentationStaysInsideItsTaskRingAndOnlyTurnsGreenWhenShown() {
        let tasks = [task(1, .done), task(2, .done, resultMode: .pending)]
        XCTAssertEqual(TaskRing.latest(tasks), [segment(1, .done), segment(2, .running)])
        let waiting = TaskRing.latest(tasks, presentations: ["t2": .running])
        XCTAssertEqual(
            waiting,
            [segment(1, .done), segment(2, .running)])
        let shown = TaskRing.latest(tasks, presentations: ["t2": .done])
        XCTAssertEqual(shown.map(\.status), [.done, .done])
        XCTAssertEqual(TaskRing.reaction(from: waiting, to: shown), .done)
        XCTAssertEqual(
            TaskRing.latest(tasks, presentations: ["t1": .done, "t2": .running]).count, 2)
    }

    func testANewTaskShiftingAFullRingPopsInsteadOfReadingAsAFinish() {
        let before = [segment(1, .running), segment(2, .done), segment(3, .done)]
        let after = [segment(2, .done), segment(3, .done), segment(4, .running)]
        XCTAssertEqual(TaskRing.reaction(from: before, to: after), .arrived)
    }

    func testATaskThatStopsRunningAnswersWithItsOutcome() {
        let running = [segment(1, .done), segment(2, .running)]
        XCTAssertEqual(
            TaskRing.reaction(from: running, to: [segment(1, .done), segment(2, .done)]), .done)
        XCTAssertEqual(
            TaskRing.reaction(from: running, to: [segment(1, .done), segment(2, .failed)]), .failed)
        XCTAssertNil(
            TaskRing.reaction(from: running, to: [segment(1, .done), segment(2, .cancelled)]))
        XCTAssertNil(TaskRing.reaction(from: [], to: running))
    }
}
