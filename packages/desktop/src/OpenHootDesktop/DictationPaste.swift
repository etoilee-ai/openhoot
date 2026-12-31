import AppKit
import Carbon.HIToolbox

/// Both delivery paths stage one private paste and restore the clipboard only after verification.
@MainActor
enum DictationPaste {
    enum Destination: Sendable {
        case editor, privatePaste, manualCopy
    }

    enum Replacement: Equatable, Sendable { case sent, stale, unsupported }

    /// Drafts and corrections borrow the pasteboard only if every format can be restored.
    /// Never retarget the paste or leave the replacement as a manual clipboard copy.
    static func replace(
        _ text: String, board: NSPasteboard = .general, verified: @MainActor () async -> Bool,
        post: @MainActor () async -> Bool
    ) async -> Replacement {
        guard !Task.isCancelled else { return .stale }
        let previous = board.changeCount
        let saved = Clipboard.snapshot(from: board)
        guard saved.complete, let item = TextPasteboard.concealedItem(text) else { return .unsupported }
        guard !Task.isCancelled, board.changeCount == previous else { return .stale }
        var ours = board.prepareForNewContents(with: .currentHostOnly)
        defer {
            Clipboard.restore(saved.items, to: board, ifUnchangedSince: ours, clearIfEmpty: true, localOnly: true)
        }
        guard board.writeObjects([item]) else { return .unsupported }
        ours = board.changeCount
        guard await verified(), board.changeCount == ours, !Task.isCancelled else { return .stale }
        return await post() ? .sent : .unsupported
    }

    /// A browser can dispatch paste to page scripts when no editor has focus.
    /// Native and Electron apps can instead own editors invisible to Accessibility.
    static func destination(_ check: PasteVerification, sensitive: Bool) async -> (Destination, NSRunningApplication?) {
        for _ in 0..<2 {
            guard let app = NSWorkspace.shared.frontmostApplication else { break }
            let pid = app.processIdentifier
            let bundle = app.bundleURL.flatMap { Bundle(url: $0) }
            let browser = handlesWebLinks(bundle?.object(forInfoDictionaryKey: "CFBundleURLTypes"))
            let result = await check.inspect(pid, browser: browser, sensitive: sensitive)
            // A switch during the lookup needs a fresh decision for the new app.
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { continue }
            if result == .editor && IsSecureEventInputEnabled() { return (.privatePaste, nil) }
            return (result, result == .editor && !sensitive ? app : nil)
        }
        return (.manualCopy, nil)
    }

    static func handlesWebLinks(_ types: Any?) -> Bool {
        guard let types = types as? [[String: Any]] else { return false }
        return types.contains { item in
            let schemes = item["CFBundleURLSchemes"] as? [String] ?? []
            return schemes.contains { ["http", "https"].contains($0.lowercased()) }
        }
    }

    nonisolated static func destination(
        browser: Bool, role: String?, enabled: Bool?, privacy: FieldPrivacy, editable: @autoclosure () -> Bool
    ) -> Destination {
        let textRoles = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
        guard let role, role != kAXUnknownRole, role != "AXWebArea", !role.isEmpty, enabled != false,
            (!browser && textRoles.contains(role)) || editable()
        else { return browser ? .manualCopy : .privatePaste }
        return privacy == .standard ? .editor : .privatePaste
    }

    static func send(
        _ text: String, board: NSPasteboard, sensitive: Bool, review: PasteVerification? = nil,
        stillCurrent: (@MainActor () async -> Bool)? = nil,
        beforePost: @MainActor () -> Void = {}
    ) async -> (outcome: TextInsertion.Outcome, bundleID: String?) {
        let check = review ?? PasteVerification()
        let change = PasteChange()
        defer { change.stop() }
        var editor: NSRunningApplication?
        var bundleID: String?
        let outcome = await send(
            text, board: board, sensitive: sensitive,
            current: {
                let (result, app) = await destination(check, sensitive: sensitive)
                editor = app
                if result == .editor, !sensitive, let pid = await review?.needsChangeSignal(for: text) {
                    change.start(pid)
                }
                return result
            },
            post: PasteShortcut.send, confirmed: { await check.confirmed(text, valueChanged: change.received) },
            confirmForReview: review != nil, stillCurrent: stillCurrent,
            beforePost: {
                beforePost()
                // Focus can change during review setup or as soon as the shortcut is posted.
                if let editor, PasteVerification.frontmost(editor.processIdentifier) {
                    bundleID = editor.bundleIdentifier
                }
            })
        return (outcome, outcome == .pasteSent(concealed: false) ? bundleID : nil)
    }

    /// A spoken reply cannot follow a focus change or use dictation's private paste into
    /// an unidentified control. Only send the chord to the process captured at the first press.
    static func sendTask(
        _ text: String, board: NSPasteboard, field: TextInsertion.FocusedField,
        current: @MainActor (pid_t) async -> Destination, post: @MainActor (pid_t) async -> Bool,
        confirmed: @MainActor () async -> Bool
    ) async -> TextInsertion.Outcome {
        guard let pid = field.pid else { return TextInsertion.copy(text, to: board, concealed: true) }
        return await send(
            text, board: board, sensitive: false,
            current: {
                guard await field.stillCurrent(), await current(pid) == .editor, await field.stillCurrent()
                else { return .manualCopy }
                return .editor
            },
            post: { await post(pid) }, confirmed: confirmed, requireConfirmation: true)
    }

