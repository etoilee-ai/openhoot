import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem
import OpenHootInterface

/// The modifiers a capture shortcut can use. Caps Lock and the keypad flag are not modifiers.
package struct ShortcutModifiers: OptionSet, Hashable, Sendable {
    package let rawValue: Int
    package init(rawValue: Int) { self.rawValue = rawValue }

    package static let control = ShortcutModifiers(rawValue: 1 << 0)
    package static let option = ShortcutModifiers(rawValue: 1 << 1)
    package static let shift = ShortcutModifiers(rawValue: 1 << 2)
    package static let command = ShortcutModifiers(rawValue: 1 << 3)
    package static let function = ShortcutModifiers(rawValue: 1 << 4)
    private static let all: ShortcutModifiers = [.control, .option, .shift, .command, .function]

    package init(_ flags: NSEvent.ModifierFlags, functionDown: Bool? = nil) {
        var flags = flags
        // Arrow and F-key events carry AppKit's .function flag even without the Fn key.
        if let functionDown {
            if functionDown { flags.insert(.function) } else { flags.remove(.function) }
        }
        self = Self.table.reduce(into: []) {
            if flags.contains($1.event) { $0.insert($1.modifier) }
        }
    }

    /// Most keys carry the modifiers from the moment of the event. Navigation and F keys
    /// carry an implicit function flag, so only those need physical Fn disambiguation.
    static func recorded(_ flags: NSEvent.ModifierFlags, keyCode: UInt16, hardwareFn: Bool) -> Self {
        Self(flags, functionDown: KeyName.hasImplicitFunctionFlag(keyCode) ? hardwareFn : nil)
    }

    /// Carbon modifier masks, as `RegisterEventHotKey` and the system's symbolic hot keys use them.
    package init(carbon: Int) {
        self = Self.table.reduce(into: []) { if carbon & $1.carbon != 0 { $0.insert($1.modifier) } }
    }

    package var eventFlags: NSEvent.ModifierFlags {
        Self.table.reduce(into: []) { if contains($1.modifier) { $0.insert($1.event) } }
    }

    package var carbon: Int { Self.table.reduce(0) { contains($1.modifier) ? $0 | $1.carbon : $0 } }

    /// In the order macOS menus print them: ⌃⌥⇧⌘.
    package var symbols: String {
        Self.table.filter { contains($0.modifier) }.map(\.symbol).joined()
    }

    private static let table:
        [(modifier: ShortcutModifiers, event: NSEvent.ModifierFlags, carbon: Int, symbol: String)] =
            [
                (.control, .control, controlKey, "⌃"), (.option, .option, optionKey, "⌥"),
                (.shift, .shift, shiftKey, "⇧"), (.command, .command, cmdKey, "⌘"),
                (.function, .function, Int(kEventKeyModifierFnMask), "Fn "),
            ]

    fileprivate var isValid: Bool { Self.all.isSuperset(of: self) }
}

/// A Globe keyboard can send this virtual key in addition to the Fn modifier transition.
package enum FunctionKey {
    package static let code = UInt16(kVK_Function)
    package static let globe: UInt16 = 179

    package static var hardwareFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(CGEventSource.flagsState(.hidSystemState).rawValue))
    }
}

/// Coalesce the AppKit event and the hardware observation of the same physical edge.
/// A queued event may predate an edge already sampled on the main thread.
package struct FunctionKeyState {
    package private(set) var down: Bool
    private var changedAt: TimeInterval
    private var previousHold: Range<TimeInterval>?

    package init(down: Bool, at time: TimeInterval) {
        self.down = down
        changedAt = time
    }

    package mutating func changed(to value: Bool, at time: TimeInterval) -> Bool {
        guard time >= changedAt, value != down else { return false }
        if down { previousHold = changedAt..<time }
        down = value
        changedAt = time
        return true
    }

    func downForEvent(
        at time: TimeInterval, hardwareDown: Bool, lastHardwareFlagsChange: TimeInterval
    ) -> Bool {
        if time < changedAt { return previousHold?.contains(time) == true }
        // The next edge may already be visible in hardware but still queued behind this event.
        if hardwareDown != down, lastHardwareFlagsChange > time { return down }
        return hardwareDown
    }
}

