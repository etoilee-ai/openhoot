/// Metadata stored with tasks that ran on another device in earlier versions.
public struct RemoteConnectorCall: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let connector: String
    public let tool: String
    public let state: String
}
