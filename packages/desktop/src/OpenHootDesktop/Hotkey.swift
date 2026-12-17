import AppKit
import Carbon.HIToolbox
import Observation
import OpenHootContracts
import OpenHootInterface

/// How long the presses of the shortcut take (owner 2026-12-06).
package enum ShortcutTiming {
    /// Held at least this long, a press is a long press: released, it ends what it started. A
    /// shorter one is a tap, and what it started goes on until the next press.
    package static let longPress = 0.5
    /// A press that goes down within this long after a tap came up is its second: a double tap.
    /// The 0.4 s from tap to tap before missed deliberate double taps too often (owner 2026-12-06).
    package static let doubleTap = 0.5
    /// A press sooner than this after the last one came up is the key bouncing, not a press.
    package static let bounce = 0.06
    /// How often a modifier press that is down looks for something else joining it: keys, clicks
    /// and scrolls show only in the session's counters.
    package static let joinCheck = Duration.milliseconds(30)
}

/// One change of the shortcut.
package enum ShortcutPress: Equatable {
    /// It went down on its own. `second`: the lone modifier came down again within
    /// `ShortcutTiming.doubleTap` of a tap.
    case down(second: Bool)
    /// No second tap followed a shared key whose single tap starts a task.
    case singleTapConfirmed
    /// It has stayed down `ShortcutTiming.longPress` with nothing else pressed.
    case held
    /// Something else joined it while it is down (another key, modifier, click or scroll): it is
    /// part of something else, an ⌥ arrow or a symbol typed with ⌥, and is no use of the shortcut.
    /// Reported at once, so what it started does not listen until it comes up.
    case joined
    /// It came up. `long`: it was down at least `longPress`. `alone`: no other key, modifier,
    /// click, drag or scroll while it was down; otherwise it was part of something else, a symbol
    /// typed with ⌥ or an ⌥-click, and is no use of the shortcut.
    case up(long: Bool, alone: Bool)
}

/// The presses of one modifier key on its own, from its modifier changes. A press counts when the
/// key goes down with no other modifier and no mouse button held; whether anything else was pressed
/// meanwhile shows when it comes up.
package struct ModifierPresses {
    package let keyCode: UInt16
    private let held: NSEvent.ModifierFlags
    /// The key is down: since when, the session's other-input count then, whether this press
    /// counts, and whether something else joined it meanwhile (another modifier changed, or a
    /// join was reported).
    private var press: (at: TimeInterval, otherInputs: UInt64, counts: Bool, mixed: Bool)?
    private var lastUp: TimeInterval = -.infinity
    /// When the last tap came up, until the next press.
    private var lastTap: TimeInterval?

    /// Nil unless the key code is one of the modifier keys in `ModifierKey`.
    package init?(keyCode: UInt16) {
        guard let modifier = ModifierKey.modifier(of: keyCode) else { return nil }
        self.keyCode = keyCode
        held = modifier.eventFlags
    }

    /// When the counted press now down went down; nil when none is.
    package var pressedAt: TimeInterval? { press?.counts == true ? press?.at : nil }

    /// Feed every modifier change.
    package mutating func modifiersChanged(
        keyCode: UInt16, modifiers: NSEvent.ModifierFlags, at time: TimeInterval,
        otherInputs: UInt64, mouseDown: Bool = false
    ) -> ShortcutPress? {
        let down = modifiers.intersection([.option, .command, .control, .shift, .function])
        guard keyCode == self.keyCode else {
            guard let pressed = press, !pressed.mixed else { return nil }
            press?.mixed = true
            return pressed.counts ? .joined : nil
        }
        guard let pressed = press else {
            // Some keyboards repeat the release: a change without the modifier is no press.
            guard down.contains(held) else { return nil }
            let counts = down == held && !mouseDown && time - lastUp >= ShortcutTiming.bounce
            press = (time, otherInputs, counts, false)
            guard counts else { return nil }
            let second = lastTap.map { time - $0 <= ShortcutTiming.doubleTap } ?? false
            lastTap = nil
            return .down(second: second)
        }
        // The other key of the same modifier may still hold its flag: any change of this key
        // while it is down is it coming up.
        press = nil
        lastUp = time
        guard pressed.counts else { return nil }
        let long = time - pressed.at >= ShortcutTiming.longPress
        let alone = !pressed.mixed && otherInputs == pressed.otherInputs
        lastTap = !long && alone ? time : nil
        return .up(long: long, alone: alone)
    }

    /// Whether a key, click or scroll has just joined the counted press now down: `otherInputs`
    /// moved since it went down. Reported once; the press then comes up as not alone.
    package mutating func joins(otherInputs: UInt64) -> Bool {
        guard let pressed = press, otherInputs != pressed.otherInputs else { return false }
        return join()
    }

    /// A registered key combination joined this modifier, before its key counter is polled.
    package mutating func join() -> Bool {
        guard let pressed = press, pressed.counts, !pressed.mixed else { return false }
        press?.mixed = true
        return true
    }

    /// Whether the press now down has been down `longPress` by `time` with nothing else pressed.
    package func holds(at time: TimeInterval, otherInputs: UInt64) -> Bool {
        guard let press, press.counts, !press.mixed, otherInputs == press.otherInputs else {
            return false
        }
        return time - press.at >= ShortcutTiming.longPress
    }
}

