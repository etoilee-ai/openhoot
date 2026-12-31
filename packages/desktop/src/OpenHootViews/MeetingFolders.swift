import Foundation
import Observation
import OpenHootDesktop
import OpenHootInterface

struct MeetingFolder: Identifiable, Equatable, Codable {
    let id: UUID
    var name: String
    var noteIDs: Set<UUID>
}

/// Folders are local references. Filing a note never writes its contents or touches an editor's pending changes.
@MainActor @Observable
final class MeetingFolders {
    private let files: MeetingFiles
    private(set) var items: [MeetingFolder] = []
    private(set) var readError = false
    private var snapshot: [MeetingFolder]?
    private var deleted: Set<UUID> = []

    init(files: MeetingFiles) {
        self.files = files
    }

    func load(validNoteIDs: Set<UUID>? = nil) {
        do {
            let saved = try files.loadFolders([MeetingFolder].self)
            var folders = saved ?? []
            guard Set(folders.map(\.id)).count == folders.count,
                folders.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            else { throw CocoaError(.fileReadCorruptFile) }
            snapshot = saved
            if let validNoteIDs {
                for index in folders.indices { folders[index].noteIDs.formIntersection(validNoteIDs) }
            }
            items = folders
            readError = false
        } catch { readError = true }
    }

    func matching(_ query: String) -> [MeetingFolder] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(term) }
    }

    @discardableResult
    func create(_ name: String, assigning noteID: UUID? = nil) throws -> UUID {
        let name = try checkedName(name)
        var folder = MeetingFolder(id: UUID(), name: name, noteIDs: [])
        if let noteID {
            guard !deleted.contains(noteID) else { throw Problem.changed }
            folder.noteIDs.insert(noteID)
        }
        try save(items + [folder])
        return folder.id
    }

    func rename(_ id: UUID, to name: String) throws {
        var next = items
        guard let index = next.firstIndex(where: { $0.id == id }) else { throw Problem.changed }
        next[index].name = try checkedName(name, excluding: id)
        try save(next)
    }

    func delete(_ id: UUID) throws {
        try save(items.filter { $0.id != id })
    }

    func toggle(_ id: UUID, noteID: UUID) throws {
        var next = items
        guard !deleted.contains(noteID), let index = next.firstIndex(where: { $0.id == id }) else {
            throw Problem.changed
        }
        next[index].noteIDs.formSymmetricDifference([noteID])
        try save(next)
    }

    // Prune dead references on the next folder edit. Deleting a note only needs one file operation.
    func forgetNote(_ id: UUID) {
        deleted.insert(id)
        for index in items.indices { items[index].noteIDs.remove(id) }
    }

    /// Another folder has this name.
    func taken(_ raw: String, excluding id: UUID? = nil) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.contains { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    private func checkedName(_ raw: String, excluding id: UUID? = nil) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Problem.empty }
        guard !taken(name, excluding: id) else { throw Problem.duplicate }
        return name
    }

    private func save(_ next: [MeetingFolder]) throws {
        guard !readError else { throw Problem.changed }
        do { try files.saveFolders(next, replacing: snapshot) } catch is MeetingFiles.Conflict { throw Problem.changed }
        snapshot = next
        items = next
    }

    enum Problem: Error {
        case empty, duplicate, changed

        static func message(for error: Error) -> String {
            switch error as? Self {
            case .empty: L10n.text("请输入文件夹名称。", "Enter a folder name.")
            case .duplicate: L10n.text("已经有同名的文件夹了", "This name is already used")
            case .changed: L10n.text("文件夹已更改，请重新打开应用。", "Folders changed. Reopen the app to reload them.")
            case nil:
                L10n.text("无法保存文件夹。请检查磁盘空间和权限。", "Couldn’t save folders. Check disk space and permissions.")
            }
        }
    }
}
