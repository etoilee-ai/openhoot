import AppKit
import Observation
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI
import XCTest

@testable import OpenHootViews

@MainActor
final class MeetingWindowTests: XCTestCase {
    func testHubButtonCreatesIndependentWindowAndOnlyStopDrains() throws {
        let run = try MeetingFixture(home: meetingHome())
        let main = run.main
        let original = main.contentView
        let frame = main.frame
        try run.press("meeting-start", in: main)
        let window = try XCTUnwrap(run.windows.noteWindow)
        XCTAssertTrue(window !== main)
        XCTAssertNil(main.attachedSheet)
        XCTAssertNil(window.parent)
        XCTAssertTrue(window.styleMask.isSuperset(of: [.titled, .closable, .miniaturizable, .resizable]))
        XCTAssertEqual(window.frame.width, 518, accuracy: 1)
        XCTAssertNotNil(window.standardWindowButton(.closeButton))
        XCTAssertTrue(window.delegate !== main.delegate)
        XCTAssertTrue(main.contentView === original)
        XCTAssertEqual(main.frame, frame)
        XCTAssertEqual(run.hubReturns, 0)
        let session = try XCTUnwrap(run.windows.session)
        XCTAssertEqual(session.tab, .transcript)
        XCTAssertEqual(session.phase, .recording)
        XCTAssertEqual(run.starts, 1)
        try run.press("meeting-start", in: main)
        XCTAssertTrue(window === run.windows.noteWindow)
        XCTAssertEqual(run.starts, 1)

        session.title = "Garden design"
        session.thoughts = "Leave room for herbs."
        try run.press("meeting-tab-thoughts", in: window)
        try run.press("meeting-back", in: window)
        XCTAssertEqual(run.hubReturns, 1)
        XCTAssertEqual(run.stops, 0)
        let pill = try XCTUnwrap(run.windows.pill)
        XCTAssertTrue(run.presented.last === pill)
        let count = run.presented.count
        run.hear("A narrow path", final: false)
        run.hear("A wide path fits.", final: true)
        XCTAssertEqual(run.presented.count, count, "A draft must never order the Note front")
        try run.press("meeting-reopen", in: pill)
        XCTAssertTrue(run.presented.last === window)
        XCTAssertTrue(run.windows.session === session)
        XCTAssertEqual(session.tab, .thoughts)
        XCTAssertEqual(session.note.turns.map(\.text), ["A wide path fits."])
        window.performClose(nil)
        XCTAssertNotNil(run.windows.pill)
        XCTAssertTrue(run.presented.last === run.windows.pill)
        XCTAssertEqual(run.stops, 0)
        try run.press("meeting-start", in: main)
        XCTAssertTrue(run.presented.last === window)
        XCTAssertEqual(session.title, "Garden design")
        XCTAssertEqual(session.thoughts, "Leave room for herbs.")
        XCTAssertEqual(run.starts, 1)
        try run.press("meeting-stop", in: window)
        session.stop()
        XCTAssertEqual(run.sent, ["start", "audio", "tail", "stop"])
        XCTAssertEqual(session.phase, .stopping)
        run.hear("Use gravel.", final: true, source: .system)
        run.end()
        XCTAssertEqual(session.phase, .ended)
        XCTAssertTrue(run.presented.last === window)
        window.close()
        let restored = MeetingFixture(home: run.home)
        XCTAssertEqual(restored.windows.history.count, 1)
        let content = try XCTUnwrap(restored.main.contentView)
        let point = restored.main.convertPoint(toScreen: NSPoint(x: 170, y: content.bounds.height - 224))
        let row = try XCTUnwrap(content.accessibilityHitTest(point) as AnyObject?)
        XCTAssertEqual(row.accessibilityIdentifier?(), "meeting-row-\(session.note.id)")
        XCTAssertEqual(row.accessibilityPerformPress?(), true)
        let reopened = try XCTUnwrap(restored.windows.inline?.note)
        XCTAssertEqual(reopened, session.note)
        let you = L10n.text("你", "You")
        let them = L10n.text("对方", "Them")
        XCTAssertEqual(reopened.turns.map(\.source.label), [you, them])
        XCTAssertEqual(reopened.transcript, "\(you): A wide path fits.\n\n\(them): Use gravel.")
        XCTAssertEqual(restored.windows.inline?.phase, .ended)
        XCTAssertEqual(restored.starts, 0)
        XCTAssertNil(restored.windows.noteWindow)
    }

    func testSavedRowOpensInsideMainAndBackReturnsToHub() async throws {
        let run = try samples()
        let main = run.main
        let hub = try XCTUnwrap(main.contentView)
        let note = try XCTUnwrap(run.windows.history.first)
        let point = main.convertPoint(toScreen: NSPoint(x: 170, y: hub.bounds.height - 224))
        let row = try XCTUnwrap(hub.accessibilityHitTest(point) as AnyObject?)
        XCTAssertEqual(row.accessibilityIdentifier?(), "meeting-row-\(note.id)")
        XCTAssertEqual(row.accessibilityPerformPress?(), true)
        XCTAssertNil(run.windows.noteWindow)
        XCTAssertTrue(run.presented.isEmpty)
        try await waitForLayout(in: hub, timeout: .milliseconds(200)) {
            accessibilityNode("meeting-back", in: hub) != nil
        }
        XCTAssertEqual(run.hit(300, 108)?.accessibilityRole?(), .textField)
        for id in [
            "meeting-more", "meeting-share", "meeting-copy-link", "meeting-previous",
            "meeting-next", "meeting-detach", "meeting-folder-chip-\(note.id)",
        ] {
            XCTAssertNotNil(accessibilityNode(id, in: hub), id)
        }
        try run.press("meeting-back", in: main)
        try await waitForLayout(in: hub, timeout: .milliseconds(200)) {
            accessibilityNode("meeting-folders", in: hub) != nil
        }
        XCTAssertEqual(run.starts, 0)
        XCTAssertTrue(run.requests.isEmpty)
    }

