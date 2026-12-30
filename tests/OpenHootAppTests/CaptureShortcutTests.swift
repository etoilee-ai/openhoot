import AppKit
import Carbon.HIToolbox
import Foundation
import IOKit.hidsystem
import Testing

@testable import OpenHootDesktop
@testable import OpenHootInterface

struct CaptureShortcutTests {
    @Test func onlySpokenTasksListenForEscapeDuringCapture() {
        #expect(ShortcutPurpose.openHootInput.cancelKey == nil)
        #expect(ShortcutPurpose.openHootTask.cancelKey == UInt16(kVK_Escape))
    }

    @Test func doubleTapTaskKeepsTheFirstAppEvenIfSharedDictationCouldNotStart() {
        for trigger in [ShortcutGesture.Trigger.doubleTapTask, .shared] {
            var capture = ShortcutCapture<Int>()
            var front = 11
            let first = capture.use(.down(second: false), listening: nil, trigger: trigger, at: 1) { front }
            if trigger == .shared {
                #expect(first?.0 == .startOpenHootInput)
                #expect(first?.1 == 11)
            } else {
                #expect(first == nil)
            }
            front = 22
            _ = capture.use(.up(long: false, alone: true), listening: nil, trigger: trigger, at: 1.4) { front }
            let task = capture.use(.down(second: true), listening: nil, trigger: trigger, at: 1.8) { front }
            #expect(task?.0 == .startOpenHootTask)
            #expect(task?.1 == 11)
        }
    }

    @Test func deferredSingleTaskKeepsTheAppFromBeforeConfirmationOrHold() {
        for press in [ShortcutPress.singleTapConfirmed, .held, .up(long: true, alone: true)] {
            var capture = ShortcutCapture<Int>()
            let trigger = ShortcutGesture.Trigger.sharedTaskSingle
            _ = capture.use(.down(second: false), listening: nil, trigger: trigger, at: 1) { 11 }
            if press == .singleTapConfirmed {
                _ = capture.use(.up(long: false, alone: true), listening: nil, trigger: trigger, at: 1.1) { 22 }
            }
            let task = capture.use(press, listening: nil, trigger: trigger, at: 1.7) { 33 }
            #expect(task?.0 == .startOpenHootTask)
            #expect(task?.1 == 11)
        }
    }

    @Test func doubleTapDictationChecksPrivacyWhenItStarts() {
        let trigger = ShortcutGesture.Trigger.sharedTaskSingle
        var capture = ShortcutCapture<FieldPrivacy>()
        _ = capture.use(.down(second: false), listening: nil, trigger: trigger) { .standard }
        _ = capture.use(.up(long: false, alone: true), listening: nil, trigger: trigger) { .standard }
        let input = capture.use(.down(second: true), listening: nil, trigger: trigger) { .sensitive }
        #expect(input?.0 == .startOpenHootInput)
        #expect(input?.1 == .sensitive)
        let timer = capture.use(.singleTapConfirmed, listening: nil, trigger: trigger) { .standard }
        #expect(timer == nil)
    }

    @Test func eventTimePairsTapsEvenWhenTheSecondCallbackRunsLate() throws {
        let trigger = ShortcutGesture.Trigger.doubleTapTask
        for expired in [false, true] {
            let presses = try #require(Presses(kVK_RightOption))
            var capture = ShortcutCapture<Int>()
            let down = try #require(presses.change(kVK_RightOption, .option, at: 1))
            _ = capture.use(down, listening: nil, trigger: trigger, at: 1) { 11 }
            let up = try #require(presses.change(kVK_RightOption, [], at: 1.1))
            _ = capture.use(up, listening: nil, trigger: trigger, at: 1.1) { 11 }
            let time = 1.1 + ShortcutTiming.doubleTap + (expired ? 0.01 : -0.01)
            let next = try #require(presses.change(kVK_RightOption, .option, at: time))
            let task = capture.use(next, listening: nil, trigger: trigger, at: time + 0.05) { 22 }
            if expired {
                #expect(next == .down(second: false))
                #expect(task == nil)
                let release = try #require(presses.change(kVK_RightOption, [], at: time + 0.1))
                _ = capture.use(release, listening: nil, trigger: trigger, at: time + 0.1) { 33 }
                let second = try #require(presses.change(kVK_RightOption, .option, at: time + 0.2))
                let fresh = capture.use(second, listening: nil, trigger: trigger, at: time + 0.2) { 33 }
                #expect(fresh?.1 == 22)
            } else {
                #expect(task?.0 == .startOpenHootTask)
                #expect(task?.1 == 11)
            }
        }
    }

    @Test func interruptedDoubleTapCannotPickUpEitherApp() {
        let trigger = ShortcutGesture.Trigger.doubleTapTask
        enum Interruption: CaseIterable { case missing, unreleased, joined, cancelled, other, mismatch }
        for interruption in Interruption.allCases {
            var capture = ShortcutCapture<Int>()
            if interruption != .missing {
                _ = capture.use(.down(second: false), listening: nil, trigger: trigger, at: 1) { 11 }
                if interruption == .joined {
                    _ = capture.use(.joined, listening: nil, trigger: trigger, at: 1.05) { 22 }
                }
                if interruption != .unreleased {
                    _ = capture.use(.up(long: false, alone: true), listening: nil, trigger: trigger, at: 1.1) { 22 }
                }
            }
            if interruption == .cancelled { capture.cancelPending() }
            if interruption == .other {
                _ = capture.use(.down(second: false), listening: nil, trigger: .openHootInput, at: 1.2) { 22 }
            }
            let second: ShortcutGesture.Trigger = interruption == .mismatch ? .shared : trigger
            let task = capture.use(.down(second: true), listening: nil, trigger: second, at: 1.3) { 33 }
            #expect(task?.1 == nil)
        }
    }

    @Test func cancellingASingleTaskDropsTheTimerAndLeavesTheNextShortcutIndependent() {
        let trigger = ShortcutGesture.Trigger.sharedTaskSingle
        var capture = ShortcutCapture<Int>()
        _ = capture.use(.down(second: false), listening: nil, trigger: trigger) { 11 }
        _ = capture.use(.up(long: false, alone: true), listening: nil, trigger: trigger) { 22 }
        capture.cancelPending()
        let expired = capture.use(.singleTapConfirmed, listening: nil, trigger: trigger) { 33 }
        #expect(expired == nil)
        let direct = capture.use(.down(second: false), listening: nil, trigger: .openHootTask) { 44 }
        #expect(direct?.0 == .startOpenHootTask)
        #expect(direct?.1 == 44)
    }

