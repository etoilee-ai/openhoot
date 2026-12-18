import Darwin
import Foundation

/// Learning, history and sign-in have separate lifetimes. Share the same
/// descriptor-relative reads and atomic replacements across all three.
struct SkydivePrivateFiles: Sendable {
    enum Area {
        case memory, history, credentials

        var components: [String] {
            switch self {
            case .memory: ["skydive"]
            case .history: ["skydive", "history"]
            case .credentials: ["skydive", "credentials"]
            }
        }
    }
    let home: URL
    let area: Area

    func write(_ bytes: Data, name: String) throws {
        guard let root = try directory(create: true) else { throw CocoaError(.fileNoSuchFile) }
        defer { close(root) }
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

    func delete(_ name: String) throws {
        guard let root = try directory(create: false) else { return }
        defer { close(root) }
        guard try existingFile(root, name) else { return }
        guard unlinkat(root, name, 0) == 0 || errno == ENOENT else { throw Self.failure() }
    }

    func read(_ name: String, at root: Int32, limit: Int = .max) throws -> Data? {
        let fd = openat(root, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw Self.failure()
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, regular(info), info.st_size <= limit else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let data = try limit == .max ? file.readToEnd() : file.read(upToCount: limit + 1)
        guard let bytes = data, bytes.count <= limit else { throw CocoaError(.fileReadCorruptFile) }
        return bytes
    }

    static func failure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private func regular(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 && info.st_uid == getuid()
            && (area != .credentials || info.st_mode & 0o777 == 0o600)
    }

    private func existingFile(_ root: Int32, _ name: String) throws -> Bool {
        var info = stat()
        guard fstatat(root, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw Self.failure()
        }
        guard regular(info) else { throw POSIXError(.EPERM) }
        return true
    }

    /// Hold each parent while opening its child. A symlink must never redirect a private file operation.
    func directory(create: Bool) throws -> Int32? {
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
        for part in area.components {
            let parent = root
            defer { close(parent) }
            if create, mkdirat(parent, part, 0o700) != 0, errno != EEXIST { throw Self.failure() }
            root = openat(parent, part, flags)
            guard root >= 0 else {
                if !create && errno == ENOENT { return nil }
                throw Self.failure()
            }
            var info = stat()
            guard fstat(root, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0,
                area != .credentials || part != "credentials" || info.st_mode & 0o777 == 0o700
            else {
                close(root)
                throw POSIXError(.EPERM)
            }
        }
        return root
    }
}
