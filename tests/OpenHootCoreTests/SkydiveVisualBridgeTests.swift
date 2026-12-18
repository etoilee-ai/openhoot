import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

@MainActor
final class SkydiveVisualBridgeTests: XCTestCase {
    private let session = UUID()
    private let command = UUID()
    private let png = Data([1, 2, 3])
    private var tickets = [UUID]()
    private var cancellations = [UUID]()
    private var deltas = [String]()
    private var fallbacks = 0
    private lazy var bridge = SkydiveVisualBridge(id: session) { [unowned self] event in
        switch event {
        case .visualDecision(let id, let epoch, let turn, let ticket, let frame, let instructions, let goal):
            XCTAssertEqual(id, session)
            XCTAssertEqual(epoch, 7)
            XCTAssertEqual(turn, command)
            XCTAssertEqual(frame, "aaaaaaaaaaaa")
            XCTAssertEqual(instructions, "Choose")
            XCTAssertEqual(goal, "Navigate")
            tickets.append(ticket)
        case .cancelVisualDecision(let id, let epoch, let ticket):
            XCTAssertEqual(id, session)
            XCTAssertEqual(epoch, 7)
            cancellations.append(ticket)
        default: XCTFail("Unexpected bridge event")
        }
    }

    private func run(frame: String? = "aaaaaaaaaaaa") async throws -> String {
        let stream = bridge.stream(frameID: frame, epoch: 7, command: command) {
            [self] instructions, goal, image, emit in
            XCTAssertEqual(instructions, "Choose")
            XCTAssertEqual(goal, "Navigate")
            XCTAssertEqual(image.current, png)
            fallbacks += 1
            try emit("local")
            return "local"
        }
        return try await stream("Choose", "Navigate", .init(current: png)) { [self] in deltas.append($0) }
    }

    private func start() async throws -> (Task<String, Error>, UUID) {
        let count = tickets.count
        let task = Task { try await run() }
        let deadline = ContinuousClock.now + .milliseconds(400)
        while tickets.count == count, .now < deadline { await Task.yield() }
        if tickets.count == count { task.cancel() }
        return (task, try XCTUnwrap(tickets.dropFirst(count).first))
    }

    private func reply(_ ticket: UUID, _ part: SkydiveVisualPart) {
        bridge.receive(part, epoch: 7, command: command, ticket: ticket)
    }

    func testOnlyCurrentCommandEpochAndTicketCanSupplyOutput() async throws {
        let (first, stale) = try await start()
        let (next, ticket) = try await start()
        XCTAssertNotEqual(stale, ticket)
        guard case .failure(is CancellationError) = await first.result else { return XCTFail("Expected supersession") }
        reply(stale, .delta("old"))
        reply(stale, .completed)
        bridge.receive(.delta("old epoch"), epoch: 6, command: command, ticket: ticket)
        bridge.receive(.unavailable, epoch: 7, command: UUID(), ticket: ticket)
        reply(ticket, .delta("A"))
        reply(ticket, .delta("B"))
        reply(ticket, .completed)
        reply(ticket, .delta("late"))
        let answer = try await next.value
        XCTAssertEqual(answer, "AB")
        XCTAssertEqual(deltas, ["A", "B"])
        XCTAssertEqual(cancellations, [stale])
        XCTAssertEqual(fallbacks, 0)
    }

    func testSubscriptionLimitIsNotAnInterruptionOrARouteChange() async throws {
        let (task, ticket) = try await start()
        reply(ticket, .usageLimit)
        do {
            _ = try await task.value
            XCTFail("Expected the subscription limit")
        } catch SkydiveCodexIssue.usageLimit {}
        XCTAssertEqual(fallbacks, 0)
    }

    func testMissingFrameSkipsDirectRouteAndUnavailableBeforeOutputStartsCooldown() async throws {
        let missing = try await run(frame: nil)
        XCTAssertEqual(missing, "local")
        XCTAssertTrue(tickets.isEmpty)
        let (task, ticket) = try await start()
        reply(ticket, .unavailable)
        let fallback = try await task.value
        XCTAssertEqual(fallback, "local")
        let next = try await run()
        XCTAssertEqual(next, "local")
        XCTAssertEqual(tickets, [ticket])
        XCTAssertEqual(fallbacks, 3)
        XCTAssertEqual(deltas, ["local", "local", "local"])
        XCTAssertTrue(cancellations.isEmpty)
    }

    func testPartialOutputOrInterruptionCannotReplayThroughFallback() async throws {
        for partial in [true, false] {
            let (task, ticket) = try await start()
            if partial { reply(ticket, .delta("A\n")) }
            reply(ticket, partial ? .unavailable : .interrupted)
            guard case .failure = await task.result else { return XCTFail("Expected interrupted output") }
        }
        XCTAssertEqual(deltas, ["A\n"])
        XCTAssertEqual(fallbacks, 0)
        XCTAssertTrue(cancellations.isEmpty)
    }

    func testCancellingTaskOrBridgeStopsExactlyOneDecisionWithoutFallback() async throws {
        for cancelTask in [false, true] {
            let (task, ticket) = try await start()
            if cancelTask { task.cancel() } else { bridge.cancel() }
            guard case .failure(is CancellationError) = await task.result else {
                return XCTFail("Expected cancellation")
            }
            bridge.cancel()
            reply(ticket, .unavailable)
        }
        XCTAssertEqual(cancellations, tickets)
        XCTAssertEqual(fallbacks, 0)
        XCTAssertTrue(deltas.isEmpty)
    }
}
