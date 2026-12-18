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
    var position: CGPoint = .zero
    var beforeInsertion: SkydiveFrameChange?

    static func click(_ fields: [String: Any], in window: SkydiveLiveFrames.Window) -> CGPoint? {
        guard (fields["button"] as? String ?? "left") == "left",
            (fields["count"] as? Int ?? 1) == 1,
            fields["modifiers"] == nil || (fields["modifiers"] as? [String])?.isEmpty == true,
            SkydiveObservedPoints.insideWindow(window, fields: fields, front: { window })
        else { return nil }
        if let point = PointerGeometry.xy(fields["xy"]) {
            return CGPoint(x: point.x - window.bounds.minX, y: point.y - window.bounds.minY)
        }
        return PointerGeometry.xy(fields["window_xy"])
    }

    func contains(_ text: String, in visible: SkydiveWindowText, after: SkydiveFrameChange? = nil) -> Bool {
        guard visible.size == window.bounds.size, visible.overlay == nil, !text.isEmpty else { return false }
        // Identical text in a neighbouring column or a second nearby row
        // cannot establish which control is about to receive the key.
        var found = false
        for label in visible.labels where label.text.first == text.first {
            // Vision can segment one line into adjacent runs. Never infer
            // missing characters, cross lines or accept existing fragments.
            guard let line = Self.joined(text, from: label, in: visible) else { continue }
            let tolerance = max(16, label.rect.height)
            if label.text != text || !line.insetBy(dx: -tolerance, dy: -tolerance).contains(position) {
                // A click in an empty multiline field need not be at its text origin.
                // Require the exact line and changes across its width since insertion.
                let extent = min(96, tolerance * 5)
                let rect = line.offsetBy(dx: window.bounds.minX, dy: window.bounds.minY)
                guard let beforeInsertion, beforeInsertion.window == window, let after else { continue }
                if line.insetBy(dx: -extent, dy: -extent).contains(position) {
                    guard after.spansNewText(from: beforeInsertion, in: rect) else { continue }
                } else {
                    let click = CGPoint(x: position.x + window.bounds.minX, y: position.y + window.bounds.minY)
                    guard after.sharesEmptyRegion(from: beforeInsertion, line: rect, click: click) else { continue }
                }
            }
            guard !found else { return false }
            found = true
        }
        return found
    }

    private static func joined(
        _ text: String, from first: SkydiveWindowText.Label, in visible: SkydiveWindowText
    ) -> CGRect? {
        guard !first.text.isEmpty else { return nil }
        let peers = visible.labels.filter {
            $0.rect != first.rect && abs($0.rect.midY - first.rect.midY) < min(first.rect.height, $0.rect.height) / 3
        }.sorted { $0.rect.minX < $1.rect.minX }
        var word = first.text
        var box = first.rect
        for run in peers {
            let gap = min(first.rect.height, run.rect.height) / 2
            if run.rect.maxX < first.rect.minX - gap { continue }
            if run.rect.minX > box.maxX + gap { break }
            guard run.rect.minX >= box.maxX, !run.text.isEmpty else { return nil }
            // At a tight OCR run boundary only, Vision can pad either run
            // with a space. Never strip punctuation or spaces inside a run.
            if !text.hasPrefix(word + run.text), !text.contains(" ") {
                if word.last == " " { word.removeLast() }
                word += run.text.first == " " ? String(run.text.dropFirst()) : run.text
            } else {
                word += run.text
            }
            guard text.hasPrefix(word) else { return nil }
            box = box.union(run.rect)
        }
        return word == text ? box : nil
    }

    enum Verification {
        case matched, changed, unreadable, mismatch
    }

    /// A verification must use a new observation of the original editor.
    func verify(_ text: String, live: SkydiveLiveObserver, valid: () -> Bool) async -> Verification {
        let id = "w-\(window.id)"
        guard valid(), current(id), let layers = SkydiveWindowOverlay.current(in: window) else { return .changed }
        guard case .localText(let frame, let evidence?) = await live.screenshot(in: window, textOnly: true),
            frame.capturedAt > clicked
        else {
            return current(id) && valid() && SkydiveWindowOverlay.current(in: window) == layers ? .unreadable : .changed
        }
        let after = beforeInsertion == nil ? nil : await SkydiveLiveObserver.InputBaseline.measure(frame)
        guard current(id), valid(), SkydiveWindowOverlay.current(in: window) == layers else { return .changed }
        return contains(text, in: evidence, after: after) ? .matched : .mismatch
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
        let front = SkydiveLiveFrames.front()
        let events: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let idle = events.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
        return matches(id, front: front, now: .now, idle: idle)
    }

    func insert(_ text: String, id: String, valid: () -> Bool) async -> SkydiveOutcome {
        guard valid(), current(id) else {
            return .retryableObservation("No text delivered. The foreground click is no longer current.")
        }
        guard
            let info = await SkydiveFocusContext.read(
                includeNearby: false, learning: false, watching: nil, checkWindow: true),
            info.pid == window.pid, !info.secure, let bundle = info.bundle
        else { return .retryableObservation("No text delivered. Could not verify a nonsecure input destination.") }
        guard
            let role = info.focus?.split(separator: " ").first.map(String.init)
                ?? (info.menuWindow != nil ? "window" : nil),
            ["text_field", "search_field", "window"].contains(role)
        else { return .retryableObservation("No text delivered. The focused control does not support window typing.") }
        guard await SkydiveSurfaceIdentity.inspect(pid: window.pid, bundle: bundle)?.browser == false else {
            return .retryableObservation("No text delivered. Window typing requires a verified native app.")
        }
        guard let source = CGEventSource(stateID: .privateState), CGPreflightPostEventAccess() else {
            return .retryableObservation("No text delivered. System keyboard event access is unavailable.")
        }
        // Construct both halves before delivery. Never emulate a submit key,
        // modify the user's clipboard or redirect the release to a new app.
        var events = [(CGEvent, CGEvent)]()
        for character in text {
            let units = Array(String(character).utf16)
            guard units.count <= 20,
                let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            else { return .retryableObservation("No text delivered. Could not encode the keyboard events.") }
            down.flags = []
            up.flags = []
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            events.append((down, up))
        }
        guard
            let focus = await SkydiveFocusContext.read(
                includeNearby: false, learning: false, watching: nil, checkWindow: true),
            info.sameFocus(as: focus), !focus.secure, current(id), valid()
        else { return .retryableObservation("No text delivered. Focus or input authority changed before typing.") }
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
        return .delivered("Literal keyboard input dispatched to \(id). Check visible text before submitting.")
    }
}
