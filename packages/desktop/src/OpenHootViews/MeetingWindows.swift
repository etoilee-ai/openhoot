import AppKit
import Observation
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The Note owns its own delegate and lives independently of the selected main page.
@MainActor @Observable
package final class MeetingWindows: NSObject, NSWindowDelegate, NSMenuItemValidation {
    enum QuitDecision { case retry, cancel, discard }

    package let summaries: MeetingSummaries
    let folders: MeetingFolders
    var list = MeetingListState()
    private var detachedList: MeetingListState?
    private let files: MeetingFiles
    private unowned let input: any MeetingInput
    private let showHub: () -> Void
    private let present: @MainActor (NSWindow) -> Void
    private let defaults: UserDefaults?
    private let frameKey = "openhoot.meetings.noteFrame"
    private(set) var noteWindow: NSWindow?
    private(set) var pill: NSPanel?
    private(set) var editor: MeetingSessionModel?
    private(set) var inline: MeetingSessionModel?
    // Detaching a saved note reuses the same window. Keep the recording's hosting view so that
    // returning also restores the reader's scroll position and any open search.
    private var background: (session: MeetingSessionModel, content: NSView)?
    package var session: MeetingSessionModel? { background?.session ?? editor }
    @ObservationIgnored var onRecordingStart: ((String?) -> Void)?
    @ObservationIgnored var onRecordingStop: (() -> Void)?
    @ObservationIgnored private var afterDrain: ((Bool) -> Void)?
    @ObservationIgnored var hideNote: @MainActor (NSWindow) -> Void = { $0.orderOut(nil) }
    @ObservationIgnored var confirmQuit: @MainActor () -> QuitDecision = MeetingWindows.confirmSaveFailure
    @ObservationIgnored var confirmDeletion: @MainActor (MeetingNote) -> Bool = MeetingWindows.confirmDelete
    @ObservationIgnored var reportDeletionFailure: @MainActor () -> Void = MeetingWindows.deletionFailed
    private(set) var history: [MeetingNote] = []
    private var unreadable = false
    private(set) var actionFailed = false
    var readError: Bool { unreadable || actionFailed }
    private var loaded = false

    package init(
        files: MeetingFiles, input: any MeetingInput, defaults: UserDefaults? = .standard,
        present: @escaping @MainActor (NSWindow) -> Void = MeetingWindows.showWindow, showHub: @escaping () -> Void
    ) {
        self.summaries = MeetingSummaries(input: input)
        folders = MeetingFolders(files: files)
        self.files = files
        self.input = input
        self.defaults = defaults
        self.present = present
        self.showHub = showHub
        super.init()
    }

    package static func showWindow(_ window: NSWindow) {
        if window is NSPanel {
            window.orderFrontRegardless()
        } else {
            NSApp.activate()
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
    }

    func load() {
        guard !loaded else { return }
        do {
            let result = try files.load(MeetingNote.self)
            history = result.notes.sorted { $0.startedAt > $1.startedAt }
            unreadable = result.unreadable
            folders.load(validNoteIDs: readError ? nil : Set(history.map(\.id)))
            loaded = true
        } catch { unreadable = true }
    }

    var canStartNewMeeting: Bool {
        background == nil && session?.isLive != true && session?.phase != .blocked
    }

    func start() { start(disclosing: summaries.agent) }

    func start(disclosing agent: ExecutorsSnapshot.ID?, owner: String? = nil) {
        if !canStartNewMeeting {
            reopen()
        } else {
            load()
            open(MeetingNote(), recording: true, disclosedAgent: agent, owner: owner)
        }
    }

    // A closed note can be refreshed. Never rebase an editor or a pending summary on another writer's changes.
    private func refreshSavedNote(_ id: UUID) -> MeetingNote? {
        guard !summaries.deleted.contains(id), let current = try? files.load(MeetingNote.self, id: id) else {
            actionFailed = true
            return nil
        }
        let index = history.firstIndex { $0.id == id }
        let cached = index.map { history[$0] }
        if cached != current {
            guard openSession(id) == nil else {
                actionFailed = true
                return nil
            }
            if let index {
                history[index] = current
            } else {
                // A link can name a note created after the library was loaded.
                let position = history.firstIndex { $0.startedAt < current.startedAt } ?? history.endIndex
                history.insert(current, at: position)
            }
        }
        actionFailed = false
        return current
    }

    // One session moves between the main page and Note. A different live Note can stay open.
    @discardableResult
    func openInline(_ note: MeetingNote) -> Bool {
        openInline(id: note.id)
    }

    private func openInline(id: UUID) -> Bool {
        guard let note = refreshSavedNote(id) else { return false }
        if inline?.noteID == id { return true }
        // Retry must stay with the independent recording window, which receives audio callbacks.
        if let open = openSession(id), open.phase != .ended {
            if open.phase == .blocked { review(note) }
            return false
        }
        guard inline?.flush() != false else { return false }
        let next = model(for: note)
        if next === editor { releaseEditor() }
        if next === background?.session { background = nil }
        if next.note.summary?.isEmpty == false { next.tab = .summary }
        inline = next
        return true
    }

    @discardableResult
    package func openLink(_ url: URL) -> Bool {
        guard let id = MeetingLink.noteID(from: url) else { return false }
        load()
        guard (openSession(id)?.phase ?? .ended) == .ended, openInline(id: id) else { return false }
        showHub()
        return true
    }

    func closeInline() {
        if inline?.flush() != false { inline = nil }
    }

    func detach() {
        if let inline { review(inline.note) }
    }

    func review(_ note: MeetingNote) {
        guard !summaries.deleted.contains(note.id) else { return }
        if history.contains(where: { $0.id == note.id }), refreshSavedNote(note.id) == nil { return }
        if note.id == editor?.note.id {
            showEditor()
        } else if note.id == session?.note.id {
            reopen()
        } else {
            open(note, recording: false)
        }
    }

    private func openSession(_ id: UUID) -> MeetingSessionModel? {
        if let inline, inline.noteID == id { return inline }
        if let editor, editor.noteID == id { return editor }
        // The background editor can still own the only copy of a failed final save.
        if let background, background.session.noteID == id { return background.session }
        return summaries.pending(id)
    }

    func current(_ note: MeetingNote) -> MeetingNote {
        openSession(note.id)?.note ?? note
    }

    func generate(_ note: MeetingNote, replaceEdits: Bool) {
        // A confirmation to replace a summary only applies to the version the user reviewed.
        guard !summaries.deleted.contains(note.id) else { return }
        let session = model(for: note)
        guard !replaceEdits || session.note == note else {
            actionFailed = true
            return
        }
        summaries.generate(session, replaceEdits: replaceEdits)
        actionFailed = session.savedCopyChanged
    }

    private func model(for saved: MeetingNote) -> MeetingSessionModel {
        if let session = openSession(saved.id) { return session }
        // Each editor must compare against its own last successful write, even after history refreshes.
        var stored = history.first(where: { $0.id == saved.id })
        let note = stored ?? saved
        let editor = MeetingSessionModel(note: note, input: input, summaries: summaries, hasSavedCopy: stored != nil) {
            [weak self, files] value in
            try files.save(value, replacing: stored)
            stored = value
            guard let self else { return }
            if let index = history.firstIndex(where: { $0.id == value.id }) {
                history[index] = value
            } else {
                history.insert(value, at: 0)
            }
        }
        editor.validateSavedCopy = { [files] in
            guard let stored else { return false }
            return (try? files.load(MeetingNote.self, id: stored.id)) == stored
        }
        if stored == nil {
            editor.removeCheckpoint = { [weak self, weak editor, files] in
                guard let checkpoint = stored else { return }
                try files.delete(checkpoint)
                stored = nil
                self?.history.removeAll { $0.id == checkpoint.id }
                // An interrupted editor can still be saved by adding thoughts to it.
                if editor?.note.interrupted == false { self?.folders.forgetNote(checkpoint.id) }
            }
        }
        if note.summary?.isEmpty == false { editor.tab = .summary }
        editor.onFinish = { [weak self, weak editor] in
            guard let self, let editor else { return }
            hidePill()
            if self.editor === editor, editor.phase == .ended, editor.problem == nil, !editor.hasSavedCopy {
                releaseEditor()
            }
            if background?.session.flush() != false { background = nil }
            if let reply = afterDrain {
                afterDrain = nil
                reply(canQuit())
            }
        }
        return editor
    }

    private func open(
        _ note: MeetingNote, recording: Bool, disclosedAgent: ExecutorsSnapshot.ID? = nil, owner: String? = nil
    ) {
        guard editor?.flush() != false else {
            // Opening history must not reveal a different note whose final save is still failing.
            if recording { showEditor() }
            return
        }
        if let editor, editor.isLive, let content = noteWindow?.contentView {
            background = (editor, content)
        }
        let editor = model(for: note)
        detachedList = recording ? nil : list
        if editor === inline { inline = nil }
        self.editor = editor
        let window = noteWindow ?? makeWindow()
        noteWindow = window
        let view = MeetingNoteView(
            session: editor, folders: folders,
            delete: { [weak self] note in self?.requestDelete(note) },
            back: { [weak self] in self?.back() })
        let host = NSHostingView(rootView: AnyView(view))
        host.sizingOptions = []
        window.contentView = host
        showEditor()
        if recording {
            // Keep the source with this editor through a blocked start and explicit retry.
            editor.onRecordingStart = { [weak self] in self?.onRecordingStart?(owner) }
            editor.onRecordingStop = { [weak self] in self?.onRecordingStop?() }
            editor.begin(disclosing: disclosedAgent)
        }
    }

    private func releaseEditor() {
        // The detached Note may be shared. Hide it while it still contains the outgoing note.
        if let noteWindow { hideNote(noteWindow) }
        editor = background?.session
        noteWindow?.contentView = background?.content
        background = nil
        detachedList = nil
        showPill()
    }

    @discardableResult
    func requestDelete(_ note: MeetingNote) -> Bool {
        let id = note.id
        guard let stored = history.first(where: { $0.id == id }), openSession(id)?.isLive != true,
            confirmDeletion(current(stored)), openSession(id)?.isLive != true
        else { return false }
        // Keep all pending edits and generation alive until the file is actually gone.
        do { try files.delete(stored) } catch {
            reportDeletionFailure()
            return false
        }
        openSession(id)?.discardEdits()
        summaries.discard(id)
        history.removeAll { $0.id == id }
        folders.forgetNote(id)
        if inline?.note.id == id { inline = nil }
        if background?.session.note.id == id { background = nil }
        if editor?.note.id == id { releaseEditor() }
        return true
    }

    private static func confirmDelete(_ note: MeetingNote) -> Bool {
        let alert = NSAlert()
        let title = String(note.displayTitle.prefix(100))
        alert.messageText = L10n.text("删除「\(title)」？", "Delete “\(title)”?")
        alert.informativeText = L10n.text(
            "这会永久删除这台 Mac 上的笔记、转写和摘要，无法撤销。",
            "This permanently deletes the note, transcript and summary on this Mac. You can’t undo this.")
        alert.addButton(withTitle: L10n.text("取消", "Cancel")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L10n.text("删除", "Delete")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    private static func deletionFailed() {
        let alert = NSAlert()
        alert.messageText = L10n.text("无法删除笔记", "Couldn’t delete the note")
        alert.informativeText = L10n.text("请检查笔记文件和访问权限。", "Check the note file and its permissions.")
        alert.runModal()
    }

    package func menuItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: L10n.text("打开会议笔记", "Open meeting note"), action: #selector(reopen), keyEquivalent: "")
        item.target = self
        return item
    }

    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { session != nil }

    @objc private func reopen() {
        if let background, editor?.flush() != false {
            editor = background.session
            noteWindow?.contentView = background.content
            self.background = nil
            detachedList = nil
        }
        showEditor()
    }

    package func prepareToQuit(_ reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        guard afterDrain == nil else { return .terminateLater }
        summaries.cancelAll()
        if let session, session.isLive {
            session.stop()
            // Stop can finish synchronously. AppKit only expects a reply after terminateLater.
            if session.isLive {
                afterDrain = reply
                return .terminateLater
            }
        }
        return canQuit() ? .terminateNow : .terminateCancel
    }

    private func canQuit() -> Bool {
        while true {
            let editorSaved = editor?.flush() != false
            let backgroundSaved = background?.session.flush() != false
            let inlineSaved = inline?.flush() != false
            if editorSaved && backgroundSaved && inlineSaved { return true }
            switch confirmQuit() {
            case .retry: continue
            case .discard: return true
            case .cancel:
                if !inlineSaved { showHub() } else if editorSaved { reopen() } else { showEditor() }
                return false
            }
        }
    }

    private static func confirmSaveFailure() -> QuitDecision {
        let alert = NSAlert()
        alert.messageText = L10n.text("无法保存会议笔记", "Couldn’t save meeting notes")
        alert.informativeText = L10n.text(
            "请检查磁盘空间和权限后重试。若放弃更改并退出，所有未保存的修改和转写内容都会丢失。",
            "Check disk space and permissions, then retry. If you quit now, you’ll lose unsaved edits and transcripts.")
        alert.addButton(withTitle: L10n.text("重试保存", "Retry Save"))
        alert.addButton(withTitle: L10n.text("取消", "Cancel")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L10n.text("放弃更改并退出", "Discard Changes and Quit")).hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .retry
        case .alertThirdButtonReturn: return .discard
        default: return .cancel
        }
    }

    private func showEditor() {
        guard let window = noteWindow else { return }
        if background == nil { hidePill() } else { showPill() }
        // The main workspace forces Aqua. The detached editor follows the Mac.
        if let defaults {
            let dark = defaults.string(forKey: "AppleInterfaceStyle") == "Dark"
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        }
        if let screen = window.screen ?? NSScreen.main, !window.styleMask.contains(.fullScreen) {
            let frame = Self.placement(saved: window.frame, in: screen.visibleFrame)
            if window.frame != frame { window.setFrame(frame, display: false) }
        }
        present(window)
    }

    private func back() {
        guard editor?.flush() != false else { return }
        closeInline()
        if let detachedList, inline == nil { list = detachedList }
        if editor?.phase == .blocked {
            releaseEditor()
        } else {
            noteWindow?.orderOut(nil)
            showPill()
        }
        showHub()
    }

    static func placement(saved: NSRect?, in screen: NSRect) -> NSRect {
        let width = min(screen.width, max(360, saved?.width ?? 518))
        let height = min(screen.height, max(440, saved?.height ?? min(1080, screen.height - 24)))
        let x = saved?.minX ?? screen.maxX - width - 12
        let y = saved?.maxY ?? screen.maxY - 12
        return NSRect(
            x: max(screen.minX, min(x, screen.maxX - width)),
            y: min(screen.maxY, max(y, screen.minY + height)) - height,
            width: width, height: height)
    }

    private func makeWindow() -> NSWindow {
        let saved = defaults?.string(forKey: frameKey).map(NSRectFromString)
        let screen = NSScreen.screens.first { saved?.intersects($0.visibleFrame) == true } ?? NSScreen.main
        let frame = Self.placement(
            saved: saved, in: screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1040, height: 768))
        let window = NSWindow(
            contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.identifier = .init("openhoot-meeting-note")
        window.title = L10n.text("会议笔记", "Meeting note")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 440)
        window.delegate = self
        window.setFrame(frame, display: false)
        positionButtons(window)
        return window
    }

    private func positionButtons(_ window: NSWindow) {
        for (index, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let button = window.standardWindowButton(kind), let parent = button.superview else { continue }
            button.setFrameOrigin(
                NSPoint(x: 17 + 20 * CGFloat(index), y: parent.bounds.height - 27 - button.frame.height / 2))
        }
    }

    package func windowDidMove(_ notification: Notification) { rememberFrame() }
    package func windowDidResize(_ notification: Notification) {
        guard let window = noteWindow else { return }
        positionButtons(window)
        rememberFrame()
    }

    private func rememberFrame() {
        guard let window = noteWindow, !window.styleMask.contains(.fullScreen), !window.isMiniaturized else { return }
        defaults?.set(NSStringFromRect(window.frame), forKey: frameKey)
    }

    package func windowDidBecomeKey(_ notification: Notification) {
        noteWindow?.level = .floating
        if background == nil { hidePill() }
    }

    package func windowDidResignKey(_ notification: Notification) {
        noteWindow?.level = .normal
        showPill()
    }

    package func windowDidMiniaturize(_ notification: Notification) { showPill() }

    package func windowWillClose(_ notification: Notification) {
        if let editor, editor.flush(), !editor.isLive {
            releaseEditor()
        } else {
            showPill()
        }
    }

    private func hidePill() {
        pill?.orderOut(nil)
        pill = nil
    }

    private func showPill() {
        guard pill == nil, let session, session.isLive, let noteWindow else { return }
        let bounds = (noteWindow.screen ?? NSScreen.main)?.visibleFrame ?? noteWindow.frame
        let panel = NSPanel(
            contentRect: NSRect(x: bounds.maxX - 186, y: bounds.minY + 18, width: 168, height: 42),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isExcludedFromWindowsMenu = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(
            rootView: AnyView(MeetingPill(session: session) { [weak self] in self?.reopen() }))
        pill = panel
        present(panel)
    }
}

private struct MeetingPill: View {
    let session: MeetingSessionModel
    let reopen: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: reopen) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform").foregroundStyle(.mint)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(session.elapsed(at: context.date)).monospacedDigit()
                    }
                    Image(systemName: "arrow.up.right.square")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }
            .accessibilityIdentifier("meeting-reopen")
            .help(L10n.text("打开会议笔记", "Open meeting note"))
            Divider().frame(height: 20)
            Button(action: session.stop) {
                Image(systemName: "stop.fill").foregroundStyle(.red).frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .help(L10n.text("停止录音", "Stop recording")).disabled(session.phase == .stopping)
            .accessibilityIdentifier("meeting-pill-stop")
        }
        .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
        .padding(.horizontal, 4).background(.black.opacity(0.88), in: Capsule())
    }
}
