import CSQLite
import Darwin
import Foundation
import OpenHootContracts

/// The helper receives a bounded slice for the current surface. Only the
/// management page can search across apps, and only through this local store.
package final class SkydiveGuideStore: Sendable {
    private let files: SkydivePrivateFiles
    private static let name = "guides.sqlite"
    private static let order = "priority DESC, updated DESC, key DESC"
    private static let maximum = 4096

    package init(home: URL) {
        files = .init(home: home, area: .memory)
    }

    package func records(scope: String) throws -> [SkydiveGuideRecord] {
        try read("WHERE scope = ?", [scope], limit: 128, budget: 480 * 1024)
    }

    package func searchIncludingApps(_ query: String) async throws -> [SkydiveGuideRecord] {
        let app = await SkydiveApplications.installed(named: query)
        return try search(query, appScope: app.flatMap(SkydiveSurfaceIdentity.searchScope))
    }

    package func search(_ query: String) throws -> [SkydiveGuideRecord] {
        try search(query, appScope: nil)
    }

    func search(_ query: String, appScope: String?) throws -> [SkydiveGuideRecord] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return try read("", []) }
        guard text.utf8.count <= 1024, !text.contains("\0") else { return [] }
        // Treat operator characters as text. Literal matching also covers
        // partial shortcuts and scripts with no spaces between words.
        let match = text.split(whereSeparator: \.isWhitespace).map {
            "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*"
        }.joined(separator: " AND ")
        return try read(
            """
            WHERE key IN (
              SELECT rowid FROM lookup WHERE lookup MATCH ?
              UNION SELECT rowid FROM lookup WHERE instr(lower(terms), lower(?)) > 0
              UNION SELECT key FROM guides WHERE scope = ?
            )
            """, [match, text, appScope ?? ""])
    }

    private func read(_ filter: String, _ values: [String], limit: Int = maximum, budget: Int = .max) throws
        -> [SkydiveGuideRecord]
    {
        var result: [SkydiveGuideRecord] = []
        var remaining = budget - 2  // Array delimiters in the helper message.
        try withDatabase { db in
            let sql = "SELECT id,scope,payload FROM guides \(filter) ORDER BY \(Self.order) LIMIT \(limit)"
            let decoder = JSONDecoder()
            try db.run(sql, values) { row in
                guard let id = sqlite3_column_text(row, 0), let scope = sqlite3_column_text(row, 1),
                    let bytes = sqlite3_column_blob(row, 2)
                else { throw CocoaError(.fileReadCorruptFile) }
                let size = Int(sqlite3_column_bytes(row, 2))
                guard size <= 64 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
                guard size + 1 <= remaining else { return }
                remaining -= size + 1
                let data = Data(bytes: bytes, count: size)
                let record = try decoder.decode(SkydiveGuideRecord.self, from: data)
                guard record.validated(), record.id.uuidString == String(cString: id),
                    record.scope == String(cString: scope)
                else { throw CocoaError(.fileReadCorruptFile) }
                result.append(record)
            }
        }
        return result
    }

    package func save(_ records: [SkydiveGuideRecord]) throws {
        guard !records.isEmpty else { return }
        guard records.count <= Self.maximum, records.allSatisfy({ $0.validated() }) else {
            throw Failure.invalidRecord
        }
        try withDatabase(write: true, create: true) { db in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var changed = false
            for record in records {
                let data = try encoder.encode(record)
                let priority: Int
                switch record.status {
                case .practiced: priority = 3
                case .verified: priority = 2
                case .discovered: priority = 1
                case .review: priority = 0
                }
                let values = [
                    record.id.uuidString, record.scope, String(priority), String(record.updated),
                    String(decoding: data, as: UTF8.self),
                ]
                // Keep the rowid stable for the search index. Identical observations
                // neither dirty the database nor churn FTS segments.
                try db.run(
                    """
                    INSERT INTO guides(id,scope,priority,updated,payload) VALUES(?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET
                      scope=excluded.scope, priority=excluded.priority, updated=excluded.updated, payload=excluded.payload
                    WHERE guides.payload<>excluded.payload
                    RETURNING key
                    """, values
                ) { row in
                    let key = String(sqlite3_column_int64(row, 0))
                    try db.run("INSERT OR REPLACE INTO lookup(rowid,terms) VALUES(?,?)", [key, record.searchText])
                    changed = true
                }
            }
            if changed {
                try db.run(
                    "DELETE FROM guides WHERE key IN (SELECT key FROM guides ORDER BY \(Self.order) LIMIT -1 OFFSET \(Self.maximum))"
                )
                if sqlite3_changes(db.handle) > 0 { try db.pruneIndex() }
            }
        }
    }

    package func remove(_ ids: Set<UUID>) throws {
        guard !ids.isEmpty else { return }
        try withDatabase(write: true) { db in
            for id in ids { try db.run("DELETE FROM guides WHERE id=?", [id.uuidString]) }
            try db.pruneIndex()
        }
    }

    package func clear() throws {
        try withDatabase(write: true) { db in
            try db.run("DELETE FROM guides")
            try db.run("DELETE FROM lookup")
        }
    }

    /// Hold the private directory during open. SQLite requires a filename, so
    /// resolve the directory descriptor, reject links and pre-create mode 0600.
    private func withDatabase(write: Bool = false, create: Bool = false, _ body: (Database) throws -> Void) throws {
        guard let root = try files.directory(create: create) else { return }
        defer { close(root) }
        let name = Self.name
        if create {
            let fd = openat(root, name, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 || errno == EEXIST else { throw SkydivePrivateFiles.failure() }
            if fd >= 0 { close(fd) }
        }
        for suffix in ["", "-journal", "-wal", "-shm"] {
            var info = stat()
            guard fstatat(root, name + suffix, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                guard errno == ENOENT else { throw SkydivePrivateFiles.failure() }
                if suffix.isEmpty { return }
                continue
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == getuid(),
                info.st_mode & 0o077 == 0
            else { throw POSIXError(.EPERM) }
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(root, F_GETPATH, &buffer) == 0,
            let path = buffer.withUnsafeBufferPointer({
                String(validatingCString: $0.baseAddress!)
            })
        else { throw SkydivePrivateFiles.failure() }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_NOFOLLOW | (write ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY)
        let status = sqlite3_open_v2(path + "/" + name, &handle, flags, nil)
        defer { sqlite3_close(handle) }
        guard status == SQLITE_OK, let handle else { throw Failure.sqlite(status) }
        sqlite3_busy_timeout(handle, 500)
        let db = Database(handle: handle)
        try db.run("PRAGMA trusted_schema=OFF")
        try db.run("PRAGMA temp_store=MEMORY")
        if write { try db.run("PRAGMA secure_delete=ON") }
        try db.run(write ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            try db.checkSchema(create: create)
            try body(db)
            try db.run("COMMIT")
        } catch {
            try? db.run("ROLLBACK")
            throw error
        }
    }

    private enum Failure: Error {
        case sqlite(Int32)
        case schema, invalidRecord
    }

    private struct Database {
        let handle: OpaquePointer

        func checkSchema(create: Bool) throws {
            let applicationID = 0x4F48_5347  // OHSG
            let version = try scalar("PRAGMA user_version")
            let owner = try scalar("PRAGMA application_id")
            if version == 1, owner == applicationID { return }
            guard create, version == 0, owner == 0, try scalar("SELECT count(*) FROM sqlite_schema") == 0 else {
                throw Failure.schema
            }
            try run(
                """
                CREATE TABLE guides(
                  key INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, scope TEXT NOT NULL,
                  priority INTEGER NOT NULL, updated INTEGER NOT NULL, payload TEXT NOT NULL
                )
                """)
            try run("CREATE INDEX by_scope ON guides(scope,\(SkydiveGuideStore.order))")
            try run("CREATE INDEX by_rank ON guides(\(SkydiveGuideStore.order))")
            try run(
                """
                CREATE TRIGGER pinned_scope BEFORE UPDATE ON guides WHEN new.scope<>old.scope
                BEGIN SELECT RAISE(ABORT,'Scope mismatch'); END
                """)
            try run("CREATE VIRTUAL TABLE lookup USING fts5(terms)")
            try run("INSERT INTO lookup(lookup, rank) VALUES('secure-delete',1)")
            try run("PRAGMA application_id=\(applicationID)")
            try run("PRAGMA user_version=1")
        }

        func pruneIndex() throws {
            try run("DELETE FROM lookup WHERE rowid NOT IN (SELECT key FROM guides)")
        }

        private func scalar(_ sql: String) throws -> Int {
            var value: Int?
            try run(sql) { value = Int(sqlite3_column_int64($0, 0)) }
            guard let value else { throw Failure.schema }
            return value
        }

        func run(_ sql: String, _ values: [String] = [], row: (OpaquePointer) throws -> Void = { _ in }) throws {
            var statement: OpaquePointer?
            let status = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
            guard status == SQLITE_OK, let statement else { throw Failure.sqlite(status) }
            defer { sqlite3_finalize(statement) }
            for (i, value) in values.enumerated() {
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                let bound = sqlite3_bind_text(statement, Int32(i + 1), value, -1, transient)
                guard bound == SQLITE_OK else { throw Failure.sqlite(bound) }
            }
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { return }
                guard result == SQLITE_ROW else { throw Failure.sqlite(result) }
                try row(statement)
            }
        }
    }
}
