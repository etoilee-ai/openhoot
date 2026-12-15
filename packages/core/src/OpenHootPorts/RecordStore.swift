import Foundation

/// One row of the local record table, with its payload exactly as stored.
package struct StoredRecord: Equatable, Sendable {
    package let kind: String
    package let id: String
    package let revision: Int
    package let payload: Data

    package init(kind: String, id: String, revision: Int = 1, payload: Data) {
        self.kind = kind
        self.id = id
        self.revision = revision
        self.payload = payload
    }
}

package enum RecordWrite: Equatable, Sendable {
    case put(StoredRecord)
    /// Every revision of the row when `revision` is nil.
    case delete(kind: String, id: String, revision: Int?)
    /// Every row whose kind starts with `prefix`.
    case deleteKinds(prefix: String)
}

/// The trailing separator keeps deletion of one task from matching another task's ID prefix.
package enum TaskCallRecords {
    package static func prefix(_ taskID: String) -> String { "task.calls/" + taskID + "/" }
}

/// Raw access to local records and atomic writes.
@MainActor
package protocol RecordStoring: AnyObject {
    func records(kind: String, id: String?, revision: Int?) throws -> [StoredRecord]
    /// All writes commit together or not at all.
    func write(_ writes: [RecordWrite]) throws
}

extension RecordStoring {
    package func records(kind: String) throws -> [StoredRecord] {
        try records(kind: kind, id: nil, revision: nil)
    }

    package func record(kind: String, id: String, revision: Int = 1) throws -> StoredRecord? {
        try records(kind: kind, id: id, revision: revision).first
    }
}

/// A store that keeps records only for reading, such as a test double, was asked to delete one.
package struct RecordDeletionUnsupported: Error {
    package init() {}
}

/// A task store that keeps no files, such as a test double, was given a picture to keep.
package struct ScreenImageUnsupported: Error {
    package init() {}
}
