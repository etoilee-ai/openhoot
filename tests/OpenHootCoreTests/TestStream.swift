import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts

/// In-memory transcription for core tests. Tests drive the same callbacks as a speech provider.
@MainActor
final class TestStream: TranscriptionStream {
    var onTokens: ([SpeechToken]) -> Void = { _ in }
    var onFailure: (CaptureProblem) -> Void = { _ in }
    var onReady: () -> Void = {}
    var recognitionTime: Duration?
    var reviewRisk: DictationRisk?
    private(set) var scoredDrafts: [String] = []
    func wordReviewRisk(for text: String) -> DictationRisk? {
        scoredDrafts.append(text)
        return reviewRisk
    }
    private(set) var wordReviewPreparations = 0
    func requestWordRisk() { wordReviewPreparations += 1 }
    var autoReady = true
    var stopFailure: CaptureProblem?
    var finalTokens: [[String: Any]] = []
    var holdStop = false
    private var stopWaiter: CheckedContinuation<Void, Never>?
    private(set) var endpointPause: Int?
    var started = false
    // A graceful stop drains final tokens. Cancellation closes the stream directly.
    private(set) var stopped = false
    private(set) var closed = false
    private(set) var bytes = 0

    func requireEndpointPause(milliseconds: Int) { endpointPause = milliseconds }

    func emit(_ text: String) {
        onTokens([SpeechToken(text: text, isFinal: true)])
    }

    func emitTokens(_ values: [[String: Any]]) {
        onTokens(values.compactMap(fixtureToken))
    }

    func start() {
        started = true
        if autoReady { onReady() }
    }

    func push(_ data: Data) { bytes += data.count }

    func stop() async -> CaptureProblem? {
        stopped = true
        if holdStop { await withCheckedContinuation { stopWaiter = $0 } }
        closed = true
        if !finalTokens.isEmpty { emitTokens(finalTokens) }
        if let stopFailure { onFailure(stopFailure) }
        return stopFailure
    }

    func close() {
        closed = true
        resumeStop()
    }

    func resumeStop() {
        stopWaiter?.resume()
        stopWaiter = nil
    }
}
