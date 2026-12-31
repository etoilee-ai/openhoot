import Foundation
import OpenHootContracts
import Synchronization

typealias AstraWordReviewerProcess = WordReviewerProcess<DictationTranscript.AstraReview>

/// One recording’s request, independent of the app-server lifetime. All blocking I/O and WAV packaging run off
/// the main actor. Cancellation, timeout, and a complete reply race for one result.
final class WordReviewerProcess<Output: Sendable>: Sendable {
    typealias Review = DictationTranscript.AstraReview
    typealias Request = @Sendable (inout AstraWordReviewExchange) throws -> Output
    private typealias Response = Result<Output, Review.Failure>
    private struct State {
        var started = false
        var connection: WordReviewConnection?
        var request: Request?
        var completion: CheckedContinuation<Response, Never>?
        var deadline: Task<Void, Error>?
        var finished: Review.Failure?
    }

    private let role: AstraWordReviewExchange.Role
    private let privacy: DictationReviewPrivacy
    private let id = UUID()
    private let pool: WordReviewPool
    private let state = Mutex(State())
    private let submitted = DispatchSemaphore(value: 0)
    private let mark: @Sendable (String) -> Void

    init(
        role: AstraWordReviewExchange.Role, pool: WordReviewPool = WordReviewResidents.pool,
        privacy: DictationReviewPrivacy = .init(), mark: @escaping @Sendable (String) -> Void
    ) {
        self.privacy = privacy
        self.pool = pool
        self.role = role
        self.mark = mark
    }

    func prepare() {
        let start = state.withLock {
            guard !$0.started, $0.finished == nil else { return false }
            $0.started = true
            // The capture owner cancels abandoned sessions. Recording time must
            // never use up the request deadline before a turn has even started.
            return true
        }
        guard start else { return }
        mark("prepare")
        let connection = pool.acquire(role, id: id) { [weak self] in self?.finish(.failure(.unavailable)) }
        let cancelled = state.withLock { state in
            guard state.finished == nil else { return true }
            state.connection = connection
            return false
        }
        if cancelled { connection.cancel(id) }
        connection.use(
            id, privacy: privacy, mark: mark, failure: { [self] error in finish(.failure(error)) },
            request: { [self] exchange in
                // Only a borrowed worker waits. No turn exists until the recording is submitted.
                submitted.wait()
                guard
                    let request = state.withLock({ state in
                        defer { state.request = nil }
                        return state.request
                    })
                else { return }
                finish(.success(try request(&exchange)))
            })
    }

    func run(timeout: Int?, request: @escaping Request) async -> Result<Output, Review.Failure> {
        await withTaskCancellationHandler {
            await withCheckedContinuation { completion in
                let failure = state.withLock { state -> Review.Failure? in
                    if let failure = state.finished { return failure }
                    guard state.completion == nil else { return .unavailable }
                    state.request = request
                    state.completion = completion
                    state.deadline = timeout.map { deadline(seconds: $0) }
                    return nil
                }
                if let failure { return completion.resume(returning: .failure(failure)) }
                prepare()
                submitted.signal()
            }
        } onCancel: {
            self.cancel()
        }
    }

    static func responseTimeout(pcmBytes: Int, ordinary: Bool) -> Int? {
        ordinary ? nil : max(20, 12 + pcmBytes / (32_000 * 3))
    }

    private func deadline(seconds: Int) -> Task<Void, Error> {
        Task { [weak self] in
            try await Task.sleep(for: .seconds(seconds))
            self?.finish(.failure(.timeout))
        }
    }

    func cancel() { finish(.failure(.unavailable)) }

    private func finish(_ result: Response) {
        let end = state.withLock { state -> (WordReviewConnection?, CheckedContinuation<Response, Never>?)? in
            guard state.finished == nil else { return nil }
            switch result {
            case .success: state.finished = .unavailable
            case .failure(let failure): state.finished = failure
            }
            state.deadline?.cancel()
            state.deadline = nil
            state.request = nil
            defer {
                state.completion = nil
                state.connection = nil
            }
            return (state.connection, state.completion)
        }
        guard let (connection, completion) = end else { return }
        if completion != nil, case .failure(let failure) = result { mark("failure.\(failure)") }
        submitted.signal()
        if case .failure = result { connection?.cancel(id) }
        completion?.resume(returning: result)
    }
}
