import Foundation
import OpenHootTelemetry

/// A local database error that keeps SQLite's result code and the system errno behind it, so a
/// failure can be counted by cause. `message` is the wording people already see.
package struct StorageFailure: Error, LocalizedError, Sendable {
    /// SQLite's (extended) result code.
    package let sqliteCode: Int32
    /// `sqlite3_system_errno` for the failing call; 0 when SQLite did not report one.
    package let systemErrno: Int32
    package let message: String

    package init(_ message: String, sqliteCode: Int32, systemErrno: Int32 = 0) {
        self.message = message
        self.sqliteCode = sqliteCode
        self.systemErrno = systemErrno
    }

    package var errorDescription: String? { message }
}

extension TelemetryCode {
    /// The `storage.*` code for a local storage error: by SQLite result code, otherwise by errno (a
    /// POSIX error, or the one under a Cocoa file error). Anything without either is
    /// `storage.unknown`.
    package static func storage(_ error: any Error) -> TelemetryCode {
        storageDetails(error).code
    }

    /// Returns the catalog code and numeric filesystem error. Error messages and paths stay local.
    package static func storageDetails(_ error: any Error) -> (code: TelemetryCode, errno: Int32?) {
        if let failure = error as? StorageFailure {
            let number = failure.systemErrno == 0 ? nil : failure.systemErrno
            let code: TelemetryCode =
                switch failure.sqliteCode & 0xff {
                case 5, 6: .storageSqliteBusy  // BUSY, LOCKED
                case 11, 26: .storageSqliteCorrupt  // CORRUPT, NOTADB
                case 13: .storageDiskFull  // FULL
                case 3, 8, 23: .storagePermissionDenied  // PERM, READONLY, AUTH
                case 10, 14: number.map { storage(errno: $0) } ?? .storageIOError  // IOERR, CANTOPEN
                default: .storageUnknown
                }
            return (code, number)
        }
        let error = error as NSError
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            let details = storageDetails(underlying)
            if details.code != .storageUnknown { return details }
        }
        if error.domain == NSPOSIXErrorDomain, let number = Int32(exactly: error.code) {
            return (storage(errno: number), number)
        }
        guard error.domain == NSCocoaErrorDomain else { return (.storageUnknown, nil) }
        let code: TelemetryCode =
            switch error.code {
            case NSFileWriteOutOfSpaceError: .storageDiskFull
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError:
                .storagePermissionDenied
            case NSFileErrorMinimum...NSFileErrorMaximum: .storageIOError
            default: .storageUnknown
            }
        return (code, nil)
    }

    private static func storage(errno: Int32) -> TelemetryCode {
        switch errno {
        case ENOSPC, EDQUOT: .storageDiskFull
        case EACCES, EPERM, EROFS: .storagePermissionDenied
        default: .storageIOError
        }
    }
}
