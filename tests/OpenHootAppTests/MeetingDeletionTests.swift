import AppKit
import OpenHootDesktop
import OpenHootPresentation
import XCTest

@testable import OpenHootViews

@MainActor
final class MeetingDeletionTests: XCTestCase {
    private func sample() throws -> (MeetingFixture, MeetingNote, MeetingNote) {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        var first = MeetingNote()
        first.title = "Kitchen garden"
        first.thoughts = "Plant basil"
        var second = MeetingNote()
        second.title = "Seating"
        second.thoughts = "Order chairs"
        let files = MeetingFiles(home: home)
        try files.save(first)
        try files.save(second)
        let run = try MeetingFixture(home: home)
        run.windows.confirmDeletion = { _ in true }
        return (run, first, second)
    }

    func testOtherOwnerCannotResurrectDeletedRecordOnAutosaveOrQuit() async throws {
        let (owner, note, other) = try sample()
        defer { try? FileManager.default.removeItem(at: owner.home) }
        let second = try MeetingFixture(home: owner.home)
        let windows = second.windows
        windows.openInline(note)
        let editor = try XCTUnwrap(windows.inline)
        editor.title = "Unsaved in another window"
        XCTAssertTrue(owner.windows.requestDelete(note))
        let deadline = ContinuousClock.now + .milliseconds(700)
        while editor.problem == nil, .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(editor.problem)
        let files = MeetingFiles(home: owner.home)
        XCTAssertEqual(try files.load(MeetingNote.self).notes, [other])
        XCTAssertFalse(windows.openLink(MeetingLink.url(for: note.id)))
        windows.openInline(other)
        XCTAssertTrue(windows.inline === editor)
        XCTAssertEqual(windows.prepareToQuit { _ in XCTFail() }, .terminateCancel)
        XCTAssertEqual(editor.title, "Unsaved in another window")
        windows.confirmQuit = { .discard }
        XCTAssertEqual(windows.prepareToQuit { _ in XCTFail() }, .terminateNow)
        XCTAssertEqual(try files.load(MeetingNote.self).notes, [other])
    }

    func testDeleteRejectsSameIDReplacementDuringConfirmationAndRetainsDraft() throws {
        let (owner, note, _) = try sample()
        defer { try? FileManager.default.removeItem(at: owner.home) }
        let second = try MeetingFixture(home: owner.home)
        owner.windows.openInline(note)
        let editor = try XCTUnwrap(owner.windows.inline)
        editor.thoughts = "Local draft"
        second.windows.openInline(note)
        let writer = try XCTUnwrap(second.windows.inline)
        owner.windows.confirmDeletion = { _ in
            writer.summary = "Other owner's change"
            XCTAssertTrue(writer.flush())
            return true
        }
        var failed = false
        owner.windows.reportDeletionFailure = { failed = true }
        XCTAssertFalse(owner.windows.requestDelete(note))
        XCTAssertTrue(failed)
        XCTAssertTrue(owner.windows.inline === editor)
        XCTAssertEqual(editor.thoughts, "Local draft")
        XCTAssertFalse(editor.flush())
        XCTAssertEqual(try MeetingFiles(home: owner.home).load(MeetingNote.self, id: note.id), writer.note)
    }