/// Modifier keys that can be tapped on their own, including Fn; left and right keys differ.
package enum ModifierKey {
    private static let keys: [UInt16: (modifier: ShortcutModifiers, right: Bool)] = [
        UInt16(kVK_Control): (.control, false), UInt16(kVK_RightControl): (.control, true),
        UInt16(kVK_Option): (.option, false), UInt16(kVK_RightOption): (.option, true),
        UInt16(kVK_Shift): (.shift, false), UInt16(kVK_RightShift): (.shift, true),
        UInt16(kVK_Command): (.command, false), UInt16(kVK_RightCommand): (.command, true),
        UInt16(kVK_Function): (.function, false),
    ]

    package static func modifier(of keyCode: UInt16) -> ShortcutModifiers? {
        keys[keyCode]?.modifier
    }

    package static func isRight(_ keyCode: UInt16) -> Bool { keys[keyCode]?.right == true }

    /// Device flags describe the side that was down at the time of this event, even if the
    /// opposite side has changed again by the time the event reaches the monitor.
    static func isDown(_ code: UInt16, flags: NSEvent.ModifierFlags, previouslyDown: Bool) -> Bool {
        guard let key = keys[code], flags.contains(key.modifier.eventFlags) else { return false }
        let masks: (left: Int32, right: Int32)
        switch key.modifier {
        case .control: masks = (NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK)
        case .option: masks = (NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK)
        case .shift: masks = (NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK)
        case .command: masks = (NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK)
        default: return true  // Fn has one physical key.
        }
        if flags.rawValue & UInt(masks.left | masks.right) == 0 {
            // A keyboard that supplies only the family flag still identifies the changed key.
            return !previouslyDown
        }
        return flags.rawValue & UInt(key.right ? masks.right : masks.left) != 0
    }

    fileprivate static func title(of keyCode: UInt16) -> AppText? {
        guard let key = keys[keyCode] else { return nil }
        if key.modifier == .function { return AppText(verbatim: "Fn") }
        let name =
            switch key.modifier {
            case .control: "⌃ Control"
            case .option: "⌥ Option"
            case .shift: "⇧ Shift"
            default: "⌘ Command"
            }
        return AppText(
            "\(key.right ? "右" : "左") \(name)", "\(key.right ? "Right" : "Left") \(name)")
    }
}

/// The gesture that starts or stops capture from any app.
package enum CaptureShortcut: Hashable, Sendable {
    /// One modifier key pressed and released on its own.
    case modifierTap(keyCode: UInt16)
    /// Two taps of a modifier, used by the default openhoot-task binding.
    case modifierDoubleTap(keyCode: UInt16)
    case combinationDoubleTap(keyCode: UInt16, modifiers: ShortcutModifiers)
    /// Any key, with or without modifiers.
    case combination(keyCode: UInt16, modifiers: ShortcutModifiers)
    /// Mouse buttons use the numbers shown to the user, not zero-based event indices.
    case mouseButton(Int)
    case mouseDoubleTap(Int)

    static let mouseButtonRange = 4...8
    package static let standard = CaptureShortcut.modifierTap(keyCode: UInt16(kVK_RightOption))

    package static func saved(in defaults: UserDefaults = .standard) -> CaptureShortcut {
        defaults.string(forKey: AppPreferences.captureShortcutKey).flatMap(Self.init(storage:))
            ?? .standard
    }

    /// A modifier code, a key with modifier bits, or a mouse button number.
    package init?(storage: String) {
        let parts = storage.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        switch (parts.first, parts.count) {
        case ("mouse", 2), ("doubleMouse", 2):
            guard let number = Int(parts[1]), Self.mouseButtonRange.contains(number), String(number) == parts[1]
            else { return nil }
            self = parts[0] == "doubleMouse" ? .mouseDoubleTap(number) : .mouseButton(number)
        case ("tap", 2), ("double", 2):
            guard let keyCode = UInt16(parts[1]), ModifierKey.modifier(of: keyCode) != nil else {
                return nil
            }
            self =
                parts[0] == "double"
                ? .modifierDoubleTap(keyCode: keyCode) : .modifierTap(keyCode: keyCode)
        case ("key", 3), ("doubleKey", 3):
            guard let keyCode = UInt16(parts[1]), let bits = Int(parts[2]) else { return nil }
            let modifiers = ShortcutModifiers(rawValue: bits)
            guard modifiers.isValid, ModifierKey.modifier(of: keyCode) == nil else { return nil }
            self =
                parts[0] == "doubleKey"
                ? .combinationDoubleTap(keyCode: keyCode, modifiers: modifiers)
                : .combination(keyCode: keyCode, modifiers: modifiers)
        default: return nil
        }
    }

    package var storage: String {
        switch self {
        case .mouseButton(let number): "mouse:\(number)"
        case .mouseDoubleTap(let number): "doubleMouse:\(number)"
        case .modifierTap(let keyCode): "tap:\(keyCode)"
        case .modifierDoubleTap(let keyCode): "double:\(keyCode)"
        case .combinationDoubleTap(let code, let mods): "doubleKey:\(code):\(mods.rawValue)"
        case .combination(let keyCode, let modifiers): "key:\(keyCode):\(modifiers.rawValue)"
        }
    }

    /// Character keys are named after the current keyboard layout, so read this on the main thread.
    @MainActor package var title: AppText {
        switch self {
        case .mouseButton(let number), .mouseDoubleTap(let number):
            AppText("鼠标侧键 \(number)", "Mouse \(number)")
        case .modifierTap(let keyCode), .modifierDoubleTap(let keyCode):
            ModifierKey.title(of: keyCode) ?? AppText("按键 \(keyCode)", "Key \(keyCode)")
        case .combination(let keyCode, let modifiers), .combinationDoubleTap(let keyCode, let modifiers):
            KeyName.of(keyCode).prefixed(modifiers.symbols)
        }
    }

    package var isDoubleTap: Bool {
        switch self {
        case .modifierDoubleTap, .combinationDoubleTap, .mouseDoubleTap: true
        default: false
        }
    }

    package var physical: CaptureShortcut {
        switch self {
        case .mouseDoubleTap(let number): .mouseButton(number)
        case .modifierDoubleTap(let code): .modifierTap(keyCode: code)
        case .combinationDoubleTap(let code, let mods): .combination(keyCode: code, modifiers: mods)
        default: self
        }
    }

    package var doubleTap: CaptureShortcut {
        switch self {
        case .mouseButton(let number): .mouseDoubleTap(number)
        case .modifierTap(let code): .modifierDoubleTap(keyCode: code)
        case .combination(let code, let mods): .combinationDoubleTap(keyCode: code, modifiers: mods)
        default: self
        }
    }
}

