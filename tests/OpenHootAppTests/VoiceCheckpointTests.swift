import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceCheckpointTests: XCTestCase {
    @MainActor
    private final class Probe: VoiceModel, VoiceComputer {
        let voiceGeneration: UUID? = UUID()
        let turn = UUID()
        var requests: [VoiceModelRequest] = []
        var sent: [String] = []
        var tickets: [Int] = []
        var paused: CheckedContinuation<Void, Never>?
        var holdFirst = false
        var tab: VoiceBrowserWindow?
        var output: [String] = []
        var state = VoiceSessionState(id: "live", captureID: "synthetic")
        lazy var runner = VoiceHarness(
            model: self, computer: self, send: { _ in }, invalidate: {},
            browser: .init(read: { [weak self] in self?.tab }, exists: { _ in true }),
            continuous: true, streamLines: true)

        func start() {
            runner.begin(state.id)
            state.speaking = true
            runner.update(state)
        }

        func receive(_ text: String, draft: Bool = true) {
            state.revision += 1
            state.speaking = draft
            state.preparingRevision = nil
            state.pending = 1
            runner.update(state)
            let a = VoiceTurnAddress(session: state.id, turn: turn, revision: state.revision)
            runner.receive(.init(a, .input(text: text, draft: draft, utterance: 1)))
            state.pending = 0
            state.preparingRevision = draft ? state.revision : nil
            runner.update(state)
        }

        func respond(_ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void)
            async throws -> VoiceCompletion
        {
            requests.append(request)
            guard request.earlySpeech, !output.isEmpty else { throw VoiceServiceError.unavailable }
            let line = output.removeFirst()
            if holdFirst && requests.count == 1 { await withCheckedContinuation { paused = $0 } }
            return try XCTUnwrap(VoiceSpeechPrefix(request)).read(line)
        }

        func dismissVoiceReview() {}
        func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool)
            async throws -> LocalToolOutput
        {
            sent.append(name)
            tickets.append(try XCTUnwrap(VoiceInputFence.draftApp))
            return .init(data: Data("Issued".utf8))
        }

        func wait(_ predicate: () -> Bool) async {
            let deadline = ContinuousClock.now + .milliseconds(350)
            while !predicate() && .now < deadline { await Task.yield() }
            XCTAssertTrue(predicate())
        }
    }

    func testGrowthKeepsOnePredictionAndOnlyTheNewestPreparationTicket() async {
        let probe = Probe()
        probe.holdFirst = true
        probe.output = ["open com.google.Chrome"]
        probe.start()
        defer { probe.runner.end() }
        probe.receive("Open Chrome")
        await probe.wait { probe.paused != nil }
        probe.receive("Open Chrome and")
        probe.receive("Open Chrome and look up")
        XCTAssertEqual(probe.requests.count, 1)
        probe.paused?.resume()
        await probe.wait { probe.sent.count == 1 }
        XCTAssertEqual(probe.tickets, [3])
        probe.receive("Open Chrome and look up drawing tools", draft: false)
        await probe.wait { probe.requests.last?.draft == nil }
        XCTAssertTrue(
            probe.requests.last?.input.contains {
                if case .words("assistant", let text) = $0 { return text.contains("Opened com.google.Chrome") }
                return false
            } == true)
        XCTAssertEqual(probe.sent, ["open"])
    }

    func testRewrittenTargetDropsLateProposal() async {
        let probe = Probe()
        probe.holdFirst = true
        probe.output = ["open com.google.Chrome", "open com.apple.Safari"]
        probe.start()
        defer { probe.runner.end() }
        probe.receive("Open Chrome")
        await probe.wait { probe.paused != nil }
        probe.receive("Open Safari")
        probe.paused?.resume()
        await probe.wait { probe.sent.count == 1 }
        XCTAssertEqual(probe.tickets, [2])
    }

    func testWithdrawalCannotRearmOldCandidate() async {
        let probe = Probe()
        probe.holdFirst = true
        probe.output = ["open com.google.Chrome", "wait"]
        probe.start()
        defer { probe.runner.end() }
        probe.receive("Open Chrome")
        await probe.wait { probe.paused != nil }
        probe.state.preparingRevision = nil
        probe.runner.update(probe.state)
        probe.paused?.resume()
        probe.receive("Open Chrome settings")
        await probe.wait { probe.requests.count == 2 }
        XCTAssertTrue(probe.sent.isEmpty)
    }

    func testCanPrepareAppAndThenNamedHomepageBeforeFinalWords() async {
        let probe = Probe()
        probe.output = ["open com.google.Chrome", "visit_homepage example.org"]
        probe.start()
        defer { probe.runner.end() }
        probe.receive("Open Chrome")
        await probe.wait { probe.sent == ["open"] }
        probe.tab = .init(pid: 1, id: 7, document: "about:blank")
        probe.receive("Open Chrome and go to example.org")
        await probe.wait { probe.sent == ["open", "visit_homepage"] }
        XCTAssertEqual(probe.tickets, [1, 2])
        XCTAssertFalse(probe.requests[1].allowDraftApp)
        XCTAssertTrue(probe.requests[1].allowDraftHomepage)
    }
}
