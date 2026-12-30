import AppKit
import OpenHootDesktop
import OpenHootPresentation
import XCTest

@testable import OpenHootViews

@MainActor
final class MeetingLibrarySummaryTests: XCTestCase {
    func testStaleSummaryActionCannotReplaceAnotherOwnersNewEdits() throws {
        let home = try meetingHome()
        var note = MeetingNote()
        note.title = "Workshop"
        note.thoughts = "Bring seeds."
        note.summary = "Old summary"
        try MeetingFiles(home: home).save(note)
        let first = MeetingFixture(home: home)
        let second = MeetingFixture(home: home)
        first.agent.id = .codex
        second.windows.openInline(note)
        let writer = try XCTUnwrap(second.windows.inline)
        writer.summary = "New manual edits"
        XCTAssertTrue(writer.flush())
        first.windows.generate(note, replaceEdits: true)
        XCTAssertTrue(first.windows.readError)
        XCTAssertTrue(first.requests.isEmpty)
        XCTAssertNil(first.windows.summaries.pending(note.id))
        XCTAssertTrue(first.windows.openInline(note))
        XCTAssertEqual(first.windows.inline?.summary, writer.summary)
        XCTAssertNil(first.windows.inline?.problem)
        XCTAssertNil(first.windows.summaries.failures[note.id])
        XCTAssertFalse(first.windows.readError)
    }