    @Test func liveDictationUpgradesWithTheSameOriginAndNeverSamplesAgain() {
        var capture = ShortcutCapture<Int>()
        let trigger = ShortcutGesture.Trigger.shared
        var front = 11
        let input = capture.use(.down(second: false), listening: nil, trigger: trigger, at: 1) { front }
        front = 22
        _ = capture.use(.up(long: false, alone: true), listening: .openHootInput, trigger: trigger, at: 1.1) { front }
        let upgrade = capture.use(.down(second: true), listening: .openHootInput, trigger: trigger, at: 1.2) { front }
        #expect(upgrade?.0 == .upgradeToOpenHootTask)
        #expect(upgrade?.1 == input?.1)
    }

    private let rightOption = UInt16(kVK_RightOption)
    private let leftOption = UInt16(kVK_Option)
    private let rightCommand = UInt16(kVK_RightCommand)
    private let space = UInt16(kVK_Space)
    private let letterK = UInt16(kVK_ANSI_K)

    @Test func savedShortcutSurvivesReloadAndUnusableValuesFallBackToTheStandard() throws {
        let suite = "openhoot-shortcut-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(CaptureShortcut.saved(in: defaults) == .standard)
        #expect(CaptureShortcut.standard == .modifierTap(keyCode: rightOption))

        let combination = CaptureShortcut.combination(
            keyCode: space, modifiers: [.control, .option])
        defaults.set(combination.storage, forKey: AppPreferences.captureShortcutKey)
        let reloaded = try #require(UserDefaults(suiteName: suite))
        #expect(CaptureShortcut.saved(in: reloaded) == combination)

        for unusable in [
            "", "tap", "tap:40", "key:49", "key:49:x", "key:49:64",
            "key:\(rightOption):2", "other:1:2",
            "mouse:3", "doubleMouse:9", "mouse:x", "mouse::4", "mouse:4:", "doubleMouse:4:1",
        ] {
            defaults.set(unusable, forKey: AppPreferences.captureShortcutKey)
            #expect(CaptureShortcut.saved(in: defaults) == .standard, "\(unusable)")
        }
    }

    @Test func storageRoundTripsEveryKind() {
        let shortcuts: [CaptureShortcut] = [
            .modifierTap(keyCode: UInt16(kVK_Function)),
            .modifierDoubleTap(keyCode: rightOption),
            .combination(keyCode: letterK, modifiers: [.function, .command]),
            .modifierTap(keyCode: leftOption), .modifierTap(keyCode: rightCommand),
            .combination(keyCode: letterK, modifiers: [.shift, .command]),
            .combination(keyCode: UInt16(kVK_F5), modifiers: []),
            .mouseButton(4), .mouseDoubleTap(8),
        ]
        for shortcut in shortcuts {
            #expect(CaptureShortcut(storage: shortcut.storage) == shortcut)
        }
    }

    @MainActor @Test func mouseButtonsUseTheSameIndependentAndSharedBindingsAsKeys() throws {
        let suite = "openhoot-mouse-shortcut-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mouse = CaptureShortcut.mouseButton(4)
        #expect(mouse.doubleTap.title == AppText("鼠标侧键 4", "Mouse 4"))
        #expect(mouse.doubleTap.physical == mouse)
        let bindings = CaptureShortcuts(openHootInput: mouse, openHootTask: .mouseDoubleTap(8))
        bindings.save(in: defaults)
        let saved = CaptureShortcuts.saved(in: defaults)
        #expect(saved == bindings)
        #expect(saved.trigger(for: mouse) == .openHootInput)
        #expect(saved.trigger(for: .mouseButton(8)) == .doubleTapTask)
        let shared = CaptureShortcuts(openHootInput: mouse, openHootTask: mouse.doubleTap)
        #expect(shared.trigger(for: mouse) == .shared)
        let reversed = CaptureShortcuts(openHootInput: mouse.doubleTap, openHootTask: mouse)
        #expect(reversed.trigger(for: mouse) == .sharedTaskSingle)
    }

    /// Any key is a shortcut the person may choose (owner 2026-12-07): one that types, ⇧ with a
    /// key, or an app's ⌘ command, and it is kept when saved.
    @Test func anyKeyWithOrWithoutModifiersIsAShortcut() {
        let recording = Recording()
        let pressed: [(key: Int, modifiers: ShortcutModifiers)] = [
            (kVK_ANSI_K, []), (kVK_ANSI_K, .shift), (kVK_ANSI_K, .command), (kVK_Space, []),
            (kVK_F5, []), (kVK_F13, []), (kVK_F20, []),
        ]
        for (key, modifiers) in pressed {
            let shortcut = CaptureShortcut.combination(keyCode: UInt16(key), modifiers: modifiers)
            #expect(recording.key(key, modifiers) == .recorded(shortcut))
            #expect(CaptureShortcut(storage: shortcut.storage) == shortcut)
        }
    }

    @MainActor @Test func titlesNameTheSideOfAModifierAndPrintModifiersInMenuOrder() {
        #expect(CaptureShortcut.standard.title == AppText("右 ⌥ Option", "Right ⌥ Option"))
        #expect(
            CaptureShortcut.modifierTap(keyCode: UInt16(kVK_Command)).title
                == AppText("左 ⌘ Command", "Left ⌘ Command"))
        #expect(
            CaptureShortcut.combination(keyCode: space, modifiers: [.command, .option, .control])
                .title == AppText("⌃⌥⌘空格", "⌃⌥⌘Space"))
        #expect(
            CaptureShortcut.combination(keyCode: UInt16(kVK_F12), modifiers: [.command, .shift])
                .title == AppText(verbatim: "⇧⌘F12"))
    }

    @Test func functionKeyAndArrowFlagsDoNotPretendFnWasPressed() {
        #expect(ShortcutModifiers([.function, .command], functionDown: false) == .command)
        #expect(ShortcutModifiers([.function, .command], functionDown: true) == [.function, .command])
        #expect(ShortcutModifiers([], functionDown: true) == .function)
        #expect(ShortcutModifiers(.function).carbon == Int(kEventKeyModifierFnMask))
    }

    @Test func modifierFlagsKeepFnAndIgnoreCapsLock() {
        let flags: NSEvent.ModifierFlags = [.command, .shift, .function, .capsLock]
        #expect(ShortcutModifiers(flags) == [.command, .shift, .function])
        #expect(ShortcutModifiers([.command, .shift]).eventFlags == [.command, .shift])
        let carbon = ShortcutModifiers([.control, .option]).carbon
        #expect(carbon == controlKey | optionKey)
        #expect(ShortcutModifiers(carbon: carbon | Int(alphaLock)) == [.control, .option])
    }
}

