import Darwin
import Foundation
import OpenHootInterface

/// Each listening session is independently replaceable. Reads and deletes never create directories.
package final class SkydiveChatStore: Sendable {
    private let files: SkydivePrivateFiles

    package init(home: URL) {
        files = SkydivePrivateFiles(home: home, area: .history)
    }

    package func save(_ record: SkydiveChatRecord) throws {
        guard Self.hasUniqueRows(record) else { throw POSIXError(.EINVAL) }
        try files.write(JSONEncoder().encode(record), name: record.id.uuidString + ".json")
    }

    package func delete(_ id: UUID) throws {
        try files.delete(id.uuidString + ".json")
    }

    package func load() throws -> [SkydiveChatRecord] {
        try loadReport().records
    }

    /// Preserve unreadable entries in place and allow the UI to surface a partial result.
    package func loadReport() throws -> (records: [SkydiveChatRecord], unreadable: Int) {
        guard let root = try files.directory(create: false) else { return ([], 0) }
        guard let listing = fdopendir(root) else {
            let error = SkydivePrivateFiles.failure()
            close(root)
            throw error
        }
        defer { closedir(listing) }
        var records = [SkydiveChatRecord]()
        var unreadable = 0
        let decoder = JSONDecoder()
        while true {
            errno = 0
            guard let item = readdir(listing) else {
                if errno != 0 { throw SkydivePrivateFiles.failure() }
                break
            }
            let name = withUnsafePointer(to: &item.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            guard name.hasSuffix(".json"), let id = UUID(uuidString: String(name.dropLast(5))),
                name == id.uuidString + ".json"
            else { continue }
            do {
                guard let data = try files.read(name, at: root) else { throw CocoaError(.fileReadCorruptFile) }
                let record = try decoder.decode(SkydiveChatRecord.self, from: data)
                guard record.id == id, Self.hasUniqueRows(record) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                records.append(record)
            } catch {
                unreadable += 1
            }
        }
        records.sort {
            if $0.startedAt != $1.startedAt { return $0.startedAt > $1.startedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        return (records, unreadable)
    }

    private static func hasUniqueRows(_ record: SkydiveChatRecord) -> Bool {
        Set(record.entries.map(\.id)).count == record.entries.count
    }
}