    func testNavigationAndDetachKeepEditsTabAndGeneration() async throws {
        let run = try samples()
        let main = run.main
        let hub = try XCTUnwrap(main.contentView)
        let windows = run.windows
        let first = try XCTUnwrap(windows.history.first)
        let last = try XCTUnwrap(windows.history.last)
        windows.openInline(first)
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-next", in: hub) != nil
        }
        XCTAssertEqual(accessibilityNode("meeting-previous", in: hub)?.isAccessibilityEnabled?(), false)
        windows.inline?.thoughts = "Measure the gate"
        try run.press("meeting-next", in: main)
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-next", in: hub)?.isAccessibilityEnabled?() == false
        }
        XCTAssertEqual(windows.inline?.note.id, last.id)
        try run.press("meeting-previous", in: main)
        let editor = try XCTUnwrap(windows.inline)
        XCTAssertEqual(editor.thoughts, "Measure the gate")
        run.agent.id = .codex
        editor.tab = .summary
        windows.generate(first, replaceEdits: false)
        let request = try XCTUnwrap(run.requests.first)
        editor.title = "New title"
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-summary-progress", in: hub) != nil
        }
        try run.press("meeting-detach", in: main)
        let detached = try XCTUnwrap(windows.noteWindow)
        XCTAssertNil(windows.inline)
        XCTAssertTrue(windows.editor === editor)
        XCTAssertEqual(editor.tab, .summary)
        XCTAssertEqual(editor.title, "New title")
        windows.summaries.receive(.init(id: request.id, summary: "Measure before Friday."))
        XCTAssertEqual(editor.summary, "Measure before Friday.")
        try run.press("meeting-back", in: detached)
        XCTAssertEqual(run.hubReturns, 1)
        windows.openInline(first)
        XCTAssertTrue(windows.inline === editor)
        windows.detach()
        XCTAssertTrue(windows.noteWindow === detached)
        XCTAssertEqual(run.requests.count, 1)
        XCTAssertEqual(run.starts, 0)
        let saved = try XCTUnwrap(MeetingFixture(home: run.home).windows.history.first)
        XCTAssertEqual(saved, editor.note)
    }

    func testFolderBrowserUsesAllNotesAndKeepsTheListOnBack() async throws {
        let run = try samples()
        let hub = try XCTUnwrap(run.main.contentView)
        let first = try XCTUnwrap(run.windows.history.first)
        let id = try run.windows.folders.create("Community", assigning: first.id)
        try run.press("meeting-folders", in: run.main)
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            run.hit(520, 201)?.accessibilityIdentifier?() == "meeting-folder-create"
        }
        if ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil {
            try renderPreview("folders", in: hub)
        }
        XCTAssertEqual(run.hit(120, 201)?.accessibilityIdentifier?(), "meeting-folder-open-\(id)")
        XCTAssertEqual(run.hit(120, 201)?.accessibilityPerformPress?(), true)
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-folder-back", in: hub) != nil
        }
        XCTAssertEqual(run.hit(120, 322)?.accessibilityIdentifier?(), "meeting-row-\(first.id)")
        XCTAssertEqual(run.hit(120, 322)?.accessibilityPerformPress?(), true)
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-previous", in: hub) != nil
        }
        XCTAssertEqual(accessibilityNode("meeting-previous", in: hub)?.isAccessibilityEnabled?(), false)
        XCTAssertEqual(accessibilityNode("meeting-next", in: hub)?.isAccessibilityEnabled?(), true)
        try run.press("meeting-next", in: run.main)
        XCTAssertEqual(run.windows.inline?.note.id, run.windows.history.last?.id)
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-next", in: hub)?.isAccessibilityEnabled?() == false
        }
        try run.press("meeting-back", in: run.main)
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-folder-back", in: hub) != nil
        }
        XCTAssertNil(run.windows.inline)
        XCTAssertNil(run.windows.noteWindow)
    }

    func testSavedSummaryOpensInlineAndDetachedBackRestoresTheFolder() async throws {
        let home = try meetingHome()
        let files = MeetingFiles(home: home)
        var note = MeetingNote()
        note.title = "Planning the community garden"
        note.thoughts = "Ask about Saturday."
        note.summary = """
            The garden will open on Saturday. Volunteers will meet at the north gate at nine.

            Planting schedule

            • Mark out the beds and leave room for a wheelbarrow.
            • Plant basil after the last frost.

            Next steps

            • Measure the gate and bring the seed trays.
            • Confirm the watering schedule with the team.
            """
        try files.save(note)
        var earlier = MeetingNote()
        earlier.startedAt = note.startedAt.addingTimeInterval(-86_400)
        earlier.title = "Earlier workshop"
        try files.save(earlier)
        let run = MeetingFixture(home: home)
        let windows = run.windows
        let id = try windows.folders.create("Garden", assigning: note.id)
        windows.list = MeetingListState(browsingFolders: true, folderID: id)
        let main = run.main
        let hub = try XCTUnwrap(main.contentView)
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            run.hit(120, 322)?.accessibilityIdentifier?() == "meeting-row-\(note.id)"
        }
        try preview("folder-open", hub)
        XCTAssertEqual(run.hit(120, 322)?.accessibilityPerformPress?(), true)
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-read-time", in: hub) != nil
        }
        let editor = try XCTUnwrap(windows.inline)
        XCTAssertEqual(editor.tab, .summary)
        XCTAssertEqual(accessibilityNode("meeting-next", in: hub)?.isAccessibilityEnabled?(), true)
        XCTAssertNil(windows.noteWindow)
        try preview("inline", hub)
        main.setContentSize(NSSize(width: 800, height: 484))
        try preview("inline-small", hub)
        main.setContentSize(NSSize(width: 1126, height: 760))
        editor.thoughts = "Check the weather"
        try run.press("meeting-detach", in: main)
        let detached = try XCTUnwrap(windows.noteWindow)
        XCTAssertTrue(windows.editor === editor)
        XCTAssertNil(windows.inline)
        let frame = try XCTUnwrap(detached.contentView?.superview)
        detached.setContentSize(NSSize(width: 768, height: 1415))
        try preview("detached", frame)
        detached.appearance = NSAppearance(named: .darkAqua)
        detached.setContentSize(NSSize(width: 518, height: 740))
        try preview("detached-dark", frame)
        windows.list = MeetingListState()
        try run.press("meeting-back", in: detached)
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-folder-back", in: hub) != nil
        }
        XCTAssertEqual(windows.list.folderID, id)
        XCTAssertEqual(windows.list.selected, note.id)
        XCTAssertNil(windows.inline)
        XCTAssertEqual(try files.load(MeetingNote.self, id: note.id).thoughts, editor.thoughts)
        try preview("folder-return", hub)
        XCTAssertTrue(run.requests.isEmpty)
    }

    // Exercise the actual popover content without presenting a system window.
    private func rowMenuWindow(_ menu: MeetingRowMenu) async throws -> NSWindow {
        let host = NSHostingView(rootView: menu.environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        try await waitForLayout(in: host, timeout: .milliseconds(250)) {
            accessibilityNode("meeting-delete", in: host) != nil
        }
        return window
    }

    func testRowMenuCancelThenDeleteDoesNotOpenEditor() async throws {
        let run = try samples()
        let windows = run.windows
        let note = try XCTUnwrap(windows.history.first)
        XCTAssertEqual(run.hit(615, 226)?.accessibilityIdentifier?(), "meeting-row-\(note.id)")
        XCTAssertEqual(run.hit(715, 226)?.accessibilityIdentifier?(), "meeting-folder-chip-\(note.id)")
        XCTAssertEqual(run.hit(778, 226)?.accessibilityIdentifier?(), "meeting-actions-\(note.id)")
        var dismissed = false
        let window = try await rowMenuWindow(MeetingRowMenu(windows: windows, note: note) { dismissed = true })
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        XCTAssertNil(accessibilityNode("meeting-row-link", in: host))
        XCTAssertNotNil(accessibilityNode("meeting-row-copy-transcript", in: host))
        XCTAssertNil(accessibilityNode("meeting-row-copy-summary", in: host))
        XCTAssertNotNil(accessibilityNode("meeting-row-share", in: host))
        try preview("row-menu", host)
        windows.confirmDeletion = { _ in false }
        try run.press("meeting-delete", in: window)
        XCTAssertTrue(dismissed)
        XCTAssertEqual(windows.history.count, 2)
        windows.confirmDeletion = { $0.id == note.id }
        try run.press("meeting-delete", in: window)
        XCTAssertEqual(windows.history.count, 1)
        XCTAssertNil(windows.inline)
        XCTAssertNil(windows.noteWindow)
    }

    func testRowMenuCopiesCurrentTranscriptAndSummarySeparately() async throws {
        let home = try meetingHome()
        let row = MeetingNote()
        var note = row
        note.title = "Garden plans"
        note.thoughts = "Check the forecast."
        note.turns = [
            .init(source: .microphone, startMS: 0, endMS: 500, text: "When?"),
            .init(source: .system, startMS: 600, endMS: 900, text: "Friday."),
        ]
        try MeetingFiles(home: home).save(note)
        let run = MeetingFixture(home: home)
        run.windows.review(row)
        let editor = try XCTUnwrap(run.windows.editor)
        editor.summary = "Meet on Friday.\nBring seeds."
        var copied: [String] = []
        let menu = MeetingRowMenu(
            windows: run.windows, note: row,
            copy: { text in
                copied.append(text)
                return true
            }, dismiss: {})
        let window = try await rowMenuWindow(menu)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        let transcript = "meeting-row-copy-transcript"
        let summary = "meeting-row-copy-summary"
        func label(_ id: String) -> String? { accessibilityNode(id, in: host)?.accessibilityLabel?() }
        XCTAssertEqual(label(transcript), L10n.text("复制转写", "Copy Transcript"))
        XCTAssertEqual(label(summary), L10n.text("复制摘要", "Copy Summary"))
        try preview("row-menu-summary", host)

        let dialogue = "\(L10n.text("你", "You")): When?\n\n\(L10n.text("对方", "Them")): Friday."
        try run.press(transcript, in: window)
        XCTAssertEqual(copied, [dialogue])
        try await waitForLayout(in: host, timeout: .milliseconds(250)) {
            label(transcript) == L10n.text("已复制转写", "Transcript copied")
        }
        try preview("row-menu-transcript-copied", host)
        editor.summary = "Meet on Saturday.\nBring seeds.\n"
        try run.press(summary, in: window)
        XCTAssertEqual(copied, [dialogue, editor.summary])
        try await waitForLayout(in: host, timeout: .milliseconds(250)) {
            label(summary) == L10n.text("已复制摘要", "Summary copied")
        }
        XCTAssertEqual(label(transcript), L10n.text("复制转写", "Copy Transcript"))
        try preview("row-menu-summary-copied", host)
        editor.summary = "  \n"
        try await waitForLayout(in: host, timeout: .milliseconds(250)) {
            accessibilityNode(summary, in: host) == nil
        }
    }

    func testRowMenuDisablesMissingTranscriptAndOmitsBlankSummary() async throws {
        let home = try meetingHome()
        var row = MeetingNote()
        row.summary = "Old summary"
        var note = row
        note.summary = " \n\t"
        try MeetingFiles(home: home).save(note)
        let run = MeetingFixture(home: home)
        let window = try await rowMenuWindow(MeetingRowMenu(windows: run.windows, note: row) {})
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        XCTAssertEqual(accessibilityNode("meeting-row-copy-transcript", in: host)?.isAccessibilityEnabled?(), false)
        XCTAssertNil(accessibilityNode("meeting-row-copy-summary", in: host))
        try preview("row-menu-empty", host)
    }

    func testActiveSearchLimitsArrowsAndSurvivesBack() async throws {
        let run = try samples()
        let windows = run.windows
        let first = try XCTUnwrap(windows.history.first)
        windows.list = MeetingListState(searching: true, query: "wheelbarrow")
        windows.openInline(first)
        let host = try XCTUnwrap(run.main.contentView)
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-next", in: host) != nil
        }
        XCTAssertEqual(accessibilityNode("meeting-next", in: host)?.isAccessibilityEnabled?(), false)
        XCTAssertEqual(accessibilityNode("meeting-previous", in: host)?.isAccessibilityEnabled?(), false)
        try run.press("meeting-back", in: run.main)
        XCTAssertEqual(windows.list.query, "wheelbarrow")
        XCTAssertTrue(windows.list.searching)
        XCTAssertNil(windows.inline)
    }

    func testBlockedNoteStaysWithTheRecordingOwnerUntilRetry() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.blocked = "Unavailable"
        run.windows.start()
        let editor = try XCTUnwrap(run.windows.editor)
        editor.thoughts = "Pending"
        XCTAssertTrue(editor.flush())
        XCTAssertFalse(run.windows.openLink(MeetingLink.url(for: editor.note.id)))
        run.windows.openInline(editor.note)
        XCTAssertNil(run.windows.inline)
        XCTAssertTrue(run.windows.session === editor)
        run.blocked = nil
        editor.retry()
        XCTAssertEqual(editor.phase, .recording)
        editor.stop()
        run.end()
    }

    func testBackFromBlockedNoteAllowsANewCallToStartFresh() throws {
        try checkBlockedNoteExit { run, window in
            try run.press("meeting-back", in: window)
            XCTAssertEqual(run.hubReturns, 1)
        }
    }

    func testClosingBlockedNoteAllowsANewCallToStartFresh() throws {
        try checkBlockedNoteExit { _, window in window.close() }
    }

    private func checkBlockedNoteExit(_ exit: (MeetingFixture, NSWindow) throws -> Void) throws {
        let run = try MeetingFixture(home: meetingHome())
        run.blocked = "Unavailable"
        run.windows.start()
        let blocked = try XCTUnwrap(run.windows.session)
        XCTAssertEqual(blocked.phase, .blocked)
        blocked.thoughts = "Keep this draft"
        try exit(run, XCTUnwrap(run.windows.noteWindow))
        XCTAssertEqual(run.windows.history, [blocked.note])
        XCTAssertTrue(run.windows.canStartNewMeeting)

        run.blocked = nil
        let reminder = MeetingReminderController(
            windows: run.windows, available: { true }, settings: { XCTFail() }, present: { _ in })
        let now = ProcessInfo.processInfo.systemUptime
        reminder.sample(["new-call"], at: now - 2)
        reminder.sample(["new-call"], at: now)
        try XCTUnwrap(reminder.panel?.action)(.start)
        let fresh = try XCTUnwrap(run.windows.session)
        XCTAssertNotEqual(fresh.note.id, blocked.note.id)
        XCTAssertEqual(fresh.phase, .recording)
        fresh.stop()
        run.end()
    }

    func testLinkFindsANoteCreatedAfterHistoryLoaded() throws {
        let run = try samples()
        var expected = run.windows.history
        var added = MeetingNote()
        added.startedAt = try XCTUnwrap(expected.first).startedAt.addingTimeInterval(-3_600)
        added.thoughts = "New from another window"
        try MeetingFiles(home: run.home).save(added)
        expected.insert(added, at: 1)

        XCTAssertTrue(run.windows.openLink(MeetingLink.url(for: added.id)))
        XCTAssertEqual(run.windows.inline?.note, added)
        XCTAssertEqual(run.windows.history, expected)
        XCTAssertEqual(run.hubReturns, 1)
        XCTAssertTrue(run.sent.isEmpty)
        XCTAssertTrue(run.requests.isEmpty)
    }

    func testClosedDetachedNoteRefreshesAfterExternalEdit() throws {
        let run = try samples()
        let note = try XCTUnwrap(run.windows.history.first)
        XCTAssertTrue(run.windows.openInline(note))
        run.windows.detach()
        try XCTUnwrap(run.windows.noteWindow).close()
        var changed = note
        changed.title = "Updated elsewhere"
        try MeetingFiles(home: run.home).save(changed, replacing: note)

        XCTAssertTrue(run.windows.openInline(note))
        XCTAssertEqual(run.windows.inline?.note, changed)
        XCTAssertFalse(run.windows.readError)
        XCTAssertTrue(run.sent.isEmpty)
    }

    func testLinkNeverOpensANowMissingOrCorruptFile() throws {
        let run = try samples()
        let note = try XCTUnwrap(run.windows.history.first)
        let file = run.home.appending(path: "meeting-notes/\(note.id).json")
        try FileManager.default.moveItem(at: file, to: file.appendingPathExtension("backup"))
        let link = MeetingLink.url(for: note.id)
        XCTAssertFalse(run.windows.openLink(link))
        XCTAssertTrue(run.windows.readError)
        XCTAssertEqual(run.windows.history.first, note)
        try Data("broken".utf8).write(to: file)
        XCTAssertFalse(run.windows.openLink(link))
        XCTAssertNil(run.windows.inline)
        XCTAssertEqual(run.hubReturns, 0)
    }

    func testOnlySavedNotesOfferLocalLinksAndFiling() async throws {
        let run = try MeetingFixture(home: meetingHome())
        run.windows.start()
        let editor = try XCTUnwrap(run.windows.editor)
        let host = try XCTUnwrap(run.windows.noteWindow?.contentView)
        editor.disconnected()
        XCTAssertEqual(editor.phase, .ended)
        XCTAssertNotNil(editor.problem)
        XCTAssertTrue(run.windows.editor === editor)
        XCTAssertFalse(editor.hasSavedCopy)
        XCTAssertTrue(MeetingFixture(home: run.home).windows.history.isEmpty)
        XCTAssertTrue(run.windows.history.isEmpty)
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(accessibilityNode("meeting-copy-link", in: host))
        XCTAssertNil(accessibilityNode("meeting-folder-chip-\(editor.note.id)", in: host))
        editor.thoughts = "Draft the schedule."
        XCTAssertTrue(editor.flush())
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-copy-link", in: host) != nil
        }
        XCTAssertNotNil(accessibilityNode("meeting-folder-chip-\(editor.note.id)", in: host))
        XCTAssertNoThrow(try run.windows.folders.create("Recovered", assigning: editor.noteID))
        XCTAssertEqual(MeetingFixture(home: run.home).windows.history, [editor.note])
        XCTAssertTrue(run.requests.isEmpty)
    }

    func testOneMinuteAutomaticSummaryOpensWithoutRegenerating() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.agent.id = .codex
        run.startDate = Date().addingTimeInterval(-61.36)
        run.windows.start()
        let session = try XCTUnwrap(run.windows.editor)
        run.hear("Open Saturday.", final: true)
        session.stop()
        run.end()
        let request = try XCTUnwrap(run.requests.first)
        XCTAssertTrue(request.title && request.summary)
        session.summaries.receive(.init(id: request.id, title: "Weekend", summary: "Open on Saturday."))
        run.windows.openInline(session.note)
        XCTAssertTrue(run.windows.inline === session)
        XCTAssertEqual(session.tab, .summary)
        XCTAssertEqual(run.requests.count, 1)
    }

    func testInlineNavigationAndQuitCannotLoseAFailedEdit() throws {
        let run = try samples()
        let first = try XCTUnwrap(run.windows.history.first)
        let last = try XCTUnwrap(run.windows.history.last)
        run.windows.openInline(first)
        let editor = try XCTUnwrap(run.windows.inline)
        editor.thoughts = "Still here"
        let directory = run.home.appending(path: "meeting-notes")
        let backup = run.home.appending(path: "backup")
        try FileManager.default.moveItem(at: directory, to: backup)
        try Data().write(to: directory)
        run.windows.openInline(last)
        run.windows.closeInline()
        XCTAssertTrue(run.windows.inline === editor)
        XCTAssertNotNil(editor.problem)
        XCTAssertEqual(run.windows.prepareToQuit { _ in XCTFail() }, .terminateCancel)
        XCTAssertEqual(editor.thoughts, "Still here")
        try FileManager.default.moveItem(at: directory, to: run.home.appending(path: "blocked"))
        try FileManager.default.moveItem(at: backup, to: directory)
        XCTAssertEqual(run.windows.prepareToQuit { _ in XCTFail() }, .terminateNow)
        let restored = MeetingFixture(home: run.home)
        XCTAssertEqual(restored.windows.history.first?.thoughts, editor.thoughts)
    }

    func testGenerationPlanUsesOnlyFinalSpeechOrThoughtsAndInclusiveOneMinuteBoundary() throws {
        var note = MeetingNote()
        note.turns = [
            .init(source: .system, startMS: 0, endMS: 8, text: " ... "),
            .init(source: .microphone, startMS: 8, endMS: 9, text: "Private draft", isFinal: false),
        ]
        XCTAssertNil(note.generationRequest(agent: .codex, automatic: true))
        note.thoughts = "订好场地"
        for duration in [1, 59.9, 59.999, 60, 60.1, 61.36, 300.01] {
            note.duration = duration
            let request = try XCTUnwrap(note.generationRequest(agent: .codex, automatic: true))
            XCTAssertTrue(request.title)
            XCTAssertEqual(request.summary, duration >= 60)
            XCTAssertFalse(request.transcript.contains("Private draft"))
            XCTAssertEqual(request.thoughts, note.thoughts)
        }
        note.title = "My title"
        XCTAssertFalse(try XCTUnwrap(note.generationRequest(agent: .claude, automatic: true)).title)
        note.duration = 59.999
        XCTAssertNil(note.generationRequest(agent: .claude, automatic: true))
        XCTAssertTrue(try XCTUnwrap(note.generationRequest(agent: .claude, automatic: false)).summary)
        note.thoughts = String(repeating: "庭", count: 40_000)
        XCTAssertNil(note.generationRequest(agent: .codex, automatic: false))
    }

    func testTitleWaitsForSavedTailAndCannotUndoRenameEvenIfCleared() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.agent.id = .codex
        run.windows.start()
        let session = try XCTUnwrap(run.windows.session)
        session.thoughts = "Plan the workshop"
        run.hear("Unfinished", final: false)
        session.summaries.generate(session)
        session.stop()
        run.hear("Open Saturday.", final: true)
        session.summaries.generate(session)
        XCTAssertTrue(run.requests.isEmpty)
        run.end()
        run.end()
        let request = try XCTUnwrap(run.requests.first)
        XCTAssertEqual(run.requests.count, 1)
        XCTAssertEqual(run.savedWhenSent?.turns, session.note.turns)
        XCTAssertEqual(request.transcript, session.note.transcript)
        XCTAssertTrue(request.title)
        XCTAssertFalse(request.summary)
        session.title = "Handwritten"
        session.title = ""
        session.summaries.receive(.init(id: request.id, title: "Saturday workshop"))
        XCTAssertEqual(session.title, "")
        XCTAssertEqual(session.note.displayTitle, "Open Saturday.")
        XCTAssertNil(session.note.summary)
    }

    func testConfigureLaterThenGenerateSwitchAndReopenWithoutStartingAnotherRequest() throws {
        let run = try samples()
        run.windows.start()
        let session = try XCTUnwrap(run.windows.session)
        run.hear("Open Saturday.", final: true)
        session.stop()
        run.end()
        let old = session.note
        let other = try XCTUnwrap(run.windows.history.last)
        run.windows.review(other)
        run.agent.id = .claude
        run.windows.review(old)
        let first = try XCTUnwrap(run.windows.editor)
        let summaries = first.summaries
        XCTAssertTrue(run.requests.isEmpty)
        first.thoughts = "Move the gate"
        summaries.generate(first)
        summaries.generate(first)
        let request = try XCTUnwrap(run.requests.first)
        XCTAssertEqual(run.requests.count, 1)
        XCTAssertEqual(request.agent, .claude)
        XCTAssertEqual(request.thoughts, first.thoughts)
        XCTAssertTrue(request.title && request.summary)
        run.windows.noteWindow?.close()
        run.windows.review(other)
        run.windows.review(old)
        XCTAssertTrue(run.windows.editor === first)
        first.title = "My workshop"
        run.windows.review(other)
        summaries.receive(.init(id: request.id, title: "Saturday", summary: "The workshop opens on Saturday."))
        summaries.receive(.init(id: request.id, title: "Stale", summary: "Stale"))
        XCTAssertEqual(run.windows.editor?.note, other)
        run.windows.review(old)
        let result = try XCTUnwrap(run.windows.editor?.note)
        XCTAssertEqual(result.title, "My workshop")
        XCTAssertEqual(result.thoughts, "Move the gate")
        XCTAssertEqual(result.turns, old.turns)
        XCTAssertEqual(result.summary, "The workshop opens on Saturday.")
        let reloaded = MeetingFixture(home: run.home)
        XCTAssertEqual(reloaded.windows.history.first, result)
        XCTAssertTrue(reloaded.requests.isEmpty)
    }

    func testEditedSummarySurvivesFailureAndStaleReplies() throws {
        let run = try samples()
        let note = try XCTUnwrap(run.windows.history.first)
        run.agent.id = .codex
        run.windows.review(note)
        let editor = try XCTUnwrap(run.windows.editor)
        let summaries = editor.summaries
        editor.summary = "Personal correction"
        summaries.generate(editor)
        XCTAssertTrue(run.requests.isEmpty, "Replacing edits needs confirmation")
        summaries.generate(editor, replaceEdits: true)
        let first = try XCTUnwrap(run.requests.first)
        XCTAssertFalse(first.title)
        editor.summary = "Read-only while generating"
        summaries.receive(.init(id: first.id))
        XCTAssertEqual(editor.summary, "Personal correction")
        XCTAssertEqual(summaries.failures[note.id], .summary)
        XCTAssertEqual(MeetingFixture(home: run.home).windows.history.first?.summaryEdited, true)
        summaries.generate(editor, replaceEdits: true)
        let second = try XCTUnwrap(run.requests.last)
        XCTAssertNotEqual(first.id, second.id)
        summaries.receive(.init(id: first.id, summary: "Late"))
        editor.thoughts = "The date changed"
        summaries.receive(.init(id: second.id, summary: "Out of date"))
        XCTAssertEqual(editor.summary, "Personal correction")
        summaries.generate(editor, replaceEdits: true)
        let third = try XCTUnwrap(run.requests.last)
        summaries.receive(.init(id: third.id, summary: "Updated"))
        XCTAssertNil(summaries.failures[note.id])
        XCTAssertEqual(editor.summary, "Updated")
        XCTAssertEqual(editor.title, note.title)
        XCTAssertEqual(MeetingFixture(home: run.home).windows.history.first, editor.note)
    }

    func testNoAutomaticSharingOnQuitInterruptionOrProviderChange() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.agent.id = .codex
        run.windows.start()
        run.hear("Disconnected", final: true)
        run.windows.session?.disconnected()
        run.windows.start()
        run.hear("Interrupted", final: true)
        run.hear("Latest draft", final: false)
        let interrupted = try XCTUnwrap(run.windows.session)
        interrupted.stop()
        interrupted.receive(
            MeetingUpdate(
                id: try XCTUnwrap(run.request), ended: true,
                problem: CoreProblem("speech.final_timeout", text: "Timed out")))
        XCTAssertTrue(interrupted.note.interrupted)
        XCTAssertEqual(interrupted.note.turns.map(\.text), ["Interrupted", "Latest draft"])
        XCTAssertEqual(interrupted.note.turns.last?.isFinal, false)
        run.windows.start()
        run.hear("Provider changed", final: true)
        run.hear("Not confirmed", final: false)
        run.agent.id = .claude
        run.windows.session?.stop()
        run.end()
        XCTAssertEqual(run.windows.session?.note.turns.map(\.text), ["Provider changed"])
        run.windows.start()
        run.hear("Quit", final: true)
        run.endOnStop = true
        XCTAssertEqual(run.windows.prepareToQuit { _ in XCTFail() }, .terminateNow)
        XCTAssertTrue(run.requests.isEmpty)
    }

    func testLongMeetingStoppedFromBackgroundCombinesWorkAndKeepsVisibleNote() throws {
        let run = try samples()
        let old = try XCTUnwrap(run.windows.history.first)
        run.agent.id = .codex
        run.startDate = Date().addingTimeInterval(-301)
        run.windows.start()
        let live = try XCTUnwrap(run.windows.session)
        run.windows.review(old)
        let editor = try XCTUnwrap(run.windows.editor)
        editor.title = "Personal title"
        live.stop()
        run.hear("Meet by the gate.", final: true)
        run.end()
        let request = try XCTUnwrap(run.requests.first)
        XCTAssertTrue(request.title && request.summary)
        XCTAssertEqual(run.requests.count, 1)
        XCTAssertTrue(run.windows.editor === editor)
        editor.summaries.generate(editor)
        let manual = try XCTUnwrap(run.requests.last)
        XCTAssertEqual(run.requests.count, 2)
        XCTAssertFalse(manual.title)
        run.windows.summaries.receive(.init(id: manual.id, summary: "Private plan"))
        run.windows.summaries.receive(.init(id: request.id, title: "Gate", summary: "Meet at the gate."))
        XCTAssertEqual(editor.summary, "Private plan")
        XCTAssertEqual(editor.title, "Personal title")
        XCTAssertEqual(run.windows.history.first?.summary, "Meet at the gate.")
        XCTAssertEqual(run.windows.history.first?.title, "Gate")
        let restored = MeetingFixture(home: run.home)
        XCTAssertEqual(restored.windows.history, run.windows.history)
    }

    func testSaveFailureBlocksDispatchAndCannotReplaceAnEditedSummary() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.agent.id = .codex
        try Data().write(to: run.home)
        run.windows.start()
        let editor = try XCTUnwrap(run.windows.editor)
        editor.thoughts = "Buy a shovel"
        editor.stop()
        run.end()
        XCTAssertTrue(run.requests.isEmpty)
        XCTAssertNotNil(editor.problem)
        let blocker = run.home.appendingPathExtension("blocker")
        try FileManager.default.moveItem(at: run.home, to: blocker)
        editor.summary = "Keep these words"
        editor.summaries.generate(editor, replaceEdits: true)
        let request = try XCTUnwrap(run.requests.first)
        let backup = run.home.appendingPathExtension("backup")
        try FileManager.default.moveItem(at: run.home, to: backup)
        try FileManager.default.moveItem(at: blocker, to: run.home)
        editor.title = "Keep this title too"
        editor.summaries.receive(.init(id: request.id, title: "Tools", summary: "Discard this"))
        XCTAssertFalse(editor.flush())
        XCTAssertEqual(editor.title, "Keep this title too")
        XCTAssertEqual(editor.summary, "Keep these words")
        XCTAssertEqual(try MeetingFiles(home: backup).load(MeetingNote.self).notes.first?.summary, editor.summary)
    }

    func testStartingRecordingCancelsPendingWorkAndNeverDispatchesAnEmptyNote() throws {
        let run = try samples()
        run.agent.id = .codex
        let note = try XCTUnwrap(run.windows.history.first)
        run.windows.generate(note, replaceEdits: false)
        let request = try XCTUnwrap(run.requests.first)
        run.windows.start()
        XCTAssertEqual(run.cancelled, [request.id])
        run.windows.summaries.receive(.init(id: request.id, summary: "Late"))
        run.windows.session?.stop()
        run.end()
        XCTAssertEqual(run.requests.count, 1)
        XCTAssertTrue(run.windows.history.contains(note))
    }

    func testPreviewUsesUnsavedFinalTurnAfterBackgroundSaveError() throws {
        let run = try samples()
        run.agent.id = .codex
        let old = try XCTUnwrap(run.windows.history.first)
        run.windows.start()
        let live = try XCTUnwrap(run.windows.session)
        run.hear("Before the break.", final: true)
        run.windows.review(old)
        let checkpoint = try XCTUnwrap(run.windows.history.first)
        let backup = run.home.appendingPathExtension("backup")
        try FileManager.default.moveItem(at: run.home, to: backup)
        try Data().write(to: run.home)
        live.stop()
        run.hear("After the break.", final: true)
        run.end()
        XCTAssertTrue(run.requests.isEmpty)
        run.windows.generate(checkpoint, replaceEdits: false)
        XCTAssertTrue(run.requests.isEmpty)
        try FileManager.default.moveItem(at: run.home, to: run.home.appendingPathExtension("blocker"))
        try FileManager.default.moveItem(at: backup, to: run.home)
        run.windows.generate(checkpoint, replaceEdits: false)
        let request = try XCTUnwrap(run.requests.first)
        XCTAssertEqual(request.transcript, live.note.transcript)
        run.windows.summaries.receive(.init(id: request.id, title: "Break", summary: "No action needed."))
        run.windows.review(checkpoint)
        XCTAssertEqual(run.windows.editor?.summary, "No action needed.")
        XCTAssertEqual(run.windows.history.first, live.note)
    }

    func testShortTitleFailureStillOffersManualSummaryAndReusesFallback() async throws {
        let run = try MeetingFixture(home: meetingHome())
        run.agent.id = .codex
        run.windows.start()
        let session = try XCTUnwrap(run.windows.session)
        let host = try XCTUnwrap(run.windows.noteWindow?.contentView)
        session.tab = .summary
        run.hear("Discuss the workshop.", final: true)
        session.stop()
        run.end()
        let title = try XCTUnwrap(run.requests.first)
        session.summaries.receive(.init(id: title.id))
        XCTAssertEqual(session.note.displayTitle, "Discuss the workshop.")
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-generate", in: host) != nil
        }
        try run.press("meeting-generate", in: XCTUnwrap(run.windows.noteWindow))
        let combined = try XCTUnwrap(run.requests.last)
        XCTAssertTrue(combined.title && combined.summary)
        session.summaries.receive(.init(id: combined.id, title: "Workshop", summary: "Workshop plans remain open."))
        run.agent.id = nil
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            accessibilityNode("meeting-summary-unavailable", in: host) != nil
                && accessibilityNode("meeting-copy-summary", in: host) != nil
        }
        XCTAssertEqual(session.title, "Workshop")
        XCTAssertEqual(session.summary, "Workshop plans remain open.")
        XCTAssertEqual(run.requests.count, 2)
    }

    private func preview(_ name: String, _ view: NSView) throws {
        guard ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil else { return }
        view.layoutSubtreeIfNeeded()
        try renderPreview(name, in: view)
    }

    private func samples() throws -> MeetingFixture {
        let home = try meetingHome()
        for (days, title, quote) in [
            (
                1, "Garden layout and spring planting",
                "We agreed to keep the path wide enough for a wheelbarrow. The next step is to measure the space by the gate."
            ),
            (20, "Planning the community workshop", "Bring seed trays and a watering can to the workshop."),
        ] {
            var note = MeetingNote()
            note.title = title
            note.startedAt = Calendar.current.date(byAdding: .day, value: -days, to: Date())!
            note.turns = [.init(source: .system, startMS: 0, endMS: 5000, text: quote)]
            note.duration = 5
            try MeetingFiles(home: home).save(note)
        }
        return MeetingFixture(home: home)
    }

    func testSummaryUIFromUnavailableToReadyAndRetryInOverview() async throws {
        let run = try samples()
        let note = try XCTUnwrap(run.windows.history.first)
        run.windows.review(note)
        let window = try XCTUnwrap(run.windows.noteWindow)
        window.setContentSize(NSSize(width: 360, height: 440))
        let host = try XCTUnwrap(window.contentView)
        let frame = try XCTUnwrap(host.superview)
        let hub = try XCTUnwrap(run.main.contentView)
        func shows(_ id: String, in view: NSView) async throws {
            try await waitForLayout(in: view, timeout: .milliseconds(300)) { accessibilityNode(id, in: view) != nil }
        }
        try run.press("meeting-tab-summary", in: window)
        try await shows("meeting-summary-unavailable", in: host)
        XCTAssertNil(accessibilityNode("meeting-generate", in: host))
        try preview("summary-unavailable", frame)
        run.agent.id = .codex
        try await shows("meeting-generate", in: host)
        XCTAssertTrue(run.requests.isEmpty)
        try preview("summary-ready", frame)
        try run.press("meeting-generate", in: window)
        try await shows("meeting-summary-progress", in: host)
        let first = try XCTUnwrap(run.requests.first)
        let summaries = run.windows.summaries
        summaries.receive(.init(id: first.id))
        // Offscreen AppKit scroll views expose their visible controls via hit testing.
        let point = run.main.convertPoint(toScreen: NSPoint(x: hub.bounds.width - 225, y: hub.bounds.height - 240))
        func retryButton() -> AnyObject? { hub.accessibilityHitTest(point) as AnyObject? }
        try await waitForLayout(in: hub, timeout: .milliseconds(300)) {
            retryButton()?.accessibilityIdentifier?() == "meeting-retry-summary"
        }
        try preview("overview-retry", hub)
        XCTAssertEqual(retryButton()?.accessibilityPerformPress?(), true)
        let second = try XCTUnwrap(run.requests.last)
        XCTAssertNotEqual(first.id, second.id)
        let body = "The path will fit a wheelbarrow.\n\nNext step\nMeasure the opening by the gate."
        summaries.receive(.init(id: second.id, summary: body))
        try await shows("meeting-copy-summary", in: host)
        XCTAssertEqual(run.windows.editor?.summary, body)
        try preview("summary-done", frame)
        try preview("overview-done", hub)
        try run.press("meeting-regenerate", in: window)
        try await shows("meeting-summary-progress", in: host)
        try preview("summary-working", frame)
        XCTAssertEqual(run.windows.editor?.summary, body)
        summaries.cancelAll()
        XCTAssertEqual(run.cancelled, [run.requests.last?.id].compactMap { $0 })
        XCTAssertEqual(run.windows.editor?.summary, body)
    }

    func testLiveSummaryHasNoActionsUntilDrained() async throws {
        let run = try samples()
        run.agent.id = .codex
        run.windows.start()
        let window = try XCTUnwrap(run.windows.noteWindow)
        window.setContentSize(NSSize(width: 360, height: 440))
        let host = try XCTUnwrap(window.contentView)
        let frame = try XCTUnwrap(host.superview)
        let hub = try XCTUnwrap(run.main.contentView)
        try run.press("meeting-tab-summary", in: window)
        let session = try XCTUnwrap(run.windows.session)
        session.thoughts = "A short thought"
        try await waitForLayout(in: host) { accessibilityNode("meeting-after-stop", in: host) != nil }
        XCTAssertNotNil(accessibilityNode("meeting-sharing", in: host))
        if ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil {
            frame.layoutSubtreeIfNeeded()
            try renderPreview("summary-live", in: frame)
        }
        try run.press("meeting-stop", in: window)
        for view in [host, hub] {
            view.layoutSubtreeIfNeeded()
            XCTAssertNil(accessibilityNode("meeting-generate", in: view))
        }
        XCTAssertTrue(run.requests.isEmpty)
        run.end()
        let request = try XCTUnwrap(run.requests.first)
        XCTAssertTrue(request.transcript.isEmpty)
        XCTAssertEqual(request.thoughts, session.thoughts)
        XCTAssertFalse(request.summary)
        session.summaries.receive(.init(id: request.id, title: "Workshop"))
        try await waitForLayout(in: host) { accessibilityNode("meeting-generate", in: host) != nil }
        XCTAssertEqual(session.title, "Workshop")
        XCTAssertNil(session.note.summary)
    }

    func testRendersHubAndRealNoteWindow() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil)
        let run = try samples()
        let hub = try XCTUnwrap(run.main.contentView)
        run.main.appearance = NSAppearance(named: .aqua)
        hub.layoutSubtreeIfNeeded()
        try renderPreview("hub", in: hub)
        run.main.setContentSize(NSSize(width: 800, height: 484))
        hub.layoutSubtreeIfNeeded()
        try renderPreview("hub-small", in: hub)
        try run.press("meeting-start", in: run.main)
        let note = try XCTUnwrap(run.windows.noteWindow)
        let host = try XCTUnwrap(note.contentView)
        let frame = try XCTUnwrap(host.superview)
        note.appearance = NSAppearance(named: .aqua)
        note.setContentSize(NSSize(width: 518, height: 940))
        run.hear("大家好，我们今天一起看一下花园设计。", final: false)
        try await waitForLayout(in: host) { accessibilityNode("meeting-stop", in: host) != nil }
        frame.layoutSubtreeIfNeeded()
        try renderPreview("note", in: frame)
        run.hear("We should leave room for a bench.", final: true)
        run.hear(
            "Let's try one by the apple tree. The afternoon shade will make it a good spot to sit in summer.",
            final: true, source: .system)
        run.hear("I'll measure the space tomorrow.", final: false)
        note.appearance = NSAppearance(named: .darkAqua)
        note.setContentSize(NSSize(width: 518, height: 740))
        try await Task.sleep(for: .milliseconds(35))
        frame.layoutSubtreeIfNeeded()
        try renderPreview("note-dark", in: frame)
        note.setContentSize(NSSize(width: 360, height: 440))
        frame.layoutSubtreeIfNeeded()
        try renderPreview("note-small", in: frame)
        note.close()
        let pill = try XCTUnwrap(run.windows.pill?.contentView)
        pill.layoutSubtreeIfNeeded()
        try renderPreview("pill", in: pill)
        run.windows.session?.stop()
        run.end()
    }

    func testHubCommandNAndNoteFindAreWindowScoped() async throws {
        let run = try MeetingFixture(home: meetingHome())
        func command(_ key: String, code: UInt16, in window: NSWindow) throws -> Bool {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            return window.performKeyEquivalent(with: event)
        }
        XCTAssertTrue(try command("n", code: 45, in: run.main))
        let window = try XCTUnwrap(run.windows.noteWindow)
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(accessibilityNode("meeting-attribution", in: host))
        let stop = try XCTUnwrap(accessibilityNode("meeting-stop", in: host))
        XCTAssertEqual(stop.isAccessibilityEnabled?(), true)
        XCTAssertTrue(window.frame.contains(try XCTUnwrap(stop.accessibilityFrame?())))
        XCTAssertFalse(try command("n", code: 45, in: window))
        XCTAssertEqual(accessibilityNode("meeting-find", in: host)?.isAccessibilityEnabled?(), false)
        XCTAssertEqual(accessibilityNode("meeting-copy-transcript", in: host)?.isAccessibilityEnabled?(), false)
        run.hear("The gate faces east.", final: true)
        try await waitForLayout(in: host, timeout: .milliseconds(200)) {
            accessibilityNode("meeting-find", in: host)?.isAccessibilityEnabled?() == true
        }
        XCTAssertTrue(try command("f", code: 3, in: window))
        try await waitForLayout(in: host, timeout: .milliseconds(200)) {
            accessibilityNode("meeting-close-find", in: host) != nil
        }
        XCTAssertEqual(run.starts, 1)
        run.windows.session?.stop()
        run.end()
        try run.press("meeting-search", in: run.main)
        let main = try XCTUnwrap(run.main.contentView)
        try await waitForLayout(in: main, timeout: .milliseconds(200)) {
            accessibilityNode("meeting-close-search", in: main) != nil
        }
        XCTAssertFalse(try command("n", code: 45, in: run.main), "Never start a meeting while editing a search")
        XCTAssertEqual(run.starts, 1)
    }

    func testBackgroundPillStopsOnceAndClosingMainDoesNotAffectNote() throws {
        let run = try MeetingFixture(home: meetingHome())
        try run.press("meeting-start", in: run.main)
        let window = try XCTUnwrap(run.windows.noteWindow)
        let session = try XCTUnwrap(run.windows.session)
        run.main.close()
        XCTAssertNil(run.windows.pill)
        XCTAssertTrue(session.isLive)
        window.delegate?.windowDidResignKey?(.init(name: NSWindow.didResignKeyNotification, object: window))
        let pill = try XCTUnwrap(run.windows.pill)
        XCTAssertTrue(pill.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(pill.hidesOnDeactivate)
        XCTAssertEqual(run.stops, 0)
        let menu = NSMenu()
        menu.addItem(run.windows.menuItem())
        menu.performActionForItem(at: 0)
        XCTAssertTrue(run.presented.last === window)
        XCTAssertNil(run.windows.pill)
        window.delegate?.windowDidMiniaturize?(.init(name: NSWindow.didMiniaturizeNotification, object: window))
        try run.press("meeting-pill-stop", in: XCTUnwrap(run.windows.pill))
        session.stop()
        XCTAssertEqual(run.stops, 1)
        run.end()
        XCTAssertNil(run.windows.pill)
        XCTAssertEqual(run.starts, 1)
        XCTAssertEqual(session.phase, .ended)
    }

    func testBlockerRetryAndStopDuringHandshake() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.agent.id = .codex
        run.blocked = "Install the local speech model."
        try run.press("meeting-start", in: run.main)
        let window = try XCTUnwrap(run.windows.noteWindow)
        let session = try XCTUnwrap(run.windows.session)
        XCTAssertEqual(session.problem, run.blocked?.text)
        XCTAssertTrue(run.sent.isEmpty)
        XCTAssertTrue(run.windows.history.isEmpty)
        run.blocked = nil
        run.acknowledge = false
        try run.press("meeting-retry", in: window)
        try run.press("meeting-start", in: run.main)
        XCTAssertTrue(run.windows.noteWindow === window)
        XCTAssertEqual(run.starts, 1)
        XCTAssertEqual(session.phase, .starting)
        session.thoughts = "Written before the microphone was ready."
        XCTAssertTrue(session.flush())
        session.stop()
        session.receive(MeetingUpdate(id: try XCTUnwrap(run.request)))
        run.end()
        XCTAssertEqual(run.sent, ["start", "stop"])
        XCTAssertTrue(run.requests.isEmpty)
        XCTAssertEqual(session.phase, .ended)
        XCTAssertEqual(run.windows.history.first?.interrupted, false)
    }

    func testAutosaveAndDisconnectKeepEditsWithoutQuotingSpeechAsASummary() async throws {
        let run = try MeetingFixture(home: meetingHome())
        try run.press("meeting-start", in: run.main)
        let session = try XCTUnwrap(run.windows.session)
        session.title = "Workshop"
        session.thoughts = "Buy more pots."
        run.hear("We agreed to meet on Tuesday.", final: true, source: .system)
        run.hear("We agreed to meet on Tuesday.", final: true)
        run.hear("Tentative", final: false)
        XCTAssertNil(session.note.summary)
        let files = MeetingFiles(home: run.home)
        let deadline = ContinuousClock.now + .milliseconds(800)
        while run.windows.history.first?.thoughts != session.thoughts, .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let saved = try XCTUnwrap(files.load(MeetingNote.self).notes.first)
        XCTAssertTrue(saved.interrupted)
        XCTAssertEqual(saved.title, "Workshop")
        XCTAssertEqual(saved.thoughts, "Buy more pots.")
        session.disconnected()
        XCTAssertEqual(session.note.turns.last?.text, "Tentative")
        XCTAssertEqual(session.phase, .ended)
        XCTAssertNotNil(session.problem)
        let last = session.note
        run.hear("Stale", final: true)
        XCTAssertEqual(session.note, last)
        XCTAssertEqual(try files.load(MeetingNote.self).notes.first, last)
        XCTAssertEqual(run.sent, ["start", "audio"])
    }

    func testScreenRecoveryAndSavedPlacement() {
        let display = NSRect(x: -1280, y: 25, width: 1280, height: 695)
        let initial = MeetingWindows.placement(saved: nil, in: display)
        XCTAssertEqual(initial.width, 518)
        XCTAssertEqual(initial.maxX, -12)
        XCTAssertTrue(display.contains(initial))
        let moved = NSRect(x: -950, y: 75, width: 544, height: 520)
        XCTAssertEqual(MeetingWindows.placement(saved: moved, in: display), moved)
        let laptop = NSRect(x: 0, y: 45, width: 1024, height: 500)
        XCTAssertTrue(laptop.contains(MeetingWindows.placement(saved: moved, in: laptop)))
    }

    func testOpeningHistoryNeverWritesUntilEditedAndClearingTheLastTextPersists() throws {
        let run = try MeetingFixture(home: meetingHome())
        var note = MeetingNote()
        note.title = "Temporary title"
        var writes: [MeetingNote] = []
        let editor = MeetingSessionModel(note: note, input: run) { writes.append($0) }
        XCTAssertTrue(editor.flush())
        XCTAssertTrue(writes.isEmpty)
        editor.title = ""
        XCTAssertTrue(editor.flush())
        XCTAssertEqual(writes.map(\.title), [""])
        XCTAssertTrue(editor.flush())
        XCTAssertEqual(writes.count, 1)
    }

    func testCorruptNeighbourAndSaveFailurePreserveLastGoodCopy() throws {
        let run = try samples()
        let files = MeetingFiles(home: run.home)
        let first = try XCTUnwrap(run.windows.history.first)
        let directory = run.home.appending(path: "meeting-notes")
        try Data("invalid".utf8).write(to: directory.appending(path: "damaged.json"))
        let result = try files.load(MeetingNote.self)
        XCTAssertTrue(result.unreadable)
        XCTAssertEqual(result.notes.count, 2)
        try run.press("meeting-popout", in: run.main)
        let editor = try XCTUnwrap(run.windows.session)
        XCTAssertEqual(editor.note, first)
        XCTAssertEqual(run.starts, 0)
        let backup = run.home.appending(path: "backup")
        try FileManager.default.moveItem(at: directory, to: backup)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: backup)
        editor.title = "Unsaved change"
        XCTAssertFalse(editor.flush())
        XCTAssertNotNil(editor.problem)
        try run.press("meeting-start", in: run.main)
        XCTAssertTrue(run.windows.session === editor)
        XCTAssertEqual(run.starts, 0)
        let original = try Data(contentsOf: backup.appending(path: "\(first.id).json"))
        XCTAssertEqual(try JSONDecoder().decode(MeetingNote.self, from: original), first)
        try XCTUnwrap(run.windows.noteWindow).close()
        XCTAssertTrue(run.windows.editor === editor)
        XCTAssertEqual(editor.title, "Unsaved change")
    }

    func testPastNoteUsesSameWindowWhileLiveRecordingStaysOnPill() throws {
        let run = try samples()
        try run.press("meeting-start", in: run.main)
        let window = try XCTUnwrap(run.windows.noteWindow)
        let session = try XCTUnwrap(run.windows.session)
        let original = window.contentView
        session.title = "Bench placement"
        session.tab = .thoughts
        try run.press("meeting-popout", in: run.main)
        XCTAssertTrue(run.windows.noteWindow === window)
        XCTAssertFalse(window.contentView === original)
        let pill = try XCTUnwrap(run.windows.pill)
        run.hear("The west wall gets the most sun.", final: true, source: .system)
        try run.press("meeting-reopen", in: pill)
        XCTAssertTrue(run.windows.noteWindow === window)
        XCTAssertTrue(window.contentView === original)
        XCTAssertEqual(run.windows.session?.note.turns.count, 1)
        XCTAssertEqual(run.windows.session?.title, "Bench placement")
        XCTAssertEqual(run.windows.session?.tab, .thoughts)
        XCTAssertEqual(run.starts, 1)
        session.stop()
        run.end()
        XCTAssertEqual(run.stops, 1)
    }

    func testLeavingDetachedHistoryKeepsTheRecordingHiddenUntilPillReopen() throws {
        try checkDetachedHistoryRelease(failedFinalSave: false)
    }

    func testLeavingDetachedHistoryKeepsFailedFinalSaveHiddenUntilMenuReopen() throws {
        try checkDetachedHistoryRelease(failedFinalSave: true)
    }

    private func checkDetachedHistoryRelease(failedFinalSave: Bool) throws {
        enum Action: CaseIterable { case link, row, delete }
        for action in Action.allCases {
            let run = try samples()
            let windows = run.windows
            let saved = try XCTUnwrap(windows.history.first)
            windows.start()
            let recording = try XCTUnwrap(windows.session)
            let window = try XCTUnwrap(windows.noteWindow)
            let original = try XCTUnwrap(window.contentView)
            windows.review(saved)
            let detached = try XCTUnwrap(window.contentView)
            XCTAssertFalse(detached === original)
            let path = run.home.appending(path: "meeting-notes/\(recording.note.id).json")
            let checkpoint = try Data(contentsOf: path)
            if failedFinalSave {
                try Data().write(to: path)
                recording.stop()
                run.hear("Private final turn.", final: true)
                run.end()
                XCTAssertNotNil(recording.problem)
            }
            var hidden = false
            windows.hideNote = { [weak windows] note in
                XCTAssertTrue(note.contentView === detached, "\(action)")
                XCTAssertEqual(windows?.editor?.note.id, saved.id, "\(action)")
                note.orderOut(nil)
                hidden = true
            }
            let presentations = run.presented.count
            switch action {
            case .link:
                XCTAssertTrue(windows.openLink(MeetingLink.url(for: saved.id)))
            case .row:
                windows.openInline(saved)
            case .delete:
                windows.confirmDeletion = { _ in true }
                windows.reportDeletionFailure = { XCTFail("Unexpected deletion failure") }
                XCTAssertTrue(windows.requestDelete(saved))
            }
            XCTAssertTrue(hidden, "\(action)")
            XCTAssertEqual(run.presented.count, presentations)
            XCTAssertEqual(windows.inline?.note.id, action == .delete ? nil : saved.id)
            XCTAssertTrue(windows.session === recording)
            if failedFinalSave {
                XCTAssertNil(windows.pill)
                XCTAssertEqual(recording.note.turns.last?.text, "Private final turn.")
                // Reopening history while the save still fails must not present the private transcript.
                if action != .delete {
                    windows.detach()
                    XCTAssertEqual(run.presented.count, presentations)
                    XCTAssertEqual(windows.inline?.note.id, saved.id)
                }
                try checkpoint.write(to: path)
                let menu = NSMenu()
                menu.addItem(windows.menuItem())
                menu.performActionForItem(at: 0)
                XCTAssertTrue(recording.flush())
            } else {
                XCTAssertEqual(run.stops, 0)
                run.hear("Still recording.", final: true)
                try run.press("meeting-reopen", in: XCTUnwrap(windows.pill))
                XCTAssertEqual(recording.note.turns.last?.text, "Still recording.")
                recording.stop()
                run.end()
            }
            XCTAssertEqual(run.presented.count, presentations + 1)
            XCTAssertTrue(run.presented.last === window)
            XCTAssertTrue(window.contentView === original)
            XCTAssertEqual(run.starts, 1)
            XCTAssertEqual(run.stops, 1)
        }
    }

    func testEmptyStopWaitsForDrainThenClosesOnlyTheNewNote() throws {
        let home = try meetingHome()
        let files = MeetingFiles(home: home)
        let old = MeetingNote()
        try files.save(old)
        let run = MeetingFixture(home: home)
        run.agent.id = .codex
        run.startDate = Date().addingTimeInterval(-65)
        try run.press("meeting-start", in: run.main)
        let window = try XCTUnwrap(run.windows.noteWindow)
        let session = try XCTUnwrap(run.windows.session)
        let folder = try run.windows.folders.create("Garden", assigning: session.noteID)
        var hidden = false
        run.windows.hideNote = { hidden = $0 === window }
        try run.press("meeting-stop", in: window)
        XCTAssertEqual(session.phase, .stopping)
        XCTAssertTrue(run.windows.session === session)
        XCTAssertFalse(hidden)
        run.end()
        XCTAssertTrue(hidden)
        XCTAssertNil(run.windows.session)
        XCTAssertNil(window.contentView)
        XCTAssertNil(run.windows.pill)
        XCTAssertFalse(session.hasSavedCopy)
        XCTAssertTrue(run.requests.isEmpty)
        XCTAssertEqual(run.windows.history, [old])
        XCTAssertEqual(run.windows.folders.items.first?.id, folder)
        XCTAssertEqual(run.windows.folders.items.first?.noteIDs, [])
        // A final binding write from the dismissed view must not recreate the note.
        session.title = ""
        XCTAssertTrue(session.flush())
        XCTAssertEqual(try files.load(MeetingNote.self).notes, [old])
        let path = home.appending(path: "meeting-notes/\(session.noteID).json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        XCTAssertEqual(MeetingFixture(home: home).windows.history, [old])

        try run.press("meeting-start", in: run.main)
        XCTAssertEqual(run.starts, 2)
        let second = try XCTUnwrap(run.windows.session)
        XCTAssertNotEqual(second.noteID, session.noteID)
        second.stop()
        run.hear("Last words", final: true)
        run.end()
        let restored = MeetingFixture(home: home)
        XCTAssertEqual(restored.windows.history.first { $0.id == second.noteID }?.turns.first?.text, "Last words")
    }

    func testEmptyStopBeforeAcknowledgementClosesTheEditor() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.acknowledge = false
        run.windows.start()
        let editor = try XCTUnwrap(run.windows.editor)
        editor.stop()
        run.end()
        XCTAssertNil(run.windows.editor)
        XCTAssertTrue(run.windows.canStartNewMeeting)
        XCTAssertTrue(MeetingFixture(home: run.home).windows.history.isEmpty)
    }

    func testEmptyBackgroundStopKeepsTheVisibleEditorAndDropsBlankTurns() throws {
        let run = try samples()
        let original = run.windows.history
        run.agent.id = .codex
        run.windows.start()
        let live = try XCTUnwrap(run.windows.session)
        live.title = "  "
        live.thoughts = "\t\n"
        run.hear("  \n　", final: true)
        run.hear("Provisional", final: false)
        run.windows.review(try XCTUnwrap(original.first))
        let visible = try XCTUnwrap(run.windows.editor)
        try run.press("meeting-pill-stop", in: XCTUnwrap(run.windows.pill))
        run.end()
        XCTAssertTrue(run.windows.editor === visible)
        XCTAssertTrue(run.windows.session === visible)
        XCTAssertNil(run.windows.pill)
        XCTAssertTrue(run.windows.canStartNewMeeting)
        XCTAssertTrue(run.requests.isEmpty)
        XCTAssertEqual(run.windows.history, original)
        XCTAssertEqual(MeetingFixture(home: run.home).windows.history, original)
    }

    func testNoFinalSpeechStillKeepsTitleThoughtsOrInterruptedDraft() throws {
        enum Content { case title, thoughts, draft }
        for content in [Content.title, .thoughts, .draft] {
            let run = try MeetingFixture(home: meetingHome())
            run.windows.start()
            let editor = try XCTUnwrap(run.windows.session)
            switch content {
            case .title: editor.title = "✍️"
            case .thoughts: editor.thoughts = "Keep the notes."
            case .draft: run.hear("In progress", final: false)
            }
            editor.stop()
            if content == .draft {
                editor.disconnected()
                XCTAssertTrue(editor.note.interrupted)
                XCTAssertEqual(editor.note.turns.first?.text, "In progress")
            } else {
                run.end()
            }
            XCTAssertTrue(run.windows.editor === editor)
            let restored = MeetingFixture(home: run.home)
            XCTAssertEqual(restored.windows.history, [editor.note])
            XCTAssertTrue(restored.windows.openInline(editor.note))
            XCTAssertEqual(restored.windows.inline?.note, editor.note)
            XCTAssertEqual(restored.starts, 0)
        }
    }

    func testEmptyStopCannotRemoveAnotherWritersChangesAndCanRetry() throws {
        let run = try MeetingFixture(home: meetingHome())
        let files = MeetingFiles(home: run.home)
        run.windows.start()
        let editor = try XCTUnwrap(run.windows.session)
        let checkpoint = try files.load(MeetingNote.self, id: editor.noteID)
        var changed = checkpoint
        changed.thoughts = "Another window"
        try files.save(changed, replacing: checkpoint)
        editor.stop()
        run.end()
        XCTAssertNotNil(editor.problem)
        XCTAssertTrue(run.windows.editor === editor)
        XCTAssertEqual(try files.load(MeetingNote.self).notes, [changed])
        XCTAssertEqual(run.windows.prepareToQuit { _ in XCTFail() }, .terminateCancel)
        try files.save(checkpoint, replacing: changed)
        XCTAssertEqual(run.windows.prepareToQuit { _ in XCTFail() }, .terminateNow)
        XCTAssertTrue(try files.load(MeetingNote.self).notes.isEmpty)
        XCTAssertTrue(run.windows.history.isEmpty)
    }

    func testAppQuitWaitsForFinalTurnAndCannotDrainTwice() throws {
        let run = try MeetingFixture(home: meetingHome())
        try run.press("meeting-start", in: run.main)
        let window = try XCTUnwrap(run.windows.noteWindow)
        try run.press("meeting-stop", in: window)
        var reply: Bool?
        XCTAssertEqual(run.windows.prepareToQuit { reply = $0 }, .terminateLater)
        XCTAssertNil(reply)
        run.hear("See you on Friday.", final: true)
        run.end()
        XCTAssertEqual(reply, true)
        XCTAssertEqual(run.stops, 1)
        XCTAssertNil(run.windows.history.first?.summary)
        XCTAssertEqual(run.windows.history.first?.turns.last?.text, "See you on Friday.")
    }

    func testQuitStopsBeforeFailedSaveAndCancellationKeepsFinalTurn() throws {
        let run = try MeetingFixture(home: meetingHome())
        try Data().write(to: run.home)
        run.windows.start()
        let session = try XCTUnwrap(run.windows.session)
        session.thoughts = "Check the gate."
        var prompts = 0
        run.windows.confirmQuit = {
            prompts += 1
            XCTAssertEqual(session.phase, .ended)
            return .cancel
        }
        var replies: [Bool] = []
        XCTAssertEqual(run.windows.prepareToQuit { replies.append($0) }, .terminateLater)
        XCTAssertEqual(run.sent, ["start", "audio", "tail", "stop"])
        XCTAssertTrue(replies.isEmpty)
        run.hear("The gate opens at nine.", final: true)
        run.end()
        run.end()
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(replies, [false])
        XCTAssertEqual(session.thoughts, "Check the gate.")
        XCTAssertEqual(session.note.turns.map(\.text), ["The gate opens at nine."])
        try FileManager.default.moveItem(at: run.home, to: run.home.appendingPathExtension("blocker"))
        XCTAssertEqual(run.windows.prepareToQuit { _ in XCTFail() }, .terminateNow)
        XCTAssertEqual(run.stops, 1)
        XCTAssertEqual(try MeetingFiles(home: run.home).load(MeetingNote.self).notes, [session.note])
    }

    func testQuitWithSynchronousFinishReturnsDirectly() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.endOnStop = true
        run.windows.start()
        XCTAssertEqual(run.windows.prepareToQuit { _ in XCTFail("Unexpected deferred reply") }, .terminateNow)
        XCTAssertEqual(run.sent, ["start", "audio", "tail", "stop"])
        XCTAssertTrue(run.windows.history.isEmpty)
        XCTAssertTrue(MeetingFixture(home: run.home).windows.history.isEmpty)
    }

    func testQuitRetriesBothEditorAndBackgroundNoteAfterDrain() throws {
        let run = try MeetingFixture(home: meetingHome())
        run.windows.start()
        let live = try XCTUnwrap(run.windows.session)
        run.windows.review(MeetingNote())
        let visible = try XCTUnwrap(run.windows.editor)
        let home = run.home
        try FileManager.default.moveItem(at: home, to: home.appendingPathExtension("backup"))
        try Data().write(to: home)
        visible.title = "Edited during the meeting"
        live.thoughts = "Bring a map."
        var prompts = 0
        run.windows.confirmQuit = {
            prompts += 1
            guard prompts == 1 else { return .cancel }
            XCTAssertEqual(live.phase, .ended)
            XCTAssertNotNil(visible.problem)
            XCTAssertNotNil(live.problem)
            try? FileManager.default.moveItem(at: home, to: home.appendingPathExtension("blocker"))
            try? FileManager.default.moveItem(at: home.appendingPathExtension("backup"), to: home)
            return .retry
        }
        var replies: [Bool] = []
        XCTAssertEqual(run.windows.prepareToQuit { replies.append($0) }, .terminateLater)
        XCTAssertEqual(run.stops, 1)
        run.hear("Meet at the gate.", final: true)
        run.end()
        XCTAssertEqual(replies, [true])
        XCTAssertEqual(prompts, 1)
        let notes = try MeetingFiles(home: home).load(MeetingNote.self).notes
        XCTAssertTrue(notes.contains(visible.note))
        XCTAssertTrue(notes.contains(live.note))
    }

    func testQuitWithUnsavedIdleEditorRequiresExplicitDiscard() throws {
        let run = try MeetingFixture(home: meetingHome())
        try Data().write(to: run.home)
        run.windows.review(MeetingNote())
        run.windows.session?.title = "Still in memory"
        XCTAssertEqual(run.windows.prepareToQuit { _ in XCTFail() }, .terminateCancel)
        XCTAssertEqual(run.windows.session?.title, "Still in memory")
        run.windows.confirmQuit = { .discard }
        XCTAssertEqual(run.windows.prepareToQuit { _ in XCTFail() }, .terminateNow)
        XCTAssertTrue(run.sent.isEmpty)
    }
}

