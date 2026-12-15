import XCTest

@testable import OpenHootClient
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPageRendering
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
final class TaskResultLifecycleTests: XCTestCase {
    private func task(_ id: String = "result", start: Double = 1) -> TaskSnapshot {
        TaskSnapshot(
            id: id, seq: 1, origin: .user, kind: .research, title: "Research", dispatchText: "",
            status: .done, summary: "Summary", detail: "Original result", startedAt: start,
            finishedAt: start + 1)
    }

    private func visible(_ message: CoreMessage?) throws -> TaskSnapshot {
        guard case .task(let task) = message else {
            throw NSError(domain: "Expected task", code: 1)
        }
        return task
    }

    func testCompletionAndCueWaitForPresentationAndStayDeduplicated() throws {
        var lifecycle = TaskResultLifecycle()
        let result = task()
        lifecycle.begin(result)
        let waiting = try visible(lifecycle.receive(.task(result)))
        XCTAssertEqual(waiting, result)
        XCTAssertEqual(lifecycle.phases[result.id], .running)
        XCTAssertNil(lifecycle.receive(.cue(.done, taskId: result.id)))
        let completed = lifecycle.finish(TaskResultID(result), status: .done)
        XCTAssertEqual(try visible(completed.first), result)
        guard case .cue(.done, result.id, _) = completed.last else {
            return XCTFail("Missing presentation completion cue")
        }
        XCTAssertTrue(lifecycle.finish(TaskResultID(result), status: .done).isEmpty)
        XCTAssertNil(lifecycle.receive(.cue(.done, taskId: result.id)))
        XCTAssertEqual(try visible(lifecycle.receive(.task(result))), result)
    }

    func testPagesOffKeepTheCoreCompletionAndNeverRequestAPage() throws {
        var pagesEnabled = false
        var requests = 0
        let controller = ResultPageWindowController(
            pagesEnabled: { pagesEnabled },
            makeLoader: { _ in
                requests += 1
                throw URLError(.cancelled)
            })
        var delivered: [CoreMessage] = []
        controller.onUpdate = { message, _ in delivered.append(message) }
        var page = task()
        page.resultMode = .generativeUI
        var running = page
        running.status = .running
        controller.receive(.snapshot(state: .initial, transcript: nil, tasks: [running]))
        delivered.removeAll()
        controller.receive(.task(page))
        controller.receive(.cue(.done, taskId: page.id))
        XCTAssertEqual(try visible(delivered.first), page, "The text result is not held for a page")
        guard case .cue(.done, page.id, _) = delivered.last else {
            return XCTFail("The core's completion cue must still play")
        }
        controller.show(page)
        // Turning pages back on does not open pages for tasks that already finished.
        pagesEnabled = true
        controller.receive(.task(page))
        XCTAssertEqual(requests, 0)
        XCTAssertEqual(delivered.count, 3)
    }

