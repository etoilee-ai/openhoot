import Foundation
import OpenHootContracts
import OpenHootDesktop
import Testing

struct SkydiveMemoryStoreTests {
    private let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var file: URL { home.appending(path: "skydive/memory.json") }

    @Test func savesOnlyValidatedDataAndClearsIndependentlyOfChatHistory() throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let store = SkydiveMemoryStore(home: home)
        #expect(try store.load().isEmpty)
        try store.clear()
        #expect(!files.fileExists(atPath: home.path))
        let bytes = try SkydiveMemory().encoded()
        try store.save(bytes)
        let attributes = try files.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        var object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        object["text"] = "Do not persist"
        let injected = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        #expect(throws: (any Error).self) { try store.save(injected) }
        #expect(throws: (any Error).self) { try store.save(Data(count: SkydiveMemory.maximumBytes + 1)) }
        #expect(try SkydiveMemoryStore(home: home).load() == bytes)
        let history = home.appending(path: "skydive/history")
        try files.createDirectory(at: history, withIntermediateDirectories: true)
        try store.clear()
        #expect(try store.load().isEmpty)
        #expect(files.fileExists(atPath: history.path))
    }

    @Test func rejectsCorruptionAndNeverFollowsAReplacementLink() throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let store = SkydiveMemoryStore(home: home)
        let bytes = try SkydiveMemory().encoded()
        try store.save(bytes)
        let corrupt = Data("broken".utf8)
        try corrupt.write(to: file)
        #expect(throws: (any Error).self) { _ = try store.load() }
        #expect(try Data(contentsOf: file) == corrupt)
        let target = home.appending(path: "untouched")
        try files.moveItem(at: file, to: target)
        try files.createSymbolicLink(at: file, withDestinationURL: target)
        #expect(throws: (any Error).self) { _ = try store.load() }
        #expect(throws: (any Error).self) { try store.save(bytes) }
        #expect(throws: (any Error).self) { try store.clear() }
        #expect(try Data(contentsOf: target) == corrupt)
    }
}
