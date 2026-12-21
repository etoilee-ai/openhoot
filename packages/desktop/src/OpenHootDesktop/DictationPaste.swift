import AppKit
import Carbon.HIToolbox

/// Ordinary dictation follows the current keyboard focus. Voice Assistant never posts keys.
@MainActor
enum DictationPaste {
    enum Destination: Sendable {
        case editor, privatePaste, manualCopy
    }

    /// A browser can dispatch paste to page scripts when no editor has focus.
    /// Native and Electron apps can instead own editors invisible to Accessibility.
    static func destination() async -> Destination {
        for _ in 0..<2 {
            guard let app = NSWorkspace.shared.frontmostApplication else { return .manualCopy }
            let pid = app.processIdentifier
            let bundle = app.bundleURL.flatMap { Bundle(url: $0) }
            let browser = handlesWebLinks(bundle?.object(forInfoDictionaryKey: "CFBundleURLTypes"))
            let result = await Task.detached { inspect(pid, browser: browser) }.value
            // A switch during the lookup needs a fresh decision for the new app.
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { continue }
            if result == .editor && IsSecureEventInputEnabled() { return .privatePaste }
            return result
        }
        return .manualCopy
    }

    static func handlesWebLinks(_ types: Any?) -> Bool {
        guard let types = types as? [[String: Any]] else { return false }
        return types.contains { item in
            let schemes = item["CFBundleURLSchemes"] as? [String] ?? []
            return schemes.contains { ["http", "https"].contains($0.lowercased()) }
        }
    }

    private nonisolated static func inspect(_ pid: pid_t, browser: Bool) -> Destination {
        // Query focus by itself. Some apps return an error for the same attribute
        // in a batch, even while a text area is focused.
        guard
            let field = TextInsertion.focusedElement(owner: AXUIElementCreateApplication(pid), pid: pid, timeout: 0.03)
        else { return browser ? .manualCopy : .privatePaste }
        func value(_ name: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(field, name as CFString, &result) == .success else { return nil }
            return result
        }
        return destination(
            browser: browser, role: value(kAXRoleAttribute) as? String,
            enabled: value(kAXEnabledAttribute) as? Bool, privacy: TextInsertion.inspect(field).privacy,
            editable: value("AXEditable") as? Bool == true || value("AXEditableAncestor") != nil
                || field.isAttributeSettable(kAXSelectedTextAttribute))
    }

    nonisolated static func destination(
        browser: Bool, role: String?, enabled: Bool?, privacy: FieldPrivacy, editable: @autoclosure () -> Bool
    ) -> Destination {
        let textRoles = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
        guard let role, role != kAXUnknownRole, role != "AXWebArea", !role.isEmpty, enabled != false,
            textRoles.contains(role) || editable()
        else { return browser ? .manualCopy : .privatePaste }
        return privacy == .standard ? .editor : .privatePaste
    }

    static func send(
        _ text: String, board: NSPasteboard, sensitive: Bool,
        current: @MainActor () async -> Destination, post: @MainActor () async -> Bool,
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
        let destination = await current()
        guard board.changeCount == ours, !Task.isCancelled else {
            restore()
            return .copyFailed(concealed: true)
        }
        guard destination != .manualCopy else { return .copiedPrivately }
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
        let concealed = sensitive || destination != .editor
        return unchanged ? .pasteSent(concealed: concealed) : .unconfirmedPaste(concealed: concealed)
    }
}
