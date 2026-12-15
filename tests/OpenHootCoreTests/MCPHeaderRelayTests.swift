import Foundation
import OpenHootConnectorContracts
import OpenHootConnectorExecution
import OpenHootContracts
import XCTest

@testable import OpenHootExecution

@MainActor
final class MCPHeaderRelayTests: XCTestCase {
    func testOnlyTheMatchingCapabilityForwardsConfiguredHeadersAndAnSSEBody() async throws {
        let connection = MCPServerBinding(
            name: "docs", displayName: "Docs", connectionID: UUID(),
            transport: .http(url: URL(string: "https://docs.invalid/catalog")!, headers: ["X-Docs": "upstream-only"]))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineHTTP.self]
        configuration.timeoutIntervalForResource = 7200
        OfflineHTTP.answer = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://docs.invalid/catalog")
            XCTAssertEqual(request.timeoutInterval, 7200)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Docs"), "upstream-only")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Mcp-Session-Id"), "fixture-session")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return (200, Data("data: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}\n\n".utf8))
        }
        OfflineHTTP.headers = { _ in ["Content-Type": "text/event-stream", "Mcp-Session-Id": "fixture-session"] }
        defer {
            OfflineHTTP.answer = nil
            OfflineHTTP.headers = nil
            OfflineHTTP.delay = nil
        }
        let opened = try await MCPHeaderRelay.open(for: [connection], configuration: configuration)
        let relay = try XCTUnwrap(opened)
        defer { relay.close() }
        guard case .http(let url, let headers) = relay.configuration(for: connection).transport else {
            return XCTFail("Expected loopback HTTP")
        }
        XCTAssertEqual(url.host, "127.0.0.1")
        XCTAssertNil(headers["X-Docs"])
        let local = URLSession(configuration: .ephemeral)
        defer { local.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        let (_, denied) = try await local.data(for: request)
        XCTAssertEqual((denied as? HTTPURLResponse)?.statusCode, 403)
        request.allHTTPHeaderFields = headers
        request.setValue("https://example.invalid", forHTTPHeaderField: "Origin")
        let (_, browser) = try await local.data(for: request)
        XCTAssertEqual((browser as? HTTPURLResponse)?.statusCode, 403)
        request.setValue(nil, forHTTPHeaderField: "Origin")
        request.setValue("fixture-session", forHTTPHeaderField: "Mcp-Session-Id")
        let (body, accepted) = try await local.data(for: request)
        XCTAssertEqual((accepted as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((accepted as? HTTPURLResponse)?.value(forHTTPHeaderField: "Mcp-Session-Id"), "fixture-session")
        XCTAssertEqual(accepted.mimeType, "text/event-stream")
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "data: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}\n\n")
        let started = expectation(description: "Forwarding a silent upstream request")
        let stopped = expectation(description: "Closing the task interrupts its stream")
        OfflineHTTP.answer = { _ in
            started.fulfill()
            return (200, Data())
        }
        OfflineHTTP.delay = { _ in 30 }
        request.timeoutInterval = 40
        local.dataTask(with: request) { _, response, _ in
            XCTAssertNotEqual((response as? HTTPURLResponse)?.statusCode, 200)
            stopped.fulfill()
        }.resume()
        await fulfillment(of: [started], timeout: 3)
        relay.close()
        await fulfillment(of: [stopped], timeout: 3)
        do {
            _ = try await local.data(for: request)
            XCTFail("Ended task still accepted a request")
        } catch { XCTAssertTrue(error is URLError) }
    }

    func testExpiredRelayRouteRejectsNewRequestsWhileASecondRouteStillForwards() async throws {
        let url = URL(string: "https://docs.invalid/mcp")!
        let transport = MCPServerBinding.Transport.http(url: url, headers: ["X-Docs": "fixture"])
        let expired = MCPServerBinding(
            name: "expired", displayName: "Expired", connectionID: UUID(), transport: transport, expiresAt: .distantPast
        )
        let active = MCPServerBinding(name: "active", displayName: "Active", connectionID: UUID(), transport: transport)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineHTTP.self]
        OfflineHTTP.answer = { request in
            XCTAssertEqual(request.timeoutInterval, 480)
            return (200, Data("ok".utf8))
        }
        defer { OfflineHTTP.answer = nil }
        let opened = try await MCPHeaderRelay.open(
            for: [expired, active], taskTimeout: 480, configuration: configuration)
        let relay = try XCTUnwrap(opened)
        defer { relay.close() }
        let local = URLSession(configuration: .ephemeral)
        defer { local.invalidateAndCancel() }
        for (server, status) in [(expired, 403), (active, 200)] {
            guard case .http(let endpoint, let headers) = relay.configuration(for: server).transport else {
                return XCTFail("Expected loopback HTTP")
            }
            var request = URLRequest(url: endpoint)
            request.allHTTPHeaderFields = headers
            let (_, response) = try await local.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status)
        }
    }
}
