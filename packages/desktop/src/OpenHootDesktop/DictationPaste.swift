import AppKit

/// Ordinary dictation follows the current keyboard focus. Voice Assistant never posts keys.
@MainActor
enum DictationPaste {
    static func send(
        _ text: String, board: NSPasteboard, sensitive: Bool,
        current: () -> CaptureOrigin, post: @MainActor () async -> Bool,
        wait: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        write: (NSPasteboard, NSPasteboardItem) -> Bool = { $0.writeObjects([$1]) }
    ) async -> TextInsertion.Outcome {
        guard !text.isEmpty, !Task.isCancelled else { return .copyFailed(concealed: true) }
        let previous = board.changeCount
        let saved = Clipboard.snapshot(from: board)
        // A promised format can be unavailable. Keep every readable format, but
        // never erase a clipboard item we cannot restore at all.
        guard saved.complete || (!saved.items.isEmpty && saved.items.allSatisfy({ !$0.isEmpty })),
            let item = TextPasteboard.concealedItem(text), board.changeCount == previous, !Task.isCancelled
        else { return .copyFailed(concealed: true) }
        let cleared = board.prepareForNewContents(with: .currentHostOnly)
        guard write(board, item) else {
            Clipboard.restore(saved.items, to: board, ifUnchangedSince: cleared, clearIfEmpty: true, localOnly: true)
            return .copyFailed(concealed: true)
        }
        let ours = board.changeCount
        func restore() {
            Clipboard.restore(saved.items, to: board, ifUnchangedSince: ours, clearIfEmpty: true, localOnly: true)
        }

        // Match Handy's default macOS paste timing. A clipboard manager reading
        // the text does not tell us whether the editor accepted the shortcut.
        await wait(.milliseconds(60))
        let destination = sensitive ? nil : current()
        guard board.changeCount == ours, !Task.isCancelled else {
            restore()
            return .copyFailed(concealed: true)
        }
        guard await post() else {
            if Task.isCancelled {
                restore()
                return .copyFailed(concealed: true)
            }
            return board.changeCount == ours ? .copiedPrivately : .copyFailed(concealed: true)
        }
        await wait(.milliseconds(60))
        let unchanged = board.changeCount == ours
        restore()

        // A private start always stays private. A missing or secure destination
        // also excludes this dictation from History, counts and diagnostics.
        let concealed = await destination?.privacy != .standard
        return unchanged ? .pasteSent(concealed: concealed) : .unconfirmedPaste(concealed: concealed)
    }
}