/// Feeds one recorder; `#expect` cannot call a mutating method itself.
private final class Recording {
    private var recorder = ShortcutRecorder()
    func flags(_ keyCode: Int, _ modifiers: ShortcutModifiers) -> ShortcutRecorder.Outcome {
        recorder.modifiersChanged(keyCode: UInt16(keyCode), modifiers: modifiers)
    }
    func key(_ keyCode: Int, _ modifiers: ShortcutModifiers) -> ShortcutRecorder.Outcome {
        recorder.keyDown(keyCode: UInt16(keyCode), modifiers: modifiers)
    }
}

struct ShortcutRecorderTests {
    private func tap(_ keyCode: Int) -> ShortcutRecorder.Outcome {
        .recorded(.modifierTap(keyCode: UInt16(keyCode)))
    }

    @Test func aModifierPressedAndReleasedAloneRecordsATap() {
        let recording = Recording()
        #expect(recording.flags(kVK_RightOption, .option) == .pending)
        #expect(recording.flags(kVK_RightOption, []) == tap(kVK_RightOption))
        #expect(recording.flags(kVK_Command, .command) == .pending)
        #expect(recording.flags(kVK_Command, []) == tap(kVK_Command))
    }

    @Test func modifiersHeldTogetherRecordNothingUntilAllAreReleased() {
        let recording = Recording()
        _ = recording.flags(kVK_RightOption, .option)
        _ = recording.flags(kVK_Command, [.option, .command])
        _ = recording.flags(kVK_Command, .option)
        #expect(recording.flags(kVK_RightOption, []) == .pending)

        // Both Option keys share one flag: holding the left one taints a tap of the right one.
        _ = recording.flags(kVK_Option, .option)
        _ = recording.flags(kVK_RightOption, .option)
        _ = recording.flags(kVK_RightOption, .option)
        #expect(recording.flags(kVK_Option, []) == .pending)

        #expect(recording.flags(kVK_RightOption, .option) == .pending)
        #expect(recording.flags(kVK_RightOption, []) == tap(kVK_RightOption))
    }

    @Test func aKeyWithModifiersRecordsACombinationAndTheModifierReleaseRecordsNothing() {
        let recording = Recording()
        _ = recording.flags(kVK_RightOption, .option)
        #expect(
            recording.key(kVK_Space, .option)
                == .recorded(.combination(keyCode: UInt16(kVK_Space), modifiers: .option)))
        #expect(recording.flags(kVK_RightOption, []) == .pending)
    }

    @Test func escapeAloneCancelsAndEscapeWithAModifierRecords() {
        let recording = Recording()
        #expect(recording.key(kVK_Escape, []) == .cancelled)
        #expect(
            recording.key(kVK_Escape, .option)
                == .recorded(.combination(keyCode: UInt16(kVK_Escape), modifiers: .option)))
    }

    @Test func doubleTapNeedsAFreshPressOfTheSameShortcutWithinTheWindow() {
        let fn = CaptureShortcut.modifierTap(keyCode: FunctionKey.code)
        let chord = CaptureShortcut.combination(keyCode: UInt16(kVK_ANSI_K), modifiers: .command)
        var late = RecordedTaps()
        let first = late.completed(fn, at: 1)
        let tooLate = late.began(fn, at: 1.6)
        let result = late.completed(fn, at: 1.7)
        #expect(first == nil && !tooLate && result == fn)
        var different = RecordedTaps()
        _ = different.completed(fn, at: 1)
        let differentDown = different.began(chord, at: 1.1)
        let differentUp = different.completed(chord, at: 1.2)
        #expect(!differentDown && differentUp == fn)
        var heldSecond = RecordedTaps()
        _ = heldSecond.completed(chord, at: 1)
        let inTime = heldSecond.began(chord, at: 1.45)
        let secondUp = heldSecond.completed(chord, at: 2.5)
        #expect(inTime && secondUp == chord.doubleTap)
    }

    @Test func aQueuedFnChordUsesEventFlagsAndEscAfterReleaseStillCancels() {
        let chord = ShortcutModifiers.recorded(.function, keyCode: UInt16(kVK_ANSI_K), hardwareFn: false)
        #expect(chord == .function)
        #expect(
            ShortcutModifiers.recorded(.function, keyCode: UInt16(kVK_LeftArrow), hardwareFn: false).isEmpty)
        #expect(ShortcutModifiers.recorded([], keyCode: UInt16(kVK_Escape), hardwareFn: true).isEmpty)
        var state = FunctionKeyState(down: false, at: 0)
        _ = state.changed(to: true, at: 1)
        #expect(state.downForEvent(at: 1.5, hardwareDown: false, lastHardwareFlagsChange: 2))
        _ = state.changed(to: false, at: 2)
        #expect(state.downForEvent(at: 1.5, hardwareDown: false, lastHardwareFlagsChange: 2))
        #expect(!state.downForEvent(at: 2.3, hardwareDown: true, lastHardwareFlagsChange: 2.4))
    }

    @Test func aGlobeKeyDownRecordsFnAndCannotStealAMixedModifierGesture() {
        let recording = Recording()
        #expect(recording.key(Int(FunctionKey.globe), []) == tap(kVK_Function))
        _ = recording.flags(kVK_Function, .function)
        #expect(recording.key(Int(FunctionKey.globe), .function) == tap(kVK_Function))
        let mixed = Recording()
        _ = mixed.flags(kVK_Option, .option)
        _ = mixed.flags(kVK_Function, [.function, .option])
        #expect(mixed.key(Int(FunctionKey.globe), [.function, .option]) == .pending)
    }

    @Test func sampledFnAndAppKitDeliverOnePressWhenEventsAreMissingLateOrDuplicated() {
        var state = FunctionKeyState(down: false, at: 1)
        let recording = Recording()
        func edge(_ down: Bool, _ time: Double) -> ShortcutRecorder.Outcome? {
            guard state.changed(to: down, at: time) else { return nil }
            return recording.flags(kVK_Function, down ? .function : [])
        }
        #expect(edge(true, 2) == .pending)
        #expect(edge(true, 2.01) == nil)
        #expect(edge(false, 1.99) == nil)
        #expect(edge(false, 2.12) == tap(kVK_Function))
        #expect(edge(true, 2.02) == nil)
        #expect(edge(false, 2.13) == nil)
        var alreadyHeld = FunctionKeyState(down: true, at: 3)
        let duplicate = alreadyHeld.changed(to: true, at: 3.1)
        #expect(!duplicate)
    }

    @Test func fnCanBeRecordedAndMonitoredWhileCapsLockIsIgnored() {
        let recording = Recording()
        #expect(recording.flags(kVK_CapsLock, []) == .pending)
        #expect(recording.flags(kVK_Function, .function) == .pending)
        #expect(recording.flags(kVK_Function, []) == tap(kVK_Function))
        #expect(ModifierKey.modifier(of: UInt16(kVK_Function)) == .function)
        #expect(ModifierPresses(keyCode: UInt16(kVK_Function)) != nil)
    }
}

