import AppKit
import Carbon.HIToolbox
import Testing

@testable import OpenHootDesktop

@MainActor
struct DictationSelectionKeysTests {
    @Test func selectingToTheStartUsesOneTaggedShortcutRegardlessOfLength() throws {
        var events: [CGEvent] = []
        #expect(DictationSelectionKeys.press(.extend, shortcuts: .standard, post: { events.append($0) }))
        #expect(events.count == 2)
        #expect(events.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_UpArrow) })
        #expect(events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == DictationEditor.editEventTag })
        #expect(events.allSatisfy { $0.flags == [.maskCommand, .maskShift] })
        #expect(events.map(\.type) == [.keyDown, .keyUp])
        let first = try #require(events.first)
        let key = try #require(NSEvent(cgEvent: first))
        #expect(DictationEditor.isReplacement(key))
        let real = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_LeftArrow), keyDown: true))
        let untagged = try #require(NSEvent(cgEvent: real))
        #expect(!DictationEditor.isReplacement(untagged))
    }

    @Test func selectsTheInsertedGraphemesAcrossParagraphsWithoutSelectingThePrefix() async {
        let prefix = "已有草稿。"
        let draft = "第一段 👩🏻‍🚀。\n\n第二段 e\u{301} 🇨🇳。"
        let suffix = "保留这部分。"
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        editor.string = prefix + draft + suffix
        editor.setSelectedRange(NSRange(location: (prefix + draft).utf16.count, length: 0))
        var events: [CGEvent] = []
        let selected = await DictationSelectionKeys.selectDraft(
            draft, shortcuts: .standard, active: { true },
            post: { event in
                events.append(event)
                if event.type == .keyDown { editor.moveLeftAndModifySelection(nil) }
            }, interrupted: { _ in Issue.record("A successful selection needs no recovery") })
        #expect(selected)
        #expect(editor.selectedRange() == NSRange(location: prefix.utf16.count, length: draft.utf16.count))
        #expect(events.count == 2 * draft.count)
        #expect(events.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_LeftArrow) })
        #expect(events.allSatisfy { $0.flags == .maskShift })
        #expect(events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == DictationEditor.editEventTag })
        #expect(events.enumerated().allSatisfy { $0.element.type == ($0.offset.isMultiple(of: 2) ? .keyDown : .keyUp) })
    }

    @Test func switchingWindowsInOneAppStopsBeforeAnotherBatch() async {
        var events = 0
        var sameWindow = true
        var interrupted: [Int] = []
        let result = await DictationSelectionKeys.selectDraft(
            "第一批八个字符。第二批不要选。", shortcuts: .standard, active: { true },
            post: { _ in events += 1 }, pause: { sameWindow = false }, sameTarget: { sameWindow },
            interrupted: { interrupted.append($0) })
        #expect(!result && events == 16)
        #expect(interrupted == [8])
    }

    @Test func selectionStopsOnTheFirstInactiveKeyAndNeverStartsForAConflict() async {
        var events: [CGEventType] = []
        var interrupted: [Int] = []
        let selected = await DictationSelectionKeys.selectDraft(
            "不要继续👩🏻‍🚀", shortcuts: .standard, active: { events.isEmpty }, post: { events.append($0.type) },
            interrupted: { interrupted.append($0) })
        #expect(!selected)
        #expect(interrupted == [1])
        #expect(events == [.keyDown, .keyUp])
        var shortcuts = CaptureShortcuts.standard
        shortcuts.openHootInput = .combination(keyCode: CGKeyCode(kVK_LeftArrow), modifiers: .shift)
        for text in ["", "快捷键冲突"] {
            let result = await DictationSelectionKeys.selectDraft(
                text, shortcuts: shortcuts, active: { true }, post: { events.append($0.type) },
                interrupted: { interrupted.append($0) })
            #expect(!result)
        }
        #expect(interrupted == [1])
        #expect(events == [.keyDown, .keyUp])
    }

    @Test(arguments: [1, 8, 9, 16, 64])
    func cancellationBetweenBatchesOrDuringFinalPauseReportsAllDispatchedArrows(length: Int) async {
        let stopped = await Task { @MainActor in
            var events: [CGEventType] = []
            var interrupted: [Int] = []
            let limit = min(16, length)
            let selected = await DictationSelectionKeys.selectDraft(
                String(repeating: "字", count: length), shortcuts: .standard, active: { true },
                post: { events.append($0.type) },
                pause: {
                    if events.count >= limit * 2 { withUnsafeCurrentTask { $0?.cancel() } }
                },
                interrupted: { interrupted.append($0) })
            return !selected && events.count == limit * 2 && events.last == .keyUp && interrupted == [limit]
        }.value
        #expect(stopped)
    }

    @Test func pressingShiftDuringWindowCheckPreventsTheNextArrow() async {
        var events = 0
        var shiftHeld = false
        var interrupted: [Int] = []
        let result = await DictationSelectionKeys.selectDraft(
            "第一批八个字符。停", shortcuts: .standard, active: { !shiftHeld }, post: { _ in events += 1 },
            pause: {},
            sameTarget: {
                if events > 0 { shiftHeld = true }
                return true
            }, interrupted: { interrupted.append($0) })
        #expect(!result && events == 16)
        #expect(interrupted == [8])
    }

    @Test func pressingShiftMidBatchReportsOnlyTheCompletedPairs() async {
        var shiftHeld = false
        var events: [CGEventType] = []
        var interrupted: [Int] = []
        let result = await DictationSelectionKeys.selectDraft(
            "不要继续反选", shortcuts: .standard, active: { !shiftHeld },
            post: { event in
                events.append(event.type)
                if events.count == 5 { shiftHeld = true }
            },
            interrupted: { interrupted.append($0) })
        #expect(!result)
        #expect(events.count == 6 && events.last == .keyUp)
        #expect(interrupted == [3])
    }

    @Test func aCancelledDraftReleasesItsLastArrowOnly() async {
        let stopped = await Task { @MainActor in
            var events: [CGEventType] = []
            var interrupted: [Int] = []
            let selected = await DictationSelectionKeys.selectDraft(
                "停止", shortcuts: .standard, active: { true },
                post: { event in
                    events.append(event.type)
                    if event.type == .keyDown { withUnsafeCurrentTask { $0?.cancel() } }
                },
                interrupted: { count in
                    if events.last == .keyUp { interrupted.append(count) }
                })
            return !selected && events == [.keyDown, .keyUp] && interrupted == [1]
        }.value
        #expect(stopped)
    }

    @Test func cancellationDoesNotLeaveAKeyHeld() async {
        let cancelled = await Task { @MainActor in
            var types: [CGEventType] = []
            let success = DictationSelectionKeys.press(
                .extend, shortcuts: .standard,
                post: { event in
                    types.append(event.type)
                    if event.type == .keyDown { withUnsafeCurrentTask { $0?.cancel() } }
                })
            let additional = DictationSelectionKeys.press(
                .collapse, shortcuts: .standard, post: { types.append($0.type) })
            return success && !additional && types == [.keyDown, .keyUp]
        }.value
        #expect(cancelled)
    }

    @Test func copyMapsCommandCAndCollapseUsesUnmodifiedRight() {
        let mapped = PasteShortcut.pasteKey(.copy) { code, modifiers in
            code == 47 && modifiers == 1 ? UInt16(UInt8(ascii: "c")) : nil
        }
        #expect(mapped == 47)
        #expect(PasteShortcut.pasteKey(.copy) { _, _ in nil } == CGKeyCode(kVK_ANSI_C))
        var events: [CGEvent] = []
        #expect(DictationSelectionKeys.press(.copy(mapped), shortcuts: .standard, post: { events.append($0) }))
        #expect(DictationSelectionKeys.press(.collapse, shortcuts: .standard, post: { events.append($0) }))
        let right = Int64(kVK_RightArrow)
        #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [47, 47, right, right])
        #expect(events.map(\.flags) == [.maskCommand, .maskCommand, [], []])
        #expect(events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == DictationEditor.editEventTag })
    }

    @Test func invalidOrConflictingKeysNeverPost() {
        var shortcuts = CaptureShortcuts.standard
        shortcuts.openHootTask = .combinationDoubleTap(keyCode: CGKeyCode(kVK_UpArrow), modifiers: [.command, .shift])
        shortcuts.openHootInput = .combination(keyCode: CGKeyCode(kVK_ANSI_C), modifiers: .command)
        var sent = false
        for key in [kVK_Return, kVK_ANSI_KeypadEnter, kVK_ANSI_C] {
            #expect(
                !DictationSelectionKeys.press(.copy(CGKeyCode(key)), shortcuts: shortcuts, post: { _ in sent = true }))
        }
        #expect(!DictationSelectionKeys.press(.extend, shortcuts: shortcuts, post: { _ in sent = true }))
        #expect(!sent)
    }
}
