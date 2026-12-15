import Foundation
import Synchronization
import Testing

@testable import OpenHootClient
@testable import OpenHootContracts

private final class CatalogProtocol: URLProtocol, @unchecked Sendable {
    struct State: Sendable {
        var replies: [(Int, String)] = []
        var requests: [URLRequest] = []
    }
    static let state = Mutex(State())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.state.withLock { state in
            state.requests.append(request)
            return state.replies.isEmpty ? (500, "") : state.replies.removeFirst()
        }
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) @MainActor
struct CoreClientCatalogTests {
    private func client(_ replies: [(Int, String)]) -> CoreClient {
        CatalogProtocol.state.withLock { $0 = .init(replies: replies) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogProtocol.self]
        return CoreClient(
            port: 47999, localToken: "test-token",
            session: URLSession(configuration: configuration))
    }

    @Test(arguments: [ExecutorsSnapshot.ID.codex, .claude])
    func olderHelperReturnsCompleteCatalog(agent: ExecutorsSnapshot.ID) async throws {
        let client = client([
            (404, #"{"error":"Unknown intent model provider."}"#),
            (200, #"[{"id":"default","name":"Default"}]"#),
        ])
        var initial: [[IntentModelOption]] = []
        let result = try await client.intentModels(agent) { initial.append($0) }
        #expect(result.map(\.id) == ["default"])
        #expect(initial == [result])
        let requests = CatalogProtocol.state.withLock { $0.requests }
        #expect(requests.count == 2)
        #expect(requests.last?.url?.absoluteString == "http://127.0.0.1:47999/api/models/intent/\(agent.rawValue)")
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-OpenHoot-Local-Token") == "test-token" })
    }

    @Test func emptyLegacyCatalogSucceeds() async throws {
        let client = client([(404, ""), (200, "[]")])
        var initial: [[IntentModelOption]] = []
        let result = try await client.intentModels(.codex) { initial.append($0) }
        #expect(result.isEmpty)
        #expect(initial == [[]])
        #expect(CatalogProtocol.state.withLock { $0.requests.count } == 2)
    }

    @Test(arguments: [401, 403, 503])
    func supportedRouteErrorsDoNotFallBack(status: Int) async {
        let client = client([(status, #"{"error":"Catalog unavailable"}"#)])
        do {
            _ = try await client.intentModels(.claude) { _ in Issue.record("Unexpected catalog") }
            Issue.record("Expected failure")
        } catch {
            #expect((error as NSError).code == status)
            #expect(error.localizedDescription == "Catalog unavailable")
        }
        #expect(CatalogProtocol.state.withLock { $0.requests.count } == 1)
    }

    @Test func legacyDiscoveryErrorSurfaces() async {
        let client = client([(404, ""), (503, #"{"error":"CLI discovery failed"}"#)])
        do {
            _ = try await client.intentModels(.codex) { _ in Issue.record("Unexpected catalog") }
            Issue.record("Expected failure")
        } catch {
            #expect((error as NSError).code == 503)
            #expect(error.localizedDescription == "CLI discovery failed")
        }
        #expect(CatalogProtocol.state.withLock { $0.requests.count } == 2)
    }

    @Test func stagedRefreshKeepsRequestID() async throws {
        let client = client([
            (200, #"{"options":[{"id":"default","name":"Default"}],"complete":false}"#),
            (200, #"{"options":[{"id":"default","name":"Default","resolvedModel":"model"}],"complete":true}"#),
        ])
        var initial: [IntentModelOption] = []
        let result = try await client.intentModels(.claude) { initial = $0 }
        #expect(initial.first?.resolvedModel == nil)
        #expect(result.first?.resolvedModel == "model")
        let requests = CatalogProtocol.state.withLock { $0.requests }
        #expect(requests.count == 2)
        #expect(requests.first?.url == requests.last?.url)
        #expect(UUID(uuidString: requests.first!.url!.lastPathComponent) != nil)
    }
}