/// Feeds one modifier's presses with the session's other-input counter.
private final class Presses {
    private var presses: ModifierPresses
    init?(_ keyCode: Int) {
        guard let presses = ModifierPresses(keyCode: UInt16(keyCode)) else { return nil }
        self.presses = presses
    }
    func change(
        _ keyCode: Int, _ modifiers: NSEvent.ModifierFlags, at time: Double, inputs: UInt64 = 0,
        mouseDown: Bool = false
    ) -> ShortcutPress? {
        presses.modifiersChanged(
            keyCode: UInt16(keyCode), modifiers: modifiers, at: time, otherInputs: inputs,
            mouseDown: mouseDown)
    }
    func holds(at time: Double, inputs: UInt64 = 0) -> Bool {
        presses.holds(at: time, otherInputs: inputs)
    }
    func joins(inputs: UInt64) -> Bool { presses.joins(otherInputs: inputs) }
}

/// A press of the lone modifier counts the moment it goes down (owner 2026-12-06); how long it was
/// held and whether anything else was pressed show when it comes up.
struct ModifierPressTests {
    @Test func aPressGoesDownAtOnceAndComesUpAsATapOrALongPress() throws {
        let presses = try #require(Presses(kVK_RightControl))
        #expect(
            presses.change(kVK_RightControl, .control, at: 1, inputs: 5) == .down(second: false))
        #expect(
            presses.change(kVK_RightControl, [], at: 1.1, inputs: 5)
                == .up(long: false, alone: true))
        #expect(presses.change(kVK_RightControl, .control, at: 3) == .down(second: false))
        #expect(!presses.holds(at: 3 + ShortcutTiming.longPress - 0.01))
        #expect(presses.holds(at: 3 + ShortcutTiming.longPress))
        #expect(
            presses.change(kVK_RightControl, [], at: 3 + ShortcutTiming.longPress)
                == .up(long: true, alone: true))
    }

    @Test func anotherInputOrModifierMakesThePressPartOfSomethingElse() throws {
        let presses = try #require(Presses(kVK_RightOption))
        #expect(presses.change(kVK_RightOption, .option, at: 1, inputs: 0) == .down(second: false))
        #expect(!presses.holds(at: 2, inputs: 1), "A symbol typed with ⌥ is no long press")
        #expect(
            presses.change(kVK_RightOption, [], at: 2, inputs: 1) == .up(long: true, alone: false))

        #expect(presses.change(kVK_RightOption, .option, at: 3) == .down(second: false))
        #expect(presses.change(kVK_Shift, [.option, .shift], at: 3.05) == .joined, "At once")
        #expect(presses.change(kVK_Shift, .option, at: 3.1) == nil, "Only once")
        #expect(presses.change(kVK_RightOption, [], at: 3.2) == .up(long: false, alone: false))
    }

    /// A key, click or scroll shows only in the session's counters, which the monitor watches
    /// while the press is down: an ⌥ arrow is known before ⌥ comes up.
    @Test func aKeyClickOrScrollJoiningThePressIsReportedOnce() throws {
        let presses = try #require(Presses(kVK_RightOption))
        #expect(!presses.joins(inputs: 4), "Nothing is down")
        #expect(presses.change(kVK_RightOption, .option, at: 1, inputs: 4) == .down(second: false))
        #expect(!presses.joins(inputs: 4))
        #expect(presses.joins(inputs: 5))
        #expect(!presses.joins(inputs: 6), "Only once")
        #expect(!presses.holds(at: 2, inputs: 6))
        #expect(
            presses.change(kVK_RightOption, [], at: 2, inputs: 6) == .up(long: true, alone: false))
        // A press that does not count is never joined.
        #expect(presses.change(kVK_RightOption, .option, at: 3, inputs: 6, mouseDown: true) == nil)
        #expect(!presses.joins(inputs: 7))
    }

    @Test func theOtherSideAnotherModifierHeldOrADragIsNoPress() throws {
        let presses = try #require(Presses(kVK_RightOption))
        #expect(presses.change(kVK_Option, .option, at: 1) == nil)
        #expect(presses.change(kVK_Option, [], at: 1.1) == nil)

        #expect(presses.change(kVK_RightOption, [.option, .function], at: 2) == nil)
        #expect(presses.change(kVK_RightOption, [], at: 2.1) == nil)

        #expect(presses.change(kVK_RightOption, .option, at: 3, mouseDown: true) == nil)
        #expect(presses.change(kVK_RightOption, [], at: 3.1) == nil)
    }

    @Test func aBounceOrARepeatedReleaseIsNoPress() throws {
        let presses = try #require(Presses(kVK_RightOption))
        _ = presses.change(kVK_RightOption, .option, at: 1)
        #expect(presses.change(kVK_RightOption, [], at: 1.1) == .up(long: false, alone: true))
        #expect(presses.change(kVK_RightOption, [], at: 1.11) == nil, "A repeated release")
        #expect(presses.change(kVK_RightOption, .option, at: 1.13) == nil, "A bounce")
        #expect(presses.change(kVK_RightOption, [], at: 1.14) == nil)
        // The tap before the bounce still pairs with the next press.
        #expect(presses.change(kVK_RightOption, .option, at: 1.3) == .down(second: true))
    }
}

