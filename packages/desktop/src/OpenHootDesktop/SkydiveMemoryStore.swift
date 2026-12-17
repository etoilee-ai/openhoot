import Darwin
import Foundation
import OpenHootContracts

/// The desktop owns the opt-in switch and the only disk copy. Reading an
/// empty store must not create files or overwrite an unreadable archive.
package final class SkydiveMemoryStore: Sendable {
    private let files: SkydivePrivateFiles
    private let name = "memory.json"

    package init(home: URL) {
        files = .init(home: home, area: .memory)
    }

    package func load() throws -> Data {
        guard let root = try files.directory(create: false) else { return Data() }
        defer { close(root) }
        guard let bytes = try files.read(name, at: root, limit: SkydiveMemory.maximumBytes) else { return Data() }
        _ = try SkydiveMemory.decode(bytes)
        return bytes
    }

    package func save(_ data: Data) throws {
        _ = try SkydiveMemory.decode(data)
        try files.write(data, name: name)
    }

    package func clear() throws {
        try files.delete(name)
    }
}