extension XCTestCase {
    // Keep the home and its displaced .backup and .blocker siblings in one test-owned directory.
    func meetingHome() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root.appending(path: "home")
    }
}

/// Offscreen SwiftUI and AppKit windows with simulated devices and helper replies.
@MainActor
final class MeetingFixture: MeetingInput {
    @Observable final class Agent { var id: ExecutorsSnapshot.ID? }
    let agent = Agent()
    var meetingAgent: ExecutorsSnapshot.ID? { agent.id }
    var requests: [MeetingGenerationRequest] = []
    var cancelled: [UUID] = []
    var savedWhenSent: MeetingNote?
    let home: URL
    let main: NSWindow
    var hubReturns = 0
    var presented: [NSWindow] = []
    var sent: [String] = []
    var starts: Int { sent.filter { $0 == "start" }.count }
    var stops: Int { sent.filter { $0 == "stop" }.count }
    var blocked: AppText?
    var acknowledge = true
    var endOnStop = false
    var startDate: Date?
    var request: UUID?
    private let hosts = NSHashTable<NSView>.weakObjects()
    lazy var windows = MeetingWindows(
        files: MeetingFiles(home: home), input: self, defaults: nil,
        present: { [weak self] panel in
            if let host = panel.contentView as? NSHostingView<AnyView>, self?.hosts.contains(host) == false {
                self?.hosts.add(host)
                host.rootView = AnyView(host.rootView.environment(\.accessibilityEnabled, true))
            }
            self?.presented.append(panel)
        },
        showHub: { [weak self] in self?.hubReturns += 1 })

