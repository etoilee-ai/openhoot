import Foundation
import Synchronization
import Testing

@testable import OpenHootDesktop

struct WordReviewConnectionTests {
    @Test func interruptIsBoundToTheAcknowledgedTurnAndSentAtMostOnce() throws {
        var turn = try WordReviewTurn(
            start: ["id": 11, "params": ["threadId": "capture"]], privacy: .init(secure: { false }))
        let result = ["turn": ["id": "other"]]
        turn.observe(["id": 10, "result": result])
        turn.observe(["method": "unexpected", "id": 11, "result": result])
        #expect(!turn.canInterrupt)
        #expect(turn.interrupt() == nil)

        turn.observe(["id": 11, "result": ["turn": ["id": "active"]]])
        turn.observe(["id": 11, "result": result])
        #expect(turn.canInterrupt)
        let interrupt = turn.interrupt()
        let frame = try #require(interrupt)
        #expect(frame["id"] as? Int == -1)
        #expect(frame["method"] as? String == "turn/interrupt")
        #expect(frame["params"] as? [String: String] == ["threadId": "capture", "turnId": "active"])
        #expect(!turn.canInterrupt)
        #expect(turn.interrupt() == nil)
    }

    @Test func cancellationBeforeHandshakeStopsOnlyTheMatchingTemporaryWorker() {
        for resident in [true, false] {
            let worker = WordReviewConnection(role: .proofreader, resident: resident)
            let owner = UUID()
            #expect(worker.claim(owner) {})
            worker.cancel(UUID())
            #expect(!worker.stopped)
            worker.cancel(owner)
            #expect(worker.stopped == !resident)
            worker.stop()
        }
    }

    @Test func staleCancellationDoesNotStopAnotherCaptureAndShutdownIsIdempotent() {
        let connection = WordReviewConnection(role: .astra, resident: true)
        let aborts = Mutex(0)
        let owner = UUID()
        let other = UUID()
        #expect(connection.claim(owner) { aborts.withLock { $0 += 1 } })
        #expect(!connection.claim(other) { Issue.record("A second capture took over a live reviewer") })
        connection.cancel(other)
        connection.stop(ifStalled: other)
        #expect(!connection.stopped)
        #expect(aborts.withLock { $0 } == 0)
        connection.stop()
        connection.stop()
        #expect(connection.stopped)
        #expect(!connection.claim(other) {})
        #expect(aborts.withLock { $0 } == 1)
    }
}
