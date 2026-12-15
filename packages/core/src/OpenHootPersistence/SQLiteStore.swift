import CSQLite
import Foundation
import OpenHootPorts
import OpenHootSupport

/// SQLite's full-mutex connection is safe to release on the final reference's thread.
private final class SQLiteConnection: @unchecked Sendable {
    let pointer: OpaquePointer
    init(_ pointer: OpaquePointer) { self.pointer = pointer }
    deinit { sqlite3_close(pointer) }
}

/// One transactional store for versioned business records. Existing files are never reset.
@MainActor
package final class SQLiteStore: RecordStoring {
    private let file: URL
    private var connectionOwner: SQLiteConnection?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    package init(home: URL) { file = home.appendingPathComponent("state/openhoot.sqlite") }

    private func open(create: Bool) throws -> OpaquePointer? {
        if let connectionOwner { return connectionOwner.pointer }
        let exists = FileManager.default.fileExists(atPath: file.path)
        guard create || exists else { return nil }
        if create {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        var connection: OpaquePointer?
        let flags =
            SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0) | SQLITE_OPEN_FULLMUTEX
        let opened = sqlite3_open_v2(file.path, &connection, flags, nil)
        guard opened == SQLITE_OK, let connection else {
            let failure = StorageFailure(
                "Local record database could not be opened; existing data was preserved",
                sqliteCode: connection.map(sqlite3_extended_errcode) ?? opened,
                systemErrno: connection.map(sqlite3_system_errno) ?? 0)
            if let connection { sqlite3_close(connection) }
            throw failure
        }
        do {
            sqlite3_busy_timeout(connection, 5000)
            if try scalar("PRAGMA user_version", on: connection) == 0 {
                try execute("BEGIN IMMEDIATE", on: connection)
                do {
                    guard try scalar("PRAGMA user_version", on: connection) == 0,
                        try scalar("PRAGMA application_id", on: connection) == 0,
                        try scalar("SELECT count(*) FROM sqlite_schema", on: connection) == 0
                    else {
                        throw CoreFailure(
                            "Unrecognized database schema; existing data was preserved")
                    }
                    try execute(
                        "CREATE TABLE records (kind TEXT NOT NULL, id TEXT NOT NULL, revision INTEGER NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(kind,id,revision))",
                        on: connection)
                    try execute("PRAGMA user_version=1", on: connection)
                    try execute("COMMIT", on: connection)
                } catch {
                    try? execute("ROLLBACK", on: connection)
                    throw error
                }
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
            let version = try prepare("PRAGMA user_version", on: connection)
            defer { sqlite3_finalize(version) }
            guard sqlite3_step(version) == SQLITE_ROW, sqlite3_column_int(version, 0) == 1 else {
                throw CoreFailure("Local record schema is unsupported; existing data was preserved")
            }
            connectionOwner = SQLiteConnection(connection)
            return connection
        } catch {
            sqlite3_close(connection)
            throw error
        }
    }

    /// `also` joins the record's transaction, such as the upload mark of a synced record.
    package func save<T: Encodable>(
        _ value: T, kind: String, id: String, revision: Int = 1, also extra: [RecordWrite] = []
    ) throws {
        let payload = try JSONEncoder().encode(value)
        try write([.put(StoredRecord(kind: kind, id: id, revision: revision, payload: payload))] + extra)
    }

    package func write(_ writes: [RecordWrite]) throws {
        let creates = writes.contains {
            if case .put = $0 { return true }
            return false
        }
        guard !writes.isEmpty else { return }
        guard let connection = try open(create: creates) else {
            // Nothing was ever saved, so there is nothing to delete.
            if creates { throw CoreFailure("Local record database unavailable") }
            return
        }
        try execute("BEGIN IMMEDIATE", on: connection)
        do {
            for write in writes { try apply(write, on: connection) }
            try execute("COMMIT", on: connection)
        } catch {
            try? execute("ROLLBACK", on: connection)
            throw error
        }
    }

    private func apply(_ write: RecordWrite, on connection: OpaquePointer) throws {
        let statement: OpaquePointer
        switch write {
        case .put(let record):
            statement = try prepare(
                "INSERT INTO records(kind,id,revision,payload) VALUES(?,?,?,?) ON CONFLICT(kind,id,revision) DO UPDATE SET payload=excluded.payload",
                on: connection)
            sqlite3_bind_text(statement, 1, record.kind, -1, transient)
            sqlite3_bind_text(statement, 2, record.id, -1, transient)
            sqlite3_bind_int64(statement, 3, Int64(record.revision))
            let bound = record.payload.withUnsafeBytes {
                // An empty Data has no base address, and a null pointer would bind NULL.
                sqlite3_bind_blob(
                    statement, 4, $0.baseAddress ?? UnsafeRawPointer(bitPattern: 1), Int32($0.count), transient)
            }
            guard bound == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw failure("Local record write failed", on: connection)
            }
        case .delete(let kind, let id, let revision):
            statement = try prepare(
                "DELETE FROM records WHERE kind=? AND id=?" + (revision == nil ? "" : " AND revision=?"),
                on: connection)
            sqlite3_bind_text(statement, 1, kind, -1, transient)
            sqlite3_bind_text(statement, 2, id, -1, transient)
            if let revision { sqlite3_bind_int64(statement, 3, Int64(revision)) }
        case .deleteKinds(let prefix):
            statement = try prepare(
                "DELETE FROM records WHERE substr(kind,1,length(?))=?", on: connection)
            sqlite3_bind_text(statement, 1, prefix, -1, transient)
            sqlite3_bind_text(statement, 2, prefix, -1, transient)
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw failure("Local record write failed", on: connection)
        }
    }

    package func records(kind: String, id: String?, revision: Int?) throws -> [StoredRecord] {
        guard let connection = try open(create: false) else { return [] }
        let statement = try prepare(
            "SELECT id,revision,payload FROM records WHERE kind=?" + (id == nil ? "" : " AND id=?")
                + (revision == nil ? "" : " AND revision=?") + " ORDER BY id,revision",
            on: connection)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, kind, -1, transient)
        if let id { sqlite3_bind_text(statement, 2, id, -1, transient) }
        if let revision { sqlite3_bind_int64(statement, id == nil ? 2 : 3, Int64(revision)) }
        var rows: [StoredRecord] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else {
                throw CoreFailure("Local records could not be read; existing data was preserved")
            }
            let bytes = sqlite3_column_blob(statement, 2)
            let payload = bytes.map { Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, 2))) } ?? Data()
            rows.append(
                StoredRecord(
                    kind: kind, id: String(cString: text), revision: Int(sqlite3_column_int64(statement, 1)),
                    payload: payload))
        }
    }

    package func load<T: Decodable>(
        _ type: T.Type, kind: String, id: String? = nil, revision: Int? = nil
    ) throws -> [T] {
        guard let connection = try open(create: false) else { return [] }
        let statement = try prepare(
            "SELECT payload FROM records WHERE kind=?" + (id == nil ? "" : " AND id=?")
                + (revision == nil ? "" : " AND revision=?") + " ORDER BY id,revision",
            on: connection)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, kind, -1, transient)
        if let id { sqlite3_bind_text(statement, 2, id, -1, transient) }
        if let revision { sqlite3_bind_int64(statement, id == nil ? 2 : 3, Int64(revision)) }
        var values: [T] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return values }
            guard status == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else {
                throw CoreFailure("Local records could not be read; existing data was preserved")
            }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            values.append(try JSONDecoder().decode(type, from: data))
        }
    }

    package func validate() throws { _ = try open(create: false) }

    private func scalar(_ sql: String, on connection: OpaquePointer) throws -> Int {
        let statement = try prepare(sql, on: connection)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw CoreFailure("Local record schema could not be read")
        }
        return Int(sqlite3_column_int(statement, 0))
    }

    private func execute(_ sql: String, on connection: OpaquePointer) throws {
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
            throw failure(
                "Local record transaction failed; existing data was preserved", on: connection)
        }
    }

    private func prepare(_ sql: String, on connection: OpaquePointer) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement
        else {
            throw failure(
                "Local record query failed; existing data was preserved", on: connection)
        }
        return statement
    }

    /// The connection's last error, kept by code so storage failures can be counted by cause.
    private func failure(_ message: String, on connection: OpaquePointer) -> StorageFailure {
        StorageFailure(
            message, sqliteCode: sqlite3_extended_errcode(connection),
            systemErrno: sqlite3_system_errno(connection))
    }
}