/// Right Option pressed twice starts a spoken task; one press is kept for dictation
/// (docs/design/openhoot-modes/README.md).
struct DoublePressTests {
    @Test func aQuickSecondPressIsASecondNotABounce() throws {
        let presses = try #require(Presses(kVK_RightOption))
        _ = presses.change(kVK_RightOption, .option, at: 1)
        _ = presses.change(kVK_RightOption, [], at: 1.08)
        #expect(presses.change(kVK_RightOption, .option, at: 1.16) == .down(second: true))
        _ = presses.change(kVK_RightOption, [], at: 1.25)
        #expect(presses.change(kVK_RightOption, .option, at: 1.4) == .down(second: true))
    }

    /// Lengthened from 0.4 s between taps (owner 2026-12-06).
    @Test func aSecondPressPairsWithinTheWindowAfterATap() throws {
        let presses = try #require(Presses(kVK_RightOption))
        _ = presses.change(kVK_RightOption, .option, at: 1)
        _ = presses.change(kVK_RightOption, [], at: 1.1)
        #expect(
            presses.change(kVK_RightOption, .option, at: 1.09 + ShortcutTiming.doubleTap)
                == .down(second: true))
        _ = presses.change(kVK_RightOption, [], at: 1.7)
        #expect(presses.change(kVK_RightOption, .option, at: 2.3) == .down(second: false))
        // A long press is no tap: the press after it starts over.
        _ = presses.change(kVK_RightOption, [], at: 3)
        #expect(presses.change(kVK_RightOption, .option, at: 3.1) == .down(second: false))
    }

    @Test func onePressStartsOpenHootInputAndASecondTurnsItIntoAnOpenHootTask() {
        var gesture = ShortcutGesture()
        #expect(
            gesture.use(.down(second: false), listening: nil, trigger: .shared)
                == .startOpenHootInput)
        #expect(
            gesture.use(.up(long: false, alone: true), listening: .openHootInput, trigger: .shared)
                == nil)
        #expect(
            gesture.use(.down(second: true), listening: .openHootInput, trigger: .shared)
                == .upgradeToOpenHootTask)
        #expect(
            gesture.use(.up(long: false, alone: true), listening: .openHootTask, trigger: .shared)
                == nil)
        // A double press from nothing, as when the first one started nothing.
        var fresh = ShortcutGesture()
        #expect(
            fresh.use(.down(second: true), listening: nil, trigger: .shared) == .startOpenHootTask)
    }

    /// Every end is one press (owner 2026-12-06), dictation and spoken task alike.
    @Test func onePressEndsEitherWhenItComesUp() {
        for listening in [ShortcutGesture.Listening.openHootInput, .openHootTask] {
            var gesture = ShortcutGesture()
            #expect(
                gesture.use(.down(second: false), listening: listening, trigger: .shared) == nil)
            #expect(gesture.use(.held, listening: listening, trigger: .shared) == nil)
            #expect(
                gesture.use(.up(long: true, alone: true), listening: listening, trigger: .shared)
                    == .finish)
            // Part of something else (⌥-click): it ends nothing.
            #expect(
                gesture.use(.down(second: false), listening: listening, trigger: .shared) == nil)
            #expect(
                gesture.use(
                    .up(long: false, alone: false), listening: listening, trigger: .shared)
                    == nil)
        }
    }

    @Test func theRestOfADoublePressThatEndedSomethingStartsNothing() {
        var gesture = ShortcutGesture()
        _ = gesture.use(.down(second: false), listening: .openHootTask, trigger: .shared)
        #expect(
            gesture.use(.up(long: false, alone: true), listening: .openHootTask, trigger: .shared)
                == .finish)
        #expect(gesture.use(.down(second: true), listening: nil, trigger: .shared) == nil)
        #expect(
            gesture.use(.up(long: false, alone: true), listening: nil, trigger: .shared) == nil)
        // Only that one: the next press starts as usual.
        #expect(
            gesture.use(.down(second: true), listening: nil, trigger: .shared) == .startOpenHootTask)
    }

    /// Held, what the press started ends when it is released (owner 2026-12-06).
    @Test func aHeldPressEndsWhatItStartedWhenReleased() {
        var input = ShortcutGesture()
        #expect(
            input.use(.down(second: false), listening: nil, trigger: .shared) == .startOpenHootInput)
        #expect(input.use(.held, listening: .openHootInput, trigger: .shared) == .hold)
        #expect(
            input.use(.up(long: true, alone: true), listening: .openHootInput, trigger: .shared)
                == .finish)

        var task = ShortcutGesture()
        _ = task.use(.down(second: false), listening: nil, trigger: .shared)
        _ = task.use(.up(long: false, alone: true), listening: .openHootInput, trigger: .shared)
        #expect(
            task.use(.down(second: true), listening: .openHootInput, trigger: .shared)
                == .upgradeToOpenHootTask)
        #expect(task.use(.held, listening: .openHootTask, trigger: .shared) == .hold)
        #expect(
            task.use(.up(long: true, alone: true), listening: .openHootTask, trigger: .shared)
                == .finish)

        var combination = ShortcutGesture()
        #expect(
            combination.use(.down(second: false), listening: nil, trigger: .openHootTask)
                == .startOpenHootTask)
        #expect(combination.use(.held, listening: .openHootTask, trigger: .openHootTask) == .hold)
        #expect(
            combination.use(
                .up(long: true, alone: true), listening: .openHootTask, trigger: .openHootTask)
                == .finish)
    }

    @Test func aStartThatWasPartOfSomethingElseIsDropped() {
        var gesture = ShortcutGesture()
        #expect(
            gesture.use(.down(second: false), listening: nil, trigger: .shared)
                == .startOpenHootInput)
        #expect(
            gesture.use(.up(long: true, alone: false), listening: .openHootInput, trigger: .shared)
                == .discard)
    }

    /// Known while the press is down, so dictation does not listen until it comes up.
    @Test func aStartThatSomethingElseJoinsIsDroppedAtOnce() {
        var gesture = ShortcutGesture()
        #expect(
            gesture.use(.down(second: false), listening: nil, trigger: .shared)
                == .startOpenHootInput)
        #expect(gesture.use(.joined, listening: .openHootInput, trigger: .shared) == .discard)
        #expect(gesture.use(.held, listening: nil, trigger: .shared) == nil)
        #expect(
            gesture.use(.up(long: true, alone: false), listening: nil, trigger: .shared) == nil)
        // A press that would end something ends nothing once joined.
        #expect(gesture.use(.down(second: false), listening: .openHootTask, trigger: .shared) == nil)
        #expect(gesture.use(.joined, listening: .openHootTask, trigger: .shared) == nil)
        #expect(
            gesture.use(.up(long: false, alone: false), listening: .openHootTask, trigger: .shared)
                == nil)
    }

    /// The core ended the spoken task at its pause just as the person pressed to end it: that
    /// press, and the rest of their double press, start nothing.
    @Test func aPressRightAfterTheCoreEndedAnOpenHootTaskStartsNothing() {
        var gesture = ShortcutGesture()
        gesture.listeningEnded(at: 10)
        #expect(
            gesture.use(.down(second: false), listening: nil, trigger: .shared, at: 10.3) == nil)
        #expect(
            gesture.use(.up(long: false, alone: true), listening: nil, trigger: .shared, at: 10.4)
                == nil)
        #expect(
            gesture.use(.down(second: true), listening: nil, trigger: .shared, at: 10.6) == nil)
        #expect(
            gesture.use(.up(long: false, alone: true), listening: nil, trigger: .shared, at: 10.7)
                == nil)
        #expect(
            gesture.use(.down(second: true), listening: nil, trigger: .shared, at: 10.9)
                == .startOpenHootTask)

        var later = ShortcutGesture()
        later.listeningEnded(at: 10)
        #expect(
            later.use(
                .down(second: false), listening: nil, trigger: .shared,
                at: 10.01 + ShortcutTiming.doubleTap) == .startOpenHootInput)
    }

    @Test func theCombinationEndsOpenHootInputAndNeverPairs() {
        var gesture = ShortcutGesture()
        #expect(
            gesture.use(.down(second: false), listening: .openHootInput, trigger: .openHootTask) == nil)
        #expect(
            gesture.use(.up(long: false, alone: true), listening: .openHootInput, trigger: .openHootTask)
                == .finish)
    }

    @Test @MainActor func aModifierTapStartsAnOpenHootTaskWithTwoTapsAndAComboWithOnePress() {
        let defaults = UserDefaults(suiteName: "openhoot-double-tap-\(UUID())")!
        defaults.set("tap:\(kVK_RightOption)", forKey: AppPreferences.captureShortcutKey)
        let tap = HotkeyMonitor(defaults: defaults)
        #expect(tap.openHootTaskGesture.chinese.hasPrefix("双击"))
        #expect(tap.openHootTaskGesture.english.hasPrefix("Double-tap "))
        let combo = CaptureShortcut.combination(keyCode: UInt16(kVK_Space), modifiers: .option)
        defaults.set(combo.storage, forKey: AppPreferences.captureShortcutKey)
        let pressed = HotkeyMonitor(defaults: defaults)
        #expect(pressed.openHootTaskGesture.chinese.hasPrefix("按"))
        #expect(pressed.openHootTaskGesture.english.hasPrefix("Press "))
    }
}

