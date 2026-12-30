import Foundation
import OpenHootContracts
import OpenHootDesktop
import OpenHootPresentation
import XCTest

@testable import OpenHootViews

final class MeetingLibraryLinkTests: XCTestCase {
    @MainActor
    func testLinkAndRowReadCurrentRecordAndOldEditorCannotBorrowItsVersion() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let files = MeetingFiles(home: home)
        let note = MeetingNote()
        try files.save(note)
        let reader = try MeetingFixture(home: home)
        let writer = try MeetingFixture(home: home)
        let windows = reader.windows
        windows.openInline(note)
        let stale = try XCTUnwrap(windows.inline)
        windows.closeInline()
        writer.windows.openInline(note)
        let current = try XCTUnwrap(writer.windows.inline)
        current.thoughts = "Changed in the other window"
        XCTAssertTrue(current.flush())

        XCTAssertTrue(windows.openLink(MeetingLink.url(for: note.id)))
        let fresh = try XCTUnwrap(windows.inline)
        XCTAssertEqual(fresh.note, current.note)
        XCTAssertEqual(windows.history, [current.note])
        stale.title = "Delayed edit"
        XCTAssertFalse(stale.flush())
        XCTAssertEqual(try files.load(MeetingNote.self, id: note.id), current.note)
        windows.closeInline()
        current.title = "New title"
        XCTAssertTrue(current.flush())
        windows.openInline(note)
        XCTAssertEqual(windows.inline?.note, current.note)
        windows.inline?.summary = "Added after reopening"
        XCTAssertEqual(windows.inline?.flush(), true)
        let saved = try files.load(MeetingNote.self, id: note.id)
        XCTAssertEqual(saved.title, current.title)
        XCTAssertEqual(saved.thoughts, current.thoughts)
        XCTAssertEqual(saved.summary, "Added after reopening")
    }

    @MainActor
    func testLinkConflictKeepsDirtyEditorAndCannotOverwriteExternalEdits() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let files = MeetingFiles(home: home)
        let note = MeetingNote()
        try files.save(note)
        let first = try MeetingFixture(home: home)
        let second = try MeetingFixture(home: home)
        first.windows.openInline(note)
        second.windows.openInline(note)
        let local = try XCTUnwrap(first.windows.inline)
        let other = try XCTUnwrap(second.windows.inline)
        local.thoughts = "Keep in memory"
        other.summary = "Saved elsewhere"
        XCTAssertTrue(other.flush())
        XCTAssertFalse(first.windows.openLink(MeetingLink.url(for: note.id)))
        XCTAssertEqual(first.hubReturns, 0)
        XCTAssertFalse(local.flush())
        first.windows.closeInline()
        XCTAssertTrue(first.windows.inline === local)
        XCTAssertNotNil(local.problem)
        XCTAssertEqual(local.thoughts, "Keep in memory")
        XCTAssertEqual(try files.load(MeetingNote.self, id: note.id), other.note)
    }

    @MainActor
    func testLinksOnlyRevealExistingSavedNotesWithoutStartingWork() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let files = MeetingFiles(home: home)
        var note = MeetingNote()
        note.duration = 61.36
        note.thoughts = "Check the herb garden."
        try files.save(note)
        let run = try MeetingFixture(home: home)
        run.agent.id = .codex
        let windows = run.windows
        XCTAssertFalse(windows.openLink(MeetingLink.url(for: UUID())))
        XCTAssertFalse(windows.openLink(try XCTUnwrap(URL(string: "openhoot://meeting/\(note.id)?record=1"))))
        XCTAssertNil(windows.inline)
        XCTAssertTrue(windows.openLink(MeetingLink.url(for: note.id)))
        XCTAssertEqual(windows.inline?.note, note)
        XCTAssertEqual(run.hubReturns, 1)
        XCTAssertNil(windows.noteWindow)
        XCTAssertEqual(run.starts, 0)
        XCTAssertTrue(run.requests.isEmpty)
        XCTAssertEqual(try files.load(MeetingNote.self).notes, [note])
    }

    @MainActor
    func testLinksCannotRevealOrDisturbARecordingOrItsFinalDrain() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let saved = MeetingNote()
        try MeetingFiles(home: home).save(saved)
        let run = try MeetingFixture(home: home)
        let windows = run.windows
        windows.start()
        let live = try XCTUnwrap(windows.session)
        let link = MeetingLink.url(for: live.note.id)
        XCTAssertFalse(windows.openLink(link))
        XCTAssertTrue(windows.openLink(MeetingLink.url(for: saved.id)))
        XCTAssertTrue(windows.session === live)
        XCTAssertEqual(windows.inline?.note.id, saved.id)
        XCTAssertEqual(run.starts, 1)
        XCTAssertEqual(run.stops, 0)
        live.stop()
        XCTAssertFalse(windows.openLink(link))
        XCTAssertEqual(windows.inline?.note.id, saved.id)
        run.hear("The gate is open.", final: true)
        run.end()
        XCTAssertTrue(windows.openLink(link))
        XCTAssertTrue(windows.inline === live)
        XCTAssertEqual(live.note.turns.first?.text, "The gate is open.")
        XCTAssertEqual(run.starts, 1)
        XCTAssertEqual(run.stops, 1)
    }

    func testLocalLinkRoundTripsOnlyTheNoteID() throws {
        let id = UUID()
        let url = MeetingLink.url(for: id)
        XCTAssertEqual(url.absoluteString, "openhoot://meeting/\(id)")
        XCTAssertEqual(MeetingLink.noteID(from: url), id)
        let lowercase = try XCTUnwrap(URL(string: url.absoluteString.lowercased()))
        XCTAssertEqual(MeetingLink.noteID(from: lowercase), id)
    }

    func testRejectsOtherChannelsCommandsAndNonCanonicalPaths() throws {
        let id = UUID()
        for link in [
            "https://meeting/\(id)", "openhoot.preview://meeting/\(id)", "openhoot.dev://meeting/\(id)",
            "openhoot://record/\(id)", "openhoot://meeting/new", "openhoot://meeting",
            "openhoot://guest@meeting/\(id)", "openhoot://meeting:8080/\(id)",
            "openhoot://meeting//\(id)", "openhoot://meeting/%2F\(id)", "openhoot://meeting/../\(id)",
            "openhoot://meeting/\(id)/", "openhoot://meeting/\(id)/delete",
            "openhoot://meeting/\(id)?record=1", "openhoot://meeting/\(id)#delete",
        ] {
            let url = try XCTUnwrap(URL(string: link))
            XCTAssertNil(MeetingLink.noteID(from: url), link)
        }
    }

    func testAppRegistersOnlyTheMeetingScheme() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "packages/desktop/app/Resources/Info.plist"))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let types = try XCTUnwrap(plist["CFBundleURLTypes"] as? [[String: Any]])
        XCTAssertEqual(types.count, 1)
        XCTAssertEqual(types.first?["CFBundleURLSchemes"] as? [String], ["openhoot"])
    }
}