    func testCleanEditorChecksDiskBeforeSendingEvenAfterConfirmation() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.agent.id = .codex
        run.windows.start()
        let editor = try XCTUnwrap(run.windows.session)
        editor.title = "Workshop"
        editor.thoughts = "Private thoughts"
        editor.stop()
        run.end()
        editor.summary = "Manual edits"
        XCTAssertTrue(editor.flush())
        let files = MeetingFiles(home: run.home)
        var remote = editor.note
        remote.thoughts = "Changed elsewhere"
        try files.save(remote, replacing: editor.note)
        editor.summaries.generate(editor, replaceEdits: true)
        XCTAssertTrue(run.requests.isEmpty)
        XCTAssertNotNil(editor.problem)
        try files.delete(remote)
        editor.summaries.generate(editor, replaceEdits: true)
        XCTAssertNil(editor.summaries.pending(remote.id))
        XCTAssertTrue(run.requests.isEmpty)
        XCTAssertTrue(try files.load(MeetingNote.self).notes.isEmpty)
    }

    func testLateSummariesCannotOverwriteOrRecreateNotesChangedByAnotherOwner() throws {
        let home = try meetingHome()
        let files = MeetingFiles(home: home)
        var edited = MeetingNote()
        edited.title = "Workshop"
        edited.thoughts = "Bring seeds."
        edited.summary = "Plant in spring."
        var deleted = MeetingNote()
        deleted.title = "Site visit"
        deleted.thoughts = "Check the gate."
        try files.save(edited)
        try files.save(deleted)

        let first = MeetingFixture(home: home)
        let second = MeetingFixture(home: home)
        first.agent.id = .codex
        first.windows.openInline(edited)
        let local = try XCTUnwrap(first.windows.inline)
        first.windows.generate(edited, replaceEdits: false)
        let refresh = try XCTUnwrap(first.requests.last)
        first.windows.generate(deleted, replaceEdits: false)
        let hidden = try XCTUnwrap(first.requests.last)
        XCTAssertNotEqual(refresh.id, hidden.id)
        local.title = "Unsaved workshop title"

        second.windows.openInline(edited)
        let remote = try XCTUnwrap(second.windows.inline)
        remote.thoughts = "Bring seedlings instead."
        XCTAssertTrue(remote.flush())
        second.windows.confirmDeletion = { _ in true }
        second.windows.reportDeletionFailure = { XCTFail("Unexpected deletion failure") }
        XCTAssertTrue(second.windows.requestDelete(deleted))

        let summaries = first.windows.summaries
        summaries.receive(.init(id: hidden.id, summary: "Late reply"))
        summaries.receive(.init(id: refresh.id, summary: "Stale refresh"))
        XCTAssertEqual(summaries.failures[deleted.id], .summary)
        XCTAssertEqual(summaries.failures[edited.id], .summary)
        XCTAssertEqual(first.windows.prepareToQuit { _ in XCTFail() }, .terminateCancel)
        XCTAssertTrue(first.windows.inline === local)
        XCTAssertEqual(local.title, "Unsaved workshop title")
        XCTAssertEqual(local.summary, edited.summary)
        XCTAssertEqual(try files.load(MeetingNote.self).notes, [remote.note])
    }

    func testSummarySearchMovesBetweenMatchesAndWraps() throws {
        let text = "🌱 Gate 会议\n第二次会议 gate"
        let first = try XCTUnwrap(MeetingSummary.match("会议", in: text))
        let next = try XCTUnwrap(MeetingSummary.match("会议", in: text, from: first))
        XCTAssertEqual(String(text[next]), "会议")
        XCTAssertGreaterThan(next.lowerBound, first.upperBound)
        XCTAssertEqual(MeetingSummary.match("会议", in: text, from: next), first)
        XCTAssertEqual(MeetingSummary.match("会议", in: text, from: first, backwards: true), next)
        XCTAssertEqual(MeetingSummary.match("gate", in: text), text.range(of: "Gate"))
        XCTAssertNil(MeetingSummary.match("", in: text))
        XCTAssertNil(MeetingSummary.match("winter", in: text))
    }

    func testSavedSummaryHasReadingToolsAndSearchLeavesEditedTextIntact() async throws {
        let run = try MeetingFixture(home: meetingHome())
        var note = MeetingNote()
        note.title = "Spring workshop"
        note.thoughts = "Bring seeds."
        note.summary = "Measure the gate.\n\nWater the seedlings by the gate."
        run.windows.review(note)
        let editor = try XCTUnwrap(run.windows.editor)
        XCTAssertEqual(editor.tab, .summary)
        let window = try XCTUnwrap(run.windows.noteWindow)
        window.setContentSize(NSSize(width: 360, height: 440))
        let host = try XCTUnwrap(window.contentView)
        try await waitForLayout(in: host, timeout: .milliseconds(250)) {
            accessibilityNode("meeting-copy-summary", in: host) != nil
        }
        XCTAssertNotNil(accessibilityNode("meeting-read-time", in: host))
        editor.summary += "\nBring seed trays."
        let edited = editor.summary
        try run.press("meeting-find-summary", in: window)
        try await waitForLayout(in: host, timeout: .milliseconds(250)) {
            accessibilityNode("meeting-close-summary-search", in: host) != nil
        }
        XCTAssertEqual(accessibilityNode("meeting-summary-next", in: host)?.isAccessibilityEnabled?(), false)
        try run.press("meeting-close-summary-search", in: window)
        XCTAssertEqual(editor.summary, edited)
        XCTAssertTrue(editor.flush())
        XCTAssertTrue(run.requests.isEmpty)
    }

    func testRefreshAndRetryKeepOriginalSummaryAndCopyAction() async throws {
        let run = try MeetingFixture(home: meetingHome(), openHub: false)
        run.agent.id = .codex
        var note = MeetingNote()
        note.title = "Site visit"
        note.thoughts = "Mark both exits."
        note.summary = "Add two signs."
        try MeetingFiles(home: run.home).save(note)
        run.windows.load()
        run.windows.review(note)
        let window = try XCTUnwrap(run.windows.noteWindow)
        let host = try XCTUnwrap(window.contentView)
        try run.press("meeting-regenerate", in: window)
        let request = try XCTUnwrap(run.requests.first)
        try await waitForLayout(in: host, timeout: .milliseconds(250)) {
            accessibilityNode("meeting-summary-progress", in: host) != nil
        }
        XCTAssertNotNil(accessibilityNode("meeting-copy-summary", in: host))
        run.windows.summaries.receive(.init(id: request.id))
        try await waitForLayout(in: host, timeout: .milliseconds(250)) {
            accessibilityNode("meeting-retry-summary", in: host) != nil
        }
        XCTAssertEqual(run.windows.editor?.summary, note.summary)
        XCTAssertNotNil(accessibilityNode("meeting-copy-summary", in: host))
        XCTAssertNotNil(accessibilityNode("meeting-find-summary", in: host))
    }
}
