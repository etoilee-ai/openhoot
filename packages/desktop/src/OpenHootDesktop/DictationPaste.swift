import AppKit
import Carbon.HIToolbox

/// Ordinary dictation only. The receiving app routes ⌘V to its current editor, which may
/// change after the last focus check. A Voice Assistant reply must never use this path.
@MainActor
enum DictationPaste {
    enum Check {
        case destination
        case beforePosting
    }

    /// Chrome and Electron can expose an editor without making AXSelectedText writable.
    /// A page alone can also read paste events, so require evidence of a text destination.
    nonisolated static func acceptsText(_ element: AXUIElement) -> Bool {
        func value(_ name: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
            return result
        }
        return acceptsText(
            role: value(kAXRoleAttribute) as? String, enabled: value(kAXEnabledAttribute) as? Bool,
            editable: value("AXEditable") as? Bool == true || value("AXEditableAncestor") != nil
                || element.isAttributeSettable(kAXSelectedTextAttribute))
    }

    nonisolated static func acceptsText(role: String?, enabled: Bool?, editable: @autoclosure () -> Bool) -> Bool {
        guard let role, !role.isEmpty, role != kAXUnknownRole, role != "AXWebArea", enabled != false else {
            return false
        }
        return [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"].contains(role) || editable()
    }

    static func send(
        _ text: String, to pid: pid_t, app: String, board: NSPasteboard, ifStill previous: Int,
        privateOrigin: Bool, active: () -> Bool, verified: (Check) async -> Bool,
        post: (pid_t) -> Bool = { postPaste(to: $0) },
        timing: PasteRead.Timing = .standard, restoreDelay: Duration = .milliseconds(250),
        answers: @escaping @Sendable (pid_t) async -> Bool = PasteRead.answers
    ) async -> TextInsertion.Outcome {
        func sameDestination(_ check: Check = .destination) async -> Bool {
            guard active(), await verified(check) else { return false }
            return active() && !Task.isCancelled
        }
        func current(_ count: Int, check: Check = .destination) async -> Bool {
            guard board.changeCount == count, await sameDestination(check) else { return false }
            return board.changeCount == count
        }
        func fallback(_ count: Int) -> TextInsertion.Outcome {
            guard board.changeCount == count else { return .copyFailed(concealed: true) }
            return TextInsertion.copy(text, to: board, concealed: true)
        }
        guard !text.isEmpty, pid > 0, await current(previous) else { return fallback(previous) }

        // Reading a promised item can take time. Recheck both focus and clipboard ownership.
        let saved = Clipboard.snapshot(from: board)
        guard saved.complete else {
            // Private dictation has no History entry. Preserve its manual copy when
            // we cannot safely borrow and restore every representation.
            return privateOrigin ? fallback(previous) : .copyFailed(concealed: true)
        }
        guard await current(previous) else { return fallback(previous) }
        let read = PasteRead(text: text)
        guard read.write(to: board), let posted = read.changeCount else {
            return fallback(read.changeCount ?? previous)
        }
        guard await current(posted, check: .beforePosting), read.beginPosting(), post(pid) else {
            return fallback(posted)
        }

        let verdict = await read.verdict(timing: timing) { await answers(pid) }
        switch verdict {
        case .notRead, .notResponding:
            guard board.changeCount == posted else {
                // A newer copy prevents a fallback. It tells us nothing about the field's privacy.
                return .unconfirmedPaste(concealed: !(await sameDestination()))
            }
            return fallback(posted)
        case .read:
            // Keep this delivery open until restoration so a second dictation cannot borrow
            // the temporary item as its own clipboard snapshot.
            try? await Task.sleep(for: restoreDelay)
            Clipboard.restore(saved.items, to: board, ifUnchangedSince: posted, clearIfEmpty: true, localOnly: true)
            guard await sameDestination() else { return .unconfirmedPaste(concealed: true) }
            return .inserted(app: app)
        }
    }

    // A focus change between key-down and key-up must not redirect either event.
    static func postPaste(
        to pid: pid_t, send: (CGEvent, pid_t) -> Void = { $0.postToPid($1) }
    ) -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(kVK_ANSI_V)
        guard pid > 0,
            let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = .maskCommand
            send(event, pid)
        }
        return true
    }
}
