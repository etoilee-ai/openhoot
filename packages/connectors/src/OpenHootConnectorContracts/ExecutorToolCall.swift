import Foundation

/// A single observed tool call. The list can be read without loading any argument or result bodies.
package struct ExecutorToolCall: Codable, Equatable, Sendable {
    package enum Kind: String, Codable, Sendable { case mcp, command, file, search, tool }
    package enum State: String, Codable, Sendable { case started, done, failed, unconfirmed }

    package struct Summary: Codable, Equatable, Identifiable, Sendable {
        package let id: String
        package let revision: Int
        package let executionID: String
        package let executor: String
        package let startedAt: Double
        package let kind: Kind
        package let tool: String
        package let server: String?
        package let connectorID: String?
        package let connectionID: String?
        package var label: String?
        package var state: State
        package var elapsedMs: Int?

        package init(
            revision: Int, executionID: String, executor: String, kind: Kind, tool: String,
            server: String? = nil, connectorID: String? = nil, connectionID: String? = nil
        ) {
            id = UUID().uuidString.lowercased()
            startedAt = Date().timeIntervalSince1970 * 1000
            self.revision = revision
            self.executionID = executionID
            self.executor = executor
            self.kind = kind
            self.tool = tool
            self.server = server
            self.connectorID = connectorID
            self.connectionID = connectionID
            state = .started
        }
    }

    package var summary: Summary
    package var input: String?
    package var output: String?

    package init(summary: Summary, input: String? = nil, output: String? = nil) {
        self.summary = summary
        self.input = input
        self.output = output
    }
}
