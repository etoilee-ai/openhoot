import AppKit
import Testing

@testable import OpenHootDesktop

// Keep native pasteboard callbacks from competing with other drafts on the main actor.
@Suite(.serialized)
@MainActor
struct DictationKeyboardDraftTests {
    /// Exercise the real pasteboard transaction and native text selection offscreen.
    @MainActor
    private final class Composer {
        let board = NSPasteboard.withUniqueName()
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 110))
        var available = true
        var acceptsPaste = true
        var acceptsSelection = true
        var permitsPaste = true
        var onPermit: (() -> Void)?
        var copies = 0
        var pastes = 0
        var selects = 0
        var onCopy: (() -> Void)?
        var publish: ((NSPasteboard, String) -> Void)?
        var onCollapse: (() -> Void)?
        init() {
            view.isRichText = false
            board.setString("clipboard sentinel", forType: .string)
        }

        func makeDraft(own: Bool = false) -> DictationKeyboardDraft {
            var selectDraft: (@MainActor (String, NSRange?) async -> Bool)?
            if own {
                selectDraft = { text, _ in
                    self.selects += 1
                    guard self.acceptsSelection else { return false }
                    for _ in text { self.view.moveLeftAndModifySelection(nil) }
                    return true
                }
            }
            return DictationKeyboardDraft(
                pid: 1, board: board,
                commands: .init(
                    permitsPaste: {
                        self.onPermit?()
                        return self.permitsPaste
                    },
                    active: { self.available },
                    select: {
                        self.selects += 1
                        self.view.moveToBeginningOfDocumentAndModifySelection(nil)
                        return true
                    },
                    collapse: {
                        self.onCollapse?()
                        self.view.moveRight(nil)
                        return true
                    },
                    copy: {
                        self.copies += 1
                        let range = self.view.selectedRange()
                        guard range.length > 0 else { return false }
                        let value = (self.view.string as NSString).substring(with: range)
                        if let publish = self.publish {
                            publish(self.board, value)
                            return true
                        }
                        self.board.clearContents()
                        let success = self.board.setString(value, forType: .string)
                        self.onCopy?()
                        return success
                    },
                    paste: {
                        self.pastes += 1
                        guard let value = self.board.string(forType: .string) else { return false }
                        if self.acceptsPaste {
                            self.view.insertText(value, replacementRange: self.view.selectedRange())
                        }
                        return true
                    }, selectDraft: selectDraft))
        }
    }

    @Test func oneRangeCoversTheDraftOnlyAndUsesUTF16() {
        let sample = "甲🙂\n\n乙"
        let span = DictationKeyboardDraft.selection(for: sample, endingAt: .init(location: 13, length: 0))
        #expect(span == NSRange(location: 7, length: 6))
        for location in [0, -1, 5, NSNotFound] {
            #expect(
                DictationKeyboardDraft.selection(for: sample, endingAt: .init(location: location, length: 0)) == nil)
        }
        #expect(DictationKeyboardDraft.selection(for: sample, endingAt: .init(location: 12, length: 1)) == nil)
    }

    @Test func interruptedSelectionRestoresOnlyTheOriginalSuffixAfterCancellation() async throws {
        let text = "原有文字👩‍💻甲"
        let caret = CFRange(location: text.utf16.count, length: 0)
        let span = try #require(DictationKeyboardDraft.selection(for: String(text.suffix(2)), endingAt: caret))
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        fixture.view.string = text
        fixture.view.setSelectedRange(span)
        let calls = await Task { @MainActor in
            var attempts = 0
            var pending = true
            withUnsafeCurrentTask { $0?.cancel() }
            await DictationKeyboardDraft.restoreSelection(
                span, sameTarget: { !Task.isCancelled },
                read: {
                    if pending {
                        pending = false
                        return caret
                    }
                    let range = fixture.view.selectedRange()
                    return CFRange(location: range.location, length: range.length)
                },
                collapse: {
                    attempts += 1
                    if attempts == 1 { return false }
                    fixture.view.moveRight(nil)
                    return true
                })
            return attempts
        }.value
        #expect(calls == 2)
        #expect(fixture.view.selectedRange() == NSRange(location: caret.location, length: 0))
        #expect(fixture.view.string == text)
    }

    @Test func aLongShiftHoldDoesNotExpireAnOwnedSelection() async {
        let span = NSRange(location: 5, length: 8)
        let release = ContinuousClock.now + .milliseconds(320)
        var attempts = 0
        await DictationKeyboardDraft.restoreSelection(
            span, sameTarget: { true }, read: { CFRange(location: 5, length: 8) },
            modifierHeld: { ContinuousClock.now < release },
            collapse: {
                #expect(ContinuousClock.now >= release)
                attempts += 1
                return true
            })
        #expect(attempts == 1)
    }

    @Test(arguments: [true, false])
    func inputOrSelectionChangesDuringShiftCancelRecovery(newInput: Bool) async {
        var inputs: UInt64 = 0
        var range = CFRange(location: 3, length: 8)
        var attempts = 0
        var held = true
        await DictationKeyboardDraft.restoreSelection(
            NSRange(location: 3, length: 8), sameTarget: { true }, read: { range },
            modifierHeld: {
                guard held else { return false }
                held = false
                if newInput { inputs += 1 } else { range.length = 7 }
                return true
            }, inputCount: { inputs },
            collapse: {
                attempts += 1
                return true
            })
        #expect(attempts == 0)
    }

    @Test func cleanupDoesNotFollowFocusOrAChangedSelection() async {
        let span = NSRange(location: 3, length: 8)
        var attempts = 0
        for changedFocus in [true, false] {
            var same = true
            var actual = CFRange(location: 3, length: 8)
            await DictationKeyboardDraft.restoreSelection(
                span, sameTarget: { same }, read: { actual },
                collapse: {
                    attempts += 1
                    if changedFocus { same = false } else { actual.location = 2 }
                    return false
                })
        }
        await DictationKeyboardDraft.restoreSelection(
            span, sameTarget: { true }, read: { nil },
            collapse: {
                attempts += 1
                return true
            })
        #expect(attempts == 2)
    }

    @Test(arguments: [true, false], [true, false])
    func copyFallbackRequiresFreshVerification(incomplete: Bool, stillVerified: Bool) async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let text = "初稿"
        fixture.view.string = text
        fixture.acceptsSelection = false
        if incomplete {
            let missing = NSPasteboard.PasteboardType("org.openhoot.tests.unavailable")
            fixture.board.declareTypes([.string, missing], owner: nil)
            try #require(fixture.board.setString("clipboard sentinel", forType: .string))
            try #require(!Clipboard.snapshot(from: fixture.board).complete)
        }
        let generation = fixture.board.changeCount
        let preferred = DictationEditor(
            locate: { expected, _ in
                guard fixture.view.string == expected else { return nil }
                return .init(anchor: nil, canReplace: false)
            },
            replace: { _, _ in
                Issue.record("Copy-only editor received a write")
                return .stale
            })
        let draft = fixture.makeDraft(own: true)
        let receipt = draft.afterPaste(text, preferred: preferred, allowed: { true })
        let editor = try #require(receipt)
        #expect(await editor.locate(text, "修订")?.canReplace == true)
        if !stillVerified { fixture.view.string = "其他文字" }
        let result = await editor.replace(text, "修订")
        #expect(result == (stillVerified ? .unsupported : .stale))
        if stillVerified {
            #expect(await editor.locate(text, "修订")?.canReplace == false)
            fixture.view.string = "继续输入"
            #expect(await editor.locate(text, "修订") == nil)
        }
        #expect(fixture.board.changeCount == generation)
        #expect(fixture.selects == (incomplete ? 0 : 1))
        #expect(fixture.copies == 0 && fixture.pastes == 0)
    }

    @Test func anUnverifiedFieldDoesNotOfferCopyWhenSelectionFails() async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        fixture.acceptsSelection = false
        let draft = fixture.makeDraft(own: true)
        let receipt = draft.afterPaste("初稿", preferred: nil, allowed: { true })
        let editor = try #require(receipt)
        #expect(await editor.replace("初稿", "修订") == .stale)
        #expect(fixture.copies == 0 && fixture.pastes == 0)
    }

    @Test func ordinaryPasteNeverSelectsUntilAnEditAndPreservesBothSidesOnUndo() async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let prefix = "已有草稿 🗂️\n\n"
        let suffix = "保留后面的文字"
        let text =
            String(repeating: "刚刚提到的这个中文长句，", count: 12)
            + "先看 Runecast。\n\n再看看 Open Hoot 的设置。"
        let corrected = text.replacingOccurrences(of: "Runecast", with: "Raycast")
            .replacingOccurrences(of: "Open Hoot", with: "OpenHoot")
        fixture.view.string = prefix + suffix
        fixture.view.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        fixture.view.insertText(text, replacementRange: fixture.view.selectedRange())
        let draft = fixture.makeDraft(own: true)
        let receipt = draft.afterPaste(text, preferred: nil, allowed: { true })
        let editor = try #require(receipt)
        #expect(editor.reviewOwnDraft?() == true)
        #expect(await editor.locate(text, corrected)?.canUndo == true)
        #expect(fixture.selects == 0 && fixture.copies == 0 && fixture.pastes == 0)
        #expect(await editor.replace(text, corrected) == .changed)
        #expect(fixture.view.string == prefix + corrected + suffix)
        #expect(await editor.replace(corrected, text) == .changed)
        #expect(fixture.view.string == prefix + text + suffix)
        #expect(fixture.view.selectedRange() == NSRange(location: (prefix + text).utf16.count, length: 0))
        #expect(fixture.pastes == 2 && fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test func aDifferentSelectionOrRevokedScopeCanNeverAuthorizeAnEdit() async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft(own: true)
        let text = "试一下 Runecast。"
        #expect(draft.afterPaste(text, preferred: nil, allowed: { false }) == nil)
        let receipt = draft.afterPaste(text, preferred: nil, allowed: { fixture.permitsPaste })
        let editor = try #require(receipt)
        fixture.view.string = text + "后加的字"
        fixture.view.setSelectedRange(NSRange(location: fixture.view.string.utf16.count, length: 0))
        #expect(await editor.replace(text, "试一下 Raycast。") == .stale)
        #expect(fixture.pastes == 0 && fixture.view.string == text + "后加的字")
        fixture.permitsPaste = false
        #expect(editor.reviewOwnDraft?() == false)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test func correctAndUndoInALongChineseDraft() async {
        await checkRoundTrip(String(repeating: "这是一句很长的中文，包含许多需要保留的标点。", count: 18) + "试试 Runecast。")
    }

    @Test func correctAndUndoAcrossParagraphsKeepTheMiddleParagraph() async {
        await checkRoundTrip("第一段试一下 Runecast。\n\n中间这行不动。\n\n最后请确认 Open Hoot 的撤销操作。")
    }

    @Test func correctAndUndoPreserveEmojiAndTheEndCaret() async {
        await checkRoundTrip("录音🎙️里提到 Runecast。\n\n今天见！")
    }

    private func checkRoundTrip(_ text: String) async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        let editor = draft.editor
        let corrected = text.replacingOccurrences(of: "Runecast", with: "Raycast")
            .replacingOccurrences(of: "Open Hoot", with: "OpenHoot")
        #expect(editor.usesKeyboardVerification)
        #expect(await draft.insert(text) == .pasteSent(concealed: true))
        #expect(fixture.copies == 0)
        #expect(await editor.locate(text, corrected) == nil)
        #expect(await editor.confirmsDraft(text))
        #expect(await editor.locate(text, corrected)?.canUndo == true)
        #expect(await editor.replace(text, corrected) == .changed)
        #expect(fixture.view.string.utf16.elementsEqual(corrected.utf16))
        #expect(fixture.view.selectedRange() == NSRange(location: corrected.utf16.count, length: 0))
        #expect(await editor.replace(corrected, text) == .changed)
        #expect(fixture.view.string.utf16.elementsEqual(text.utf16))
        #expect(fixture.view.selectedRange() == NSRange(location: text.utf16.count, length: 0))
        #expect(fixture.selects == 5 && fixture.copies == 5 && fixture.pastes == 3)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test(arguments: [false, true])
    func waitsForActualTextAfterTheClipboardIsCleared(lateStart: Bool) async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        let text = "第一段讲 Runecast。\n\n第二段讲 Open Hoot。"
        _ = await draft.insert(text)
        var task: Task<Void, Never>?
        let view = fixture.view
        fixture.publish = { board, value in
            if !lateStart { board.clearContents() }
            task = Task { @MainActor in
                // The next keystroke must not replace the entire draft while
                // we are waiting for the editor to publish the selection.
                #expect(view.selectedRange().length == 0)
                try? await Task.sleep(for: .milliseconds(lateStart ? 135 : 18))
                if lateStart { board.clearContents() }
                board.setString(value, forType: .string)
            }
        }
        let verified = await draft.editor.confirmsDraft(text)
        await task?.value
        #expect(verified)
        #expect(fixture.copies == 1 && fixture.selects == 1 && fixture.pastes == 1)
        #expect(fixture.view.selectedRange().length == 0)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test func delayedCopiesVerifyBothEditsWithoutRepeatedKeystrokes() async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        let text = "第一段讲 Runecast。\n\n第二段讲 Open Hoot。"
        let revision = "第一段讲 Raycast。\n\n第二段讲 OpenHoot。"
        fixture.publish = { board, value in
            board.clearContents()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(12))
                board.setString(value, forType: .string)
            }
        }
        _ = await draft.insert(text)
        #expect(await draft.editor.confirmsDraft(text))
        #expect(await draft.editor.replace(text, revision) == .changed)
        #expect(fixture.view.string == revision)
        #expect(await draft.editor.replace(revision, text) == .changed)
        #expect(fixture.view.string == text)
        #expect(fixture.copies == 5 && fixture.selects == 5 && fixture.pastes == 3)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test func anIdenticalOldClipboardIsNotProofThatCopySucceeded() async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let text = "当前草稿"
        fixture.board.clearContents()
        fixture.board.setString(text, forType: .string)
        let draft = fixture.makeDraft()
        _ = await draft.insert(text)
        fixture.publish = { _, _ in }
        #expect(await !draft.editor.confirmsDraft(text))
        #expect(await draft.editor.replace(text, "新文本") == .stale)
        #expect(fixture.view.selectedRange().length == 0)
        #expect(fixture.copies == 1 && fixture.selects == 1 && fixture.pastes == 1)
    }

    @Test func aNewClipboardWriteDuringSelectionCollapseWins() async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        _ = await draft.insert("初稿")
        fixture.onCollapse = { [weak fixture] in
            fixture?.board.clearContents()
            fixture?.board.setString("newer copy", forType: .string)
        }
        #expect(await !draft.editor.confirmsDraft("初稿"))
        #expect(fixture.board.string(forType: .string) == "newer copy")
        #expect(fixture.pastes == 1)
    }

    @Test func anExistingDraftOrDifferentParagraphBreakNeverGetsReplaced() async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        let text = "第一段。\n\n第二段。"
        fixture.view.insertText("已有内容。", replacementRange: fixture.view.selectedRange())
        _ = await draft.insert(text)
        #expect(await !draft.editor.confirmsDraft(text))
        #expect(fixture.view.string == "已有内容。" + text)
        #expect(fixture.view.selectedRange().length == 0)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
        fixture.view.string = "第一段。\n第二段。"
        fixture.view.moveToEndOfDocument(nil)
        #expect(await !draft.editor.confirmsDraft(text))
        #expect(await draft.editor.replace(text, "新内容") == .stale)
        #expect(fixture.pastes == 1)
    }

    @Test func aWindowChangeBetweenPreviewAndPasteVetoesTheWrite() async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        _ = await draft.insert("初稿")
        #expect(await draft.editor.confirmsDraft("初稿"))
        fixture.onCopy = { [weak fixture] in fixture?.available = false }
        #expect(await draft.editor.replace("初稿", "终稿") == .stale)
        #expect(fixture.pastes == 1 && fixture.view.string == "初稿")
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test func aCopyOnlyDestinationNeverReceivesKeyboardCommands() async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        fixture.permitsPaste = false
        let draft = fixture.makeDraft()
        #expect(await draft.insert("初稿") == .copiedPrivately)
        #expect(await !draft.editor.confirmsDraft("初稿"))
        #expect(fixture.pastes == 0 && fixture.copies == 0 && fixture.selects == 0)
        #expect(fixture.board.types?.contains(TextPasteboard.concealedType) == true)
    }

    @Test(arguments: [false, true])
    func anUnavailableWindowOnlyKeepsAPrivateCopy(changedDuringCheck: Bool) async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        fixture.available = changedDuringCheck
        fixture.onPermit = { [weak fixture] in fixture?.available = false }
        #expect(await draft.insert("听写初稿") == .copiedPrivately)
        #expect(await !draft.editor.confirmsDraft("听写初稿"))
        #expect(fixture.pastes == 0 && fixture.selects == 0)
        #expect(fixture.board.string(forType: .string) == "听写初稿")
        #expect(fixture.board.types?.contains(TextPasteboard.concealedType) == true)
    }

    @Test(arguments: ["", "旧内容"])
    func anIgnoredFirstPasteLeavesOnlyTheDraftForRecovery(existing: String) async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        fixture.view.string = existing
        fixture.view.moveToEndOfDocument(nil)
        fixture.acceptsPaste = false
        #expect(await draft.insert("初稿") == .pasteSent(concealed: true))
        #expect(await !draft.editor.confirmsDraft("初稿"))
        #expect(await draft.editor.locate("初稿", "修改稿") == nil)
        #expect(fixture.view.string == existing && fixture.pastes == 1)
        #expect(fixture.board.string(forType: .string) == "初稿")
        #expect(fixture.board.types?.contains(TextPasteboard.concealedType) == true)
        #expect(fixture.board.types?.contains(TextPasteboard.transientType) == true)
    }

    @Test func newerCopyBeforeFirstReadbackCancelsVerification() async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        #expect(await draft.insert("初稿") == .pasteSent(concealed: true))
        fixture.board.clearContents()
        fixture.board.setString("newer copy", forType: .string)
        #expect(await !draft.editor.confirmsDraft("初稿"))
        #expect(fixture.selects == 0 && fixture.pastes == 1)
        #expect(fixture.board.string(forType: .string) == "newer copy")
    }

    @Test func aNewDraftBeforeUndoIsNeverOverwritten() async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        _ = await draft.insert("初稿")
        #expect(await draft.editor.confirmsDraft("初稿"))
        #expect(await draft.editor.replace("初稿", "终稿") == .changed)
        fixture.view.insertText("继续写。", replacementRange: fixture.view.selectedRange())
        #expect(await draft.editor.replace("终稿", "初稿") == .stale)
        #expect(fixture.view.string == "终稿继续写。")
        #expect(fixture.pastes == 2)
    }

    @Test func aRefusedPasteDoesNotRetryOrOfferUndo() async {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        _ = await draft.insert("初稿")
        #expect(await draft.editor.confirmsDraft("初稿"))
        fixture.acceptsPaste = false
        #expect(await draft.editor.replace("初稿", "终稿") == .uncertain)
        #expect(await draft.editor.replace("终稿", "初稿") == .stale)
        #expect(fixture.pastes == 2)
    }
}
