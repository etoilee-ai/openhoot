import Foundation
import OpenHootContracts

/// User-initiated version lookup only; installation remains manual.
package struct AppUpdate: Sendable {
    package let build: Int
    package let version: String
    package let download: URL
    /// Present only when this Mac cannot run the advertised release.
    package let requiredMacOS: String?

    package static func feed(channel: ReleaseChannel, arch: RuntimeArchitecture) -> URL {
        let host = channel == .stable ? "updates.openhoot.ai" : "updates-dev.openhoot.ai"
        return URL(string: "https://\(host)/macos/\(arch.rawValue)/appcast.xml")!
    }

    package static func check(channel: ReleaseChannel, arch: RuntimeArchitecture) async throws -> AppUpdate {
        let url = feed(channel: channel, arch: arch)
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let limit = 1_000_000
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
            response.url == url, response.expectedContentLength <= limit
        else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return try parse(data, feed: url)
    }

    package static func parse(_ data: Data, feed: URL) throws -> AppUpdate {
        let document = try XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever)
        guard let item = try document.nodes(forXPath: "/rss/channel/item").first as? XMLElement,
            let buildText = item.elements(forName: "sparkle:version").first?.stringValue,
            let build = Int(buildText), build > 0,
            let version = item.elements(forName: "sparkle:shortVersionString").first?.stringValue,
            version.range(of: #"^[0-9][0-9A-Za-z.-]{0,79}$"#, options: .regularExpression) != nil,
            let minimum = item.elements(forName: "sparkle:minimumSystemVersion").first?.stringValue,
            let system = systemVersion(minimum),
            let enclosure = item.elements(forName: "enclosure").first,
            let value = enclosure.attribute(forName: "url")?.stringValue,
            let download = URL(string: value), download.scheme == "https",
            download.host == feed.host, download.port == nil,
            download.user == nil, download.password == nil,
            download.query == nil, download.fragment == nil,
            download.deletingLastPathComponent() == feed.deletingLastPathComponent(),
            download.pathExtension == "zip"
        else { throw URLError(.cannotParseResponse) }
        let compatible = ProcessInfo.processInfo.isOperatingSystemAtLeast(system)
        return AppUpdate(build: build, version: version, download: download, requiredMacOS: compatible ? nil : minimum)
    }

    private static func systemVersion(_ text: String) -> OperatingSystemVersion? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } })
        else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers[0] > 0 else { return nil }
        return OperatingSystemVersion(
            majorVersion: numbers[0], minorVersion: numbers.count > 1 ? numbers[1] : 0,
            patchVersion: numbers.count > 2 ? numbers[2] : 0)
    }
}