    /// Observe only the paste chord and its existing delivery wait. No field value
    /// is requested. The callback and teardown run on the same main run loop.
    private final class PasteChange {
        private var observer: AXObserver?
        private var field: AXUIElement?
        private(set) var received = false

        @MainActor func start(_ pid: pid_t) {
            guard PasteVerification.frontmost(pid),
                let field = TextInsertion.focusedElement(owner: AXUIElementCreateApplication(pid), pid: pid),
                TextInsertion.inspect(field).privacy == .standard
            else { return }
            var observer: AXObserver?
            let status = AXObserverCreate(
                pid,
                { _, target, _, context in
                    guard let context else { return }
                    let change = Unmanaged<PasteChange>.fromOpaque(context).takeUnretainedValue()
                    if change.field == target { change.received = true }
                }, &observer)
            guard status == .success, let observer,
                AXObserverAddNotification(
                    observer, field, kAXValueChangedNotification as CFString,
                    Unmanaged.passUnretained(self).toOpaque()) == .success
            else { return }
            self.observer = observer
            self.field = field
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }

        @MainActor func stop() {
            guard let observer, let field else { return }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            AXObserverRemoveNotification(observer, field, kAXValueChangedNotification as CFString)
            self.observer = nil
            self.field = nil
        }
    }

    static func send(
        _ text: String, board: NSPasteboard, sensitive: Bool,
        current: @MainActor () async -> Destination, post: @MainActor () async -> Bool,
        confirmed: @MainActor () async -> Bool = { false },
        confirmForReview: Bool = false, requireConfirmation: Bool = false,
        wait: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        write: (NSPasteboard, NSPasteboardItem) -> Bool = { $0.writeObjects([$1]) },
        stillCurrent: (@MainActor () async -> Bool)? = nil,
        beforePost: @MainActor () -> Void = {}
    ) async -> TextInsertion.Outcome {
        guard !text.isEmpty, !Task.isCancelled else { return .copyFailed(concealed: true) }
        let previous = board.changeCount
        let saved = Clipboard.snapshot(from: board)
        // We can still paste when the previous clipboard has an unavailable format.
        guard let item = TextPasteboard.concealedItem(text), board.changeCount == previous, !Task.isCancelled
        else { return .copyFailed(concealed: true) }
        let cleared = board.prepareForNewContents(with: .currentHostOnly)
        guard write(board, item) else {
            Clipboard.restore(saved.items, to: board, ifUnchangedSince: cleared, clearIfEmpty: true, localOnly: true)
            return .copyFailed(concealed: true)
        }
        let ours = board.changeCount
        func rollBackCancelledPaste() -> TextInsertion.Outcome {
            Clipboard.restore(saved.items, to: board, ifUnchangedSince: ours, clearIfEmpty: true, localOnly: true)
            return .copyFailed(concealed: true)
        }

        // Match Handy's default macOS paste timing. A clipboard manager reading
        // the text does not tell us whether the editor accepted the shortcut.
        await wait(.milliseconds(60))
        let destination = await current()
        // A delayed draft belongs to the field that authorized it, even if the
        // foreground app changed while the shortcut or AX lookup was pending.
        let matches = await stillCurrent?() ?? true
        guard board.changeCount == ours else { return .copyFailed(concealed: true) }
        guard !Task.isCancelled else { return rollBackCancelledPaste() }
        guard matches, destination != .manualCopy else { return .copiedPrivately }
        // Bind any keyboard review to the destination of this shortcut. Focus
        // can already have changed by the time the shortcut returns.
        beforePost()
        guard board.changeCount == ours, !Task.isCancelled else { return rollBackCancelledPaste() }
        guard await post() else {
            if Task.isCancelled { return rollBackCancelledPaste() }
            return board.changeCount == ours ? .copiedPrivately : .copyFailed(concealed: true)
        }
        await wait(.milliseconds(60))

        // A private start or destination rules out reading back any text.
        let concealed = sensitive || destination != .editor
        guard board.changeCount == ours else { return .unconfirmedPaste(concealed: concealed) }
        // Even with a partial snapshot, a task needs confirmation before it can enter History.
        let verify = !concealed && (saved.complete || confirmForReview || requireConfirmation)
        let verified = verify ? await confirmed() : false
        // Verification can take time. Preserve newer copies and never retry the shortcut.
        guard board.changeCount == ours else { return .unconfirmedPaste(concealed: concealed) }
        if requireConfirmation && !verified { return .unconfirmedPaste(concealed: concealed) }
        if saved.complete && verified {
            Clipboard.restore(saved.items, to: board, ifUnchangedSince: ours, clearIfEmpty: true, localOnly: true)
        }
        return .pasteSent(concealed: concealed)
    }
}