    func testDeleteCancelsOnlyTargetAndOldEditorCannotResaveOnQuitOrLateReply() async throws {
        let (run, target, other) = try sample()
        let windows = run.windows
        run.agent.id = .codex
        try windows.folders.create("Garden", assigning: target.id)
        windows.review(target)
        let stale = try XCTUnwrap(windows.editor)
        windows.review(other)
        windows.openInline(target)
        let liveEditor = try XCTUnwrap(windows.inline)
        windows.generate(other, replaceEdits: false)
        let keep = try XCTUnwrap(run.requests.last)
        windows.generate(target, replaceEdits: false)
        let cancel = try XCTUnwrap(run.requests.last)
        liveEditor.title = "Pending title"
        XCTAssertTrue(windows.requestDelete(target))
        XCTAssertNil(windows.inline)
        XCTAssertEqual(windows.editor?.note.id, other.id)
        XCTAssertEqual(run.cancelled, [cancel.id])
        XCTAssertNil(windows.summaries.pending(target.id))
        XCTAssertNil(windows.summaries.failures[target.id])
        windows.summaries.receive(.init(id: cancel.id, summary: "Late"))
        windows.summaries.receive(.init(id: keep.id, summary: "Other result"))
        windows.review(target)
        windows.openInline(target)
        windows.generate(target, replaceEdits: false)
        stale.thoughts = "Stale"
        liveEditor.summary = "Another late edit"
        stale.flush()
        windows.summaries.generate(stale)
        try await Task.sleep(for: .milliseconds(340))
        XCTAssertNil(windows.inline)
        XCTAssertEqual(run.requests.count, 2)
        XCTAssertEqual(windows.editor?.summary, "Other result")
        XCTAssertEqual(windows.prepareToQuit { _ in XCTFail() }, .terminateNow)
        let restored = try MeetingFixture(home: run.home)
        XCTAssertEqual(restored.windows.history.map(\.id), [other.id])
        XCTAssertEqual(restored.windows.folders.items.first?.noteIDs, [])
    }

    func testCancelAndFailureKeepEditsAndPendingGeneration() throws {
        let (run, note, _) = try sample()
        let windows = run.windows
        run.agent.id = .codex
        windows.review(note)
        let editor = try XCTUnwrap(windows.editor)
        windows.generate(note, replaceEdits: false)
        editor.title = "Pending"
        windows.confirmDeletion = { _ in false }
        XCTAssertFalse(windows.requestDelete(note))
        XCTAssertTrue(windows.editor === editor)
        XCTAssertEqual(editor.title, "Pending")
        windows.confirmDeletion = { _ in true }
        let directory = run.home.appending(path: "meeting-notes")
        let backup = run.home.appending(path: "backup")
        try FileManager.default.moveItem(at: directory, to: backup)
        var failed = false
        windows.reportDeletionFailure = { failed = true }
        XCTAssertFalse(windows.requestDelete(note))
        XCTAssertTrue(failed)
        XCTAssertTrue(windows.summaries.pending(note.id) === editor)
        XCTAssertTrue(run.cancelled.isEmpty)
        try FileManager.default.moveItem(at: backup, to: directory)
        XCTAssertTrue(editor.flush())
        let restored = try MeetingFixture(home: run.home)
        XCTAssertEqual(restored.windows.history.first { $0.id == note.id }?.title, "Pending")
        XCTAssertTrue(windows.requestDelete(note))
        XCTAssertNil(windows.editor)
        XCTAssertNil(windows.noteWindow?.contentView)
    }

    func testRecordingAndDrainAreProtectedEvenWhenDeletingAnotherNote() throws {
        let (run, note, other) = try sample()
        let windows = run.windows
        windows.start()
        let live = try XCTUnwrap(windows.session)
        windows.confirmDeletion = { _ in
            XCTFail("Live note must never prompt")
            return true
        }
        XCTAssertFalse(windows.requestDelete(live.note))
        windows.openInline(note)
        XCTAssertTrue(windows.session === live)
        windows.detach()
        XCTAssertEqual(windows.editor?.note.id, note.id)
        live.stop()
        XCTAssertFalse(windows.requestDelete(live.note))
        windows.confirmDeletion = { _ in true }
        XCTAssertTrue(windows.requestDelete(note))
        XCTAssertTrue(windows.session === live)
        XCTAssertTrue(windows.editor === live)
        run.hear("Afternoon", final: true)
        run.end()
        XCTAssertEqual(live.note.turns.first?.text, "Afternoon")
        XCTAssertEqual(Set(windows.history.map(\.id)), [other.id, live.note.id])
        XCTAssertEqual(run.stops, 1)
    }

    func testDecisionKeepsOriginalTargetWhenSelectionChanges() throws {
        let (run, note, other) = try sample()
        let windows = run.windows
        windows.openInline(note)
        windows.confirmDeletion = { [weak windows] shown in
            XCTAssertEqual(shown.id, note.id)
            windows?.openInline(other)
            return true
        }
        XCTAssertTrue(windows.requestDelete(note))
        XCTAssertEqual(windows.inline?.note.id, other.id)
        XCTAssertEqual(windows.history, [other])
    }
}
