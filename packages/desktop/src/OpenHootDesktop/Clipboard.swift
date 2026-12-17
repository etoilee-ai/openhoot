import AppKit
import Carbon.HIToolbox

/// The general pasteboard, borrowed for one paste or copy and handed back: what the person had on it
/// returns unless something newer replaced it meanwhile.
@MainActor
enum Clipboard {
    /// How long pasted content stays on the clipboard. The focused app reads it when it handles ⌘V,
    /// normally within a few milliseconds.
    nonisolated static let restoreDelay = Duration.milliseconds(600)

    typealias Items = [[(NSPasteboard.PasteboardType, Data)]]

    static func contents() -> (text: String?, html: String?) {
        (NSPasteboard.general.string(forType: .string), NSPasteboard.general.string(forType: .html))
    }

    static func put(_ text: String, html: String? = nil) {
        let board = NSPasteboard.general
        board.clearContents()
        guard let html else {
            board.setString(text, forType: .string)
            return
        }
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setString(html, forType: .html)
        board.writeObjects([item])
    }

    /// Pastes into the focused app with ⌘V. The person's clipboard returns after `restoreDelay`.
    static func paste(_ text: String, html: String? = nil) {
        let saved = snapshot(from: .general).items
        put(text, html: html)
        let ours = NSPasteboard.general.changeCount
        post(command: kVK_ANSI_V)
        Task { @MainActor in
            try? await Task.sleep(for: restoreDelay)
            restore(saved, ifUnchangedSince: ours, clearIfEmpty: false)
        }
    }

    /// Copies the focused app's selection with ⌘C and returns the clipboard to the person at once.
    /// Nil when the app put nothing on the clipboard within `timeout`.
    static func copySelection(
        timeout: Duration = .seconds(1), check: @MainActor @Sendable () throws -> Void
    ) async throws -> (
        text: String?, html: String?
    )? {
        let board = NSPasteboard.general
        let saved = snapshot(from: .general).items
        let before = board.changeCount
        try check()
        post(command: kVK_ANSI_C)
        let deadline = ContinuousClock.now + timeout
        while board.changeCount == before, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            try check()
        }
        guard board.changeCount != before else { return nil }
        // Some apps clear the clipboard and then write it in a second step.
        try await Task.sleep(for: .milliseconds(60))
        try check()
        let copied = (text: board.string(forType: .string), html: board.string(forType: .html))
        restore(saved, ifUnchangedSince: board.changeCount, clearIfEmpty: true)
        return copied
    }

    /// Dictation can decline to borrow the clipboard if a promised representation is unavailable.
    static func snapshot(from board: NSPasteboard) -> (items: Items, complete: Bool) {
        guard let items = board.pasteboardItems else { return ([], board.types?.isEmpty != false) }
        var complete = true
        let saved: Items = items.map { item in
            let types = item.types
            let data = types.compactMap { type in item.data(forType: type).map { (type, $0) } }
            if data.count != types.count || data.isEmpty { complete = false }
            return data
        }
        return (saved, complete)
    }

    static func restore(
        _ saved: Items, to board: NSPasteboard = .general, ifUnchangedSince changeCount: Int,
        clearIfEmpty: Bool, localOnly: Bool = false
    ) {
        guard board.changeCount == changeCount else { return }
        guard !saved.isEmpty else {
            if clearIfEmpty { board.clearContents() }
            return
        }
        if localOnly {
            _ = board.prepareForNewContents(with: .currentHostOnly)
        } else {
            board.clearContents()
        }
        board.writeObjects(
            saved.map { pairs in
                let item = NSPasteboardItem()
                for (type, data) in pairs { item.setData(data, forType: type) }
                return item
            })
    }

    private static func post(command key: Int) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(
                keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: down)
            // A synthetic Command on key-up latches in the combined session.
            // Preserve physical modifiers, as KeyChord.post does for shortcuts.
            event?.flags = down ? .maskCommand : CGEventSource.flagsState(.hidSystemState)
            // Keep copy and paste on the same session path as KeyChord.
            event?.post(tap: .cgSessionEventTap)
        }
    }
}
