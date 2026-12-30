import Foundation

/// A damaged record cannot erase its neighbours. Only write the edited note, never the whole list.
package struct MeetingFiles: Sendable {
    private let directory: URL

    package init(home: URL) {
        directory = home.appending(path: "meeting-notes", directoryHint: .isDirectory)
    }

    package func load<Note: Decodable & Identifiable>(_ type: Note.Type) throws -> (notes: [Note], unreadable: Bool)
    where Note.ID == UUID {
        var notes: [Note] = []
        var unreadable = false
        let files: [URL]
        do {
            try checkDirectory()
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile { return ([], false) }
        for file in files where file.pathExtension == "json" {
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else {
                    throw CocoaError(.fileReadUnknown)
                }
                let note = try JSONDecoder().decode(type, from: Data(contentsOf: file))
                guard file.lastPathComponent == "\(note.id).json" else { throw CocoaError(.fileReadCorruptFile) }
                notes.append(note)
            } catch { unreadable = true }
        }
        return (notes, unreadable)
    }

    package func save<Note: Encodable & Identifiable>(_ note: Note) throws where Note.ID == UUID {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try checkDirectory()
        let destination = directory.appending(path: "\(note.id).json")
        try JSONEncoder().encode(note).write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    private func checkDirectory() throws {
        let info = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard info[.type] as? FileAttributeType == .typeDirectory else { throw CocoaError(.fileReadInvalidFileName) }
    }
}
