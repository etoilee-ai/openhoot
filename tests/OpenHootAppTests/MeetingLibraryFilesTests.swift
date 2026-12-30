import Darwin
import Foundation
import OpenHootDesktop
import OpenHootPresentation
import XCTest

final class MeetingLibraryFilesTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var files: MeetingFiles { MeetingFiles(home: home) }
    private var directory: URL { home.appending(path: "meeting-notes") }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) {
            try FileManager.default.removeItem(at: home)
        }
    }

    func testFirstSaveCannotReplaceExistingRecordWithSameID() throws {
        let saved = MeetingNote()
        try files.save(saved)
        var collision = saved
        collision.title = "A different draft"
        XCTAssertThrowsError(try files.save(collision))
        XCTAssertEqual(try files.load(MeetingNote.self, id: saved.id), saved)
    }

    func testBusyLibraryRejectsNoteAndFolderMutationsWithoutWaiting() throws {
        let note = MeetingNote()
        try files.save(note)
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(dir, 0)
        defer { close(dir) }
        XCTAssertEqual(flock(dir, LOCK_EX | LOCK_NB), 0)
        XCTAssertThrowsError(try files.save(MeetingNote()))
        XCTAssertThrowsError(try files.saveFolders(["Garden"]))
        XCTAssertThrowsError(try files.delete(note))
        XCTAssertEqual(flock(dir, LOCK_UN), 0)
        XCTAssertEqual(try files.load(MeetingNote.self).notes, [note])
        XCTAssertNil(try files.loadFolders([String].self))
    }

    func testSavingCannotReplaceDamagedOrMismatchedNote() throws {
        let note = MeetingNote()
        try files.save(note)
        let file = directory.appending(path: "\(note.id).json")
        for original in [Data("damaged".utf8), try JSONEncoder().encode(MeetingNote())] {
            try original.write(to: file)
            XCTAssertThrowsError(try files.save(note, replacing: note))
            XCTAssertThrowsError(try files.delete(note))
            XCTAssertEqual(try Data(contentsOf: file), original)
            XCTAssertTrue(try files.load(MeetingNote.self).unreadable)
        }
    }

    func testRecordsAndMetadataArePrivateAndIndependent() throws {
        let note = MeetingNote()
        XCTAssertNil(try files.loadFolders([String].self))
        try files.saveFolders(["Garden"])
        try files.save(note)
        try files.saveFolders(["Seeds"], replacing: ["Garden"])
        for name in ["folders.v1", "\(note.id).json"] {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.appending(path: name).path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        }
        XCTAssertFalse(try files.load(MeetingNote.self).unreadable)
        try files.delete(note)
        XCTAssertEqual(try files.loadFolders([String].self), ["Seeds"])
        XCTAssertTrue(try files.load(MeetingNote.self).notes.isEmpty)
        XCTAssertThrowsError(try files.delete(note))

        let metadata = directory.appending(path: "folders.v1")
        let damaged = Data("invalid".utf8)
        try damaged.write(to: metadata)
        XCTAssertThrowsError(try files.loadFolders([String].self))
        XCTAssertThrowsError(try files.saveFolders(["Spring"], replacing: ["Seeds"]))
        XCTAssertEqual(try Data(contentsOf: metadata), damaged)
        try files.save(note)
        XCTAssertEqual(try files.load(MeetingNote.self).notes, [note])
    }

    func testUnsafeNoteCannotBeFollowedReplacedOrRemoved() throws {
        let note = MeetingNote()
        try files.save(note)
        let path = directory.appending(path: "\(note.id).json")
        let other = home.appending(path: "original")
        let manager = FileManager.default
        try manager.moveItem(at: path, to: other)
        try manager.createSymbolicLink(at: path, withDestinationURL: other)
        XCTAssertTrue(try files.load(MeetingNote.self).unreadable)
        XCTAssertThrowsError(try files.save(note, replacing: note))
        XCTAssertThrowsError(try files.delete(note))
        XCTAssertEqual(try JSONDecoder().decode(MeetingNote.self, from: Data(contentsOf: other)), note)
        try manager.removeItem(at: path)
        try manager.linkItem(at: other, to: path)
        XCTAssertTrue(try files.load(MeetingNote.self).unreadable)
        XCTAssertThrowsError(try files.save(note, replacing: note))
        XCTAssertThrowsError(try files.delete(note))
        try manager.removeItem(at: path)
        try manager.createDirectory(at: path, withIntermediateDirectories: false)
        let child = path.appending(path: "untouched")
        try Data().write(to: child)
        XCTAssertThrowsError(try files.delete(note))
        XCTAssertTrue(manager.fileExists(atPath: child.path))
    }

    func testRedirectedStorageCannotReadWriteOrDelete() throws {
        let note = MeetingNote()
        try files.save(note)
        try files.saveFolders(["Garden"])
        let manager = FileManager.default
        let alias = home.appending(path: "alias")
        try manager.createSymbolicLink(at: alias, withDestinationURL: home)
        func check(_ redirected: MeetingFiles) {
            XCTAssertThrowsError(try redirected.load(MeetingNote.self))
            XCTAssertThrowsError(try redirected.loadFolders([String].self))
            XCTAssertThrowsError(try redirected.saveFolders(["Seeds"], replacing: ["Garden"]))
            XCTAssertThrowsError(try redirected.save(note))
            XCTAssertThrowsError(try redirected.delete(note))
        }
        check(MeetingFiles(home: alias))
        let backup = home.appending(path: "backup")
        try manager.moveItem(at: directory, to: backup)
        try manager.createSymbolicLink(at: directory, withDestinationURL: backup)
        check(files)
        XCTAssertTrue(manager.fileExists(atPath: backup.appending(path: "\(note.id).json").path))
        let data = try Data(contentsOf: backup.appending(path: "folders.v1"))
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: data), ["Garden"])
    }
}
