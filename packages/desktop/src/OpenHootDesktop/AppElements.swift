import ApplicationServices
import Carbon.HIToolbox
import Foundation
import OpenHootConnectorContracts

/// One element of another app's interface as OpenHoot Computer Use shows it to the agent.
struct AppElement: Equatable, Sendable {
    var ref: String
    var kind: String
    var label: String?
    var value: String?
    var placeholder: String?
    var states: [String] = []
    /// The menu path of a menu item, such as File › Export.
    var menu: String?

    /// `e12 button "Send" (disabled)`: one line per element keeps a window readable in few tokens.
    var line: String { ref + " " + summary }

    /// The line without its reference, for text that outlives the references.
    var summary: String {
        var parts = [kind]
        if let label { parts.append(Self.quote(label, limit: 160)) }
        if let value, value != label { parts.append("value=" + Self.quote(value, limit: 300)) }
        if label == nil, value == nil, let placeholder {
            parts.append("placeholder=" + Self.quote(placeholder, limit: 80))
        }
        if let menu { parts.append("in " + Self.quote(menu, limit: 120)) }
        if !states.isEmpty { parts.append("(" + states.joined(separator: ", ") + ")") }
        return parts.joined(separator: " ")
    }

    /// The element apart from its focus, which a change reports on its own line.
    var unfocused: AppElement {
        var element = self
        element.states.removeAll { $0 == "focused" }
        return element
    }

    static func quote(_ text: String, limit: Int) -> String {
        let cut = text.count > limit ? String(text.prefix(limit)) + "…" : text
        let escaped = cut.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(
            of: "\"", with: "\\\""
        )
        .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: " ")
        return "\"" + escaped + "\""
    }

    /// Kinds the agent can filter on; other roles keep their Accessibility name.
    static func kind(role: String?, subrole: String?) -> String {
        switch role {
        case "AXButton", "AXMenuButton", "AXPopUpButton", "AXDisclosureTriangle", "AXIncrementor":
            subrole == "AXTabButton" ? "tab" : "button"
        case "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField":
            subrole == "AXSecureTextField" ? "password_field" : "text_field"
        case "AXLink": "link"
        case "AXMenuItem", "AXMenuBarItem": "menu_item"
        case "AXCheckBox": "checkbox"
        case "AXRadioButton": subrole == "AXTabButton" ? "tab" : "radio"
        case "AXRow", "AXOutlineRow": "row"
        case "AXCell": "cell"
        case "AXStaticText": "text"
        case "AXHeading": "heading"
        case "AXImage": "image"
        case "AXSlider": "slider"
        case let role?:
            role.hasPrefix("AX") ? String(role.dropFirst(2)).lowercased() : role.lowercased()
        case nil: "unknown"
        }
    }

    static let controls: Set<String> = [
        "button", "text_field", "password_field", "link", "menu_item", "checkbox", "radio", "tab",
        "slider",
    ]
    /// Elements shown when they carry text; other containers only hold what is listed inside them.
    static let content: Set<String> = ["text", "heading", "image", "cell", "row"]
    /// Controls that Return or Space press when they have the focus.
    static let pressable: Set<String> = ["button", "link", "menu_item"]
}

/// What `observe` read from one app's focused window, or from one part of it.
struct AppObservation: Sendable {
    var windowTitle: String?
    var address: String?
    /// The web page's own element, whose inside leaves out the browser's toolbars.
    var page: String?
    var document: String?
    var focused: AppElement?
    var selection: String?
    /// The element whose inside was read, when only that part of the window was asked for.
    var within: AppElement?
    var elements: [AppElement]
    /// The window held more than the read could show, by element count or time.
    var truncated: Bool
    /// Where the window, and the part read, are on screen, for a picture of what was read.
    var windowFrame: CGRect?
    var withinFrame: CGRect?
}

/// What an app's working window showed at one moment, to tell what an action changed.
struct WindowState: Equatable, Sendable {
    /// The working window's reference: another one means the work moved to another window.
    var window: String
    /// The app's focused window, which a dialog or new window an action opens takes over.
    var keyWindow: String?
    var title: String?
    var focused: AppElement?
    var elements: [AppElement]
    var truncated: Bool

    /// The same window showing the same content, wherever the focus is.
    func sameContent(as other: WindowState) -> Bool {
        window == other.window && title == other.title
            && elements.map(\.unfocused) == other.elements.map(\.unfocused)
    }
}

/// What changed in the working window between its readings before and after an action, so the agent
/// sees the result without observing again.
struct WindowChange: Equatable, Sendable {
    var lines: [String]
    /// The window, its title or an element in it changed. A move of the focus alone does not count.
    var changed: Bool
    /// Whether there was a reading before the action to compare with.
    var compared: Bool
    /// The focused element afterwards.
    var focused: String?

    var text: String { lines.joined(separator: "\n") }

    /// - Parameter kept: elements missing from `after` that are still in the window past what it read.
    static func between(
        _ before: WindowState?, _ after: WindowState, kept: Set<String> = [], limit: Int = 40
    ) -> WindowChange {
        let focus = "Focused: " + (after.focused?.line ?? "nothing")
        guard let before, before.window == after.window else {
            var lines = [
                (before == nil ? "Window: " : "Now in window: ")
                    + (after.title.map { AppElement.quote($0, limit: 200) } ?? "untitled"), focus,
            ]
            if after.elements.isEmpty {
                lines.append("Elements in view: none readable.")
            } else {
                lines.append("Elements in view:")
                lines += after.elements.prefix(limit).map(\.line)
                if after.elements.count > limit || after.truncated {
                    lines.append("More not shown; call observe.")
                }
            }
            return WindowChange(
                lines: lines, changed: before != nil, compared: before != nil,
                focused: after.focused?.ref)
        }
        var lines: [String] = []
        if before.title != after.title {
            lines.append(
                "Window title now: "
                    + (after.title.map { AppElement.quote($0, limit: 200) } ?? "none"))
        }
        lines.append(focus)
        let old = Dictionary(before.elements.map { ($0.ref, $0) }) { first, _ in first }
        let shown = Set(after.elements.map(\.ref))
        let partial = before.truncated || after.truncated
        // Past the last element both readings hold, a cut-off reading cannot tell new from unread.
        let shared = after.elements.lastIndex { old[$0.ref] != nil } ?? -1
        var changes: [String] = []
        for (index, element) in after.elements.enumerated() {
            if let was = old[element.ref] {
                if was.unfocused != element.unfocused {
                    changes.append("~ " + element.line + ", was " + was.unfocused.summary)
                }
            } else if !partial || index < shared {
                changes.append("+ " + element.line)
            }
        }
        for element in before.elements
        where !shown.contains(element.ref) && !kept.contains(element.ref) {
            changes.append("- " + element.line)
        }
        if changes.isEmpty {
            lines.append("No change in the window.")
        } else {
            lines.append("Changes (+ new, ~ changed, - gone):")
            lines += changes.prefix(limit)
            if changes.count > limit {
                lines.append("And \(changes.count - limit) more; call observe.")
            }
        }
        return WindowChange(
            lines: lines, changed: before.title != after.title || !changes.isEmpty, compared: true,
            focused: after.focused?.ref)
    }
}

