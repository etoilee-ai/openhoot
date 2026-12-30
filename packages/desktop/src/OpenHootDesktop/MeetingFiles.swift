import Darwin
import Foundation

/// Notes keep their original UUID filenames. Filing a note only edits the private folder index.
package struct MeetingFiles: Sendable {
    package struct Conflict: Error {}

    private let home: URL
    private let folders = "folders.v1"

    package init(home: URL) { self.home = home }

    package func load<Note: Decodable & Identifiable>(_ type: Note.Type) throws -> (notes: [Note], unreadable: Bool)
    where Note.ID == UUID {
        var notes: [Note] = []
        var unreadable = false
        let dir: Int32
        do { dir = try directory() } catch let error as POSIXError where error.code == .ENOENT { return ([], false) }
        guard let listing = fdopendir(dir) else {
            close(dir)
            throw CocoaError(.fileReadUnknown)
        }
        defer { closedir(listing) }
        while true {
            errno = 0
            guard let entry = readdir(listing) else {
                if errno != 0 { throw CocoaError(.fileReadUnknown) }
                return (notes, unreadable)
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            guard name.hasSuffix(".json") else { continue }
            do {
                let note = try read(type, name, in: dir)
                guard name == "\(note.id).json" else { throw CocoaError(.fileReadCorruptFile) }
                notes.append(note)
            } catch { unreadable = true }
        }
    }

    package func save<Note: Codable & Identifiable & Equatable>(_ note: Note, replacing expected: Note? = nil) throws
    where Note.ID == UUID {
        if let expected, expected.id != note.id { throw Conflict() }
        try write(note, to: "\(note.id).json", replacing: expected)
    }

    package func load<Note: Decodable & Identifiable>(_ type: Note.Type, id: UUID) throws -> Note
    where Note.ID == UUID {
        let dir = try directory()
        defer { close(dir) }
        let note = try read(type, "\(id).json", in: dir)
        guard note.id == id else { throw CocoaError(.fileReadCorruptFile) }
        return note
    }

    package func delete<Note: Decodable & Identifiable & Equatable>(_ expected: Note) throws where Note.ID == UUID {
        let name = "\(expected.id).json"
        try withRecord(name, expecting: expected) { dir in
            guard unlinkat(dir, name, 0) == 0 else { throw ioError }
        }
    }

    package func loadFolders<Value: Decodable>(_ type: Value.Type) throws -> Value? {
        do {
            let dir = try directory()
            defer { close(dir) }
            return try read(type, folders, in: dir)
        } catch let error as POSIXError where error.code == .ENOENT { return nil }
    }

    package func saveFolders<Value: Codable & Equatable>(_ value: Value, replacing expected: Value? = nil) throws {
        try write(value, to: folders, replacing: expected)
    }

    private var ioError: POSIXError { POSIXError(.init(rawValue: errno) ?? .EIO) }

    // Hold the directory through each operation. Never follow a redirected home, directory or file.
    private func directory(create: Bool = false) throws -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        if create, mkdir(home.path, 0o700) != 0 && errno != EEXIST { throw ioError }
        let root = open(home.path, flags)
        guard root >= 0 else { throw ioError }
        defer { close(root) }
        if create, mkdirat(root, "meeting-notes", 0o700) != 0 && errno != EEXIST { throw ioError }
        let dir = openat(root, "meeting-notes", flags)
        guard dir >= 0 else { throw ioError }
        return dir
    }

    private func read<Value: Decodable>(_ type: Value.Type, _ name: String, in dir: Int32) throws -> Value {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw ioError }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
        return try JSONDecoder().decode(type, from: data)
    }

    // Lock the directory, since each rename replaces the file. Never wait on another app's writer.
    private func withRecord<Value: Decodable & Equatable>(
        _ name: String, expecting expected: Value?, mutate: (Int32) throws -> Void
    ) throws {
        let dir = try directory(create: expected == nil)
        defer { close(dir) }
        guard flock(dir, LOCK_EX | LOCK_NB) == 0 else { throw ioError }
        let current: Value?
        do { current = try read(Value.self, name, in: dir) } catch let error as POSIXError where error.code == .ENOENT {
            current = nil
        }
        guard current == expected else { throw Conflict() }
        try mutate(dir)
    }

    private func write<Value: Codable & Equatable>(_ value: Value, to name: String, replacing expected: Value?) throws {
        try withRecord(name, expecting: expected) { dir in
            try publish(JSONEncoder().encode(value), to: name, in: dir)
        }
    }

    // Set permissions before publishing any data.
    private func publish(_ data: Data, to name: String, in dir: Int32) throws {
        let temporary = "\(UUID()).tmp"
        let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ioError }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            guard renameat(dir, temporary, dir, name) == 0 else { throw ioError }
        } catch {
            unlinkat(dir, temporary, 0)
            throw error
        }
    }
}
