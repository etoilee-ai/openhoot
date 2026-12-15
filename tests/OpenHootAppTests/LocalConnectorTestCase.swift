import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import XCTest

@MainActor class LocalConnectorTestCase: XCTestCase {
    struct RPC {
        let result: [String: Any]
        let status: Int
        let receipt: String?
        let errorMessage: String?
        var text: String? { (result["content"] as? [[String: String]])?.first?["text"] }
        var failed: Bool { result["isError"] as? Bool == true }
    }

    func rpc(
        _ server: MCPServerBinding, method: String = "tools/call", name: String = "",
        args: [String: Any] = [:], authenticated: Bool = true, params: [String: Any]? = nil
    ) async throws -> RPC {
        guard case .http(let url, let headers) = server.transport else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.httpMethod = "POST"
        if authenticated { request.allHTTPHeaderFields = headers }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": method,
            "params": params ?? ["name": name, "arguments": args] as [String: Any],
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return RPC(
            result: envelope?["result"] as? [String: Any] ?? [:], status: http.statusCode,
            receipt: http.value(forHTTPHeaderField: ConnectorActionReceipt.header),
            errorMessage: (envelope?["error"] as? [String: Any])?["message"] as? String)
    }

    func settle(_ library: ConnectorLibrary) async throws {
        for _ in 0..<250 where library.computerUse?.connected != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(library.computerUse?.connected, true)
    }
}