@Suite @MainActor
struct IndependentShortcutTests {
    @Test func changingAndResettingOneBindingPreservesTheOtherAndLegacyPreferences() throws {
        let name = "openhoot-shortcuts-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let legacy = CaptureShortcut.modifierTap(keyCode: UInt16(kVK_RightCommand))
        defaults.set(legacy.storage, forKey: AppPreferences.captureShortcutKey)
        let monitor = HotkeyMonitor(defaults: defaults)
        let fn = CaptureShortcut.modifierTap(keyCode: UInt16(kVK_Function))
        let oldTask = monitor.shortcuts.openHootTask
        try monitor.switchTo(fn, for: .openHootInput)
        #expect(monitor.title(for: .openHootInput) == AppText(verbatim: "Fn"))
        #expect(monitor.shortcuts.openHootTask == oldTask)
        #expect(CaptureShortcuts.saved(in: defaults) == monitor.shortcuts)
        #expect(defaults.string(forKey: AppPreferences.captureShortcutKey) == legacy.storage)
        try monitor.switchTo(.modifierTap(keyCode: UInt16(kVK_RightControl)), for: .openHootTask)
        #expect(monitor.shortcuts.openHootInput == fn)
        monitor.restoreStandard(for: .openHootTask)
        #expect(monitor.shortcuts.openHootInput == fn)
        #expect(monitor.shortcuts.openHootTask == CaptureShortcuts.standard.openHootTask)
        monitor.restoreStandard(for: .openHootInput)
        #expect(monitor.shortcuts == .standard)
    }

    @Test func hardwareFnAloneCanRecordSaveAndTriggerWithoutAWindowEvent() throws {
        let name = "openhoot-hardware-fn-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let monitor = HotkeyMonitor(defaults: defaults)
        monitor.start()
        monitor.beginRecording(for: .openHootInput)
        let start = ProcessInfo.processInfo.systemUptime + 1
        // Release a key that may already have been held when recording began.
        monitor.sampleFunctionKey([], at: start, secondsSinceKeyDown: .infinity)
        monitor.sampleFunctionKey(.function, at: start + 0.1, secondsSinceKeyDown: .infinity)
        monitor.sampleFunctionKey([], at: start + 0.2, secondsSinceKeyDown: .infinity)
        #expect(monitor.recording)
        monitor.commitSingleRecording()
        #expect(!monitor.recording)
        #expect(CaptureShortcuts.saved(in: defaults).openHootInput == .modifierTap(keyCode: FunctionKey.code))
        #expect(monitor.shortcuts.openHootTask == CaptureShortcuts.standard.openHootTask)
        var observed: [ShortcutPress] = []
        monitor.onPress = { press, trigger in
            #expect(trigger == .openHootInput)
            observed.append(press)
        }
        monitor.sampleFunctionKey(.function, at: start + 1, secondsSinceKeyDown: .infinity)
        monitor.sampleFunctionKey(.function, at: start + 1.01, secondsSinceKeyDown: .infinity)
        monitor.sampleFunctionKey([], at: start + 1.2, secondsSinceKeyDown: .infinity)
        #expect(observed == [.down(second: false), .up(long: false, alone: true)])
    }

