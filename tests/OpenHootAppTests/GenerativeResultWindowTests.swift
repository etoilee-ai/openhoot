import AppKit
import XCTest

@testable import OpenHootClient
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPageRendering
@testable import OpenHootPresentation
@testable import OpenHootViews

final class GenerativeResultWindowTests: XCTestCase {
    private func task(_ id: String = "first") -> TaskSnapshot {
        TaskSnapshot(
            id: id, seq: 1, origin: .user, kind: .research, title: "Offline result \(id)",
            dispatchText: "Working",
            status: .done, progress: nil, summary: "Fixture summary", detail: "Fixture body",
            startedAt: 1, finishedAt: 2, resultMode: .generativeUI)
    }

    @MainActor func testSuccessfulLoadDisconnectsClientWithoutOpeningWindow() async {
        let started = expectation(description: "started")
        let finished = expectation(description: "finished")
        let loader = PausedPageLoader(started: { started.fulfill() })
        let session = ResultPageSession(task: task())
        defer { session.stop() }
        session.onFinished = { finished.fulfill() }
        session.start { loader }
        await fulfillment(of: [started], timeout: 3)
        loader.finish()
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertFalse(session.loading)
        XCTAssertFalse(session.failed)
        XCTAssertEqual(loader.disconnects, 1)
    }

    @MainActor func testConcurrentSessionsUseIndependentClientsAndStopDisconnects() async {
        let started = expectation(description: "both started")
        started.expectedFulfillmentCount = 2
        let first = PausedPageLoader(started: { started.fulfill() })
        let second = PausedPageLoader(started: { started.fulfill() })
        let one = ResultPageSession(task: task("one"))
        let two = ResultPageSession(task: task("two"))
        one.start { first }
        two.start { second }
        await fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(first.titles, ["Offline result one"])
        XCTAssertEqual(second.titles, ["Offline result two"])
        one.stop()
        two.stop()
        XCTAssertEqual(first.disconnects, 1)
        XCTAssertEqual(second.disconnects, 1)
    }

    @MainActor func testMissingConnectionAndLoadFailureKeepOriginalResult() async {
        let missing = ResultPageSession(task: task())
        missing.start { throw URLError(.notConnectedToInternet) }
        XCTAssertTrue(missing.failed)
        XCTAssertFalse(missing.loading)

        let started = expectation(description: "started")
        let finished = expectation(description: "failed")
        let loader = PausedPageLoader(started: { started.fulfill() })
        let session = ResultPageSession(task: task())
        defer { session.stop() }
        session.onFinished = { finished.fulfill() }
        session.start { loader }
        await fulfillment(of: [started], timeout: 3)
        loader.finish(error: GenerativeUIError.message("fixture-provider-secret"))
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertFalse(session.loading)
        XCTAssertTrue(session.failed)
        XCTAssertEqual(session.task.resultText, "Fixture summary\n\nFixture body")
    }

    @MainActor func testRendererFailureDoesNotDiscardOriginalText() async {
        let started = expectation(description: "started")
        let loader = PausedPageLoader(started: { started.fulfill() })
        let session = ResultPageSession(task: task())
        defer { session.stop() }
        session.start { loader }
        await fulfillment(of: [started], timeout: 3)
        loader.renderer.onFailure?(loader.renderer.revision, "untrusted error")
        XCTAssertTrue(session.failed)
        XCTAssertEqual(session.task.resultText, "Fixture summary\n\nFixture body")
    }

    @MainActor func testFailureIsReportedOnceAndNeverRepeatsAPaidRequest() async {
        let started = expectation(description: "started")
        let finished = expectation(description: "failed")
        let loader = PausedPageLoader(started: { started.fulfill() })
        var factoryCalls = 0
        var problems = 0
        let session = ResultPageSession(task: task())
        defer { session.stop() }
        session.onProblem = { problems += 1 }
        session.onFinished = { finished.fulfill() }
        session.start {
            factoryCalls += 1
            return loader
        }
        await fulfillment(of: [started], timeout: 3)
        loader.renderer.onFailure?(loader.renderer.revision, "untrusted error")
        loader.finish(error: GenerativeUIError.message("offline failure"))
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertEqual(factoryCalls, 1, "A failed page never repeats a paid request")
        XCTAssertEqual(problems, 1)
        XCTAssertTrue(session.failed)
    }

