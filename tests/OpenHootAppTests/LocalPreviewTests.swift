import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

struct LocalPreviewTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func setup() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    private func preview(
        environment: BuildEnvironment = .preview, channel: ReleaseChannel? = nil,
        id: String = DesktopLaunch.previewBundleID
    ) -> LocalPreview? {
        LocalPreview(path: directory.path, bundleID: id, environment: environment, releaseChannel: channel)
    }

    @Test func onlyUnpublishedPreviewInAPrivateDirectoryParticipates() throws {
        #expect(preview() == nil)
        try setup()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(preview() != nil)
        #expect(preview(environment: .dev) == nil)
        #expect(preview(environment: .prod) == nil)
        #expect(preview(channel: .preview) == nil)
        #expect(preview(channel: .stable) == nil)
        #expect(preview(id: "ai.adastralab.openhoot") == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        #expect(preview() == nil)
    }

    @Test func waitsForConnectionAndConsecutiveIdleObservations() throws {
        try setup()
        defer { try? FileManager.default.removeItem(at: directory) }
        var session = try #require(preview())
        func poll(connected: Bool = true, idle: Bool = true) -> Bool {
            session.shouldRestart(connected: connected, idle: idle)
        }

        let ready = directory.appendingPathComponent("ready")
        let request = directory.appendingPathComponent("restart")
        #expect(!poll(connected: false))
        #expect(!FileManager.default.fileExists(atPath: ready.path))
        #expect(!poll(idle: false))
        let pid = try Data(contentsOf: ready)
        #expect(pid == Data(String(getpid()).utf8))
        try pid.write(to: request, options: .atomic)
        #expect(!poll())
        #expect(!poll(idle: false))
        #expect(!poll())
        #expect(!poll(connected: false))
        #expect(!poll())
        #expect(poll())
        #expect(!poll())
    }

    @Test func ignoresOtherProcessesLinksStaleRequestsAndCancellation() throws {
        try setup()
        defer { try? FileManager.default.removeItem(at: directory) }
        var session = try #require(preview())
        func poll() -> Bool { session.shouldRestart(connected: true, idle: true) }

        let request = directory.appendingPathComponent("restart")
        try Data(String(getpid() + 1).utf8).write(to: request)
        #expect(!poll())
        #expect(!poll())
        try FileManager.default.removeItem(at: request)
        try FileManager.default.createSymbolicLink(
            at: request, withDestinationURL: directory.appendingPathComponent("ready"))
        #expect(!poll())
        #expect(!poll())
        try FileManager.default.removeItem(at: request)
        let pid = Data(String(getpid()).utf8)
        try pid.write(to: request)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: request.path)
        #expect(!poll())
        #expect(!poll())
        try pid.write(to: request, options: .atomic)
        #expect(!poll())
        try FileManager.default.removeItem(at: request)
        #expect(!poll())
        try pid.write(to: request, options: .atomic)
        #expect(!poll())
        #expect(poll())
    }
}