    @Test func recordTwoFnTapsInEitherModeAndKeepTheGestureOnReload() throws {
        for purpose in ShortcutPurpose.allCases {
            let name = "openhoot-double-fn-\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let monitor = HotkeyMonitor(defaults: defaults)
            monitor.start()
            monitor.beginRecording(for: purpose)
            let start = ProcessInfo.processInfo.systemUptime + 1
            monitor.sampleFunctionKey([], at: start, secondsSinceKeyDown: .infinity)
            monitor.sampleFunctionKey(.function, at: start + 0.1, secondsSinceKeyDown: .infinity)
            monitor.sampleFunctionKey([], at: start + 0.2, secondsSinceKeyDown: .infinity)
            #expect(monitor.recording)
            monitor.sampleFunctionKey(.function, at: start + 0.3, secondsSinceKeyDown: .infinity)
            monitor.sampleFunctionKey([], at: start + 0.4, secondsSinceKeyDown: .infinity)
            #expect(!monitor.recording)
            let saved = CaptureShortcuts.saved(in: defaults)
            #expect(saved[purpose] == .modifierDoubleTap(keyCode: FunctionKey.code))
            var gesture = ShortcutGesture()
            let trigger = saved.trigger(for: saved[purpose].physical)
            #expect(gesture.use(.down(second: false), listening: nil, trigger: trigger) == nil)
            let expected: ShortcutGesture.Use = purpose == .openHootInput ? .startOpenHootInput : .startOpenHootTask
            #expect(gesture.use(.down(second: true), listening: nil, trigger: trigger) == expected)
        }
    }

