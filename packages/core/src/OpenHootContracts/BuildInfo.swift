import Foundation

package enum BuildEnvironment: String, Codable, Sendable { case dev, preview, prod }
// The product using core, not the module or process handling its work.
package enum RuntimePlatform: String, Codable, Sendable { case desktop, website }
package enum RuntimeOS: String, Codable, Sendable { case macos, windows, linux, ios, android }
package enum RuntimeArchitecture: String, Codable, Sendable { case arm64, x64 }
package enum ReleaseChannel: String, Codable, Sendable { case preview, stable }

package struct BuildInfo: Codable, Equatable, Sendable {
    package let schemaVersion: Int
    package let buildId: String
    package let version: String?
    package let buildNumber: String?
    package let commitSha: String?
    package let dirty: Bool?
    package let builtAt: String
    package let buildEnvironment: BuildEnvironment
    package let releaseChannel: ReleaseChannel?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, buildId, version, buildNumber, commitSha, dirty, builtAt
        case buildEnvironment, releaseChannel
    }

    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        buildId = try values.decode(String.self, forKey: .buildId)
        version = try values.decode(String?.self, forKey: .version)
        buildNumber = try values.decode(String?.self, forKey: .buildNumber)
        commitSha = try values.decode(String?.self, forKey: .commitSha)
        dirty = try values.decode(Bool?.self, forKey: .dirty)
        builtAt = try values.decode(String.self, forKey: .builtAt)
        buildEnvironment = try values.decode(BuildEnvironment.self, forKey: .buildEnvironment)
        releaseChannel = try values.decode(ReleaseChannel?.self, forKey: .releaseChannel)
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = timestamp.date(from: builtAt)
        let validText: (String?) -> Bool = { text in
            guard let text else { return true }
            return !text.isEmpty && text.utf16.count <= 80
                && text.range(of: #"[\p{Cc}\p{Cf}]"#, options: .regularExpression) == nil
        }
        guard schemaVersion == 1, UUID(uuidString: buildId)?.uuidString.lowercased() == buildId,
            validText(version), validText(buildNumber),
            commitSha == nil
                || commitSha!.range(of: #"^[a-f0-9]{40}$"#, options: .regularExpression) != nil,
            builtAt.range(
                of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$"#, options: .regularExpression)
                != nil,
            date.map({ timestamp.string(from: $0) == builtAt }) == true
        else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Invalid build information")
            )
        }
    }

    // Optional fields are explicit JSON nulls, matching the shared TypeScript contract.
    package func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(buildId, forKey: .buildId)
        try values.encode(version, forKey: .version)
        try values.encode(buildNumber, forKey: .buildNumber)
        try values.encode(commitSha, forKey: .commitSha)
        try values.encode(dirty, forKey: .dirty)
        try values.encode(builtAt, forKey: .builtAt)
        try values.encode(buildEnvironment, forKey: .buildEnvironment)
        try values.encode(releaseChannel, forKey: .releaseChannel)
    }
}

package struct RuntimeInfo: Codable, Equatable, Sendable {
    package let environment: BuildEnvironment
    package let platform: RuntimePlatform
    package let os: RuntimeOS?
    package let arch: RuntimeArchitecture?
    package let build: BuildInfo?

    package init(
        environment: BuildEnvironment, platform: RuntimePlatform, os: RuntimeOS?,
        arch: RuntimeArchitecture?, build: BuildInfo?
    ) {
        self.environment = environment
        self.platform = platform
        self.os = os
        self.arch = arch
        self.build = build
    }
    private enum CodingKeys: String, CodingKey { case environment, platform, os, arch, build }
    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        environment = try values.decode(BuildEnvironment.self, forKey: .environment)
        platform = try values.decode(RuntimePlatform.self, forKey: .platform)
        os = try values.decode(RuntimeOS?.self, forKey: .os)
        arch = try values.decode(RuntimeArchitecture?.self, forKey: .arch)
        build = try values.decode(BuildInfo?.self, forKey: .build)
    }
    package func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(environment, forKey: .environment)
        try values.encode(platform, forKey: .platform)
        try values.encode(os, forKey: .os)
        try values.encode(arch, forKey: .arch)
        try values.encode(build, forKey: .build)
    }
}

package struct SourceSnapshot: Codable, Equatable, Sendable {
    package enum Entrypoint: String, Codable, Sendable { case web, cli }
    package let schemaVersion: Int
    package let entrypoint: Entrypoint
    package let client: RuntimeInfo?
    package let server: RuntimeInfo
    private enum CodingKeys: String, CodingKey { case schemaVersion, entrypoint, client, server }
    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        entrypoint = try values.decode(Entrypoint.self, forKey: .entrypoint)
        client = try values.decode(RuntimeInfo?.self, forKey: .client)
        server = try values.decode(RuntimeInfo.self, forKey: .server)
        guard schemaVersion == 1, (entrypoint == .web) == (client != nil) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Invalid source snapshot"))
        }
    }
    package func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(entrypoint, forKey: .entrypoint)
        try values.encode(client, forKey: .client)
        try values.encode(server, forKey: .server)
    }
}
