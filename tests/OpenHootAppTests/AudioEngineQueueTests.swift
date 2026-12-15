import Dispatch
import XCTest

@testable import OpenHootDesktop

/// 2026-12-02: a microphone rebuild never returned from AVAudioEngine while the App waited for it in
/// `queue.sync`, freezing the App. Work that never returns stands in for that call here.
final class AudioEngineQueueTests: XCTestCase {
    func testCallersNeverWaitAndAStuckRebuildFailsItsCaptureOnce() throws {
        let timedOut = expectation(description: "timeout recorded once")
        let engine = AudioEngineQueue(
            queue: DispatchQueue(label: "test.microphone"), timeout: .milliseconds(100),
            onTimeout: { timedOut.fulfill() })
        let blocked = DispatchSemaphore(value: 0)
        defer { blocked.signal() }
        let failed = expectation(description: "capture failed once")
        let capture = try XCTUnwrap(
            engine.begin { problem in
                XCTAssertEqual(problem, AudioEngineQueue.notResponding)
                failed.fulfill()
            })
        let returned = expectation(description: "callers returned")
        DispatchQueue.global().async {
            // A start whose rebuild never returns, then more work queued behind it.
            engine.async { engine.run(for: capture) { blocked.wait() } }
            engine.async {}
            returned.fulfill()
        }
        wait(for: [returned, failed, timedOut], timeout: 5)
    }

    func testShortCapturesCannotHideAStalledQueueAndItRecoversOnceWorkDrains() throws {
        let stalled = expectation(description: "queue detected a stall after capture ended")
        let engine = AudioEngineQueue(
            queue: DispatchQueue(label: "test.stopped-microphone"), timeout: .milliseconds(40),
            onTimeout: { stalled.fulfill() })
        let blocked = DispatchSemaphore(value: 0)
        _ = try XCTUnwrap(engine.begin { _ in XCTFail("ended capture reported a failure") })
        engine.async { blocked.wait() }
        XCTAssertTrue(engine.end())
        engine.async {}  // The stop behind the blocked start also has to drain.
        wait(for: [stalled], timeout: 1)
        for _ in 0..<11 {
            let failed = expectation(description: "immediate failure")
            XCTAssertNil(
                engine.begin { problem in
                    XCTAssertEqual(problem, AudioEngineQueue.notResponding)
                    failed.fulfill()
                })
            wait(for: [failed], timeout: 0)
            XCTAssertFalse(engine.end())
        }
        blocked.signal()
        engine.queue.sync {}
        XCTAssertNotNil(engine.begin { _ in XCTFail("healthy queue rejected a capture") })
    }

    func testAFailureReachesOnlyTheCurrentCaptureAndOnlyOnce() throws {
        let engine = AudioEngineQueue(queue: DispatchQueue(label: "test.microphone"))
        let stale = try XCTUnwrap(engine.begin { _ in XCTFail("a replaced capture must not report") })
        let current = try XCTUnwrap(engine.begin { _ in })
        XCTAssertFalse(engine.fail(stale, AudioSourceError(AudioInputError.disconnected)))
        XCTAssertTrue(engine.fail(current, AudioSourceError(AudioInputError.silent)))
        XCTAssertFalse(engine.fail(current, AudioSourceError(AudioInputError.disconnected)))
        XCTAssertTrue(engine.end())
        XCTAssertFalse(engine.fail(current, AudioSourceError(AudioInputError.silent)))
    }
}
