import AppKit
import Carbon.HIToolbox
import OpenHootContracts

/// Some native toolkits expose a window and no editor reference. A recent
/// foreground click can bind one literal input to that same window. A read
/// alone, a predicted target or an old window number cannot authorize input.
@MainActor
struct SkydiveWindowTyping {
    let window: SkydiveLiveFrames.Window
    let clicked: ContinuousClock.Instant

    /// Carry only a single unconsumed click across the speech pause. The
    /// original deadline, human-input and window checks still apply at insert.
    struct Pause {
        let click: SkydiveWindowTyping
        let command: UUID
        let context: UUID
        let revision: UInt64

        func resume(_ previous: UUID?, context: UUID?, revision: UInt64) -> SkydiveWindowTyping? {
            guard previous == command, context == self.context, revision == self.revision else { return nil }
            return click
        }
    }

    /// A new instruction can own the same window and still retire this draft.
    struct Draft {
        let target: SkydiveWindowTyping
        let context: UUID
        let permit: SkydiveInputPermit

        // A custom editor can temporarily lose AX focus when a results panel
        // opens. Only the same non-editable AX host may bridge that gap.
        var host: SkydiveFocusContext.MenuWindow?

        func matches(
            context: UUID?, permit: SkydiveInputPermit, host: SkydiveFocusContext.MenuWindow? = nil
        ) -> Bool {
            guard let context, self.permit === permit, permit.allowsInput else { return false }
            return self.context == context || (self.host != nil && host == self.host)
        }
    }

    /// A failed attempt to select a different control must not leave the older
    /// click available for typing. Read-only checks can still inspect the editor.
    static func take(_ click: inout Self?, for action: SkydiveAction) -> Self? {
        guard !action.isObservation else { return nil }
        defer { click = nil }
        return action.target == "desktop_type" ? click : nil
    }

    static func acceptsClick(_ fields: [String: Any], in window: SkydiveLiveFrames.Window) -> Bool {
        (fields["button"] as? String ?? "left") == "left"
            && (fields["count"] as? Int ?? 1) == 1
            && (fields["modifiers"] == nil || (fields["modifiers"] as? [String])?.isEmpty == true)
            && (fields["xy"] != nil || fields["window_xy"] != nil)
            && SkydiveObservedPoints.insideWindow(window, fields: fields, front: { window })
    }

    func matches(_ id: String, front: SkydiveLiveFrames.Window?, now: ContinuousClock.Instant, idle: Double) -> Bool {
        let age = now - clicked
        return id == "w-\(window.id)" && front == window && age >= .zero && age < SkydiveObservedPoints.lifetime
            && idle >= age / .seconds(1)
    }

    func current(_ id: String) -> Bool {
        guard !Task.isCancelled, !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
            SkydiveLiveFrames.focusedWindowBounds(pid: window.pid) == window.bounds
        else { return false }
        return uninterrupted(id, front: SkydiveLiveFrames.front())
    }

    func uninterrupted(_ id: String, front: SkydiveLiveFrames.Window?) -> Bool {
        let events: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let idle = events.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
        return matches(id, front: front, now: .now, idle: idle)
    }

    /// A semantic value write can echo correctly without starting an edit.
    /// Use keystrokes for short literal inserts in the already focused control.
    static func literal(_ action: SkydiveAction, fields: [String: Any], editor: String?) -> String? {
        guard action.target == "desktop_type", action.planID == nil, action.frameID == nil,
            action.continuousID == nil, action.focusID == nil, fields.count == 2,
            let editor, fields["ref_id"] as? String == editor, let text = fields["text"] as? String,
            !text.isEmpty, text.utf16.count <= 256, text.rangeOfCharacter(from: .controlCharacters) == nil,
            text.allSatisfy({ $0.utf16.count <= 20 })
        else { return nil }
        return text
    }

    private static func events(for text: String) -> [(CGEvent, CGEvent)]? {
        guard let source = CGEventSource(stateID: .privateState), CGPreflightPostEventAccess() else { return nil }
        // Construct both halves before delivery. Never emulate a submit key,
        // modify the user's clipboard or redirect the release to a new app.
        var events = [(CGEvent, CGEvent)]()
        for character in text {
            let units = Array(String(character).utf16)
            guard units.count <= 20,
                let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            else { return nil }
            down.flags = []
            up.flags = []
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            events.append((down, up))
        }
        return events
    }

    static func typeLiteral(_ text: String, in window: SkydiveLiveFrames.Window, valid: () -> Bool) -> SkydiveOutcome {
        guard let events = events(for: text), !IsSecureEventInputEnabled(),
            CGEventSource.flagsState(.combinedSessionState)
                .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty,
            SkydiveWindowKey.canDispatch(window, followingInput: true)
                || SkydiveLiveFrames.keyboardWindow(pid: window.pid) == window, valid()
        else { return .retryableObservation("No text delivered. Editor or keyboard access changed.") }
        for (index, pair) in events.enumerated() {
            if index > 0, index.isMultiple(of: 16),
                !valid() || IsSecureEventInputEnabled()
                    || NSWorkspace.shared.frontmostApplication?.processIdentifier != window.pid
            {
                return .partialInput(confirmed: nil, requested: text.utf16.count)
            }
            pair.0.postToPid(window.pid)
            pair.1.postToPid(window.pid)
        }
        return .delivered("Text dispatched to focused editor in window w-\(window.id). Effect unverified.")
    }

    func insert(_ text: String, id: String, valid: () -> Bool) async -> SkydiveOutcome {
        guard valid(), !IsSecureEventInputEnabled(),
            let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == window.pid,
            let bundle = app.bundleIdentifier
        else {
            return .retryableObservation("No text delivered. The foreground click is no longer current.")
        }
        async let identity = SkydiveSurfaceIdentity.inspect(pid: window.pid, bundle: bundle)
        guard let events = Self.events(for: text) else {
            return .retryableObservation("No text delivered. Could not prepare keyboard events.")
        }
        guard await identity?.browser == false else {
            return .retryableObservation("No text delivered. Window typing requires a verified native app.")
        }
        guard valid(), app.isActive, !app.isTerminated,
            let focus = await SkydiveFocusContext.read(
                includeNearby: false, learning: false, watching: nil, checkWindow: true),
            focus.pid == window.pid, focus.bundle == bundle, !focus.secure, current(id), valid()
        else { return .retryableObservation("No text delivered. Focus or input authority changed before typing.") }
        guard
            let role = focus.focus?.split(separator: " ").first.map(String.init)
                ?? (focus.menuWindow != nil ? "window" : nil),
            ["text_field", "search_field", "window"].contains(role)
        else { return .retryableObservation("No text delivered. The focused control does not support window typing.") }
        for (index, pair) in events.enumerated() {
            if index > 0, index.isMultiple(of: 16) {
                await Task.yield()
                guard valid(), !IsSecureEventInputEnabled(), SkydiveLiveFrames.isFront(window),
                    let latest = await SkydiveFocusContext.read(
                        includeNearby: false, learning: false, watching: nil, checkWindow: true),
                    !latest.secure, focus.sameFocus(as: latest), valid(), SkydiveLiveFrames.isFront(window)
                else {
                    return .partialInput(confirmed: nil, requested: text.utf16.count)
                }
            }
            pair.0.postToPid(window.pid)
            pair.1.postToPid(window.pid)
        }
        return .delivered("Literal keyboard input dispatched to \(id). Effect unverified.")
    }
}