/// Where an element is, for the actions that need the app in front.
struct ElementTarget: Sendable {
    var element: AppElement
    var pid: pid_t
    var center: CGPoint?
    /// Where it is on screen, for the OpenHoot pointer.
    var frame: CGRect?
    var secure: Bool
    var actions: [String]
}

enum ElementOutcome: Sendable {
    case done(String)
    /// The element offers no press action: a click at this point does it.
    case click(CGPoint)
}

/// Text typed through Accessibility, which native text fields take without the app in front.
enum FieldTyping: Sendable {
    /// The focused element does not take text this way, and nothing changed.
    case unsupported
    /// The field may have changed. Only an accepted write with the expected length and cursor is confirmed.
    case inserted(exact: Bool)

    static func result(
        status: AXError, typed: Int, length: Int, selection: CFRange, now: Int?, cursor: CFRange?
    ) -> Self {
        if status == .success, now == length - selection.length + typed,
            cursor?.location == selection.location + typed, cursor?.length == 0
        {
            return .inserted(exact: true)
        }
        if now == length, cursor?.location == selection.location, cursor?.length == selection.length {
            return .unsupported
        }
        return .inserted(exact: false)
    }
}

/// Reads and drives other apps' Accessibility elements on one serial queue, since every call blocks until
/// the app answers. References name elements the agent was shown so a later call can act on them; the same
/// element keeps its reference, and the oldest are forgotten once there are too many.
///
/// Each app has a working window: the one `observe` last read, the window of the element last acted on,
/// or where OpenHoot's own keys and clicks left the focus. Finding, waiting and typing use it, so the person
/// switching to another window of the same app does not move the agent's work there.
final class AppElements: @unchecked Sendable {
    static let messagingTimeout: Float = 0.25
    private static let capacity = 5_000
    /// Read in one request per element. The value comes last: it can be a whole document, so when
    /// reading it with the rest fails, the rest is read without it.
    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        "AXPlaceholderValue",
        kAXEnabledAttribute, kAXFocusedAttribute, kAXSelectedAttribute, kAXPositionAttribute,
        kAXSizeAttribute, kAXValueAttribute,
    ]
    private static let attributesWithoutValue = Array(attributes.dropLast())
    private static let textAttributes = [
        kAXRoleAttribute, kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
    ]
    private static let clippingRoles: Set<String> = ["AXScrollArea", "AXWebArea"]
    private static let enhancedInterface = "AXEnhancedUserInterface"

    /// Keep blocking Accessibility calls on their own serial queue and in the calling task,
    /// so a nonescaping access check can run immediately before a write and see cancellation.
    private actor ElementQueue {
        private let queue = DispatchSerialQueue(label: "openhoot.computer-use", qos: .userInitiated)
        nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

        func run<T: Sendable>(_ body: @Sendable () throws -> T) throws -> T {
            try body()
        }
    }

    private let queue = ElementQueue()
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    // Touched only on `queue`.
    private var elements: [String: AXUIElement] = [:]
    private var refs: [ElementKey: String] = [:]
    private var order: [String] = []
    private var next = 1
    private var exposed: Set<pid_t> = []
    private var enhanced: Set<pid_t> = []
    /// When the complete tree of an app that was just asked for it is ready for actions.
    private var settling: [pid_t: ContinuousClock.Instant] = [:]
    private var windows: [pid_t: AXUIElement] = [:]
    /// Text areas read before, whose value `node` leaves out.
    private var textAreas: Set<ElementKey> = []

    func run<T: Sendable>(_ body: @Sendable (AppElements) throws -> T) async throws -> T {
        try await queue.run { try body(self) }
    }

    // MARK: Reading

    /// The app's focused window, which becomes its working window, or only the inside of `within`.
    func observe(
        pid: pid_t, appName: String, limit: Int, within: String? = nil,
        deadline: Duration = .milliseconds(2_500)
    ) throws -> AppObservation {
        let app = AXUIElementCreateApplication(pid)
        let window: AXUIElement
        let roots: [AXUIElement]
        let clip: CGRect?
        var part: AppElement?
        var partFrame: CGRect?
        if let within {
            let element = try resolve(within)
            guard owner(of: element) == pid else {
                throw LocalToolError("\(within) is not in \(appName).")
            }
            window =
                try self.element(element, kAXWindowAttribute)
                ?? workingWindow(app, pid: pid, name: appName)
            part = describe(element)
            partFrame = visibleFrame(of: element)
            // The agent asked for this part, so what is scrolled out of view inside it counts too.
            roots = children(element, max: 2_000)
            clip = nil
        } else {
            window = try focusedWindow(app, name: appName)
            roots = children(window, max: 2_000)
            clip = node(window)?.frame ?? .infinite
        }
        windows[pid] = window
        var observation = AppObservation(
            windowTitle: string(window, kAXTitleAttribute), document: document(window),
            within: part, elements: [], truncated: false, windowFrame: node(window)?.frame,
            withinFrame: partFrame)
        if let focused = element(app, kAXFocusedUIElementAttribute),
            let described = describe(focused)
        {
            observation.focused = described
            if described.kind != "password_field" {
                observation.selection = string(focused, kAXSelectedTextAttribute).map {
                    String($0.prefix(4_000))
                }
            }
        }
        let read = collect(
            roots, clip: clip, pid: pid, limit: limit, visits: 6_000, deadline: deadline)
        observation.elements = read.elements
        observation.truncated = read.truncated
        observation.address = read.address
        observation.page = read.page
        return observation
    }

    /// The working window as an action leaves it. It follows the app's focus to another window when
    /// `follow` asks for that, after OpenHoot's own keys or click, or when the focus moved since `before`.
    func state(pid: pid_t, appName: String, after before: WindowState? = nil, follow: Bool = false)
        throws -> WindowState
    {
        ready(pid)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        let key = element(app, kAXFocusedWindowAttribute)
        let keyRef = key.map(ref(for:))
        if let key, follow || (before != nil && keyRef != before?.keyWindow) { windows[pid] = key }
        let window = try workingWindow(app, pid: pid, name: appName)
        let frame = node(window)
        let read = collect(
            children(window, max: 2_000), clip: frame?.frame ?? .infinite, pid: pid, limit: 200,
            visits: 3_000,
            deadline: .milliseconds(600))
        return WindowState(
            window: ref(for: window), keyWindow: keyRef, title: frame?.title,
            focused: element(app, kAXFocusedUIElementAttribute).flatMap(describe),
            elements: read.elements, truncated: read.truncated)
    }

    /// What changed between two readings. An element missing only because the later reading stopped
    /// early, and still there, is not reported as gone.
    func change(from before: WindowState?, to after: WindowState) -> WindowChange {
        var kept: Set<String> = []
        if after.truncated, let before {
            let shown = Set(after.elements.map(\.ref))
            for element in before.elements where !shown.contains(element.ref) {
                if let handle = elements[element.ref], alive(handle) { kept.insert(element.ref) }
            }
        }
        return WindowChange.between(before, after, kept: kept)
    }

    /// The listed elements under `roots` in reading order, skipping what lies outside `clip` and
    /// outside the scroll and web areas inside it. Without `clip`, as inside a part the agent asked
    /// for, nothing is skipped.
    private func collect(
        _ roots: [AXUIElement], clip: CGRect?, pid: pid_t, limit: Int, visits: Int,
        deadline: Duration
    ) -> (elements: [AppElement], truncated: Bool, address: String?, page: String?) {
        let start = ContinuousClock.now
        var listed: [AppElement] = []
        var truncated = false
        var address: String?
        var page: String?
        var visited = 0
        var pending = roots.reversed().map { (element: $0, clip: clip) }
        while let (element, clip) = pending.popLast() {
            if listed.count >= limit || visited >= visits || start.duration(to: .now) > deadline {
                truncated = true
                break
            }
            visited += 1
            guard let node = node(element) else { continue }
            if let frame = node.frame, let clip, !frame.isEmpty, !frame.intersects(clip) {
                continue
            }
            if node.role == "AXWebArea" {
                enhance(pid)
                if page == nil {
                    page = ref(for: element)
                    address = url(element, kAXURLAttribute)
                }
            }
            let shown = listing(element, node)
            // Web content often repeats a label as the text inside it.
            if let shown, node.frame.map({ !$0.isEmpty }) ?? true {
                let text = shown.value ?? shown.label
                let previous = listed.last
                if shown.kind != "text" || (text != previous?.label && text != previous?.value) {
                    listed.append(shown)
                }
            }
            if let shown, AppElement.controls.contains(shown.kind) || shown.kind == "text" {
                continue
            }
            let inner =
                if let clip, let role = node.role, Self.clippingRoles.contains(role),
                    let frame = node.frame, !frame.isEmpty
                {
                    clip.intersection(frame)
                } else {
                    clip
                }
            pending.append(
                contentsOf: children(element, max: 1_000).reversed().map {
                    (element: $0, clip: inner)
                })
        }
        return (listed, truncated, address, page)
    }

    /// Elements of the working window, including those scrolled out of view, and of the menu bar.
    func find(
        pid: pid_t, appName: String, text: String?, kind: String?, max: Int = 20, menus: Bool = true
    ) throws
        -> (matches: [AppElement], complete: Bool)
    {
        let app = AXUIElementCreateApplication(pid)
        var matches: [AppElement] = []
        var complete = true
        func matching(_ shown: AppElement) -> Bool {
            if let kind, shown.kind != kind { return false }
            guard let text else { return true }
            return [shown.label, shown.value, shown.placeholder].contains {
                $0?.localizedCaseInsensitiveContains(text) == true
            }
        }
        if kind != "menu_item" {
            let window = try workingWindow(app, pid: pid, name: appName)
            let start = ContinuousClock.now
            var visited = 0
            var pending = Array(children(window, max: 2_000).reversed())
            while let element = pending.popLast() {
                if matches.count >= max { break }
                if visited >= 10_000 || start.duration(to: .now) > .seconds(3) {
                    complete = false
                    break
                }
                visited += 1
                guard let node = node(element) else { continue }
                if node.role == "AXWebArea" { enhance(pid) }
                let shown = listing(element, node)
                if let shown, matching(shown) { matches.append(shown) }
                if let shown, AppElement.controls.contains(shown.kind) || shown.kind == "text" {
                    continue
                }
                pending.append(contentsOf: children(element, max: 1_000).reversed())
            }
        }
        if menus, matches.count < max, kind == nil || kind == "menu_item",
            let bar = element(app, kAXMenuBarAttribute)
        {
            // The Apple menu belongs to the system, not the app.
            for item in children(bar, max: 40).dropFirst() where matches.count < max {
                guard let title = string(item, kAXTitleAttribute) else { continue }
                menuItems(under: item, path: title, depth: 0) { shown in
                    if matches.count < max, matching(shown) { matches.append(shown) }
                }
            }
        }
        return (matches, complete)
    }

    private func menuItems(
        under element: AXUIElement, path: String, depth: Int, visit: (AppElement) -> Void
    ) {
        guard depth < 4 else { return }
        for menu in children(element, max: 4) where string(menu, kAXRoleAttribute) == kAXMenuRole {
            for item in children(menu, max: 200) {
                guard let node = node(item), let title = node.title else { continue }
                var shown = AppElement(
                    ref: ref(for: item), kind: "menu_item", label: title, menu: path)
                if node.enabled == false { shown.states.append("disabled") }
                visit(shown)
                menuItems(under: item, path: path + " › " + title, depth: depth + 1, visit: visit)
            }
        }
    }

    /// The text that would match `text` in the working window, for `wait_for`.
    func windowShows(pid: pid_t, appName: String, text: String, absent: Bool = false) throws -> Bool {
        let result = try find(pid: pid, appName: appName, text: text, kind: nil, max: 1, menus: false)
        return absent ? result.complete && result.matches.isEmpty : !result.matches.isEmpty
    }

    func selectedText(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        guard let focused = element(app, kAXFocusedUIElementAttribute),
            string(focused, kAXSubroleAttribute) != kAXSecureTextFieldSubrole
        else { return nil }
        return string(focused, kAXSelectedTextAttribute)
    }

    func selectedText(of focused: AXUIElement) -> String? {
        guard TextInsertion.inspect(focused).privacy == .standard else { return nil }
        return string(focused, kAXSelectedTextAttribute)
    }

    /// Never substitute the app's latest window for the one containing the verified control.
    func window(of focused: AXUIElement, pid: pid_t) -> (title: String?, frame: CGRect?)? {
        guard let window = element(focused, kAXWindowAttribute), owner(of: window) == pid else { return nil }
        return (string(window, kAXTitleAttribute), node(window)?.frame)
    }

    func visualWindow(pid: pid_t, appName: String) throws -> (title: String?, frame: CGRect) {
        let app = AXUIElementCreateApplication(pid)
        let window = try focusedWindow(app, name: appName)
        guard pid != ownPID, !focus(pid: pid).secure, let frame = node(window)?.frame, !frame.isEmpty else {
            throw DesktopView.stale
        }
        return (string(window, kAXTitleAttribute), frame)
    }

    func checkGesture(_ gesture: DesktopGesture, pid: pid_t) throws {
        let app = AXUIElementCreateApplication(pid)
        let window = try focusedWindow(app, name: "")
        let system = AXUIElementCreateSystemWide()
        for point in gesture.endpoints {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
                let hit, owner(of: hit) == pid, string(hit, kAXSubroleAttribute) != kAXSecureTextFieldSubrole,
                CFEqual(hit, window) || element(hit, kAXWindowAttribute).map({ CFEqual($0, window) }) == true
            else { throw DesktopView.stale }
        }
    }

    func windowTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        return (try? workingWindow(app, pid: pid, name: "")).flatMap {
            string($0, kAXTitleAttribute)
        }
    }

    /// The focused element of the app, described; whether typing there would go into a password
    /// field; and whether it takes typed text at all (`editable`): a text field or area, or web
    /// content the page made editable, such as a message box or a rich-text editor.
    func focus(pid: pid_t) -> (element: AppElement?, secure: Bool, multiline: Bool, editable: Bool) {
        let app = AXUIElementCreateApplication(pid)
        expose(app)
        guard let focused = element(app, kAXFocusedUIElementAttribute) else {
            return (nil, false, false, false)
        }
        return focus(of: focused)
    }

    func focus(of focused: AXUIElement) -> (element: AppElement?, secure: Bool, multiline: Bool, editable: Bool) {
        let role = string(focused, kAXRoleAttribute)
        let secure = string(focused, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
        let singleLine: Set<String> = [kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"]
        let multiline =
            role == kAXTextAreaRole
            || (bool(focused, "AXEditable") == true && !singleLine.contains(role ?? ""))
        let field =
            (singleLine.contains(role ?? "") || role == kAXTextAreaRole)
            && (focused.isAttributeSettable(kAXValueAttribute)
                || focused.isAttributeSettable(kAXSelectedTextAttribute))
        let editable =
            !secure
            && (field || bool(focused, "AXEditable") == true
                || attribute(focused, "AXEditableAncestor") != nil)
        return (describe(focused), secure, multiline, editable)
    }

    /// Where typed text goes in the app, for the OpenHoot pointer: the insertion point, or the focused
    /// element when it does not tell where its cursor is.
    func typingFrame(pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        guard let focused = element(app, kAXFocusedUIElementAttribute) else { return nil }
        var range: CFTypeRef?
        var bounds: CFTypeRef?
        if AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString, &range)
            == .success, let range,
            AXUIElementCopyParameterizedAttributeValue(
                focused, kAXBoundsForRangeParameterizedAttribute as CFString, range, &bounds)
                == .success, let bounds, CFGetTypeID(bounds) == AXValueGetTypeID()
        {
            var caret = CGRect.zero
            if AXValueGetValue(bounds as! AXValue, .cgRect, &caret), caret.height > 0 {
                return CGRect(
                    x: caret.minX, y: caret.minY, width: max(caret.width, 2), height: caret.height)
            }
        }
        return node(focused)?.frame
    }

    /// The window's default button, whose action Return performs when no text field takes it.
    func defaultButton(pid: pid_t) -> AppElement? {
        let app = AXUIElementCreateApplication(pid)
        return (try? workingWindow(app, pid: pid, name: "")).flatMap {
            element($0, kAXDefaultButtonAttribute)
        }
        .flatMap(describe)
    }

    func target(_ ref: String) throws -> ElementTarget {
        let element = try resolve(ref)
        let pid = owner(of: element)
        guard pid != ownPID else { throw LocalToolError("OpenHoot's own windows cannot be used.") }
        guard let node = node(element), let shown = describe(element) else {
            throw LocalToolError(
                "\(ref) is no longer on screen. Call observe or find_elements again.")
        }
        if let window = self.element(element, kAXWindowAttribute) { windows[pid] = window }
        var names: CFArray?
        AXUIElementCopyActionNames(element, &names)
        return ElementTarget(
            element: shown, pid: pid,
            center: node.frame.flatMap { $0.isEmpty ? nil : CGPoint(x: $0.midX, y: $0.midY) },
            frame: node.frame, secure: node.subrole == kAXSecureTextFieldSubrole,
            actions: (names as? [String]) ?? [])
    }

    /// The app an element reference belongs to.
    func pid(of ref: String) throws -> pid_t {
        let pid = owner(of: try resolve(ref))
        guard pid != ownPID else { throw LocalToolError("OpenHoot's own windows cannot be used.") }
        return pid
    }

    /// The text of one element: a text area's visible part or start, otherwise its value.
    func content(_ ref: String, limit: Int) throws -> (text: String?, selection: String?) {
        let element = try resolve(ref)
        if string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole {
            throw LocalToolError("OpenHoot does not read password fields.")
        }
        let role = string(element, kAXRoleAttribute)
        return (
            value(element, role: role, limit: limit) ?? describe(element)?.label,
            string(element, kAXSelectedTextAttribute)
        )
    }

    // MARK: Acting

    func scrollDuringSpeech(_ expected: ElementTarget, check: LocalAccessCheck) throws {
        try check()
        let pid = expected.pid
        let ref = expected.element.ref
        let current = try target(ref)
        try expected.validate(current)
        let item = try resolve(ref)
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, Self.messagingTimeout)
        guard !current.secure, !focus(pid: pid).secure,
            let window = element(item, kAXWindowAttribute),
            let focused = element(application, kAXFocusedWindowAttribute), CFEqual(window, focused),
            bool(application, kAXFrontmostAttribute) == true, !IsSecureEventInputEnabled()
        else { throw ActInterruption.guidance }
        try check()
        let status = AXUIElementPerformAction(item, "AXScrollToVisible" as CFString)
        guard status == .success else {
            throw LocalToolError("Scroll could not be confirmed. Inspect the window before continuing.")
        }
    }

    func perform(
        _ expected: ElementTarget, action: String, value: String?, check: LocalAccessCheck
    ) throws -> ElementOutcome {
        try check()
        ready(expected.pid)
        try check()
        let ref = expected.element.ref
        let current = try target(ref)
        try expected.validate(current)
        let element = try resolve(ref)
        let name = current.element.line
        let actions = current.actions
        func run(_ action: String) throws {
            try check()
            let status = AXUIElementPerformAction(element, action as CFString)
            // Electron and web content often finish the action yet report cannotComplete.
            guard status == .success || status == .cannotComplete else {
                throw LocalToolError(
                    "\(name) did not accept \(action): \(ScreenError(status).name). Nothing was done."
                )
            }
        }
        switch action {
        case "press":
            if actions.contains(kAXPressAction) {
                try run(kAXPressAction)
                return .done("Pressed \(name).")
            }
            if let other = ["AXConfirm", "AXPick", "AXOpen"].first(where: actions.contains) {
                try run(other)
                return .done("Pressed \(name).")
            }
            guard let point = expected.center else {
                throw LocalToolError("\(name) cannot be pressed and has no position to click.")
            }
            try expected.validate(current, clickAt: point)
            return .click(point)
        case "focus":
            try check()
            try set(element, kAXFocusedAttribute, kCFBooleanTrue, name: name)
            return .done("Focused \(name).")
        case "set_value":
            guard let value else { throw LocalToolError("Give value for set_value.") }
            if string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole {
                throw LocalToolError("OpenHoot does not fill in password fields.")
            }
            try check()
            try set(element, kAXValueAttribute, value as CFString, name: name)
            func checkAfterWrite() throws {
                do { try check() } catch is ActInterruption { throw ActInterruption.valueSubmitted }
            }
            // Chromium sends a web field's new value with the next focus change, and a hidden window
            // has no other; moving the focus to the page and back to the field makes it send the value.
            if let page = webArea(containing: element) {
                try checkAfterWrite()
                AXUIElementSetAttributeValue(page, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                try checkAfterWrite()
                AXUIElementSetAttributeValue(
                    element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            }
            let role = string(element, kAXRoleAttribute)
            let wanted = value.trimmingCharacters(in: .whitespacesAndNewlines)
            // Chromium applies the value a moment later; some web fields keep their text instead.
            var shown = self.value(element, role: role, limit: value.count + 1) == wanted
            for _ in 0..<12 where !shown {
                Thread.sleep(forTimeInterval: 0.05)
                try checkAfterWrite()
                shown = self.value(element, role: role, limit: value.count + 1) == wanted
            }
            guard shown else {
                throw LocalToolError(
                    "\(name) did not show the new value. Observe it before typing, since some pages "
                        + "apply it late; otherwise focus it, select its text and use type_text.")
            }
            return .done("Set \(name) to " + AppElement.quote(value, limit: 300) + ".")
        case "select":
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(element, kAXSelectedAttribute as CFString, &settable)
                == .success,
                settable.boolValue
            {
                try check()
                try set(element, kAXSelectedAttribute, kCFBooleanTrue, name: name)
                return .done("Selected \(name).")
            }
            if actions.contains("AXPick") {
                try run("AXPick")
                return .done("Selected \(name).")
            }
            return try perform(expected, action: "press", value: nil, check: check)
        case "show_menu":
            try run(kAXShowMenuAction)
            return .done(
                "Opened the menu of \(name). Call observe or find_elements with kind menu_item to see it."
            )
        case "scroll_to":
            try run("AXScrollToVisible")
            return .done("Scrolled \(name) into view.")
        default:
            throw LocalToolError("Unknown action \(action).")
        }
    }

    /// Types at the cursor of the app's focused element through Accessibility, replacing its selection.
    /// Native text fields take it with the app in the background. Web content is left to pasting: it can
    /// show text this way that the page's own script never sees.
    func checkFocus(pid: pid_t, expected: String?) throws {
        let current = focus(pid: pid)
        guard holdsFocus(pid: pid), !current.secure, current.element?.ref == expected else {
            throw LocalToolError("The focused field changed. Observe again before entering text.")
        }
    }

    func insert(_ text: String, pid: pid_t, expected: String, check: LocalAccessCheck) throws -> FieldTyping {
        ready(pid)
        try checkFocus(pid: pid, expected: expected)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        guard let field = element(app, kAXFocusedUIElementAttribute) else { return .unsupported }
        return try insert(text, into: field) {
            guard ref(for: field) == expected else { throw ActInterruption.changed(expected) }
            try checkFocus(pid: pid, expected: expected)
            try check()
            return true
        }
    }

    /// The caller supplies the exact control and can recheck it after the blocking metadata reads.
    func insert(_ text: String, into field: AXUIElement, when verified: () throws -> Bool) rethrows -> FieldTyping {
        let typed = text.utf16.count
        guard string(field, kAXSubroleAttribute) != kAXSecureTextFieldSubrole,
            field.isAttributeSettable(kAXSelectedTextAttribute), case .native = ancestry(of: field),
            let length = textLength(field), length <= Int.max - typed, let selection = selectedRange(field),
            selection.location >= 0, selection.length >= 0, selection.length <= length,
            selection.location <= length - selection.length, try verified()
        else { return .unsupported }
        let status = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
        return .result(
            status: status, typed: typed, length: length, selection: selection, now: textLength(field),
            cursor: selectedRange(field))
    }

    /// Asks the app to come to the front with its working window on top, as clicking the window would.
    func raise(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        if let window = windows[pid], alive(window) {
            if bool(window, kAXMinimizedAttribute) == true {
                AXUIElementSetAttributeValue(
                    window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    /// Whether keys sent to the app reach its working window. True when it has none yet.
    func holdsFocus(pid: pid_t) -> Bool {
        guard let window = windows[pid], alive(window) else { return true }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        return element(app, kAXFocusedWindowAttribute).map { CFEqual($0, window) } ?? false
    }

    /// After OpenHoot's own keys or click, the work continues where they left the focus, such as a dialog or
    /// a new window they opened.
    func follow(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        if let focused = element(app, kAXFocusedWindowAttribute) { windows[pid] = focused }
    }

    /// The app and element at a screen point, so a click lands only where it was meant to, and the agent
    /// learns what covers it otherwise. OpenHoot's own elements are not described.
    func covering(_ point: CGPoint, target expected: ElementTarget) throws -> (pid: pid_t, element: AppElement?)? {
        let ref = expected.element.ref
        try expected.validate(target(ref), clickAt: point)
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, Self.messagingTimeout)
        var hit: AXUIElement?
        guard
            AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit)
                == .success, let hit
        else { return nil }
        let pid = owner(of: hit)
        if pid == expected.pid {
            let intended = try resolve(ref)
            if CFEqual(hit, intended) { return (pid, expected.element) }
            // A control's own label or icon can be under its center. A different control in
            // the very same window must not receive the click.
            if let role = string(hit, kAXRoleAttribute), [kAXStaticTextRole, kAXImageRole].contains(role),
                let parent = element(hit, kAXParentAttribute), CFEqual(parent, intended)
            {
                return (pid, expected.element)
            }
            throw ActInterruption.changed(ref)
        }
        return (pid, pid == ownPID ? nil : describe(hit))
    }

    // MARK: Elements and references

    /// Chromium browsers and Electron apps such as Lark build their Accessibility tree only for an
    /// assistive app that asks for it, once per app launch.
    func expose(_ app: AXUIElement, wait: Bool = true) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(app, &pid) == .success, exposed.insert(pid).inserted else { return }
        let status = AXUIElementSetAttributeValue(
            app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        // The app builds the tree after it answers; give it a moment before the first read.
        if wait, status == .success { Thread.sleep(forTimeInterval: 0.3) }
    }

    /// Chromium answers from a reduced tree whose actions can do nothing until an assistive app asks
    /// for the enhanced interface, as VoiceOver does. It switches to the complete tree about two
    /// seconds later, so the first action on the app waits for that. Asked only of apps that show web
    /// content, since some native apps animate window changes while it is on.
    private func enhance(_ pid: pid_t) {
        guard enhanced.insert(pid).inserted else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        guard bool(app, Self.enhancedInterface) != true else { return }
        // Chromium answers notImplemented after applying it, so only reading it back tells.
        AXUIElementSetAttributeValue(app, Self.enhancedInterface as CFString, kCFBooleanTrue)
        if bool(app, Self.enhancedInterface) == true { settling[pid] = .now + .seconds(2) }
    }

    /// Waits until an app that was just asked for its complete tree has built it.
    private func ready(_ pid: pid_t) {
        guard let until = settling.removeValue(forKey: pid) else { return }
        let wait = ContinuousClock.now.duration(to: until)
        guard wait > .zero else { return }
        Thread.sleep(
            forTimeInterval: Double(wait.components.seconds) + Double(wait.components.attoseconds)
                / 1e18)
    }

    private func focusedWindow(_ app: AXUIElement, name: String) throws -> AXUIElement {
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        expose(app)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            app, kAXFocusedWindowAttribute as CFString, &value)
        if status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            return value as! AXUIElement
        }
        if let main = element(app, kAXMainWindowAttribute) { return main }
        if let first = children(app, max: 20).first(where: {
            string($0, kAXRoleAttribute) == kAXWindowRole
        }) {
            return first
        }
        let reason =
            status == .success
            ? "it has no open window" : "it did not answer (\(ScreenError(status).name))"
        throw LocalToolError("Could not read \(name): \(reason).")
    }

    /// The app's working window while it is open, otherwise its focused window, which becomes the working one.
    private func workingWindow(_ app: AXUIElement, pid: pid_t, name: String) throws -> AXUIElement {
        if let window = windows[pid], alive(window) { return window }
        let window = try focusedWindow(app, name: name)
        windows[pid] = window
        return window
    }

    private func alive(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            == .success
    }

    private func owner(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
    }

    /// The part of the element in view: its frame cut to the scroll and web areas around it, so a
    /// picture of it shows none of what lies over or beside their viewports.
    private func visibleFrame(of element: AXUIElement) -> CGRect? {
        guard var frame = node(element)?.frame else { return nil }
        var current = element
        for _ in 0..<64 {
            guard let parent = self.element(current, kAXParentAttribute),
                let around = node(parent), around.role != kAXWindowRole
            else { break }
            if let role = around.role, Self.clippingRoles.contains(role), let bounds = around.frame,
                !bounds.isEmpty
            {
                frame = frame.intersection(bounds)
            }
            current = parent
        }
        return frame
    }

    enum FieldAncestry {
        case native
        case web(AXUIElement)
        case unknown
    }

    func ancestry(of field: AXUIElement, matching page: AXUIElement? = nil) -> FieldAncestry {
        Self.ancestry(
            of: field, matching: page, role: { string($0, kAXRoleAttribute) },
            attributes: { current in
                var names: CFArray?
                guard AXUIElementCopyAttributeNames(current, &names) == .success else { return nil }
                return names as? [String]
            },
            parent: { element($0, kAXParentAttribute) })
    }

    /// A page can expose DOM attributes before its AXWebArea appears. Only a complete
    /// chain to a window or app without a DOM marker permits a native field write.
    static func ancestry(
        of field: AXUIElement, matching page: AXUIElement? = nil,
        role: (AXUIElement) -> String?, attributes: (AXUIElement) -> [String]?,
        parent: (AXUIElement) -> AXUIElement?
    ) -> FieldAncestry {
        var current = field
        var hasDOM = false
        for _ in 0..<64 {
            guard let role = role(current), !role.isEmpty, role != kAXUnknownRole else { return .unknown }
            if role == "AXWebArea" {
                // A frame can have its own web area below the page captured at the first press.
                guard let page, !CFEqual(page, current) else { return .web(current) }
                hasDOM = true
            }
            if !hasDOM {
                guard let names = attributes(current), names.contains(kAXRoleAttribute) else { return .unknown }
                hasDOM = names.contains { $0.hasPrefix("AXDOM") }
            }
            if role == kAXWindowRole || role == kAXApplicationRole { return hasDOM ? .unknown : .native }
            guard let next = parent(current) else { return .unknown }
            current = next
        }
        return .unknown
    }

    /// Computer Use needs the nearest page. Screen retries look for a specific ancestor.
    func webArea(containing element: AXUIElement, matching original: AXUIElement? = nil) -> AXUIElement? {
        guard case .web(let page) = ancestry(of: element, matching: original) else { return nil }
        return page
    }

    private func resolve(_ ref: String) throws -> AXUIElement {
        guard let element = elements[ref] else {
            throw LocalToolError(
                "Unknown element \(ref). Call observe or find_elements to get current references.")
        }
        return element
    }

    private func ref(for element: AXUIElement) -> String {
        let key = ElementKey(element: element)
        if let ref = refs[key] { return ref }
        let ref = "e\(next)"
        next += 1
        refs[key] = ref
        elements[ref] = element
        order.append(ref)
        if order.count > Self.capacity {
            let dropped = order.prefix(order.count - Self.capacity)
            order.removeFirst(dropped.count)
            for old in dropped {
                if let element = elements.removeValue(forKey: old) {
                    refs[ElementKey(element: element)] = nil
                }
            }
        }
        return ref
    }

    private func describe(_ element: AXUIElement) -> AppElement? {
        guard let node = node(element) else { return nil }
        var shown =
            listing(element, node)
            ?? AppElement(
                ref: ref(for: element),
                kind: AppElement.kind(role: node.role, subrole: node.subrole),
                label: node.title ?? node.detail)
        if node.focused == true, !shown.states.contains("focused") {
            shown.states.append("focused")
        }
        return shown
    }

    /// The element as listed, or nil when it is a container that only holds what is listed inside it.
    private func listing(_ element: AXUIElement, _ node: Node) -> AppElement? {
        let kind = AppElement.kind(role: node.role, subrole: node.subrole)
        let control = AppElement.controls.contains(kind)
        guard control || AppElement.content.contains(kind) else { return nil }
        var label = node.title ?? node.detail
        var value: String?
        func raw() -> CFTypeRef? {
            node.valueRead ? node.value : attribute(element, kAXValueAttribute)
        }
        switch kind {
        case "password_field": break
        case "checkbox", "radio":
            if let number = Self.number(raw()) { value = number == 0 ? "off" : "on" }
        case "slider":
            value = Self.number(raw()).map { String(describing: $0) }
        case "text":
            value = text(element, node, raw: raw, limit: 400)
            if label == value { label = nil }
        default:
            value = text(element, node, raw: raw, limit: 300)
        }
        if label == nil, ["button", "link", "tab", "menu_item", "row", "cell"].contains(kind) {
            label = childText(element)
        }
        if !control, label == nil, value == nil { return nil }
        var shown = AppElement(
            ref: ref(for: element), kind: kind, label: label, value: value,
            placeholder: node.placeholder)
        if node.enabled == false { shown.states.append("disabled") }
        if node.focused == true { shown.states.append("focused") }
        if node.selected == true { shown.states.append("selected") }
        return shown
    }

    /// An element's text value: a text area's by range, since its value is the whole document.
    private func text(_ element: AXUIElement, _ node: Node, raw: () -> CFTypeRef?, limit: Int)
        -> String?
    {
        if node.role == kAXTextAreaRole { return value(element, role: node.role, limit: limit) }
        return Self.trimmed(raw(), limit: limit)
    }

    /// The text inside an unlabeled button, link or row, such as a web link's words.
    private func childText(_ element: AXUIElement) -> String? {
        var texts: [String] = []
        var pending = Array(children(element, max: 8).reversed())
        var visited = 0
        while let child = pending.popLast(), visited < 12, texts.joined().count < 160 {
            visited += 1
            guard let values = values(child, Self.textAttributes) else { continue }
            func text(_ index: Int) -> String? {
                guard let text = values[index] as? String, !text.isEmpty else { return nil }
                return text
            }
            if values[0] as? String == kAXStaticTextRole, let shown = text(1) ?? text(2) {
                texts.append(shown)
            } else if let shown = text(2) ?? text(3) {
                texts.append(shown)
            } else {
                pending.append(contentsOf: children(child, max: 4).reversed())
            }
        }
        let joined = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
            !$0.isEmpty
        }
        .joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }

    // MARK: Attributes

    private struct Node {
        var role: String?
        var subrole: String?
        var title: String?
        var detail: String?
        var placeholder: String?
        var enabled: Bool?
        var focused: Bool?
        var selected: Bool?
        var frame: CGRect?
        /// The value as read with the rest, when `valueRead`; otherwise it is read on its own if needed.
        var value: CFTypeRef?
        var valueRead: Bool
    }

    private func node(_ element: AXUIElement) -> Node? {
        // A text area's value can be a whole document, and its text is read by range: after the
        // first read, which tells its role, its value is left out.
        let key = ElementKey(element: element)
        let full = textAreas.contains(key) ? nil : values(element, Self.attributes)
        guard let values = full ?? values(element, Self.attributesWithoutValue) else { return nil }
        if values[0] as? String == kAXTextAreaRole {
            if textAreas.count >= Self.capacity { textAreas.removeAll() }
            textAreas.insert(key)
        }
        func text(_ index: Int) -> String? {
            guard
                let text = (values[index] as? String)?.trimmingCharacters(
                    in: .whitespacesAndNewlines), !text.isEmpty
            else { return nil }
            return text
        }
        func flag(_ index: Int) -> Bool? {
            CFGetTypeID(values[index]) == CFBooleanGetTypeID() ? (values[index] as? Bool) : nil
        }
        return Node(
            role: text(0), subrole: text(1), title: text(2), detail: text(3), placeholder: text(4),
            enabled: flag(5),
            focused: flag(6), selected: flag(7),
            frame: Self.frame(position: values[8], size: values[9]),
            value: full == nil ? nil : values[10], valueRead: full != nil)
    }

    /// Several attributes in one request. An attribute the element lacks comes back as an error value,
    /// which the typed readers skip.
    private func values(_ element: AXUIElement, _ names: [String]) -> [AnyObject]? {
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        var values: CFArray?
        guard
            AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values)
                == .success,
            let values = values as? [AnyObject], values.count == names.count
        else { return nil }
        return values
    }

    private func children(_ element: AXUIElement, max: Int) -> [AXUIElement] {
        var children: CFArray?
        guard
            AXUIElementCopyAttributeValues(
                element, kAXChildrenAttribute as CFString, 0, max, &children) == .success
        else { return [] }
        return (children as? [AnyObject])?.compactMap(Self.element) ?? []
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    private func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        attribute(element, name).flatMap { Self.element($0) }
    }

    private func string(_ element: AXUIElement, _ name: String) -> String? {
        guard let text = attribute(element, name) as? String, !text.isEmpty else { return nil }
        return text
    }

    private func bool(_ element: AXUIElement, _ name: String) -> Bool? {
        guard let value = attribute(element, name), CFGetTypeID(value) == CFBooleanGetTypeID()
        else { return nil }
        return value as? Bool
    }

    /// A text element's length in UTF-16 units, as Accessibility ranges count it.
    private func textLength(_ element: AXUIElement) -> Int? {
        if let count = attribute(element, kAXNumberOfCharactersAttribute) as? Int { return count }
        return (attribute(element, kAXValueAttribute) as? String)?.utf16.count
    }

    private func selectedRange(_ element: AXUIElement) -> CFRange? {
        guard let value = attribute(element, kAXSelectedTextRangeAttribute),
            CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
    }

    private func url(_ element: AXUIElement, _ name: String) -> String? {
        guard let value = attribute(element, name) else { return nil }
        if CFGetTypeID(value) == CFURLGetTypeID() { return (value as! URL).absoluteString }
        return value as? String
    }

    private func document(_ window: AXUIElement) -> String? {
        guard let document = url(window, kAXDocumentAttribute) else { return nil }
        return URL(string: document).flatMap { $0.isFileURL ? $0.path : nil } ?? document
    }

    private func set(_ element: AXUIElement, _ name: String, _ value: CFTypeRef, name label: String)
        throws
    {
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        let status = AXUIElementSetAttributeValue(element, name as CFString, value)
        guard status == .success || status == .cannotComplete else {
            throw LocalToolError(
                "\(label) cannot be changed that way (\(ScreenError(status).name)). Nothing was done. Focus it and use type_text instead."
            )
        }
    }

    /// A text area's value is its whole document, so it is read by range: the visible one, or else its start.
    private func value(_ element: AXUIElement, role: String?, limit: Int) -> String? {
        guard role == kAXTextAreaRole else {
            return Self.trimmed(attribute(element, kAXValueAttribute), limit: limit)
        }
        var visible = CFRange()
        let range: CFRange
        if let value = attribute(element, kAXVisibleCharacterRangeAttribute),
            CFGetTypeID(value) == AXValueGetTypeID(),
            AXValueGetValue(value as! AXValue, .cfRange, &visible), visible.length > 0
        {
            range = CFRange(location: visible.location, length: min(visible.length, limit))
        } else if let count = attribute(element, kAXNumberOfCharactersAttribute) as? Int, count > 0 {
            range = CFRange(location: 0, length: min(count, limit))
        } else {
            return nil
        }
        var bounded = range
        guard let parameter = AXValueCreate(.cfRange, &bounded) else { return nil }
        var text: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &text)
                == .success,
            let text = text as? String, !text.isEmpty
        else { return nil }
        return text
    }

    private static func trimmed(_ value: CFTypeRef?, limit: Int) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(limit))
    }

    private static func number(_ value: CFTypeRef?) -> Double? {
        guard let value, CFGetTypeID(value) == CFNumberGetTypeID() else { return nil }
        return (value as? NSNumber)?.doubleValue
    }

    private static func element(_ value: CFTypeRef) -> AXUIElement? {
        CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! AXUIElement) : nil
    }

    private static func frame(position: AnyObject, size: AnyObject) -> CGRect? {
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
        else { return nil }
        return CGRect(origin: origin, size: extent)
    }
}

/// Accessibility elements compare by identity in their app, not by the Swift reference.
private struct ElementKey: Hashable {
    let element: AXUIElement

    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
}