    init(home: URL, openHub: Bool = true) {
        self.home = home
        _ = NSApplication.shared
        main = NSWindow(
            contentRect: NSRect(x: 20, y: 80, width: 1126, height: 760),
            styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false
        windows.confirmQuit = { .cancel }
        guard openHub else { return }
        windows.load()
        let view = MeetingHub(windows: windows).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        main.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    // Offscreen scroll views expose visible buttons via hit testing, not always as AX children.
    func hit(_ x: CGFloat, _ y: CGFloat) -> AnyObject? {
        guard let host = main.contentView else { return nil }
        let point = main.convertPoint(toScreen: NSPoint(x: x, y: host.bounds.height - y))
        return host.accessibilityHitTest(point) as AnyObject?
    }

    func press(_ id: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        let content = try XCTUnwrap(window.contentView, file: file, line: line)
        content.layoutSubtreeIfNeeded()
        let control = try XCTUnwrap(accessibilityNode(id, in: content), id, file: file, line: line)
        XCTAssertEqual(control.accessibilityPerformPress?(), true, id, file: file, line: line)
    }

    func reserveMeeting() -> AppText? { blocked }
    func sendMeeting(_ message: AppMessage) {
        switch message {
        case .meetingGenerate(let request):
            requests.append(request)
            savedWhenSent = try? MeetingFiles(home: home).load(MeetingNote.self).notes.first
        case .meetingCancel(let id):
            cancelled.append(id)
        case .meetingStart(let id):
            sent.append("start")
            request = id
            if acknowledge { windows.session?.receive(MeetingUpdate(id: id)) }
        case .meetingAudio(let id, let data):
            XCTAssertEqual(request, id)
            sent.append(data.first == 1 ? "audio" : "tail")
        case .meetingStop(let id):
            XCTAssertEqual(request, id)
            sent.append("stop")
            if endOnStop { end() }
        default: XCTFail("Unexpected non-meeting command")
        }
    }

    func openMeetingAudio(_ session: MeetingSessionModel) {
        session.audioReady(at: startDate ?? Date())
        session.audio(Data([1, 0, 0, 0]), level: 0.35)
    }

    func closeMeetingAudio(deliverTail: Bool) {
        if deliverTail { windows.session?.audio(Data([2, 0, 0, 0]), level: 0) }
    }

    func releaseMeeting() {}

    func hear(_ text: String, final: Bool, source: MeetingSource = .microphone) {
        guard let request else { return XCTFail("No active meeting") }
        windows.session?.receive(
            MeetingUpdate(
                id: request,
                turns: [
                    MeetingTurn(source: source, startMS: 10, endMS: 500, text: text, isFinal: final)
                ]))
    }

    func end() {
        guard let request else { return XCTFail("No active meeting") }
        windows.session?.receive(MeetingUpdate(id: request, ended: true))
    }
}