    @MainActor func testResultPanelUsesNormalWindowLevelAndActivation() {
        _ = NSApplication.shared
        let panel = BorderlessResultPanel(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        defer { panel.close() }
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(panel.appearance?.name, .aqua)
        XCTAssertEqual(panel.level, .normal)
        XCTAssertFalse(panel.isFloatingPanel)
        XCTAssertFalse(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.canBecomeMain)
    }

    @MainActor func testReopeningAPageHeldWhileTypingReusesTheLoadAndItsCompletionCue() async throws {
        _ = NSApplication.shared
        let started = expectation(description: "started")
        let loader = PausedPageLoader(started: { started.fulfill() })
        var requests = 0
        let controller = ResultPageWindowController(
            reduceMotion: { true }, pagesEnabled: { true }, userIsActive: { true },
            makeLoader: { _ in
                requests += 1
                return loader
            })
        defer { controller.stop() }
        let page = task("typing")
        let id = TaskResultID(page)
        var cues: [String] = []
        controller.onUpdate = { message, _ in
            if case .cue(.done, let taskID, _) = message { cues.append(taskID) }
        }
        let ready = expectation(description: "the island announces the completed page")
        controller.onPageReady = { result in
            XCTAssertEqual(result.id, page.id)
            ready.fulfill()
        }
        var running = page
        running.status = .running
        controller.receive(.snapshot(state: .initial, transcript: nil, tasks: [running]))
        controller.receive(.task(page))
        await fulfillment(of: [started], timeout: 3)
        let window = try XCTUnwrap(controller.resultWindow)
        window.close(id, animated: false)
        XCTAssertFalse(window.isOpen(id))
        XCTAssertEqual(loader.disconnects, 0)
        controller.show(page)
        loader.renderer.onContentHeight?(loader.renderer.revision, 320)
        XCTAssertEqual(cues, [page.id])
        loader.finish()
        await fulfillment(of: [ready], timeout: 3)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isOpen(id))

        controller.show(page, byUser: true)
        controller.show(page, byUser: true)
        XCTAssertTrue(window.isOpen(id))
        // Deliver the presentation callback without drawing the fixture's empty page.
        window.onPresented?(id)
        controller.receive(.cue(.done, taskId: page.id))
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(loader.disconnects, 1)
        XCTAssertEqual(cues, [page.id])
        XCTAssertFalse(window.isVisible)
    }

    @MainActor func testCancellingPageSessionPreservesSuccessfulTask() async {
        let started = expectation(description: "started")
        let loader = PausedPageLoader(started: { started.fulfill() })
        let session = ResultPageSession(task: task("cancel-page"))
        session.start { loader }
        await fulfillment(of: [started], timeout: 3)
        session.stop()
        XCTAssertEqual(loader.disconnects, 1)
        XCTAssertEqual(session.task.status, .done)
        XCTAssertEqual(session.task.resultText, "Fixture summary\n\nFixture body")
    }
}

@MainActor
private final class PausedPageLoader: SavedPageLoading {
    let renderer = HTMLPageRenderer()
    var titles: [String] = []
    var disconnects = 0
    private var continuation: CheckedContinuation<Void, Error>?
    private let started: () -> Void

    init(started: @escaping () -> Void) {
        self.started = started
    }

    func load(title: String) async throws {
        titles.append(title)
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            started()
        }
    }

    func finish(error: Error? = nil) {
        let pending = continuation
        continuation = nil
        if let error { pending?.resume(throwing: error) } else { pending?.resume() }
    }

    func disconnect() {
        disconnects += 1
        finish(error: CancellationError())
    }
}