package enum ShortcutPurpose: CaseIterable, Hashable, Sendable {
    case openHootInput, openHootTask

    /// Dictation leaves Escape to the editor, including while waiting for insertion.
    package var cancelKey: UInt16? { self == .openHootTask ? UInt16(kVK_Escape) : nil }
}

/// Independently stored bindings. The old shared preference is read only when a new binding is absent.
package struct CaptureShortcuts: Equatable, Sendable {
    package var openHootInput: CaptureShortcut
    package var openHootTask: CaptureShortcut

    package static let standard = CaptureShortcuts(
        openHootInput: .standard, openHootTask: .modifierDoubleTap(keyCode: UInt16(kVK_RightOption)))

    package subscript(_ purpose: ShortcutPurpose) -> CaptureShortcut {
        get { purpose == .openHootInput ? openHootInput : openHootTask }
        set {
            if purpose == .openHootInput { openHootInput = newValue } else { openHootTask = newValue }
        }
    }

    package static func saved(in defaults: UserDefaults = .standard) -> Self {
        let legacy = CaptureShortcut.saved(in: defaults)
        let input: CaptureShortcut
        let task: CaptureShortcut
        switch legacy {
        case .modifierTap(let keyCode), .modifierDoubleTap(let keyCode):
            input = .modifierTap(keyCode: keyCode)
            task = .modifierDoubleTap(keyCode: keyCode)
        case .combination, .combinationDoubleTap:
            input = .standard
            task = legacy
        case .mouseButton, .mouseDoubleTap:
            // The legacy preference only supported keyboard shortcuts.
            input = standard.openHootInput
            task = standard.openHootTask
        }
        let savedInput = defaults.string(forKey: AppPreferences.openHootInputShortcutKey)
            .flatMap(CaptureShortcut.init(storage:))
        let savedTask = defaults.string(forKey: AppPreferences.openHootTaskShortcutKey)
            .flatMap(CaptureShortcut.init(storage:))
        return Self(
            openHootInput: savedInput ?? input,
            openHootTask: savedTask ?? task)
    }

    package func save(in defaults: UserDefaults) {
        defaults.set(openHootInput.storage, forKey: AppPreferences.openHootInputShortcutKey)
        defaults.set(openHootTask.storage, forKey: AppPreferences.openHootTaskShortcutKey)
    }

    package func trigger(for physical: CaptureShortcut) -> ShortcutGesture.Trigger {
        if openHootInput.physical == physical {
            if openHootTask.physical == physical, openHootTask != openHootInput {
                return openHootInput.isDoubleTap ? .sharedTaskSingle : .shared
            }
            return openHootInput.isDoubleTap ? .doubleTapInput : .openHootInput
        }
        return openHootTask.isDoubleTap ? .doubleTapTask : .openHootTask
    }
}

