import Foundation
import OpenHootContracts

/// The contract WebSocket. Reconnects forever; a connection counts once the core's snapshot arrives.
@MainActor
package final class CoreClient {
    package var onMessage: ((CoreMessage) -> Void)?
    package var onConnectionChange: ((Bool) -> Void)?
    /// Runs after a failed attempt, before the next one: the place to start the core.
    package var onUnreachable: (() -> Void)?

    private let resolvePort: () -> Int?
    private let localToken: String?
    private let session: URLSession
    private var pageProtocolAvailable: Bool?
    private var socket: URLSessionWebSocketTask?
    private var loop: Task<Void, Never>?
    private struct PageSubscription {
        let command: AppMessage
        let receive: (ResultPage) -> Void
    }
    private var pageObservers: [UUID: PageSubscription] = [:]

    package func observePages(command: AppMessage, _ receive: @escaping (ResultPage) -> Void)
        -> UUID
    {
        let id = UUID()
        pageObservers[id] = PageSubscription(command: command, receive: receive)
        submitPageCommand(command)
        return id
    }

    private func submitPageCommand(_ command: AppMessage) {
        guard let available = pageProtocolAvailable else { return }  // Snapshot will send pending requests.
        if available {
            send(command)
            return
        }
        guard case .pageGenerate(let id, let revision, _, let requestID) = command else { return }
        // Deliver after observePages returns its token so a synchronous failure cannot leak a subscription.
        Task { [weak self] in
            guard let self else { return }
            let page = ResultPage(
                taskID: id, revision: revision, attempt: requestID, status: .failed,
                html: "", error: "当前核心版本不支持结果页面，请退出旧核心后重启 App。")
            for observer in Array(self.pageObservers.values) { observer.receive(page) }
        }
    }

    package func removePageObserver(_ id: UUID) { pageObservers.removeValue(forKey: id) }

    package func intentModels(
        _ agent: ExecutorsSnapshot.ID,
        initialized: @escaping @MainActor ([IntentModelOption]) -> Void
    ) async throws -> [IntentModelOption] {
        let requestID = UUID()
        let first = try await intentModelCatalogUpdate(agent, requestID: requestID)
        initialized(first.options)
        if first.complete { return first.options }
        try Task.checkCancellation()
        let final = try await intentModelCatalogUpdate(agent, requestID: requestID)
        return final.options
    }

    private func intentModelCatalogUpdate(_ agent: ExecutorsSnapshot.ID, requestID: UUID) async throws
        -> IntentModelCatalogUpdate
    {
        guard let port = resolvePort(),
            let url = URL(
                string: "http://127.0.0.1:\(port)/api/models/intent/\(agent.rawValue)/\(requestID.uuidString)")
        else {
            throw URLError(.cannotConnectToHost)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        if let localToken { request.setValue(localToken, forHTTPHeaderField: "X-OpenHoot-Local-Token") }
        var (data, response) = try await session.data(for: request, delegate: LocalRequestDelegate())
        // Older helpers treat the UUID suffix as part of the provider and return 404.
        // Authorization and discovery errors must surface without a retry.
        let legacy = (response as? HTTPURLResponse)?.statusCode == 404
        if legacy {
            request.url = URL(string: "http://127.0.0.1:\(port)/api/models/intent/\(agent.rawValue)")!
            (data, response) = try await session.data(for: request, delegate: LocalRequestDelegate())
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            if let reason = (try? JSONDecoder().decode([String: String].self, from: data))?["error"] {
                throw NSError(
                    domain: "OpenHootCore", code: (response as? HTTPURLResponse)?.statusCode ?? 0,
                    userInfo: [NSLocalizedDescriptionKey: reason])
            }
            throw URLError(.badServerResponse)
        }
        if legacy {
            let options = try JSONDecoder().decode([IntentModelOption].self, from: data)
            return IntentModelCatalogUpdate(options: options, complete: true)
        }
        return try JSONDecoder().decode(IntentModelCatalogUpdate.self, from: data)
    }

    static func loopbackSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: LocalRequestDelegate(), delegateQueue: nil)
    }

    private final class LocalRequestDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    package init(
        port: Int, localToken: String? = nil, resolvePort: (() -> Int?)? = nil,
        session: URLSession? = nil
    ) {
        self.session = session ?? Self.loopbackSession()
        self.resolvePort = resolvePort ?? { port }
        self.localToken = localToken
    }

    package func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in await self?.run() }
    }

    package func stop() {
        loop?.cancel()
        loop = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        pageProtocolAvailable = nil
    }

    /// `sent` runs once the socket has taken the frame, never when the send failed.
    package func send(_ message: AppMessage, sent: @escaping @MainActor () -> Void = {}) {
        socket?.send(.string(message.json)) { error in
            guard error == nil else { return }
            Task { @MainActor in sent() }
        }
    }

    package func sendAudio(_ frame: Data) {
        socket?.send(.data(frame)) { _ in }
    }

    /// Send only one chunk at a time, bound to the original connection even during a reconnect.
    package func sendScreenshot(
        _ png: Data, session: UUID, command: UUID, call: UUID, evidence: String? = nil, workspace: Bool = false
    ) async throws {
        guard let connection = socket, (1...SkydiveRequest.maximumScreenshotBytes).contains(png.count) else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        let chunk = SkydiveRequest.screenshotChunkBytes
        for offset in stride(from: 0, to: png.count, by: chunk) {
            try Task.checkCancellation()
            guard socket === connection else { throw URLError(.networkConnectionLost) }
            let lower = png.startIndex + offset
            let bytes = png.subdata(in: lower..<min(png.endIndex, lower + chunk))
            let request = SkydiveRequest.screenshotPart(
                session, command: command, call: call, offset: offset, total: png.count, bytes: bytes,
                evidence: offset == 0 ? evidence : nil, workspace: workspace ? true : nil)
            try await connection.send(.string(AppMessage.skydive(request).json))
        }
    }

    private func run() async {
        var delay = 0.3
        while !Task.isCancelled {
            guard let port = resolvePort() else {
                onUnreachable?()
                try? await Task.sleep(for: .seconds(0.3))
                continue
            }
            let url = URL(string: "ws://127.0.0.1:\(port)/openhoot")!
            var request = URLRequest(url: url)
            if let localToken { request.setValue(localToken, forHTTPHeaderField: "X-OpenHoot-Local-Token") }
            let attempt = session.webSocketTask(with: request)
            attempt.maximumMessageSize = 32 << 20
            attempt.resume()
            var connected = false
            do {
                while true {
                    let message = try await attempt.receive()
                    if !connected {
                        connected = true
                        delay = 0.3
                        socket = attempt
                        onConnectionChange?(true)
                    }
                    handle(message)
                }
            } catch {}
            attempt.cancel(with: .goingAway, reason: nil)
            if Task.isCancelled { return }
            if connected {
                socket = nil
                pageProtocolAvailable = nil
                onConnectionChange?(false)
            }
            onUnreachable?()
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 1.6, 3)
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message) {
        guard case .string(let text) = message else { return }
        guard let decoded = try? JSONDecoder().decode(CoreMessage.self, from: Data(text.utf8)) else {
            return
        }
        if case .page(let page) = decoded {
            for observer in Array(pageObservers.values) { observer.receive(page) }
        }
        if case .snapshot(let state, _, _) = decoded {
            pageProtocolAvailable = (state.protocolVersion ?? 1) >= 2
            for observer in Array(pageObservers.values) { submitPageCommand(observer.command) }
        }
        onMessage?(decoded)
    }
}
