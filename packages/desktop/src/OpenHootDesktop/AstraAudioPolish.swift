import Foundation

/// One isolated audio turn returns a finished draft. Preparing the session sends no dictation.
@MainActor
final class AstraAudioPolisher {
    private let process: WordReviewerProcess<String>

    init(mark: @escaping @Sendable (String) -> Void = { _ in }) {
        process = WordReviewerProcess(role: .audioPolish, mark: mark)
    }

    deinit { process.cancel() }

    func prepare() { process.prepare() }
    func cancel() { process.cancel() }

    /// An empty string means the recording had no meaningful speech. Only nil indicates failure.
    func polish(pcm: Data, raw: String, context: [String], terms: [String], previous: String = "") async -> String? {
        guard !Task.isCancelled,
            AstraWordReviewExchange.validAudioPolishInput(pcm: pcm, raw: raw, context: context, terms: terms)
        else {
            InputDiagnostics.record("astraPolish", Task.isCancelled ? "cancelled" : "invalidInput")
            cancel()
            return nil
        }
        defer { withExtendedLifetime(self) {} }
        let timeout = AstraWordReviewerProcess.responseTimeout(pcmBytes: pcm.count)
        let result = await process.run(timeout: timeout) { exchange in
            try exchange.audioPolish(pcm: pcm, raw: raw, context: context, terms: terms, previous: previous)
        }
        guard !Task.isCancelled else { return nil }
        switch result {
        case .success(let draft): return draft
        case .failure(let code):
            InputDiagnostics.record("astraPolish", "failure=\(code)")
            return nil
        }
    }
}