/// Compare input counters only while a registered key is held. Repeats of that key
/// increment keyDown too; key releases and the key map distinguish another key.
struct CombinationPress {
    let at: TimeInterval
    let keyDowns: UInt32
    let keyUps: UInt32
    let pointerInputs: UInt64
    var mixed = false

    init(at: TimeInterval) {
        self.at = at
        keyDowns = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        keyUps = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp)
        pointerInputs = HotkeyMonitor.pointerInputCount()
    }

    func includesModifierDown(at time: TimeInterval, through end: TimeInterval = .infinity) -> Bool {
        time > at && time <= end
    }

    func joined(keyCode: UInt16, releasing: Bool, lastModifierDown: TimeInterval, at time: TimeInterval) -> Bool {
        if mixed || includesModifierDown(at: lastModifierDown, through: time) { return true }
        if pointerInputs != HotkeyMonitor.pointerInputCount() { return true }
        if CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown) == keyDowns {
            return false
        }
        let releases = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp) &- keyUps
        if releases > (releasing ? 1 : 0) { return true }
        var keys: KeyMap = (.init(), .init(), .init(), .init())
        let word = type(of: keys.0)
        withUnsafeMutablePointer(to: &keys) { map in
            map.withMemoryRebound(to: word, capacity: 4) { GetKeys($0) }
        }
        return withUnsafeBytes(of: keys) { (bytes: UnsafeRawBufferPointer) -> Bool in
            for code in 0..<128 {
                let mask = UInt8(1) << (code % 8)
                guard bytes[code / 8] & mask != 0 else { continue }
                let pressedKey = UInt16(code)
                if pressedKey != keyCode, code != kVK_CapsLock, ModifierKey.modifier(of: pressedKey) == nil {
                    return true
                }
            }
            return false
        }
    }
}

