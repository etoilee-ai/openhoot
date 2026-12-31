import Foundation
import Testing

@testable import OpenHootDesktop

/// The recordings behind History, on this Mac only.
@MainActor
struct DictationRecordingsTests {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let pcm = Data(repeating: 0, count: 16_000)

    private func permissions(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    @Test func savesOnePrivatePlayableFilePerDictation() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let recordings = DictationRecordings(home: home, secure: { false })
        let id = UUID().uuidString
        recordings.begin(id: id, eligible: true)
        recordings.append(pcm, id: id)
        recordings.append(pcm, id: "stale")
        #expect(recordings.finish(id: "stale") == nil)
        let clip = try #require(recordings.finish(id: id))
        #expect(!FileManager.default.fileExists(atPath: home.path))
        #expect(await recordings.save(clip).value)
        let url = try #require(recordings.url(id: id))
        #expect(try permissions(url) == 0o600)
        #expect(try permissions(recordings.directory) == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: recordings.directory.path).count == 1)
        let shape = try #require(await DictationRecordings.shape(of: url))
        #expect(abs(shape.seconds - 0.5) < 0.2)
        try recordings.remove(id: id)
        try recordings.remove(id: id)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func privateAndInterruptedCapturesKeepNothing() {
        var secure = false
        let recordings = DictationRecordings(home: home, secure: { secure })
        for mode in ["ineligible", "cancelled", "empty", "odd", "secure", "badID"] {
            secure = false
            let id = mode == "badID" ? "../history" : UUID().uuidString
            recordings.begin(id: id, eligible: mode != "ineligible")
            if mode == "secure" { secure = true }
            if mode != "empty" { recordings.append(mode == "odd" ? pcm + Data([1]) : pcm, id: id) }
            if mode == "cancelled" { recordings.cancel() }
            #expect(recordings.finish(id: id) == nil)
        }
        #expect(recordings.url(id: "../history") == nil)
    }

    @Test func recordingsExpireByTheirOwnAge() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let recordings = DictationRecordings(home: home, secure: { false })
        try FileManager.default.createDirectory(at: recordings.directory, withIntermediateDirectories: true)
        for (name, age) in [("old.m4a", 31.0), ("new.m4a", 29), ("other.txt", 90)] {
            let file = recordings.directory.appendingPathComponent(name)
            try pcm.write(to: file)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -age * 86_400)], ofItemAtPath: file.path)
        }
        recordings.expire(keptFor: nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: recordings.directory.path).count == 3)
        recordings.expire(keptFor: 30 * 86_400)
        #expect(
            Set(try FileManager.default.contentsOfDirectory(atPath: recordings.directory.path)) == [
                "new.m4a", "other.txt",
            ])
    }

    @Test func refusesARedirectedFolder() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let recordings = DictationRecordings(home: home, secure: { false })
        let target = home.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: recordings.directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: recordings.directory, withDestinationURL: target)
        let id = UUID().uuidString
        recordings.begin(id: id, eligible: true)
        recordings.append(pcm, id: id)
        #expect(await recordings.save(try #require(recordings.finish(id: id))).value == false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }
}