    func testPendingPageCanBeReopenedBeforeItsCompletionGateReleases() throws {
        var lifecycle = TaskResultLifecycle()
        let result = task()
        lifecycle.begin(result)
        let waiting = try visible(lifecycle.receive(.task(result)))
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720,
                topY: 900,
                screenWidth: 1440))
        XCTAssertTrue(
            model.canShowResult(waiting),
            "A successful task retains its result while the page is pending"
        )
        model.resultPhases = lifecycle.phases
        XCTAssertEqual(waiting.resultText, result.resultText)
        XCTAssertTrue(
            model.canShowResult(waiting),
            "Page loading must retain a reopen action even before HTML is shown")
    }

    func testReconnectKeepsConcurrentPagesPendingIndependently() throws {
        var lifecycle = TaskResultLifecycle()
        let first = task("first")
        let second = task("second")
        lifecycle.begin(first)
        lifecycle.begin(second)
        _ = lifecycle.finish(TaskResultID(second), status: .done)
        guard
            case .snapshot(_, _, let tasks) = lifecycle.receive(
                .snapshot(state: .initial, transcript: nil, tasks: [first, second]))
        else {
            return XCTFail("Missing snapshot")
        }
        XCTAssertEqual(tasks.map(\.status), [.done, .done])
        XCTAssertEqual(lifecycle.phases, ["first": .running, "second": .done])
    }

    func testFailedPageCompletesSilentlyAsTheTextResult() throws {
        var lifecycle = TaskResultLifecycle()
        let result = task()
        let id = TaskResultID(result)
        lifecycle.begin(result)
        let failure = lifecycle.finish(id, status: .failed)
        XCTAssertEqual(try visible(failure.first).status, .done)
        XCTAssertEqual(try visible(failure.first).detail, result.detail)
        guard case .cue(let cue, let taskID, _) = failure.last else {
            return XCTFail("Missing completion cue")
        }
        XCTAssertEqual(cue, .done, "A failed page completes as the text result, not a failure")
        XCTAssertEqual(taskID, result.id)
        XCTAssertTrue(
            lifecycle.finish(id, status: .done).isEmpty, "A late page cannot complete it again")
        XCTAssertTrue(lifecycle.finish(id, status: .failed).isEmpty)
        lifecycle.discard(id)
        XCTAssertEqual(
            lifecycle.phases[result.id], .failed, "The failed page is never offered again")

        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        var page = result
        page.resultMode = .generativeUI
        XCTAssertTrue(model.canShowResult(page))
        model.resultPhases = lifecycle.phases
        XCTAssertFalse(model.canShowResult(page))
        XCTAssertEqual(
            TaskRing.latest([page], presentations: lifecycle.phases).map(\.status), [.done])
    }

    func testAPageThatFailsAfterAppearingDoesNotAnnounceCompletionAgain() throws {
        var lifecycle = TaskResultLifecycle()
        let result = task()
        let id = TaskResultID(result)
        lifecycle.begin(result)
        XCTAssertEqual(lifecycle.finish(id, status: .done).count, 2)
        let failure = lifecycle.finish(id, status: .failed)
        XCTAssertEqual(failure.count, 1, "The completion was announced when the page appeared")
        XCTAssertEqual(try visible(failure.first), result)
        XCTAssertEqual(
            lifecycle.phases[result.id], .failed, "The failed page is no longer offered")
    }

    func testArchivedPageFailureStaysClearedAndCompletesSilently() throws {
        var lifecycle = TaskResultLifecycle()
        let result = task()
        let id = TaskResultID(result)
        lifecycle.begin(result, cleared: true)
        _ = lifecycle.receive(.snapshot(state: .initial, transcript: nil, tasks: []))
        XCTAssertNotNil(lifecycle.pending(result.id))
        let failed = lifecycle.finish(id, status: .failed)
        guard case .cue(.done, _, _) = failed[1], case .tasksCleared = failed.last else {
            return XCTFail("Archived page must complete silently and remain cleared")
        }
        XCTAssertNil(lifecycle.pending(result.id))
        XCTAssertTrue(lifecycle.finish(id, status: .done).isEmpty)
        XCTAssertEqual(lifecycle.phases[result.id], .failed)
    }

    func testArchivedExecutionClearsImmediatelyAndLatePageCueDoesNotResurrectIt() throws {
        for status in [ResultPage.Status.done, .failed, .cancelled] {
            var lifecycle = TaskResultLifecycle()
            let result = task()
            let id = TaskResultID(result)
            lifecycle.begin(result)
            XCTAssertNil(lifecycle.receive(.cue(.done, taskId: result.id)))
            guard
                case .tasksCleared(let immediate) = lifecycle.receive(
                    .tasksCleared(ids: [result.id, "failed-execution"]))
            else { return XCTFail("Missing immediate clear for unrelated execution") }
            XCTAssertEqual(immediate, [result.id, "failed-execution"])
            let model = ActivityOverlayModel(
                geometry: NotchGeometry(
                    hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                    centerX: 720, topY: 900, screenWidth: 1440))
            model.apply(.task(result))
            model.apply(.tasksCleared(ids: immediate))
            XCTAssertFalse(model.busy)
            XCTAssertNotNil(lifecycle.pending(result.id))
            let messages = lifecycle.finish(id, status: status)
            XCTAssertEqual(try visible(messages.first), result)
            if status != .cancelled {
                guard case .cue(let cue, let taskID, _) = messages[1] else {
                    return XCTFail("Missing page result cue before clear")
                }
                XCTAssertEqual(cue, .done)
                XCTAssertEqual(taskID, result.id)
            }
            guard case .tasksCleared(let cleared) = messages.last else {
                return XCTFail("Page completion must clear its cue snapshot")
            }
            XCTAssertEqual(cleared, [result.id])
            for message in messages { model.apply(message) }
            XCTAssertTrue(model.tasks.isEmpty)
            XCTAssertFalse(model.busy)
            XCTAssertEqual(model.toast?.row != nil, status != .cancelled)
            XCTAssertNil(lifecycle.pending(result.id))
            XCTAssertEqual(lifecycle.phases.isEmpty, status != .failed)
            XCTAssertTrue(lifecycle.finish(id, status: .done).isEmpty)
        }
    }

    func testPageOpenedByHandThatFailsIsMarkedWithoutACue() {
        var lifecycle = TaskResultLifecycle()
        let result = task()
        let id = TaskResultID(result)
        XCTAssertTrue(
            lifecycle.finish(id, status: .failed).isEmpty,
            "A page opened by hand has no completion to announce")
        lifecycle.markFailed(result)
        XCTAssertEqual(lifecycle.phases[result.id], .failed)
        _ = lifecycle.receive(.snapshot(state: .initial, transcript: nil, tasks: []))
        lifecycle.discard(id)
        XCTAssertEqual(lifecycle.phases[result.id], .failed)
        XCTAssertNil(lifecycle.pending(result.id))

        var completing = TaskResultLifecycle()
        completing.begin(result)
        completing.markFailed(result)
        XCTAssertEqual(
            completing.phases[result.id], .running, "The completion flow keeps its own entry")
    }

    func testArchivedPageFailureKeepsItsMarkAcrossReconnectClearsAndClosing() throws {
        for failsBeforeArchive in [false, true] {
            var lifecycle = TaskResultLifecycle()
            let result = task()
            let id = TaskResultID(result)
            lifecycle.begin(result)
            if failsBeforeArchive { _ = lifecycle.finish(id, status: .failed) }
            _ = lifecycle.receive(.tasksCleared(ids: [result.id]))
            if !failsBeforeArchive { _ = lifecycle.finish(id, status: .failed) }
            // The archived task must never offer the page that failed again.
            _ = lifecycle.receive(.snapshot(state: .initial, transcript: nil, tasks: []))
            _ = lifecycle.receive(.tasksCleared(ids: [result.id]))
            lifecycle.discard(id)
            XCTAssertEqual(lifecycle.phases[result.id], .failed)
            XCTAssertNil(lifecycle.pending(result.id))
            XCTAssertTrue(lifecycle.finish(id, status: .done).isEmpty)
        }
    }

    func testDiscardedArchivedWindowReleasesItsUnpresentedCue() {
        var lifecycle = TaskResultLifecycle()
        let result = task()
        let id = TaskResultID(result)
        lifecycle.begin(result)
        _ = lifecycle.receive(.tasksCleared(ids: [result.id]))
        lifecycle.discard(id)
        XCTAssertTrue(lifecycle.phases.isEmpty)
        XCTAssertTrue(lifecycle.finish(id, status: .done).isEmpty)

        let replacement = task(start: 3)
        lifecycle.begin(replacement)
        lifecycle.discard(id)
        XCTAssertEqual(lifecycle.pending(result.id), TaskResultID(replacement))
    }

    func testReplacedAndCancelledTasksIgnoreStalePageCallbacks() throws {
        var lifecycle = TaskResultLifecycle()
        let result = task()
        let id = TaskResultID(result)
        lifecycle.begin(result)
        var replacement = task(start: 3)
        replacement.status = .running
        XCTAssertEqual(try visible(lifecycle.receive(.task(replacement))), replacement)
        XCTAssertTrue(lifecycle.finish(id, status: .done).isEmpty)
        lifecycle.begin(result)
        _ = lifecycle.receive(.snapshot(state: .initial, transcript: nil, tasks: []))
        XCTAssertTrue(lifecycle.finish(id, status: .done).isEmpty)
        lifecycle.begin(result)
        XCTAssertNotNil(lifecycle.pending(result.id))
        XCTAssertEqual(try visible(lifecycle.finish(id, status: .cancelled).first).status, .done)
        XCTAssertNil(lifecycle.pending(result.id))
        XCTAssertTrue(lifecycle.finish(id, status: .done).isEmpty)
        XCTAssertTrue(lifecycle.finish(id, status: .failed).isEmpty)
    }
}
