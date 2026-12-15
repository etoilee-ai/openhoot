import Foundation
import OpenHootDesktop
import Testing

struct AppUpdateTests {
    private let feed = AppUpdate.feed(channel: .stable, arch: .arm64)

    private func xml(
        build: String = "439", version: String = "2026.12.71", minimum: String = "15.0", archive: String? = nil
    ) -> Data {
        let archive = archive ?? "https://updates.openhoot.ai/macos/arm64/openhoot-439.zip"
        return Data(
            """
            <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
            <sparkle:version>\(build)</sparkle:version>
            <sparkle:shortVersionString>\(version)</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>\(minimum)</sparkle:minimumSystemVersion>
            <enclosure url="\(archive)"/>
            <sparkle:deltas><enclosure url="https://other.example/patch.delta"/></sparkle:deltas>
            </item></channel></rss>
            """.utf8)
    }

    @Test func channelsAndArchitecturesStaySeparate() {
        #expect(feed.absoluteString == "https://updates.openhoot.ai/macos/arm64/appcast.xml")
        #expect(
            AppUpdate.feed(channel: .preview, arch: .x64).absoluteString
                == "https://updates-dev.openhoot.ai/macos/x64/appcast.xml")
    }

    @Test func readsFullArchiveAndBuildNumber() throws {
        let update = try AppUpdate.parse(xml(), feed: feed)
        #expect(update.build == 439)
        #expect(update.version == "2026.12.71")
        #expect(update.download.lastPathComponent == "openhoot-439.zip")
    }

    @Test func checksMinimumSystemVersionBeforeOfferingDownload() throws {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let current = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let newer = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion + 1)"
        #expect(try AppUpdate.parse(xml(minimum: current), feed: feed).requiredMacOS == nil)
        #expect(try AppUpdate.parse(xml(minimum: newer), feed: feed).requiredMacOS == newer)
        #expect(try AppUpdate.parse(xml(minimum: "15"), feed: feed).requiredMacOS == nil)
    }

    @Test(arguments: ["", "bad", "0", "15..1", "15.-1", "15.0.1.2"])
    func rejectsInvalidMinimumSystemVersion(_ minimum: String) {
        #expect(throws: (any Error).self) { try AppUpdate.parse(xml(minimum: minimum), feed: feed) }
    }

    @Test(arguments: [
        "http://updates.openhoot.ai/macos/arm64/update.zip",
        "https://other.example/macos/arm64/update.zip",
        "https://updates.openhoot.ai/macos/x64/update.zip",
        "https://updates.openhoot.ai/macos/arm64/update.delta",
        "https://updates.openhoot.ai/macos/arm64/update.zip?redirect=1",
        "https://user@updates.openhoot.ai/macos/arm64/update.zip",
    ])
    func rejectsUnexpectedDownloads(_ archive: String) {
        #expect(throws: (any Error).self) { try AppUpdate.parse(xml(archive: archive), feed: feed) }
    }

    @Test func malformedReleaseIsNotUpToDate() {
        #expect(throws: (any Error).self) { try AppUpdate.parse(Data("not XML".utf8), feed: feed) }
        #expect(throws: (any Error).self) { try AppUpdate.parse(xml(build: "bad"), feed: feed) }
        #expect(throws: (any Error).self) { try AppUpdate.parse(xml(version: ""), feed: feed) }
    }
}
