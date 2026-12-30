import Foundation
import Testing

@testable import OpenHootDesktop

@MainActor
struct PreviewDictationArchiveTests {
    private typealias Archive = PreviewDictationArchive
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var directory: URL { home.appendingPathComponent("openhoot-input/replay-audio") }
    private let pcm = Data([0, 128, 255, 127, 1, 0, 0, 0])

    private func createHome() throws {
        try FileManager.default.createDirectory(
            at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    private func permissions(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    @Test func explicitPreviewLaunchOnly() {
        let preview = DesktopLaunch.previewBundleID
        #expect(Archive.permitsArchive(bundleID: preview, environment: "preview", requested: true))
        #expect(!Archive.permitsArchive(bundleID: preview, environment: "preview", requested: false))
        #expect(!Archive.permitsArchive(bundleID: preview, environment: "production", requested: true))
        #expect(!Archive.permitsArchive(bundleID: "ai.adastralab.openhoot", environment: "preview", requested: true))
        #expect(!Archive.permitsArchive(bundleID: nil, environment: "development", requested: true))
    }

    @Test func onePrivateWavePerCompletedMicrophoneDictation() async throws {
        try createHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let archive = Archive(home: home, enabled: true, secure: { false })
        let id = "do-not-use-this-as-a-file-name"
        archive.begin(id: id, privacy: .unknown, microphone: true, systemAudio: false, practice: false)
        archive.append(pcm.prefix(2), id: id)
        archive.append(Data([42, 42]), id: "stale")
        archive.append(pcm.dropFirst(2), id: id)
        #expect(archive.finish(id: "stale") == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        let first = try #require(archive.finish(id: id))
        #expect(archive.finish(id: id) == nil)
        archive.begin(id: "next", privacy: .standard, microphone: true, systemAudio: false, practice: false)
        archive.append(Data([2, 0]), id: "next")
        let second = try #require(archive.finish(id: "next"))
        #expect(await first.value)
        #expect(await second.value)
        #expect(try permissions(directory) == 0o700)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 2)
        for file in files {
            #expect(file.pathExtension == "wav")
            #expect(UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil)
            #expect(try permissions(file) == 0o600)
        }
        let recordings = try files.map { try Data(contentsOf: $0) }
        #expect(recordings.contains(AstraWordReviewExchange.wav(pcm)))
        #expect(recordings.contains(AstraWordReviewExchange.wav(Data([2, 0]))))
    }

    @Test func disallowedSourcesAndInterruptedCapturesLeaveNoFiles() throws {
        try createHome()
        defer { try? FileManager.default.removeItem(at: home) }
        var secure = false
        let archive = Archive(home: home, enabled: true, secure: { secure })
        for mode in [
            "password", "system", "virtual", "practice", "cancel", "empty", "odd", "secure", "lateSecure", "disabled",
        ] {
            secure = mode == "secure"
            let owner = mode == "disabled" ? Archive(home: home, enabled: false, secure: { false }) : archive
            owner.begin(
                id: mode, privacy: mode == "password" ? .sensitive : .unknown, microphone: mode != "virtual",
                systemAudio: mode == "system", practice: mode == "practice")
            secure = false
            if mode != "empty" { owner.append(pcm, id: mode) }
            if mode == "cancel" { owner.cancel() }
            if mode == "odd" { owner.append(Data([1]), id: mode) }
            secure = mode == "lateSecure"
            #expect(owner.finish(id: mode) == nil)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path).isEmpty)
    }

    @Test(arguments: ["openhoot-input", "replay-audio"])
    func refusesRedirectedDirectories(_ component: String) async throws {
        try createHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let target = home.appendingPathComponent("redirect")
        try FileManager.default.createDirectory(
            at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let link = component == "openhoot-input" ? directory.deletingLastPathComponent() : directory
        if component == "replay-audio" {
            try FileManager.default.createDirectory(
                at: link.deletingLastPathComponent(), withIntermediateDirectories: false)
        }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let archive = Archive(home: home, enabled: true, secure: { false })
        archive.begin(id: "test", privacy: .standard, microphone: true, systemAudio: false, practice: false)
        archive.append(pcm, id: "test")
        let task = try #require(archive.finish(id: "test"))
        #expect(await task.value == false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }
}
