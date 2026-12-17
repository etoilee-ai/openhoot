import Carbon.HIToolbox
import CoreGraphics
import OpenHootConnectorContracts

/// Escape sent to an application must not end the voice session that sent it.
/// A real Escape from the keyboard or any other process still stops immediately.
package enum ComputerUseKeyOrigin {
    static let marker = Int64.random(in: 1...Int64.max)

    package static func isOwnEscape(_ event: CGEvent?) -> Bool {
        guard let event, event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Escape) else { return false }
        return event.getIntegerValueField(.eventSourceUserData) == marker
            && event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
    }
}

/// One key with its modifiers, as `press_key` names it: `return`, `cmd+a`, `shift+tab`.
struct KeyChord: Equatable, Sendable {
    let key: String
    let modifiers: Set<String>
    let code: CGKeyCode

    init(_ spec: String) throws {
        let parts = spec.lowercased().split(separator: "+").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let last = parts.last, !last.isEmpty else {
            throw LocalToolError("Name a key, such as return or cmd+a.")
        }
        var modifiers = Set<String>()
        for part in parts.dropLast() {
            guard let modifier = Self.modifierNames[part] else {
                throw LocalToolError("Unknown modifier \(part). Use cmd, shift, option or ctrl.")
            }
            modifiers.insert(modifier)
        }
        let key = Self.aliases[last] ?? last
        guard let code = Self.codes[key] else { throw LocalToolError("Unknown key \(last).") }
        self.key = key
        self.modifiers = modifiers
        self.code = CGKeyCode(code)
    }

    var isReturn: Bool { key == "return" || key == "enter" }

    /// Shift-Return and Option-Return start a new line in chat apps instead of sending.
    var insertsLine: Bool { isReturn && (modifiers == ["shift"] || modifiers == ["option"]) }

    /// Return and Enter, apart from a new line, and Space press what has the focus; Return also
    /// presses the window's default button.
    var presses: Bool { (isReturn && !insertsLine) || (key == "space" && modifiers.isEmpty) }

    var flags: CGEventFlags {
        var flags = CGEventFlags()
        if modifiers.contains("cmd") { flags.insert(.maskCommand) }
        if modifiers.contains("shift") { flags.insert(.maskShift) }
        if modifiers.contains("option") { flags.insert(.maskAlternate) }
        if modifiers.contains("ctrl") { flags.insert(.maskControl) }
        return flags
    }

    /// The chord as the agent would write it, such as cmd+shift+q.
    var name: String {
        (["ctrl", "option", "shift", "cmd"].filter(modifiers.contains) + [key]).joined(
            separator: "+")
    }

    /// Keys without Command, Option or Control reach an app in the background. Shortcuts with them
    /// go through the menu bar, which only the app in front answers.
    var reachesBackground: Bool { modifiers.isSubset(of: ["shift"]) }

    /// What a system or app shortcut does that the user cannot take back, or nil.
    var effect: String? {
        guard modifiers.contains("cmd") else { return nil }
        switch key {
        case "q":
            if modifiers.contains("ctrl") { return "locks the screen" }
            return modifiers.contains("shift") ? "logs out of the Mac" : "quits the app"
        case "escape" where modifiers.contains("option"): return "opens Force Quit"
        case "delete" where modifiers.contains("shift"): return "empties the Trash"
        default: return nil
        }
    }

    /// Posts the key to whichever app is in front, or only to the app `pid`, which may be in the
    /// background.
    /// Keep generated shortcuts downstream of the HID input monitored for interruption.
    func post(to pid: pid_t? = nil) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            // Do not leave a synthetic modifier held after the shortcut.
            event?.flags = down ? flags : CGEventSource.flagsState(.hidSystemState)
            if code == kVK_Escape {
                event?.setIntegerValueField(.eventSourceUserData, value: ComputerUseKeyOrigin.marker)
            }
            if let pid { event?.postToPid(pid) } else { event?.post(tap: .cgSessionEventTap) }
        }
    }

    private static let modifierNames = [
        "cmd": "cmd", "command": "cmd", "shift": "shift", "option": "option", "opt": "option",
        "alt": "option",
        "ctrl": "ctrl", "control": "ctrl",
    ]
    private static let aliases = [
        "esc": "escape", "backspace": "delete", "del": "forward_delete", "pageup": "page_up",
        "pagedown": "page_down",
        "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right",
        "spacebar": "space",
    ]
    private static let codes: [String: Int] = {
        var codes: [String: Int] = [
            "return": kVK_Return, "enter": kVK_ANSI_KeypadEnter, "tab": kVK_Tab,
            "escape": kVK_Escape,
            "space": kVK_Space, "delete": kVK_Delete, "forward_delete": kVK_ForwardDelete,
            "up": kVK_UpArrow,
            "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow, "home": kVK_Home,
            "end": kVK_End,
            "page_up": kVK_PageUp, "page_down": kVK_PageDown, ",": kVK_ANSI_Comma,
            ".": kVK_ANSI_Period,
            "/": kVK_ANSI_Slash, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote,
            "[": kVK_ANSI_LeftBracket,
            "]": kVK_ANSI_RightBracket, "\\": kVK_ANSI_Backslash, "-": kVK_ANSI_Minus,
            "=": kVK_ANSI_Equal,
            "`": kVK_ANSI_Grave,
        ]
        let letters = [
            kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G,
            kVK_ANSI_H, kVK_ANSI_I,
            kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P,
            kVK_ANSI_Q, kVK_ANSI_R,
            kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y,
            kVK_ANSI_Z,
        ]
        for (index, code) in letters.enumerated() {
            codes[String(UnicodeScalar(UInt8(97 + index)))] = code
        }
        let digits = [
            kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6,
            kVK_ANSI_7, kVK_ANSI_8,
            kVK_ANSI_9,
        ]
        for (index, code) in digits.enumerated() { codes[String(index)] = code }
        let functions = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12,
        ]
        for (index, code) in functions.enumerated() { codes["f\(index + 1)"] = code }
        return codes
    }()
}
