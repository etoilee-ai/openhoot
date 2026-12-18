import AppKit

/// A custom-drawn editor may expose only its window and editing menu to Accessibility.
/// This is evidence for a single private dictation paste, never a field for Voice Assistant.
actor WindowPasteTarget {
    typealias Read = @Sendable (AXUIElement, [String], Float) -> [AnyObject]?

    enum Focus {
        case control(AXUIElement)
        case window(AXUIElement)
    }

    private let pid: pid_t
    private let window: AXUIElement
    private let read: Read
    private lazy var command = pasteCommand()

    init(pid: pid_t, window: AXUIElement, read: @escaping Read) {
        self.pid = pid
        self.window = window
        self.read = read
    }

    /// Bind both answers in one bounded query. Only an explicit noValue permits a
    /// window lookup. A timeout, unsupported attribute or malformed answer does not.
    static func focus(_ pid: pid_t, timeout: Float, read: Read) -> Focus? {
        let app = AXUIElementCreateApplication(pid)
        guard let values = read(app, [kAXFocusedUIElementAttribute, kAXFocusedWindowAttribute], timeout) else {
            return nil
        }
        if let control = ownedElement(values[0], pid: pid) { return .control(control) }
        var error = AXError.success
        guard CFGetTypeID(values[0]) == AXValueGetTypeID(),
            AXValueGetValue(values[0] as! AXValue, .axError, &error), error == .noValue,
            let window = ownedElement(values[1], pid: pid)
        else { return nil }
        return .window(window)
    }

    private static func ownedElement(_ value: AnyObject, pid: pid_t) -> AXUIElement? {
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }
        return element
    }

    /// Reject windows with accessible content, including buttons, sheets and web views.
    /// Match the actual title bar controls, not arbitrary buttons.
    private func isCustomWindow() -> Bool {
        let attributes = [
            kAXSubroleAttribute, kAXMainAttribute, kAXModalAttribute, kAXMinimizedAttribute, kAXChildrenAttribute,
            kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute, kAXFullScreenButtonAttribute,
        ]
        guard let values = read(window, attributes, AppElements.messagingTimeout),
            values[0] as? String == kAXStandardWindowSubrole, values[1] as? Bool == true,
            values[2] as? Bool == false, values[3] as? Bool == false,
            let children = values[4] as? [AXUIElement], children.count <= 4
        else { return false }
        return children.allSatisfy { child in values.dropFirst(5).contains { CFEqual(child, $0) } }
    }

    /// Find Cut, Copy and Paste in one menu without relying on localized titles.
    private func pasteCommand() -> AXUIElement? {
        let deadline = ContinuousClock.now + .milliseconds(250)
        func children(_ parent: AXUIElement) -> [AXUIElement] {
            guard ContinuousClock.now < deadline,
                let items = read(parent, [kAXChildrenAttribute], AppElements.messagingTimeout)?.first
                    as? [AXUIElement]
            else { return [] }
            return items
        }
        let app = AXUIElementCreateApplication(pid)
        guard let bar = read(app, [kAXMenuBarAttribute], AppElements.messagingTimeout)?.first,
            let menuBar = Self.ownedElement(bar, pid: pid)
        else { return nil }
        for top in children(menuBar) {
            for menu in children(top) {
                var cut = false
                var copy = false
                var paste: AXUIElement?
                for item in children(menu) {
                    guard ContinuousClock.now < deadline else { return nil }
                    switch shortcut(item) {
                    case "X": cut = true
                    case "C": copy = true
                    case "V": paste = item
                    default: continue
                    }
                    if cut, copy, let paste { return paste }
                }
            }
        }
        return nil
    }

    private func shortcut(_ item: AXUIElement, requireEnabled: Bool = false) -> String? {
        var names = [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute]
        if requireEnabled { names.append(kAXEnabledAttribute) }
        guard let values = read(item, names, AppElements.messagingTimeout),
            let key = (values[0] as? String)?.uppercased(), values[1] as? Int == 0,
            !requireEnabled || values[2] as? Bool == true
        else { return nil }
        return key
    }

    func stillCurrent(for check: DictationPaste.Check = .destination) -> Bool {
        guard isCustomWindow(), let command else { return false }
        // Some apps validate the menu against the current clipboard. Recheck it only
        // when our temporary text is available, before sending the single shortcut.
        let posting = check == .beforePosting
        guard let currentCommand = posting ? pasteCommand() : command, CFEqual(command, currentCommand),
            shortcut(currentCommand, requireEnabled: posting) == "V",
            case .window(let current) = Self.focus(pid, timeout: AppElements.messagingTimeout, read: read)
        else { return false }
        return CFEqual(window, current)
    }
}