    @Test func heldInputStillFinishesAfterAnOverlappingStopIsCancelled() {
        var state = ShortcutGesture()
        _ = state.use(.down(second: false), listening: nil, trigger: .openHootInput)
        _ = state.use(.down(second: false), listening: .openHootInput, trigger: .openHootTask)
        #expect(state.use(.joined, listening: .openHootInput, trigger: .openHootTask) == nil)
        #expect(
            state.use(.up(long: true, alone: true), listening: .openHootInput, trigger: .openHootInput) == .finish)
        #expect(state.use(.up(long: false, alone: false), listening: nil, trigger: .openHootTask) == nil)
        state.listeningEnded(at: 10, trigger: .doubleTapTask)
        #expect(
            state.use(.down(second: false), listening: nil, trigger: .openHootInput, at: 10.1)
                == .startOpenHootInput)
    }

    @Test func aSharedSingleTaskWaitsUntilADoubleInputIsRuledOut() {
        let trigger = ShortcutGesture.Trigger.sharedTaskSingle
        var state = ShortcutGesture()
        #expect(state.use(.down(second: false), listening: nil, trigger: trigger) == nil)
        #expect(state.use(.up(long: false, alone: true), listening: nil, trigger: trigger) == nil)
        #expect(state.use(.down(second: true), listening: nil, trigger: trigger) == .startOpenHootInput)
        #expect(state.use(.singleTapConfirmed, listening: .openHootInput, trigger: trigger) == nil)
        var single = ShortcutGesture()
        _ = single.use(.down(second: false), listening: nil, trigger: trigger)
        _ = single.use(.up(long: false, alone: true), listening: nil, trigger: trigger)
        #expect(single.use(.singleTapConfirmed, listening: nil, trigger: trigger) == .startOpenHootTask)
    }

    @Test func aSharedHoldReleasedBeforeTheFirstPollLeavesTimeForCaptureStartup() async throws {
        let name = "openhoot-shared-hold-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let fn = CaptureShortcut.modifierTap(keyCode: FunctionKey.code)
        CaptureShortcuts(openHootInput: fn.doubleTap, openHootTask: fn).save(in: defaults)
        let monitor = HotkeyMonitor(defaults: defaults)
        monitor.start()
        var actions: [ShortcutGesture.Use] = []
        var gesture = ShortcutGesture()
        var listening: ShortcutGesture.Listening?
        var startup: Task<Bool, Never>?
        monitor.onPress = { event, trigger in
            guard let action = gesture.use(event, listening: listening, trigger: trigger) else { return }
            actions.append(action)
            if action == .startOpenHootTask {
                listening = .openHootTask
                startup = Task { @MainActor in listening == .openHootTask }
            }
            if action == .finish { listening = nil }
        }
        let time = ProcessInfo.processInfo.systemUptime + 1
        monitor.sampleFunctionKey([], at: time, secondsSinceKeyDown: .infinity)
        monitor.sampleFunctionKey(.function, at: time + 0.1, secondsSinceKeyDown: .infinity)
        monitor.sampleFunctionKey([], at: time + 0.605, secondsSinceKeyDown: .infinity)
        #expect(actions == [.startOpenHootTask])
        #expect(await startup?.value == true)
        monitor.sampleFunctionKey(.function, at: time + 1, secondsSinceKeyDown: .infinity)
        monitor.sampleFunctionKey([], at: time + 1.1, secondsSinceKeyDown: .infinity)
        #expect(actions == [.startOpenHootTask, .finish])

        var polled = ShortcutGesture()
        _ = polled.use(.down(second: false), listening: nil, trigger: .sharedTaskSingle)
        #expect(polled.use(.held, listening: nil, trigger: .sharedTaskSingle) == .startOpenHootTask)
        #expect(
            polled.use(.up(long: true, alone: true), listening: .openHootTask, trigger: .sharedTaskSingle) == .finish)
    }

    @Test func aChordUsesTheModifierFlagsAndTimesOfThePhysicalEdges() {
        let left = UInt16(kVK_Shift)
        let right = UInt16(kVK_RightShift)
        let leftOnly = NSEvent.ModifierFlags.shift.union(.init(rawValue: UInt(NX_DEVICELSHIFTKEYMASK)))
        let both = leftOnly.union(.init(rawValue: UInt(NX_DEVICERSHIFTKEYMASK)))
        #expect(ModifierKey.isDown(right, flags: both, previouslyDown: false))
        #expect(!ModifierKey.isDown(right, flags: leftOnly, previouslyDown: true))
        #expect(ModifierKey.isDown(left, flags: leftOnly, previouslyDown: false))
        #expect(!ModifierKey.isDown(left, flags: [], previouslyDown: true))
        #expect(ModifierKey.isDown(right, flags: .shift, previouslyDown: false))
        #expect(!ModifierKey.isDown(right, flags: .shift, previouslyDown: true))

        let chord = CombinationPress(at: 1)
        #expect(!chord.includesModifierDown(at: 0.99, through: 2))
        #expect(chord.includesModifierDown(at: 1.1, through: 2))
        #expect(!chord.includesModifierDown(at: 2.1, through: 2))
    }

    @Test func doubleCombinationUsesTheRecordedKeyAndModifierFlags() throws {
        let name = "openhoot-double-combo-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let monitor = HotkeyMonitor(defaults: defaults)
        monitor.start()
        monitor.beginRecording(for: .openHootTask)
        for (index, type) in [NSEvent.EventType.keyDown, .keyUp, .keyDown, .keyUp].enumerated() {
            let event = try #require(
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.control, .shift],
                    timestamp: ProcessInfo.processInfo.systemUptime + Double(index) * 0.1, windowNumber: 0,
                    context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                    keyCode: UInt16(kVK_F19)))
            monitor.recordEvent(event)
        }
        let binding = CaptureShortcuts.saved(in: defaults).openHootTask
        #expect(binding == .combinationDoubleTap(keyCode: UInt16(kVK_F19), modifiers: [.control, .shift]))
        monitor.restoreStandard(for: .openHootTask)
    }

    @Test func aFunctionKeyChordBeforeTheFirstHardwareSampleCannotStartDictation() throws {
        let name = "openhoot-fn-joined-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let monitor = HotkeyMonitor(defaults: defaults)
        try monitor.switchTo(.modifierTap(keyCode: FunctionKey.code), for: .openHootInput)
        monitor.start()
        var events: [ShortcutPress] = []
        monitor.onPress = { press, _ in events.append(press) }
        let time = ProcessInfo.processInfo.systemUptime
        monitor.sampleFunctionKey([], at: time, secondsSinceKeyDown: .infinity)
        monitor.sampleFunctionKey(.function, at: time + 0.016, secondsSinceKeyDown: 0.003)
        monitor.sampleFunctionKey([], at: time + 0.1, secondsSinceKeyDown: 0.087)
        #expect(events.isEmpty)
    }

    @Test func aDuplicateSingleTapIsRejectedWithoutChangingEitherBinding() throws {
        let name = "openhoot-shortcuts-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let monitor = HotkeyMonitor(defaults: defaults)
        #expect(throws: HotkeyError.duplicateBinding) {
            try monitor.switchTo(.standard, for: .openHootTask)
        }
        #expect(monitor.shortcuts == .standard)
        #expect(defaults.string(forKey: AppPreferences.openHootTaskShortcutKey) == nil)
    }

    @Test func independentCombinationsSurviveReloadAndStartTheirAssignedModes() throws {
        let name = "openhoot-shortcuts-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let input = CaptureShortcut.combination(
            keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .option])
        let task = CaptureShortcut.combination(
            keyCode: UInt16(kVK_Space), modifiers: [.command, .function])
        let bindings = CaptureShortcuts(openHootInput: input, openHootTask: task)
        bindings.save(in: defaults)
        #expect(CaptureShortcuts.saved(in: defaults) == bindings)
        var inputGesture = ShortcutGesture()
        #expect(
            inputGesture.use(
                .down(second: false), listening: nil, trigger: bindings.trigger(for: input))
                == .startOpenHootInput)
        var taskGesture = ShortcutGesture()
        #expect(
            taskGesture.use(
                .down(second: false), listening: nil, trigger: bindings.trigger(for: task))
                == .startOpenHootTask)
    }

    @Test func inputDoubleTapsDoNotBecomeTasksOnceTheBindingsAreSeparate() {
        var gesture = ShortcutGesture()
        _ = gesture.use(.down(second: false), listening: nil, trigger: .openHootInput)
        _ = gesture.use(.up(long: false, alone: true), listening: .openHootInput, trigger: .openHootInput)
        #expect(
            gesture.use(.down(second: true), listening: .openHootInput, trigger: .openHootInput) == nil)
        #expect(
            gesture.use(.up(long: false, alone: true), listening: .openHootInput, trigger: .openHootInput)
                == .finish)
    }

    @Test func anIndependentDoubleTapTaskDoesNotStartInputOnItsFirstTap() {
        var gesture = ShortcutGesture()
        #expect(gesture.use(.down(second: false), listening: nil, trigger: .doubleTapTask) == nil)
        #expect(
            gesture.use(.up(long: false, alone: true), listening: nil, trigger: .doubleTapTask)
                == nil)
        #expect(
            gesture.use(.down(second: true), listening: nil, trigger: .doubleTapTask)
                == .startOpenHootTask)
    }

    @Test func aReleasedModifierDoesNotFinishTheOtherBindingsHeldCapture() {
        var gesture = ShortcutGesture()
        _ = gesture.use(.down(second: false), listening: nil, trigger: .openHootInput)
        #expect(gesture.use(.joined, listening: .openHootInput, trigger: .openHootInput) == .discard)
        #expect(
            gesture.use(.down(second: false), listening: nil, trigger: .openHootTask)
                == .startOpenHootTask)
        #expect(
            gesture.use(.up(long: true, alone: false), listening: .openHootTask, trigger: .openHootInput)
                == nil
        )
        #expect(gesture.use(.held, listening: .openHootTask, trigger: .openHootTask) == .hold)
        #expect(
            gesture.use(.up(long: true, alone: true), listening: .openHootTask, trigger: .openHootTask)
                == .finish)
    }

    @Test func fnPressesSupportTappingHoldingAndJoiningOtherKeys() throws {
        let code = UInt16(kVK_Function)
        var presses = try #require(ModifierPresses(keyCode: code))
        #expect(
            presses.modifiersChanged(keyCode: code, modifiers: .function, at: 1, otherInputs: 0)
                == .down(second: false))
        #expect(presses.holds(at: 1.6, otherInputs: 0))
        #expect(
            presses.modifiersChanged(keyCode: code, modifiers: [], at: 1.7, otherInputs: 0)
                == .up(long: true, alone: true))
        #expect(
            presses.modifiersChanged(keyCode: code, modifiers: .function, at: 2, otherInputs: 0)
                == .down(second: false))
        let joined = presses.join()
        let joinedAgain = presses.join()
        #expect(joined)
        #expect(!joinedAgain)
        #expect(!presses.holds(at: 2.6, otherInputs: 0))
        #expect(
            presses.modifiersChanged(keyCode: code, modifiers: [], at: 2.7, otherInputs: 0)
                == .up(long: true, alone: false))
    }
}
