import AppKit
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
        let run = try MeetingFixture()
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
        let restored = try MeetingFixture(home: run.home)
        XCTAssertEqual(restored.windows.history.count, 1)
        let content = try XCTUnwrap(restored.main.contentView)
        let point = restored.main.convertPoint(toScreen: NSPoint(x: 170, y: content.bounds.height - 224))
        let row = try XCTUnwrap(content.accessibilityHitTest(point) as AnyObject?)
        XCTAssertEqual(row.accessibilityIdentifier?(), "meeting-row-\(session.note.id)")
        XCTAssertEqual(row.accessibilityPerformPress?(), true)
        let reopened = try XCTUnwrap(restored.windows.session?.note)
        XCTAssertEqual(reopened, session.note)
        let you = L10n.text("你", "You")
        let them = L10n.text("对方", "Them")
        XCTAssertEqual(reopened.turns.map(\.source.label), [you, them])
        XCTAssertEqual(reopened.transcript, "\(you): A wide path fits.\n\n\(them): Use gravel.")
        XCTAssertEqual(restored.windows.session?.phase, .ended)
        XCTAssertEqual(restored.starts, 0)
        XCTAssertNotNil(restored.windows.noteWindow)
    }

    private func samples() throws -> MeetingFixture {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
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
        return try MeetingFixture(home: home)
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
        let run = try MeetingFixture()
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
        let run = try MeetingFixture()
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
        let run = try MeetingFixture()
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
        XCTAssertEqual(session.phase, .ended)
        XCTAssertEqual(run.windows.history.first?.interrupted, false)
    }

    func testAutosaveAndDisconnectKeepEditsAndOnlyLocalExcerpts() async throws {
        let run = try MeetingFixture()
        try run.press("meeting-start", in: run.main)
        let session = try XCTUnwrap(run.windows.session)
        session.title = "Workshop"
        session.thoughts = "Buy more pots."
        run.hear("We agreed to meet on Tuesday.", final: true, source: .system)
        run.hear("We agreed to meet on Tuesday.", final: true)
        run.hear("Tentative", final: false)
        XCTAssertEqual(session.note.summary, "We agreed to meet on Tuesday.")
        let files = MeetingFiles(home: run.home)
        try await Task.sleep(for: .milliseconds(380))
        let saved = try XCTUnwrap(files.load(MeetingNote.self).notes.first)
        XCTAssertTrue(saved.interrupted)
        XCTAssertEqual(saved.title, "Workshop")
        XCTAssertEqual(saved.thoughts, "Buy more pots.")
        session.disconnected()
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
        let run = try MeetingFixture()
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
    }

    /// Manual only. Drive the same SwiftUI buttons, AppKit delegate and timer with invented turns.
    func testInteractiveMeeting() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["OPENHOOT_MEETING_HARNESS"] == "1",
            "The interactive window check requires a manual foreground run.")
        let run = try MeetingFixture(foreground: true)
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        if !application.isRunning { application.finishLaunching() }
        let menu = NSMenu()
        let actions = NSMenu(title: "Meetings")
        let parent = NSMenuItem()
        parent.submenu = actions
        menu.addItem(parent)
        for (title, action, key) in MainWindowController.editingCommands {
            actions.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        actions.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        actions.addItem(run.windows.menuItem())
        application.mainMenu = menu
        run.main.title = "Meetings · Synthetic input"
        run.main.center()
        MeetingWindows.showWindow(run.main)
        let phrases = [
            "The garden opens on Saturday.",
            "We should mark the north entrance on the map and leave room for bikes by the gate.",
            "I'll update the map this afternoon.",
            "花园北门还需要一块指示牌。",
        ]
        var tick = 0
        var next = ContinuousClock.now
        while run.main.isVisible || run.windows.noteWindow?.isVisible == true || run.windows.session?.isLive == true {
            while let event = application.nextEvent(
                matching: .any, until: .distantPast, inMode: .default, dequeue: true)
            {
                application.sendEvent(event)
            }
            application.updateWindows()
            if run.windows.session?.phase == .recording, .now >= next {
                let index = (tick / 2) % phrases.count
                let phrase = phrases[index]
                let draft = tick.isMultiple(of: 2)
                run.hear(
                    draft ? String(phrase.prefix(12)) : phrase, final: !draft,
                    source: index.isMultiple(of: 2) ? .microphone : .system)
                tick += 1
                next = .now + .seconds(1)
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        XCTAssertEqual(run.starts, run.stops)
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

    func testAppQuitWaitsForFinalTurnAndCannotDrainTwice() throws {
        let run = try MeetingFixture()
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
        XCTAssertEqual(run.windows.history.first?.summary, "See you on Friday.")
    }

    func testQuitStopsBeforeFailedSaveAndCancellationKeepsFinalTurn() throws {
        let run = try MeetingFixture()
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
        let run = try MeetingFixture()
        run.endOnStop = true
        run.windows.start()
        XCTAssertEqual(run.windows.prepareToQuit { _ in XCTFail("Unexpected deferred reply") }, .terminateNow)
        XCTAssertEqual(run.sent, ["start", "audio", "tail", "stop"])
        XCTAssertEqual(run.windows.history.first?.interrupted, false)
    }

    func testQuitRetriesBothEditorAndBackgroundNoteAfterDrain() throws {
        let run = try MeetingFixture()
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
        let run = try MeetingFixture()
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

/// A real SwiftUI destination and AppKit windows. Only the devices, helper and window ordering
/// are substituted in automated tests. Foreground mode is opt-in and confined to this test target.
@MainActor
private final class MeetingFixture: MeetingInput {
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
    let foreground: Bool
    var request: UUID?
    private let hosts = NSHashTable<NSView>.weakObjects()
    lazy var windows = MeetingWindows(
        files: MeetingFiles(home: home), input: self, defaults: nil,
        present: { [weak self] panel in
            if self?.foreground == true { return MeetingWindows.showWindow(panel) }
            if let host = panel.contentView as? NSHostingView<AnyView>, self?.hosts.contains(host) == false {
                self?.hosts.add(host)
                host.rootView = AnyView(host.rootView.environment(\.accessibilityEnabled, true))
            }
            self?.presented.append(panel)
        },
        showHub: { [weak self] in
            guard let self else { return }
            hubReturns += 1
            if foreground { main.makeKeyAndOrderFront(nil) }
        })

    init(home: URL? = nil, foreground: Bool = false) throws {
        self.home = home ?? FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        self.foreground = foreground
        _ = NSApplication.shared
        main = NSWindow(
            contentRect: NSRect(x: 20, y: 80, width: 1126, height: 760),
            styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false
        windows.confirmQuit = { .cancel }
        windows.load()
        let view = MeetingHub(windows: windows).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        main.contentView = host
        host.layoutSubtreeIfNeeded()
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
            if foreground || endOnStop {
                if let draft = windows.session?.note.turns.last, !draft.isFinal {
                    hear(draft.text, final: true, source: draft.source)
                }
                end()
            }
        default: XCTFail("Unexpected non-meeting command")
        }
    }

    func openMeetingAudio(_ session: MeetingSessionModel) {
        session.audioReady()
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