/// What the presses of either binding do. A press starts its assigned mode at once; the default
/// shared modifier uses one press for input and two for a task. Released quickly, what it started goes on
/// until the next press; held, it ends when released. Every end is one press. The second press of a
/// double press that started dictation turns it into a spoken task (#416). A press that something
/// else joins drops what it started as soon as that shows.
package struct ShortcutGesture {
    package enum Listening: Equatable { case openHootInput, openHootTask }
    package enum Trigger: Hashable {
        case openHootInput, openHootTask, doubleTapInput, doubleTapTask, sharedTaskSingle
        /// A modifier shared by single-tap input and double-tap task bindings.
        case shared
    }

    package enum Use: Equatable {
        case startOpenHootInput
        case startOpenHootTask
        /// The second press of a double press while the dictation the first one started still
        /// listens: drop it without typing anything and start a spoken task instead.
        case upgradeToOpenHootTask
        /// The press that started what listens is held: it ends when released.
        case hold
        /// End what listens: dictation types its words, a spoken task's request is judged.
        case finish
        /// The press that started what listens is part of something else: drop it silently.
        case discard
    }

    private enum Role {
        case starts, ends, ignore, trailingEnd, possibleSingleTask, waitingForSecond
    }
    private var roles: [Trigger: Role] = [:]
    private var endedBy: Trigger?
    private var automaticEnd: (trigger: Trigger, time: TimeInterval)?

    package init() {}

    package mutating func listeningEnded(at time: TimeInterval, trigger: Trigger = .shared) {
        roles.removeAll()
        automaticEnd = (trigger, time)
    }

    package mutating func use(
        _ press: ShortcutPress, listening: Listening?, trigger: Trigger,
        at time: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Use? {
        switch press {
        case .down(let second):
            let justEnded =
                automaticEnd.map {
                    $0.trigger == trigger && time - $0.time <= ShortcutTiming.doubleTap
                } ?? false
            let trailing = second && endedBy == trigger
            automaticEnd = nil
            endedBy = nil
            if listening == nil {
                if trailing || justEnded {
                    roles[trigger] = justEnded ? .trailingEnd : .ignore
                    return nil
                }
                if !second {
                    switch trigger {
                    case .doubleTapInput, .doubleTapTask:
                        roles[trigger] = .ignore
                        return nil
                    case .sharedTaskSingle:
                        roles[trigger] = .possibleSingleTask
                        return nil
                    default: break
                    }
                }
                roles = [trigger: .starts]
                switch trigger {
                case .openHootInput, .doubleTapInput, .sharedTaskSingle: return .startOpenHootInput
                case .shared: return second ? .startOpenHootTask : .startOpenHootInput
                case .openHootTask, .doubleTapTask: return .startOpenHootTask
                }
            }
            if listening == .openHootInput, second, trigger == .shared {
                roles = [trigger: .starts]
                return .upgradeToOpenHootTask
            }
            roles[trigger] = .ends
            return nil
        case .held:
            if roles[trigger] == .possibleSingleTask, listening == nil {
                roles = [trigger: .starts]
                return .startOpenHootTask
            }
            return roles[trigger] == .starts ? .hold : nil
        case .joined:
            guard roles.removeValue(forKey: trigger) == .starts else { return nil }
            roles.removeAll()
            return .discard
        case .singleTapConfirmed:
            guard roles[trigger] == .waitingForSecond else { return nil }
            roles.removeValue(forKey: trigger)
            return listening == nil ? .startOpenHootTask : nil
        case .up(let long, let alone):
            switch roles.removeValue(forKey: trigger) {
            case .starts?:
                guard alone, !long else {
                    roles.removeAll()
                    return alone ? .finish : .discard
                }
            case .ends? where alone:
                roles.removeAll()
                endedBy = trigger
                return .finish
            case .trailingEnd? where alone: endedBy = trigger
            case .possibleSingleTask? where long && alone:
                // Release beat the hold poll. Start a latched task so it has time to listen.
                return listening == nil ? .startOpenHootTask : nil
            case .possibleSingleTask? where alone:
                roles[trigger] = .waitingForSecond
            default: break
            }
            return nil
        }
    }
}

/// Remember the destination of a press even when the gesture cannot start recording yet.
/// A missing origin for a deferred start must never be replaced by the new frontmost app.
package struct ShortcutCapture<Origin> {
    private var gesture = ShortcutGesture()
    private var pending: (trigger: ShortcutGesture.Trigger, origin: Origin, released: Bool)?

    package init() {}

    package mutating func cancelPending() {
        if pending?.trigger == .sharedTaskSingle { gesture = ShortcutGesture() }
        pending = nil
    }

    package mutating func listeningEnded(at time: TimeInterval, trigger: ShortcutGesture.Trigger) {
        cancelPending()
        gesture.listeningEnded(at: time, trigger: trigger)
    }

    package mutating func use(
        _ press: ShortcutPress, listening: ShortcutGesture.Listening?, trigger: ShortcutGesture.Trigger,
        at time: TimeInterval = ProcessInfo.processInfo.systemUptime, current: () -> Origin
    ) -> (ShortcutGesture.Use, Origin?)? {
        let use = gesture.use(press, listening: listening, trigger: trigger, at: time)
        let first = pending?.trigger == trigger ? pending : nil
        var origin: Origin?
        switch press {
        case .down(let second):
            pending = nil
            if trigger == .doubleTapTask || trigger == .sharedTaskSingle || trigger == .shared {
                if second {
                    // The monitor pairs taps by event time, even when callbacks run late.
                    // Double-tap dictation starts now, so check the field's privacy again.
                    if let first, first.released {
                        origin = use == .startOpenHootInput ? current() : first.origin
                    } else if use == .upgradeToOpenHootTask || use == .startOpenHootInput {
                        gesture = ShortcutGesture()
                        return nil
                    }
                } else if listening == nil {
                    let start = current()
                    pending = (trigger, start, false)
                    origin = start
                }
            } else if use == .startOpenHootInput || use == .startOpenHootTask {
                origin = current()
            }
        case .up(long: false, alone: true):
            if first != nil { pending?.released = true }
        case .held, .up(long: true, alone: true), .singleTapConfirmed:
            if first != nil { pending = nil }
            if use == .startOpenHootTask {
                guard let first else { return nil }
                origin = first.origin
            }
        case .joined, .up(_, alone: false):
            if first != nil { pending = nil }
        }
        return use.map { ($0, origin) }
    }
}

package enum HotkeyError: AppTextError, Equatable {
    case reservedBySystem
    case takenByAnotherApp
    case unavailable(OSStatus)
    case unsupportedKey
    case duplicateBinding

    package var message: AppText {
        switch self {
        case .reservedBySystem:
            AppText(
                "macOS 已把这个组合键用作系统快捷键，请换一个",
                "macOS already uses this as a system shortcut. Choose another one")
        case .takenByAnotherApp:
            AppText(
                "另一个应用已独占这个组合键，请换一个",
                "Another app already holds this shortcut. Choose another one")
        case .unavailable(let status):
            AppText(
                "无法注册这个组合键，可能已被其他应用占用（\(status)）",
                "This shortcut could not be registered; another app may be using it (\(status))")
        case .duplicateBinding:
            AppText(
                "这个快捷键已用于另一种语音功能，请换一个",
                "The other voice mode already uses this shortcut. Choose another one")
        case .unsupportedKey:
            AppText("不支持把这个按键作为快捷键", "This key cannot be used as a shortcut")
        }
    }
}

/// Distinguishes this app's Carbon hot key from any other: 'VOIC'.
private let hotKeySignature: OSType = 0x564F_4943

/// A listening toggle has no hold or double-tap gesture. It cannot share the physical
/// key of a capture shortcut, even when that shortcut requires two presses.
struct SkydiveShortcut {
    static let id: UInt32 = 3
    static let standard = CaptureShortcut.combination(keyCode: UInt16(kVK_Space), modifiers: [.control, .shift])
    private var down = false

    static func validate(_ candidate: CaptureShortcut, against shortcuts: CaptureShortcuts) throws(HotkeyError) {
        guard !ShortcutPurpose.allCases.contains(where: { shortcuts[$0].physical == candidate.physical }) else {
            throw .duplicateBinding
        }
        guard case .combination(let code, let modifiers) = candidate, code != kVK_Escape,
            !modifiers.intersection([.control, .command, .option, .function]).isEmpty
        else { throw .unsupportedKey }
    }

    mutating func toggles(pressed: Bool) -> Bool {
        defer { down = pressed }
        return pressed && !down
    }
}

/// Monitors the independently chosen dictation and spoken task bindings from any app.
///
/// A modifier tap is watched through modifier changes, which reach a global NSEvent monitor without Input
/// Monitoring or Accessibility permission; the session's key and click counters reveal whether something
/// else was pressed while the modifier was down (key-down events themselves would need permission). A key
/// combination is registered with Carbon's hot-key API, which needs no permission either.
@MainActor @Observable
package final class HotkeyMonitor {
    package private(set) var shortcuts: CaptureShortcuts
    package private(set) var titles: [ShortcutPurpose: AppText] = [:]
    package private(set) var problems: [ShortcutPurpose: AppText] = [:]
    package private(set) var recordingPurpose: ShortcutPurpose?
    package var recording: Bool { recordingPurpose != nil || recordingSkydive }
    package private(set) var recordingSkydive = false
    package private(set) var skydiveShortcut: CaptureShortcut?
    package private(set) var skydiveProblem: AppText?
    package private(set) var skydiveNotice: AppText?
    package private(set) var skydiveTitle: AppText?
    @ObservationIgnored package var onSkydivePress: (() -> Void)?
    @ObservationIgnored private var skydiveEnabled = false
    var enabledSkydiveShortcut: CaptureShortcut? { skydiveEnabled ? skydiveShortcut : nil }
    @ObservationIgnored private var skydivePress = SkydiveShortcut()
    package private(set) var notice: AppText?
    private var noticePurpose: ShortcutPurpose?

    package func title(for purpose: ShortcutPurpose) -> AppText { titles[purpose]! }
    package func problem(for purpose: ShortcutPurpose) -> AppText? { problems[purpose] }
    package func notice(for purpose: ShortcutPurpose) -> AppText? {
        noticePurpose == purpose ? notice : nil
    }
    package var openHootTaskGesture: AppText {
        gestureTitle(for: .openHootTask)
    }

    package func gestureTitle(for purpose: ShortcutPurpose) -> AppText {
        let title = title(for: purpose)
        return shortcuts[purpose].isDoubleTap
            ? AppText("双击\(title.chinese)", "Double-tap \(title.english)")
            : AppText("按\(title.chinese)", "Press \(title.english)")
    }

    @ObservationIgnored package var onPress: ((ShortcutPress, ShortcutGesture.Trigger) -> Void)?
    @ObservationIgnored package var onChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var started = false
    @ObservationIgnored private var presses: [UInt16: ModifierPresses] = [:]
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private var hotKeys: [UInt32: EventHotKeyRef] = [:]
    @ObservationIgnored private var combinations: [UInt32: CaptureShortcut] = [:]
    @ObservationIgnored private var downModifiers: Set<UInt16> = []
    @ObservationIgnored private var lastModifierDown: TimeInterval = -.infinity
    @ObservationIgnored private var heldCombinations: [UInt32: CombinationPress] = [:]
    @ObservationIgnored private var holdChecks: [CaptureShortcut: Task<Void, Never>] = [:]
    @ObservationIgnored private var recorder = ShortcutRecorder()
    @ObservationIgnored private var recordingTaps = RecordedTaps()
    @ObservationIgnored private var recordingKey: (code: UInt16, shortcut: CaptureShortcut)?
    @ObservationIgnored private var recordingTimeout: Task<Void, Never>?
    @ObservationIgnored private var lastFnRelease: TimeInterval = -.infinity
    @ObservationIgnored private var lastFnSample: TimeInterval = 0
    @ObservationIgnored private var singleTaskTimeout: Task<Void, Never>?
    @ObservationIgnored private var lastCombinationTap: [UInt32: TimeInterval] = [:]
    @ObservationIgnored private var recordingMonitor: Any?
    @ObservationIgnored private var functionState: FunctionKeyState?
    @ObservationIgnored private var functionPoll: Task<Void, Never>?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var layoutObserver: NSObjectProtocol?

    private let modifierInput: () -> (count: UInt64, mouseDown: Bool)

    package convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults) { (Self.otherInputCount(), NSEvent.pressedMouseButtons != 0) }
    }

    init(defaults: UserDefaults, modifierInput: @escaping () -> (count: UInt64, mouseDown: Bool)) {
        self.modifierInput = modifierInput
        self.defaults = defaults
        shortcuts = CaptureShortcuts.saved(in: defaults)
        // An empty string is a deliberate clear, while an absent preference offers the default.
        if let saved = defaults.string(forKey: AppPreferences.skydiveShortcutKey) {
            skydiveShortcut = CaptureShortcut(storage: saved)
        } else {
            skydiveShortcut = SkydiveShortcut.standard
        }
        skydiveEnabled = AppPreferences.skydiveEnabled(in: defaults)
        refreshTitles()
    }

    package func setSkydiveEnabled(_ enabled: Bool) {
        guard skydiveEnabled != enabled else { return }
        skydiveEnabled = enabled
        skydiveNotice = nil
        if recordingSkydive { endRecording() }
        guard started, !recording else { return }
        deactivate()
        activateSaved()
    }

    package func clearSkydiveShortcut() {
        endRecording()
        skydiveShortcut = nil
        skydiveTitle = nil
        defaults.set("", forKey: AppPreferences.skydiveShortcutKey)
        skydiveNotice = nil
        skydiveProblem = nil
        if started {
            deactivate()
            activateSaved()
        }
    }

    package func resetSkydiveShortcut() {
        endRecording()
        setSkydiveShortcut(SkydiveShortcut.standard)
    }

    private func setSkydiveShortcut(_ candidate: CaptureShortcut) {
        guard skydiveEnabled else { return }
        deactivate()
        do throws(HotkeyError) {
            try SkydiveShortcut.validate(candidate, against: shortcuts)
            try activate(candidate, id: SkydiveShortcut.id)
            skydiveShortcut = candidate
            skydiveTitle = candidate.title
            skydiveNotice = nil
            defaults.set(candidate.storage, forKey: AppPreferences.skydiveShortcutKey)
        } catch {
            skydiveNotice = error.message
        }
        activateSaved()
    }

    package func start() {
        guard !started else { return }
        started = true
        let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) {
            [weak self] event in
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags
            let time = event.timestamp
            MainActor.assumeIsolated {
                self?.received(keyCode: keyCode, modifiers: modifiers, time: time)
            }
        }
        // The global monitor does not see events addressed to this app, e.g. while its panel is clicked.
        let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags
            let time = event.timestamp
            MainActor.assumeIsolated {
                self?.received(keyCode: keyCode, modifiers: modifiers, time: time)
            }
            return event
        }
        monitors = [global, local].compactMap { $0 }
        layoutObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.refreshTitles() } }
        activateSaved()
    }

    private func refreshTitles() {
        skydiveTitle = skydiveShortcut?.title
        let latest = Dictionary(
            uniqueKeysWithValues: ShortcutPurpose.allCases.map { ($0, shortcuts[$0].title) })
        guard latest != titles else { return }
        titles = latest
        onChange?()
    }

    /// Records the next shortcut pressed in this app and switches to it. The current shortcut is paused
    /// meanwhile, so pressing it is recorded instead of used. Leaving the window cancels.
    package func beginRecording(for purpose: ShortcutPurpose) { beginRecording(purpose) }

    package func recordSkydiveShortcut() {
        guard skydiveEnabled else { return }
        beginRecording(nil)
    }

    private func beginRecording(_ purpose: ShortcutPurpose?) {
        guard started else { return }
        endRecording()
        deactivate()
        recorder = ShortcutRecorder()
        notice = nil
        noticePurpose = nil
        recordingPurpose = purpose
        recordingSkydive = purpose == nil
        skydiveNotice = nil
        startWatchingFunctionKey()
        recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) {
            [weak self] event in
            MainActor.assumeIsolated { self?.recordEvent(event) }
            return event.type == .flagsChanged ? event : nil
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.cancelRecording() } }
    }

    /// Also clears the last notice, so leaving Settings does not keep an old complaint.
    package func cancelRecording() {
        notice = nil
        guard recording else { return }
        endRecording()
        activateSaved()
    }

    package func restoreStandard(for purpose: ShortcutPurpose) {
        endRecording()
        notice = nil
        noticePurpose = purpose
        do { try switchTo(CaptureShortcuts.standard[purpose], for: purpose) } catch {
            notice = error.message
        }
    }

    func recordEvent(_ event: NSEvent) {
        guard recording else { return }
        let code = event.keyCode
        let time = event.timestamp
        switch event.type {
        case .flagsChanged:
            if !recordingSkydive, code != FunctionKey.code {
                recordModifier(code, flags: event.modifierFlags, at: time)
            }
        case .keyUp:
            if let key = recordingKey, key.code == code {
                recordingKey = nil
                if recordingSkydive {
                    endRecording()
                    setSkydiveShortcut(key.shortcut)
                } else {
                    completeRecordedTap(key.shortcut, at: time)
                }
            }
        case .keyDown:
            guard !event.isARepeat else { return }
            if code == FunctionKey.globe,
                functionState?.down == true || abs(time - lastFnRelease) < ShortcutTiming.bounce
            {
                return
            }
            let flags = ShortcutModifiers.recorded(
                event.modifierFlags, keyCode: code,
                hardwareFn: functionState?.downForEvent(
                    at: time, hardwareDown: FunctionKey.hardwareFlags.contains(.function),
                    lastHardwareFlagsChange: ProcessInfo.processInfo.systemUptime
                        - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .flagsChanged)) ?? false)
            switch recorder.keyDown(keyCode: code, modifiers: flags) {
            case .cancelled: cancelRecording()
            case .recorded(let shortcut):
                beginRecordedTap(shortcut, at: time)
                recordingKey = (code, shortcut)
            case .pending: break
            }
        default: break
        }
    }

    private func recordModifier(_ code: UInt16, flags: NSEvent.ModifierFlags, at time: TimeInterval) {
        let modifiers = ShortcutModifiers(flags)
        if let family = ModifierKey.modifier(of: code), modifiers == family {
            beginRecordedTap(.modifierTap(keyCode: code), at: time)
        }
        if code == FunctionKey.code, !flags.contains(.function) { lastFnRelease = time }
        if case .recorded(let key) = recorder.modifiersChanged(keyCode: code, modifiers: modifiers) {
            completeRecordedTap(key, at: time)
        } else if modifiers.isEmpty, recordingKey == nil, recordingTimeout == nil,
            let first = recordingTaps.first
        {
            saveRecording(first)
        }
    }

    private func beginRecordedTap(_ shortcut: CaptureShortcut, at time: TimeInterval) {
        if recordingTaps.began(shortcut, at: time) {
            recordingTimeout?.cancel()
            recordingTimeout = nil
        }
    }

    private func completeRecordedTap(_ shortcut: CaptureShortcut, at time: TimeInterval) {
        if let choice = recordingTaps.completed(shortcut, at: time) {
            saveRecording(choice)
        } else {
            recordingTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(ShortcutTiming.doubleTap))
                guard !Task.isCancelled else { return }
                self?.commitSingleRecording()
            }
        }
    }

    func commitSingleRecording() {
        if let first = recordingTaps.first { saveRecording(first) }
    }

    private func saveRecording(_ choice: CaptureShortcut) {
        guard let purpose = recordingPurpose else { return }
        endRecording()
        noticePurpose = purpose
        do { try switchTo(choice, for: purpose) } catch { notice = error.message }
    }

    private func endRecording() {
        recordingTimeout?.cancel()
        recordingTimeout = nil
        recordingTaps = RecordedTaps()
        recordingKey = nil
        lastFnRelease = -.infinity
        if let recordingMonitor { NSEvent.removeMonitor(recordingMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        stopWatchingFunctionKey()
        recordingMonitor = nil
        resignObserver = nil
        recordingPurpose = nil
        recordingSkydive = false
    }

    /// A rejected binding leaves both saved bindings active and unchanged.
    package func switchTo(_ candidate: CaptureShortcut, for purpose: ShortcutPurpose)
        throws(HotkeyError)
    {
        let other = shortcuts[purpose == .openHootInput ? .openHootTask : .openHootInput]
        deactivate()
        do throws(HotkeyError) {
            guard candidate != other else { throw .duplicateBinding }
            if candidate.physical == enabledSkydiveShortcut?.physical { throw .duplicateBinding }
            try activate(candidate, id: purpose == .openHootInput ? 1 : 2)
        } catch {
            deactivate()
            activateSaved()
            throw error
        }
        shortcuts[purpose] = candidate
        shortcuts.save(in: defaults)
        activateSaved(keeping: purpose)
        refreshTitles()
        onChange?()
    }

    private func activateSaved(keeping registered: ShortcutPurpose? = nil) {
        problems = [:]
        for (index, purpose) in ShortcutPurpose.allCases.enumerated() {
            if purpose == registered { continue }
            if purpose == .openHootTask, shortcuts.openHootInput == shortcuts.openHootTask {
                problems[purpose] = HotkeyError.duplicateBinding.message
                continue
            }
            do { try activate(shortcuts[purpose], id: UInt32(index + 1)) } catch {
                problems[purpose] = error.message
            }
        }
        skydiveProblem = nil
        if let skydiveShortcut = enabledSkydiveShortcut {
            do throws(HotkeyError) {
                try SkydiveShortcut.validate(skydiveShortcut, against: shortcuts)
                try activate(skydiveShortcut, id: SkydiveShortcut.id)
            } catch {
                skydiveProblem = error.message
            }
        }
        if started, presses[FunctionKey.code] != nil { startWatchingFunctionKey() }
        onChange?()
    }

    private func activate(_ shortcut: CaptureShortcut, id: UInt32) throws(HotkeyError) {
        let physical = shortcut.physical
        switch physical {
        case .modifierTap(let keyCode), .modifierDoubleTap(let keyCode):
            guard let watcher = ModifierPresses(keyCode: keyCode) else { throw .unsupportedKey }
            if presses[keyCode] == nil { presses[keyCode] = watcher }
        case .combination(let keyCode, let modifiers), .combinationDoubleTap(let keyCode, let modifiers):
            if combinations.values.contains(physical) { return }
            if Self.reservedBySystem(keyCode: keyCode, modifiers: modifiers) {
                throw .reservedBySystem
            }
            try installHandler()
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(keyCode), UInt32(modifiers.carbon),
                EventHotKeyID(signature: hotKeySignature, id: id), GetApplicationEventTarget(),
                OptionBits(kEventHotKeyExclusive), &reference)
            if status == eventHotKeyExistsErr { throw .takenByAnotherApp }
            guard status == noErr, let reference else { throw .unavailable(status) }
            hotKeys[id] = reference
            combinations[id] = physical
        }
    }

    private func deactivate() {
        stopWatchingFunctionKey()
        presses = [:]
        for check in holdChecks.values { check.cancel() }
        holdChecks = [:]
        for key in hotKeys.values { UnregisterEventHotKey(key) }
        hotKeys = [:]
        combinations = [:]
        heldCombinations = [:]
        skydivePress = SkydiveShortcut()
        lastModifierDown = -.infinity
        lastCombinationTap = [:]
        singleTaskTimeout?.cancel()
        singleTaskTimeout = nil
    }

    private func installHandler() throws(HotkeyError) {
        guard handler == nil else { return }
        var types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        // The handler is never removed, so it keeps the monitor it calls alive for the app's lifetime.
        let context = Unmanaged.passRetained(self)
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil,
                    &id)
                guard status == noErr, id.signature == hotKeySignature else {
                    return OSStatus(eventNotHandledErr)
                }
                let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(context).takeUnretainedValue()
                let time = GetEventTime(event)
                MainActor.assumeIsolated { monitor.hotKeyChanged(id: id.id, pressed: pressed, at: time) }
                return noErr
            }, types.count, &types, context.toOpaque(), &handler)
        guard status == noErr else {
            context.release()
            throw .unavailable(status)
        }
    }

    private func emit(_ press: ShortcutPress, for shortcut: CaptureShortcut) {
        let trigger = shortcuts.trigger(for: shortcut)
        onPress?(press, trigger)
        if trigger == .sharedTaskSingle {
            if case .down = press { singleTaskTimeout?.cancel() }
            if case .up(long: false, alone: true) = press {
                singleTaskTimeout?.cancel()
                singleTaskTimeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(ShortcutTiming.doubleTap))
                    guard !Task.isCancelled else { return }
                    self?.onPress?(.singleTapConfirmed, trigger)
                }
            }
        }
    }

    private func hotKeyChanged(id: UInt32, pressed: Bool, at now: TimeInterval) {
        guard let shortcut = combinations[id], case .combination(let code, _) = shortcut else { return }
        if id == SkydiveShortcut.id {
            if enabledSkydiveShortcut != nil, skydivePress.toggles(pressed: pressed) {
                joinOtherKeys()
                onSkydivePress?()
            }
            return
        }
        if pressed, heldCombinations[id] == nil {
            joinOtherKeys()
            heldCombinations[id] = CombinationPress(at: now)
            let second =
                lastCombinationTap.removeValue(forKey: id).map { now - $0 <= ShortcutTiming.doubleTap }
                ?? false
            emit(.down(second: second), for: shortcut)
            holdChecks[shortcut]?.cancel()
            holdChecks[shortcut] = Task { [weak self] in
                var held = false
                while !Task.isCancelled {
                    try? await Task.sleep(for: ShortcutTiming.joinCheck)
                    guard !Task.isCancelled, let self, let press = self.heldCombinations[id],
                        press.at == now
                    else { return }
                    let time = ProcessInfo.processInfo.systemUptime
                    if press.joined(keyCode: code, releasing: false, lastModifierDown: self.lastModifierDown, at: time)
                    {
                        self.joinCombination(id)
                        return
                    }
                    if !held, time - now >= ShortcutTiming.longPress {
                        held = true
                        self.emit(.held, for: shortcut)
                    }
                }
            }
        } else if !pressed, let press = heldCombinations.removeValue(forKey: id) {
            holdChecks.removeValue(forKey: shortcut)?.cancel()
            let long = now - press.at >= ShortcutTiming.longPress
            let alone = !press.joined(keyCode: code, releasing: true, lastModifierDown: lastModifierDown, at: now)
            if !long, alone { lastCombinationTap[id] = now }
            emit(.up(long: long, alone: alone), for: shortcut)
        }
    }

    private func joinOtherKeys() {
        for other in Array(heldCombinations.keys) { joinCombination(other) }
        for keyCode in Array(presses.keys) where presses[keyCode]?.join() == true {
            let modifier = CaptureShortcut.modifierTap(keyCode: keyCode)
            holdChecks.removeValue(forKey: modifier)?.cancel()
            emit(.joined, for: modifier)
        }
    }

    private func joinCombination(_ id: UInt32) {
        guard heldCombinations[id]?.mixed == false, let shortcut = combinations[id] else { return }
        heldCombinations[id]?.mixed = true
        holdChecks.removeValue(forKey: shortcut)?.cancel()
        emit(.joined, for: shortcut)
    }

    // macOS can handle Globe before AppKit delivers flagsChanged to the focused window.
    // Sample only while recording or while a standalone Fn shortcut is actually in use.
    private func startWatchingFunctionKey() {
        guard functionPoll == nil else { return }
        functionState = FunctionKeyState(
            down: FunctionKey.hardwareFlags.contains(.function), at: ProcessInfo.processInfo.systemUptime)
        lastFnSample = ProcessInfo.processInfo.systemUptime
        functionPoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, let self else { return }
                self.sampleFunctionKey(FunctionKey.hardwareFlags, at: ProcessInfo.processInfo.systemUptime)
            }
        }
    }

    func sampleFunctionKey(
        _ flags: NSEvent.ModifierFlags, at time: TimeInterval, secondsSinceKeyDown: TimeInterval? = nil
    ) {
        let previousSample = lastFnSample
        lastFnSample = time
        guard let functionState, flags.contains(.function) != functionState.down else { return }
        let joined =
            flags.contains(.function) && !recording
            && (secondsSinceKeyDown
                ?? CGEventSource.secondsSinceLastEventType(
                    .combinedSessionState, eventType: .keyDown)) < time - previousSample
        received(keyCode: FunctionKey.code, modifiers: flags, time: time, joinedBeforeSample: joined)
    }

    private func stopWatchingFunctionKey() {
        functionPoll?.cancel()
        functionPoll = nil
        functionState = nil
    }

    private func received(
        keyCode: UInt16, modifiers: NSEvent.ModifierFlags, time: TimeInterval,
        joinedBeforeSample: Bool = false
    ) {
        if keyCode == FunctionKey.code, functionState != nil {
            guard functionState?.changed(to: modifiers.contains(.function), at: time) == true else { return }
            if recording {
                if !recordingSkydive { recordModifier(keyCode, flags: modifiers, at: time) }
                return
            }
        }
        if ModifierKey.isDown(keyCode, flags: modifiers, previouslyDown: downModifiers.contains(keyCode)) {
            downModifiers.insert(keyCode)
            lastModifierDown = max(lastModifierDown, time)
            for (id, chord) in heldCombinations where chord.includesModifierDown(at: time) { joinCombination(id) }
        } else {
            downModifiers.remove(keyCode)
        }
        // Send joins before a different modifier's down, independently of dictionary order.
        guard !presses.isEmpty else { return }
        let input = modifierInput()
        var changes: [(UInt16, ShortcutPress)] = []
        for watched in Array(presses.keys) {
            if let press = presses[watched]?.modifiersChanged(
                keyCode: keyCode, modifiers: modifiers, at: time,
                otherInputs: input.count, mouseDown: joinedBeforeSample || input.mouseDown)
            {
                changes.append((watched, press))
            }
        }
        for (watched, press) in changes.filter({ $0.1 == .joined })
            + changes.filter({ $0.1 != .joined })
        {
            let shortcut = CaptureShortcut.modifierTap(keyCode: watched)
            if case .down = press, let downAt = presses[watched]?.pressedAt {
                watchPress(keyCode: watched, downAt: downAt)
            } else {
                holdChecks.removeValue(forKey: shortcut)?.cancel()
            }
            emit(press, for: shortcut)
        }
    }

    private func watchPress(keyCode: UInt16, downAt: TimeInterval) {
        let shortcut = CaptureShortcut.modifierTap(keyCode: keyCode)
        holdChecks[shortcut]?.cancel()
        holdChecks[shortcut] = Task { [weak self] in
            var held = false
            while !Task.isCancelled {
                try? await Task.sleep(for: ShortcutTiming.joinCheck)
                guard !Task.isCancelled, let self, self.presses[keyCode]?.pressedAt == downAt else {
                    return
                }
                let inputs = Self.otherInputCount()
                if self.presses[keyCode]?.joins(otherInputs: inputs) == true {
                    self.emit(.joined, for: shortcut)
                    return
                }
                if !held,
                    self.presses[keyCode]?.holds(
                        at: ProcessInfo.processInfo.systemUptime, otherInputs: inputs) == true
                {
                    held = true
                    self.emit(.held, for: shortcut)
                }
            }
        }
    }

    private static func otherInputCount() -> UInt64 {
        pointerInputCount()
            + UInt64(CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown))
    }

    fileprivate nonisolated static func pointerInputCount() -> UInt64 {
        let types: [CGEventType] = [
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp,
            .otherMouseUp,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
        ]
        return types.reduce(0) {
            $0 + UInt64(CGEventSource.counterForEventType(.combinedSessionState, eventType: $1))
        }
    }

    /// Enabled system shortcuts, such as switching input sources or Spotlight, which macOS handles first.
    private static func reservedBySystem(keyCode: UInt16, modifiers: ShortcutModifiers) -> Bool {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
            let entries = unmanaged?.takeRetainedValue() as? [[String: Any]]
        else { return false }
        return entries.contains { entry in
            (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true
                && (entry[kHISymbolicHotKeyCode as String] as? Int) == Int(keyCode)
                && (entry[kHISymbolicHotKeyModifiers as String] as? Int).map(
                    ShortcutModifiers.init(carbon:)) == modifiers
        }
    }
}
