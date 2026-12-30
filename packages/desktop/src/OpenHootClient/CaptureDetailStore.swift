import Foundation
import Observation
import OpenHootConnectorContracts
import OpenHootContracts

/// No disk cache, personal files or extra core process. Closing the window cancels only this GET loop.
@MainActor @Observable
package final class CaptureDetailStore {
    package private(set) var detail: CaptureDetail?
    package private(set) var unavailable = false
    package private(set) var stale = true
    package private(set) var excludedTranscript: Transcript?
    package private(set) var captureStartedAt: Date?
    /// When the recording ended, while its result is still on the way.
    package private(set) var captureEndedAt: Date?
    /// Earlier revisions' outcomes, read when the person opens one in a task's change history.
    package private(set) var revisions: [String: RevisionResult] = [:]
    private let resolvePort: () -> Int?
    private let session: URLSession
    private var generation = 0

    package init(port: Int, session: URLSession? = nil, resolvePort: (() -> Int?)? = nil) {
        self.resolvePort = resolvePort ?? { port }
        self.session = session ?? CoreClient.loopbackSession()
    }

    package enum RevisionResult: Equatable, Sendable {
        case loading
        case loaded(TaskRevisionResult)
        /// Not saved, an older core without the route, or the core unreachable.
        case unavailable
    }

    package static func revisionKey(task: String, revision: Int) -> String { "\(task)#\(revision)" }

    /// Reads one revision of a task once; a failed read is tried again the next time it is opened.
    package func loadRevision(task: String, revision: Int) async {
        let key = Self.revisionKey(task: task, revision: revision)
        switch revisions[key] {
        case .loading, .loaded: return
        case .unavailable, nil: revisions[key] = .loading
        }
        do {
            guard let port = resolvePort(),
                let id = task.addingPercentEncoding(
                    withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_")))
            else { throw URLError(.cannotConnectToHost) }
            let url = URL(string: "http://127.0.0.1:\(port)/api/tasks/\(id)/revisions/\(revision)")!
            let (data, response) = try await session.data(
                for: URLRequest(url: url, timeoutInterval: 4))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let result = try JSONDecoder().decode(TaskRevisionResult.self, from: data)
            guard result.revision == revision else { throw URLError(.cannotParseResponse) }
            revisions[key] = .loaded(result)
        } catch {
            revisions[key] = .unavailable
        }
    }

    package func markStale() { stale = true }

    package func hasEmptyExecutionLog(for taskID: String) -> Bool {
        !unavailable && detail?.events(for: taskID).isEmpty == true
    }

    package func newCapture(excluding transcript: Transcript? = nil, observedStart: Bool = false) {
        generation += 1
        detail = nil
        excludedTranscript = transcript
        stale = true
        unavailable = false
        captureStartedAt = observedStart ? Date() : nil
        captureEndedAt = nil
    }

    /// Hold the recording's length; what follows is not recorded.
    package func captureEnded() {
        if captureEndedAt == nil { captureEndedAt = Date() }
    }

    package func refresh() async {
        let generation = generation
        do {
            guard let port = resolvePort() else { throw URLError(.cannotConnectToHost) }
            let url = URL(string: "http://127.0.0.1:\(port)/api/trace")!
            let (data, response) = try await session.data(
                for: URLRequest(url: url, timeoutInterval: 4))
            try Task.checkCancellation()
            guard generation == self.generation else { return }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            // Trace payloads may be large. Never decode them on the UI actor or republish an unchanged snapshot.
            let decoded = try await Task.detached(priority: .utility) {
                try JSONDecoder().decode(CaptureDetail.self, from: data)
            }.value
            try Task.checkCancellation()
            guard generation == self.generation else { return }
            if detail != decoded { detail = decoded }
            unavailable = false
            stale = false
        } catch {
            guard !Task.isCancelled, generation == self.generation else { return }
            unavailable = true
            stale = true
        }
    }

    package func poll() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }
}

extension CaptureDetailStore {
    package func callSummaries(taskID: String) async throws -> [ExecutorToolCall.Summary] {
        try await readCalls(taskID: taskID, callID: nil)
    }

    package func callDetail(taskID: String, callID: String) async throws -> ExecutorToolCall {
        try await readCalls(taskID: taskID, callID: callID)
    }

    private func readCalls<T: Decodable & Sendable>(taskID: String, callID: String?) async throws -> T {
        guard let port = resolvePort() else { throw URLError(.cannotConnectToHost) }
        var url = URL(string: "http://127.0.0.1:\(port)/api/tasks")!
        url.append(component: taskID)
        url.append(component: "calls")
        if let callID { url.append(component: callID) }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 5))
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try await Task.detached(priority: .utility) { try JSONDecoder().decode(T.self, from: data) }.value
    }
}
