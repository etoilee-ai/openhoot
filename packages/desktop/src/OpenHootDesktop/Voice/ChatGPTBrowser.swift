import AppKit
import Foundation
import Network

/// One temporary loopback socket, opened before the browser. No cookies, tokens or request
/// targets go into the callback page or logs.
@MainActor
final class ChatGPTBrowser {
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var timer: Task<Void, Never>?
    private var completion: CheckedContinuation<ChatGPTLogin.Grant, Error>?
    private let login: ChatGPTLogin
    private let open: @MainActor (URL) async throws -> Void

    init(login: ChatGPTLogin, open: @escaping @MainActor (URL) async throws -> Void = ChatGPTBrowser.openURL) {
        self.login = login
        self.open = open
    }

    static func openURL(_ url: URL) async throws {
        let workspace = NSWorkspace.shared
        if let chrome = workspace.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
            _ = try await workspace.open([url], withApplicationAt: chrome, configuration: .init())
        } else if !workspace.open(url) {
            throw VoiceServiceError.callback
        }
    }

    func signIn(timeout: Duration = .seconds(240)) async throws -> ChatGPTLogin.Grant {
        try Task.checkCancellation()
        guard listener == nil else { throw VoiceServiceError.callback }
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let server = try NWListener(using: options)
        listener = server
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { callback in
                completion = callback
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.finish(.failure(VoiceServiceError.callback))
                }
                server.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in self?.accept(connection) }
                }
                server.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self, let listener = self.listener, listener === server else { return }
                        switch state {
                        case .ready:
                            do {
                                guard let port = listener.port else { throw VoiceServiceError.callback }
                                try await self.open(self.login.authorize(port: port.rawValue))
                            } catch { self.finish(.failure(VoiceServiceError.callback)) }
                        case .failed: self.finish(.failure(VoiceServiceError.callback))
                        default: break
                        }
                    }
                }
                server.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(VoiceServiceError.cancelled)) }
        }
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil, connections.count < 8 else { return connection.cancel() }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.start(queue: .main)
        receive(connection, Data())
        Task { [weak self, weak connection] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, let connection, connections[id] === connection else { return }
            connections.removeValue(forKey: id)?.cancel()
        }
    }

    private func receive(_ connection: NWConnection, _ pending: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] bytes, _, done, error in
            Task { @MainActor in
                let id = ObjectIdentifier(connection)
                guard let self, let port = self.listener?.port, self.connections[id] != nil else {
                    return connection.cancel()
                }
                let buffer = pending + (bytes ?? Data())
                guard buffer.count <= 16_384, error == nil else {
                    self.connections.removeValue(forKey: id)?.cancel()
                    return
                }
                guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                    if done {
                        self.connections.removeValue(forKey: id)?.cancel()
                    } else {
                        self.receive(connection, buffer)
                    }
                    return
                }
                self.connections[id] = nil
                let header = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let answer: Result<ChatGPTLogin.Grant, Error>?
                do {
                    answer = try self.login.receive(header, port: port.rawValue).map { .success($0) }
                } catch { answer = .failure(error) }
                let result = answer == nil ? "400 Bad Request" : "200 OK"
                let text =
                    answer == nil
                    ? "Invalid request." : "Return to OpenHoot to check your sign-in. You may close this tab."
                let response =
                    "HTTP/1.1 \(result)\r\nCache-Control: no-store\r\nContent-Type: text/plain; charset=utf-8\r\n"
                    + "Content-Security-Policy: default-src 'none'\r\nReferrer-Policy: no-referrer\r\n"
                    + "Content-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n\(text)"
                connection.send(
                    content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                if let answer { self.finish(answer) }
            }
        }
    }

    private func finish(_ result: Result<ChatGPTLogin.Grant, Error>) {
        let callback = completion
        completion = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        timer?.cancel()
        timer = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        callback?.resume(with: result)
    }
}
