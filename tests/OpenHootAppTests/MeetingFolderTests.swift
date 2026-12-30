import AppKit
import OpenHootDesktop
import OpenHootPresentation
import SwiftUI
import XCTest

@testable import OpenHootViews

@MainActor
final class MeetingFolderTests: XCTestCase {
    private nonisolated let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var files: MeetingFiles { MeetingFiles(home: home) }
    private var catalog: URL { home.appending(path: "meeting-notes/folders.v1") }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) {
            try FileManager.default.removeItem(at: home)
        }
    }

    private func reopened() -> MeetingFolders {
        let folders = MeetingFolders(files: files)
        folders.load()
        return folders
    }

    func testFoldersAndMembershipSurviveRestartWithoutRewritingLegacyNotes() throws {
        var note = MeetingNote()
        note.thoughts = "Plan the garden"
        try files.save(note)
        let url = home.appending(path: "meeting-notes/\(note.id).json")
        let original = try Data(contentsOf: url)
        let folders = reopened()
        XCTAssertTrue(folders.items.isEmpty)
        XCTAssertFalse(folders.readError)
        let first = try folders.create(" Garden ", assigning: note.id)
        let second = try folders.create("Workshop")
        XCTAssertEqual(folders.matching(" work ").map(\.id), [second])
        XCTAssertEqual(reopened().items.map(\.name), ["Garden", "Workshop"])
        XCTAssertEqual(reopened().items.map(\.noteIDs), [[note.id], []])
        try folders.toggle(second, noteID: note.id)
        try folders.rename(first, to: "Spring")
        let restored = reopened()
        XCTAssertEqual(restored.items.map(\.name), ["Spring", "Workshop"])
        XCTAssertTrue(restored.items.allSatisfy { $0.noteIDs.contains(note.id) })
        try restored.toggle(second, noteID: note.id)
        try restored.delete(first)
        XCTAssertEqual(reopened().items.map(\.id), [second])
        XCTAssertEqual(reopened().items.first?.noteIDs, [])
        XCTAssertEqual(try Data(contentsOf: url), original)
        let loaded = try files.load(MeetingNote.self)
        XCTAssertFalse(loaded.unreadable)
        XCTAssertEqual(loaded.notes, [note])
    }

    func testDeletionPrunesDeadReferencesAndKeepsEmptyFolders() throws {
        let folders = reopened()
        let deleted = UUID()
        let saved = UUID()
        let id = try folders.create("Garden", assigning: deleted)
        try folders.toggle(id, noteID: saved)
        folders.forgetNote(deleted)
        XCTAssertThrowsError(try folders.toggle(id, noteID: deleted))
        let restored = MeetingFolders(files: files)
        restored.load(validNoteIDs: [saved])
        XCTAssertEqual(restored.items.first?.noteIDs, [saved])
        try restored.toggle(id, noteID: saved)
        XCTAssertEqual(reopened().items.first?.noteIDs, [])
    }

    func testInvalidNamesAndStaleEditsLeaveLastSaveIntact() throws {
        let folders = reopened()
        let id = try folders.create("Garden")
        XCTAssertThrowsError(try folders.create("  \n"))
        XCTAssertThrowsError(try folders.create("garden"))
        XCTAssertThrowsError(try folders.rename(id, to: " "))
        let second = reopened()
        try second.rename(id, to: "Orchard")
        XCTAssertThrowsError(try folders.delete(id))
        XCTAssertEqual(folders.items.first?.name, "Garden")
        XCTAssertEqual(reopened().items.first?.name, "Orchard")
    }

    func testCorruptCatalogCannotBeOverwrittenByOldOrNewWindow() throws {
        let folders = reopened()
        let id = try folders.create("Garden")
        let original = folders.items
        let damaged = Data("damaged".utf8)
        try damaged.write(to: catalog)
        XCTAssertThrowsError(try folders.toggle(id, noteID: UUID()))
        XCTAssertEqual(folders.items, original)
        let next = reopened()
        XCTAssertTrue(next.readError)
        XCTAssertThrowsError(try next.create("Spring"))
        XCTAssertEqual(try Data(contentsOf: catalog), damaged)
    }

    func testCreateTileSitsBesideFolderAndWrapsInNarrowGrid() async throws {
        _ = NSApplication.shared
        let folders = reopened()
        let id = try folders.create("Garden planning")
        var opened: UUID?
        let view = MeetingFolderBrowser(
            folders: folders, notes: [], matches: folders.matching("Garden"), query: "Garden", selected: nil,
            select: { _ in }
        ) {
            opened = $0
        }
        .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 280),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func tile(x: CGFloat, y: CGFloat) -> AnyObject? {
            let point = window.convertPoint(toScreen: NSPoint(x: x, y: host.bounds.height - y))
            return host.accessibilityHitTest(point) as AnyObject?
        }
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(tile(x: 460, y: 56)?.accessibilityIdentifier?(), "meeting-folder-create")
        XCTAssertEqual(tile(x: 80, y: 56)?.accessibilityIdentifier?(), "meeting-folder-open-\(id)")
        window.setContentSize(NSSize(width: 380, height: 280))
        host.layoutSubtreeIfNeeded()
        let create = try XCTUnwrap(tile(x: 80, y: 124))
        XCTAssertEqual(create.accessibilityIdentifier?(), "meeting-folder-create")
        XCTAssertEqual(create.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            tile(x: 354, y: 124)?.accessibilityIdentifier?() == "meeting-folder-save"
                && tile(x: 354, y: 124)?.isAccessibilityEnabled?() == true
        }
        XCTAssertEqual(tile(x: 354, y: 124)?.accessibilityPerformPress?(), true)
        XCTAssertNil(opened)
        XCTAssertEqual(reopened().items.map(\.name), ["Garden planning", "Garden"])
    }

    func testPickerTogglesMembershipAndOpensInlineCreation() async throws {
        _ = NSApplication.shared
        let folders = reopened()
        let note = MeetingNote()
        try files.save(note)
        let id = try folders.create("Garden", assigning: note.id)
        let view = MeetingFolderPicker(folders: folders, noteID: note.id)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        let toggle = "meeting-folder-toggle-\(id)"
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            accessibilityNode(toggle, in: host) != nil
        }
        // SwiftUI's editable fields are native AppKit children and may omit the SwiftUI identifier.
        func field(at y: CGFloat) -> AnyObject? {
            let point = window.convertPoint(toScreen: NSPoint(x: 125, y: y))
            return host.accessibilityHitTest(point) as AnyObject?
        }
        XCTAssertEqual(field(at: host.bounds.height - 30)?.accessibilityRole?(), .textField)
        if ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil {
            try renderPreview("folder-picker", in: host)
        }
        XCTAssertEqual(accessibilityNode(toggle, in: host)?.accessibilityPerformPress?(), true)
        XCTAssertEqual(reopened().items.first?.noteIDs, [])
        XCTAssertEqual(accessibilityNode("meeting-folder-create", in: host)?.accessibilityPerformPress?(), true)
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-folder-save", in: host) != nil
        }
        XCTAssertEqual(field(at: 26)?.accessibilityRole?(), .textField)
        XCTAssertEqual(accessibilityNode("meeting-folder-save", in: host)?.isAccessibilityEnabled?(), false)
        XCTAssertEqual(accessibilityNode("meeting-folder-cancel", in: host)?.accessibilityPerformPress?(), true)
    }
}
