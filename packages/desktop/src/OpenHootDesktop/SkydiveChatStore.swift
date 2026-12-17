import Darwin
import Foundation
import OpenHootInterface

/// Each listening session is independently replaceable. Reads and deletes never create directories.
package final class SkydiveChatStore: Sendable {
    private let home: URL

    package init(home: URL) {
        self.home = home
    }

    package func save(_ record: SkydiveChatRecord) throws {
        guard Self.hasUniqueRows(record) else { throw POSIXError(.EINVAL) }
        let bytes = try JSONEncoder().encode(record)
        guard let root = try directory(create: true) else { throw CocoaError(.fileNoSuchFile) }
        defer { close(root) }
        let name = record.id.uuidString + ".json"
        let staging = ".\(UUID()).tmp"
        let fd = openat(root, staging, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.failure() }
        defer { unlinkat(root, staging, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: bytes)
        try file.close()
        _ = try existingFile(root, name)
        guard renameat(root, staging, root, name) == 0 else { throw Self.failure() }
    }

    package func delete(_ id: UUID) throws {
        guard let root = try directory(create: false) else { return }
        defer { close(root) }
        let name = id.uuidString + ".json"
        guard try existingFile(root, name) else { return }
        guard unlinkat(root, name, 0) == 0 || errno == ENOENT else { throw Self.failure() }
    }

    package func load() throws -> [SkydiveChatRecord] {
        try loadReport().records
    }

    /// Preserve unreadable entries in place and allow the UI to surface a partial result.
    package func loadReport() throws -> (records: [SkydiveChatRecord], unreadable: Int) {
        guard let root = try directory(create: false) else { return ([], 0) }
        guard let listing = fdopendir(root) else {
            let error = Self.failure()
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
                if errno != 0 { throw Self.failure() }
                break
            }
            let name = withUnsafePointer(to: &item.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            guard name.hasSuffix(".json"), let id = UUID(uuidString: String(name.dropLast(5))),
                name == id.uuidString + ".json"
            else { continue }
            do {
                let fd = openat(root, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                guard fd >= 0 else { throw Self.failure() }
                let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? file.close() }
                var info = stat()
                guard fstat(fd, &info) == 0, Self.regular(info), let data = try file.readToEnd() else {
                    throw CocoaError(.fileReadCorruptFile)
                }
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

    private static func failure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func hasUniqueRows(_ record: SkydiveChatRecord) -> Bool {
        Set(record.entries.map(\.id)).count == record.entries.count
    }

    private static func regular(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 && info.st_uid == getuid()
    }

    private func existingFile(_ root: Int32, _ name: String) throws -> Bool {
        var info = stat()
        guard fstatat(root, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw Self.failure()
        }
        guard Self.regular(info) else { throw POSIXError(.EPERM) }
        return true
    }

    /// Hold each parent while opening its child. A symlink must never redirect a history operation.
    private func directory(create: Bool) throws -> Int32? {
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        var root = open(home.path, flags)
        if create, root < 0, errno == ENOENT {
            try FileManager.default.createDirectory(
                at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            root = open(home.path, flags)
        }
        guard root >= 0 else {
            if !create && errno == ENOENT { return nil }
            throw Self.failure()
        }
        for part in ["skydive", "history"] {
            let parent = root
            defer { close(parent) }
            if create, mkdirat(parent, part, 0o700) != 0, errno != EEXIST { throw Self.failure() }
            root = openat(parent, part, flags)
            guard root >= 0 else {
                if !create && errno == ENOENT { return nil }
                throw Self.failure()
            }
            var info = stat()
            guard fstat(root, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else {
                close(root)
                throw POSIXError(.EPERM)
            }
        }
        return root
    }
}