/// Measures the same release-to-next-down interval as the global shortcut listener.
struct RecordedTaps {
    private(set) var first: CaptureShortcut?
    private var releasedAt: TimeInterval = 0
    private var secondDown = false

    func mouseBounced(_ button: Int, at time: TimeInterval) -> Bool {
        first == .mouseButton(button) && time - releasedAt < ShortcutTiming.bounce
    }

    mutating func began(_ key: CaptureShortcut, at time: TimeInterval) -> Bool {
        // A queued key-down from inside the first modifier press makes that press a chord.
        if first != nil, first != key, time < releasedAt {
            self = Self()
            return true
        }
        guard first == key, time >= releasedAt, time - releasedAt <= ShortcutTiming.doubleTap else {
            return false
        }
        secondDown = true
        return true
    }

    mutating func completed(_ key: CaptureShortcut, at time: TimeInterval) -> CaptureShortcut? {
        if let first { return key == first && secondDown ? first.doubleTap : first }
        first = key
        releasedAt = time
        return nil
    }
}

/// Turns what is pressed while recording into a shortcut: a modifier pressed and released with nothing
/// else in between, or any key, with or without modifiers (owner 2026-12-07: the person chooses,
/// even a key that types or an app's ⌘ command). Escape on its own cancels.
package struct ShortcutRecorder {
    package enum Outcome: Equatable {
        case pending
        case recorded(CaptureShortcut)
        case cancelled
    }

    private var lone: UInt16?
    /// Something else happened while modifiers were down, so releasing them records nothing.
    private var mixed = false

    package init() {}

    package mutating func modifiersChanged(keyCode: UInt16, modifiers: ShortcutModifiers)
        -> Outcome
    {
        if modifiers.isEmpty {
            defer {
                lone = nil
                mixed = false
            }
            return lone == keyCode && !mixed ? .recorded(.modifierTap(keyCode: keyCode)) : .pending
        }
        if lone == nil, !mixed, ModifierKey.modifier(of: keyCode) == modifiers {
            lone = keyCode
        } else {
            lone = nil
            mixed = true
        }
        return .pending
    }

    package mutating func keyDown(keyCode: UInt16, modifiers: ShortcutModifiers) -> Outcome {
        if keyCode == FunctionKey.globe {
            guard !mixed, lone == nil || lone == FunctionKey.code,
                modifiers.subtracting(.function).isEmpty
            else { return .pending }
            return .recorded(.modifierTap(keyCode: FunctionKey.code))
        }
        lone = nil
        mixed = !modifiers.isEmpty
        if keyCode == UInt16(kVK_Escape), modifiers.isEmpty { return .cancelled }
        return .recorded(.combination(keyCode: keyCode, modifiers: modifiers))
    }
}

/// How a key is printed in a shortcut: a symbol for keys that have one, the function key's name, or the
/// character the current layout types without modifiers.
enum KeyName {
    private static let named: [Int: AppText] = [
        kVK_Space: AppText("空格", "Space"), kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤",
        kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Help: "Help",
    ]
    private static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]

    static func hasImplicitFunctionFlag(_ code: UInt16) -> Bool {
        functionKeys.contains(Int(code))
            || [
                kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home,
                kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Help,
            ].contains(Int(code))
    }

    @MainActor static func of(_ keyCode: UInt16) -> AppText {
        if let name = named[Int(keyCode)] { return name }
        if let index = functionKeys.firstIndex(of: Int(keyCode)) {
            return AppText(verbatim: "F\(index + 1)")
        }
        if let character = layoutCharacter(keyCode) { return AppText(verbatim: character) }
        return AppText("按键 \(keyCode)", "Key \(keyCode)")
    }

    @MainActor private static func layoutCharacter(_ keyCode: UInt16) -> String? {
        guard
            let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
            let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = UnsafeRawPointer(bytes).withMemoryRebound(
            to: UCKeyboardLayout.self, capacity: 1
        ) { layout in
            UCKeyTranslate(
                layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, characters.count, &length,
                &characters)
        }
        let character = String(utf16CodeUnits: characters, count: length)
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return status == noErr && !character.isEmpty ? character : nil
    }
}

extension AppText {
    fileprivate func prefixed(_ prefix: String) -> AppText {
        AppText(prefix + chinese, prefix + english)
    }
}
