import AppKit
import Testing

@testable import OpenHootDesktop

// Keep native pasteboard callbacks from competing with other drafts on the main actor.
@Suite(.serialized)
@MainActor
struct DictationKeyboardDraftTests {
    private struct CaretVerification: DictationDraftVerification {
        let prefixLength: Int

        func keyboardSelection(_ text: String) async -> PasteVerification.KeyboardSelection {
            .fromCaret(end: prefixLength + text.utf16.count)
        }

        func confirmsKeyboardReplacement(_ text: String, at start: Int) async -> Bool { false }
    }

    /// Exercise the real pasteboard transaction and native text selection offscreen.
    @MainActor
    private final class Composer {
        let board = NSPasteboard.withUniqueName()
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 110))
        var available = true
        var acceptsPaste = true
        var acceptsSelection = true
        var reviewEnabled = true
        var copies = 0
        var pastes = 0
        var selects = 0
        var keyDowns = 0
        var onCopy: (() -> Void)?
        var publish: ((NSPasteboard, String) -> Void)?
        var onCollapse: (() -> Void)?
        init() {
            view.isRichText = false
            board.setString("clipboard sentinel", forType: .string)
        }

        func makeDraft() -> DictationKeyboardDraft {
            DictationKeyboardDraft(
                pid: 1, board: board,
                commands: .init(
                    active: { self.available },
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
                    },
                    selectDraft: { text, selection in
                        self.selects += 1
                        guard self.acceptsSelection else { return false }
                        if case .fromCaret(let end) = selection {
                            guard self.view.selectedRange() == NSRange(location: end, length: 0) else { return false }
                            return await DictationSelectionKeys.selectDraft(
                                text, shortcuts: .standard, active: { self.available },
                                post: { event in
                                    guard event.type == .keyDown else { return }
                                    self.keyDowns += 1
                                    self.view.moveLeftAndModifySelection(nil)
                                }, pause: {})
                        }
                        for _ in text { self.view.moveLeftAndModifySelection(nil) }
                        return true
                    }))
        }

        /// The first insertion belongs to ordinary dictation. Count only keyboard edits.
        func editor(afterPasting text: String) throws -> DictationEditor {
            let draft = makeDraft()
            view.insertText(text, replacementRange: view.selectedRange())
            let receipt = draft.afterPaste(text, preferred: nil, allowed: { self.reviewEnabled })
            return try #require(receipt)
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

    @Test func anExplicitlyRefusedRangeCanUseKeysOnlyAtTheOriginalCaret() {
        let caret = CFRange(location: 14, length: 0)
        func allowed(_ status: AXError, _ current: CFRange?, unchanged: Bool = true) -> Bool {
            DictationKeyboardDraft.canSelectWithKeys(
                after: status, caret: caret, current: current, inputUnchanged: unchanged)
        }
        for refusal: AXError in [.attributeUnsupported, .notImplemented, .illegalArgument] {
            #expect(allowed(refusal, caret))
            #expect(!allowed(refusal, caret, unchanged: false))
            #expect(!allowed(refusal, nil))
            #expect(!allowed(refusal, CFRange(location: 13, length: 0)))
            #expect(!allowed(refusal, CFRange(location: 14, length: 1)))
        }
        for ambiguous: AXError in [.success, .cannotComplete, .invalidUIElement, .apiDisabled, .failure, .noValue] {
            #expect(!allowed(ambiguous, caret))
        }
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
        let draft = fixture.makeDraft()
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
        let draft = fixture.makeDraft()
        var steps: [String] = []
        draft.reportFailure = { steps.append(String(describing: $0)) }
        let receipt = draft.afterPaste("初稿", preferred: nil, allowed: { true })
        let editor = try #require(receipt)
        #expect(await editor.replace("初稿", "修订") == .stale)
        #expect(steps == ["selectionUnavailable"])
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
        let editor = try fixture.editor(afterPasting: text)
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

    @Test(arguments: [true, false])
    func richTextSelectionFromCaretRequiresAnExactCopyBeforeReplacingOrUndoing(mismatch: Bool) async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let prefix = "已有草稿 🗂️。"
        let suffix = "后面的文字保留。"
        let middle = String(repeating: "保留这一段的中文、标点和英文 API。", count: 6)
        let text = "先试试 Runecast。\n\n" + middle + "\n再看 Open Hoot 👩‍💻。"
        let revised = "先试试 Raycast。\n\n" + middle + "\n再看 OpenHoot 👩‍💻。"
        fixture.view.isRichText = true
        fixture.view.string = prefix + suffix
        fixture.view.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        let draft = fixture.makeDraft()
        fixture.view.insertText(text, replacementRange: fixture.view.selectedRange())
        let receipt = draft.afterPaste(
            text, preferred: nil, check: CaretVerification(prefixLength: prefix.utf16.count), allowed: { true })
        let editor = try #require(receipt)
        #expect(await editor.locate(text, revised)?.canUndo == true)
        if mismatch {
            fixture.publish = { board, value in
                board.clearContents()
                board.setString(value.replacingOccurrences(of: "API", with: "APX"), forType: .string)
            }
            #expect(await editor.replace(text, revised) == .stale)
            #expect(fixture.keyDowns == text.count && fixture.copies == 1 && fixture.pastes == 0)
        } else {
            #expect(await editor.replace(text, revised) == .changed)
            #expect(fixture.view.string == prefix + revised + suffix)
            #expect(await editor.replace(revised, text) == .changed)
            #expect(fixture.keyDowns == 2 * (text.count + revised.count))
            #expect(fixture.copies == 4 && fixture.pastes == 2)
        }
        #expect(fixture.view.string == prefix + text + suffix)
        #expect(fixture.view.selectedRange() == NSRange(location: (prefix + text).utf16.count, length: 0))
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test(arguments: [true, false])
    func deliveredDraftOnlyUsesNativeReadbackForLearning(verified: Bool) async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let text = "试一下 Raycast。"
        fixture.view.insertText(text, replacementRange: fixture.view.selectedRange())
        let native = DictationEditor.local(fixture.view, start: 0) { _ in true }
        let receipt = fixture.makeDraft().afterPaste(text, preferred: verified ? native : nil, allowed: { true })
        let editor = try #require(receipt)
        #expect(editor.reviewOwnDraft?() == true)
        #expect(await editor.confirmsDraft(text) == verified)
        fixture.view.string = ""
        #expect(await editor.confirmsDraft(text) == false)
        #expect(fixture.selects == 0 && fixture.copies == 0 && fixture.pastes == 0)
    }

    @Test func aDifferentSelectionOrDisablingReviewCanNeverAuthorizeAnEdit() async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        let text = "试一下 Runecast。"
        #expect(draft.afterPaste(text, preferred: nil, allowed: { false }) == nil)
        let receipt = draft.afterPaste(text, preferred: nil, allowed: { fixture.reviewEnabled })
        let editor = try #require(receipt)
        fixture.view.string = text + "后加的字"
        fixture.view.setSelectedRange(NSRange(location: fixture.view.string.utf16.count, length: 0))
        #expect(await editor.replace(text, "试一下 Raycast。") == .stale)
        #expect(fixture.pastes == 0 && fixture.view.string == text + "后加的字")
        fixture.reviewEnabled = false
        #expect(editor.reviewOwnDraft?() == false)
        fixture.view.string = text
        fixture.view.moveToEndOfDocument(nil)
        #expect(await editor.replace(text, "试一下 Raycast。") == .stale)
        #expect(fixture.selects == 1 && fixture.pastes == 0)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test func correctAndUndoInALongChineseDraft() async throws {
        try await checkRoundTrip(String(repeating: "这是一句很长的中文，包含许多需要保留的标点。", count: 18) + "试试 Runecast。")
    }

    @Test func correctAndUndoAcrossParagraphsKeepTheMiddleParagraph() async throws {
        try await checkRoundTrip("第一段试一下 Runecast。\n\n中间这行不动。\n\n最后请确认 Open Hoot 的撤销操作。")
    }

    @Test func correctAndUndoPreserveEmojiAndTheEndCaret() async throws {
        try await checkRoundTrip("录音🎙️里提到 Runecast。\n\n今天见！")
    }

    private func checkRoundTrip(_ text: String) async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let editor = try fixture.editor(afterPasting: text)
        let corrected = text.replacingOccurrences(of: "Runecast", with: "Raycast")
            .replacingOccurrences(of: "Open Hoot", with: "OpenHoot")
        #expect(editor.usesKeyboardVerification)
        #expect(editor.reviewOwnDraft?() == true)
        #expect(await editor.locate(text, corrected)?.canUndo == true)
        #expect(fixture.selects == 0 && fixture.copies == 0 && fixture.pastes == 0)
        #expect(await editor.replace(text, corrected) == .changed)
        #expect(fixture.selects == 2 && fixture.copies == 2 && fixture.pastes == 1)
        #expect(fixture.view.string.utf16.elementsEqual(corrected.utf16))
        #expect(fixture.view.selectedRange() == NSRange(location: corrected.utf16.count, length: 0))
        #expect(await editor.replace(corrected, text) == .changed)
        #expect(fixture.view.string.utf16.elementsEqual(text.utf16))
        #expect(fixture.view.selectedRange() == NSRange(location: text.utf16.count, length: 0))
        #expect(fixture.selects == 4 && fixture.copies == 4 && fixture.pastes == 2)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test(arguments: [false, true])
    func waitsForActualTextAfterTheClipboardIsCleared(lateStart: Bool) async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let text = "第一段讲 Runecast。\n\n第二段讲 Open Hoot。"
        let revision = "第一段讲 Raycast。\n\n第二段讲 OpenHoot。"
        let editor = try fixture.editor(afterPasting: text)
        var task: Task<Void, Never>?
        let view = fixture.view
        fixture.publish = { board, value in
            if value == text {
                board.clearContents()
                board.setString(value, forType: .string)
                return
            }
            #expect(value == revision)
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
        let result = await editor.replace(text, revision)
        await task?.value
        #expect(result == .changed)
        #expect(fixture.copies == 2 && fixture.selects == 2 && fixture.pastes == 1)
        #expect(fixture.view.selectedRange().length == 0)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test func delayedCopiesVerifyBothEditsWithoutRepeatedKeystrokes() async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let text = "第一段讲 Runecast。\n\n第二段讲 Open Hoot。"
        let revision = "第一段讲 Raycast。\n\n第二段讲 OpenHoot。"
        let editor = try fixture.editor(afterPasting: text)
        fixture.publish = { board, value in
            board.clearContents()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(12))
                board.setString(value, forType: .string)
            }
        }
        #expect(await editor.replace(text, revision) == .changed)
        #expect(fixture.view.string == revision)
        #expect(await editor.replace(revision, text) == .changed)
        #expect(fixture.view.string == text)
        #expect(fixture.copies == 4 && fixture.selects == 4 && fixture.pastes == 2)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test func anIdenticalOldClipboardIsNotProofThatCopySucceeded() async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let text = "当前草稿"
        fixture.board.clearContents()
        fixture.board.setString(text, forType: .string)
        let editor = try fixture.editor(afterPasting: text)
        let generation = fixture.board.changeCount
        fixture.publish = { _, _ in }
        #expect(await editor.replace(text, "新文本") == .stale)
        #expect(fixture.view.selectedRange().length == 0)
        #expect(fixture.copies == 1 && fixture.selects == 1 && fixture.pastes == 0)
        #expect(fixture.board.changeCount == generation)
        #expect(fixture.view.string == text)
    }

    @Test func aNewClipboardWriteDuringSelectionCollapseWins() async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let editor = try fixture.editor(afterPasting: "初稿")
        fixture.onCollapse = { [weak fixture] in
            fixture?.board.clearContents()
            fixture?.board.setString("newer copy", forType: .string)
        }
        #expect(await editor.replace("初稿", "终稿") == .uncertain)
        #expect(fixture.view.string == "终稿")
        #expect(fixture.board.string(forType: .string) == "newer copy")
        #expect(fixture.pastes == 1)
    }

    @Test(arguments: ["已有内容。Café", "Cafe\u{301}"])
    func aLongerSelectionOrDifferentUTF16NeverAuthorizesReplacement(copied: String) async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let text = "Café"
        let editor = try fixture.editor(afterPasting: text)
        fixture.publish = { board, _ in
            board.clearContents()
            board.setString(copied, forType: .string)
        }
        #expect(await editor.replace(text, "修订") == .stale)
        #expect(fixture.view.string == text && fixture.pastes == 0)
        #expect(fixture.view.selectedRange().length == 0)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test(arguments: ["第一段。\n第二段。", "第一段。  第二段。", "第一段。\n\n第三段。"])
    func differentParagraphBreaksOrWordsNeverGetReplaced(actual: String) async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let text = "第一段。\n\n第二段。"
        let editor = try fixture.editor(afterPasting: text)
        let contents = "已有内容。" + actual
        fixture.view.string = contents
        fixture.view.moveToEndOfDocument(nil)
        #expect(await editor.replace(text, "新内容") == .stale)
        #expect(fixture.view.string == contents)
        #expect(fixture.view.selectedRange() == NSRange(location: contents.utf16.count, length: 0))
        #expect(fixture.copies == 1 && fixture.pastes == 0)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test(arguments: [true, false])
    func aWindowChangeOrCancellationDuringCopyVetoesTheWrite(changeWindow: Bool) async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let editor = try fixture.editor(afterPasting: "初稿")
        #expect(await editor.locate("初稿", "终稿")?.canReplace == true)
        fixture.onCopy = { [weak fixture] in
            if changeWindow {
                fixture?.available = false
            } else {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let result = await Task { @MainActor in await editor.replace("初稿", "终稿") }.value
        #expect(result == .stale)
        #expect(fixture.copies == 1 && fixture.pastes == 0 && fixture.view.string == "初稿")
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test(arguments: [true, false])
    func losingTheWindowBeforeOrAfterAdoptingThePasteStopsReview(before: Bool) async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let draft = fixture.makeDraft()
        fixture.available = !before
        let receipt = draft.afterPaste("初稿", preferred: nil, allowed: { true })
        if before {
            #expect(receipt == nil)
        } else {
            let editor = try #require(receipt)
            fixture.available = false
            #expect(editor.reviewOwnDraft?() == false)
            #expect(await editor.locate("初稿", "终稿") == nil)
            #expect(await editor.replace("初稿", "终稿") == .stale)
        }
        #expect(fixture.pastes == 0 && fixture.copies == 0 && fixture.selects == 0)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test(arguments: ["", "旧内容"])
    func anIgnoredFirstPasteLeavesOnlyTheDraftForRecovery(existing: String) async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        fixture.view.string = existing
        fixture.view.moveToEndOfDocument(nil)
        var draft: DictationKeyboardDraft?
        let result = await DictationPaste.send(
            "初稿", board: fixture.board, sensitive: true, current: { .privatePaste },
            post: { true }, wait: { _ in }, beforePost: { draft = fixture.makeDraft() })
        #expect(result == .pasteSent(concealed: true))
        let receipt = draft?.afterPaste("初稿", preferred: nil, allowed: { true })
        let editor = try #require(receipt)
        #expect(fixture.selects == 0 && fixture.copies == 0)
        #expect(await editor.replace("初稿", "修改稿") == .stale)
        #expect(fixture.view.string == existing && fixture.pastes == 0)
        #expect(fixture.board.string(forType: .string) == "初稿")
        #expect(fixture.board.types?.contains(TextPasteboard.concealedType) == true)
        #expect(fixture.board.types?.contains(TextPasteboard.transientType) == true)
    }

    @Test func newerCopyBeforeTheFirstEditIsRestoredAfterReplacement() async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let editor = try fixture.editor(afterPasting: "初稿")
        fixture.board.clearContents()
        fixture.board.setString("newer copy", forType: .string)
        #expect(await editor.replace("初稿", "终稿") == .changed)
        #expect(fixture.view.string == "终稿" && fixture.pastes == 1)
        #expect(fixture.board.string(forType: .string) == "newer copy")
    }

    @Test func aNewDraftBeforeUndoIsNeverOverwritten() async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let editor = try fixture.editor(afterPasting: "初稿")
        #expect(await editor.replace("初稿", "终稿") == .changed)
        fixture.view.insertText("继续写。", replacementRange: fixture.view.selectedRange())
        #expect(await editor.replace("终稿", "初稿") == .stale)
        #expect(fixture.view.string == "终稿继续写。")
        #expect(fixture.pastes == 1)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test(arguments: ["undo", "ignored", "changed", "window", "revoked"])
    func opaquePasteDefersTheSecondSelectionUntilUndo(_ end: String) async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let prefix = "保留前面的段落。\n\n"
        let original = "云蓝，你在吗？"
        let revised = "云澜，你在吗？"
        fixture.view.string = prefix + original
        fixture.view.setSelectedRange(NSRange(location: fixture.view.string.utf16.count, length: 0))
        fixture.acceptsPaste = end != "ignored"
        let draft = fixture.makeDraft()
        let receipt = draft.afterPaste(
            original, preferred: nil, deferReadback: true, allowed: { fixture.reviewEnabled })
        let editor = try #require(receipt)
        #expect(await editor.replace(original, revised) == .pasteSent)
        #expect(fixture.selects == 1 && fixture.copies == 1 && fixture.pastes == 1)
        #expect(fixture.view.string == prefix + (end == "ignored" ? original : revised))
        if end == "changed" { fixture.view.insertText("新内容", replacementRange: fixture.view.selectedRange()) }
        if end == "window" { fixture.available = false }
        if end == "revoked" { fixture.reviewEnabled = false }
        let prior = fixture.view.string
        let result = await editor.replace(revised, original)
        #expect(result == (end == "undo" ? .pasteSent : .stale))
        #expect(fixture.view.string == (end == "undo" ? prefix + original : prior))
        #expect(fixture.pastes == (end == "undo" ? 2 : 1))
        #expect(fixture.copies == (["window", "revoked"].contains(end) ? 1 : 2))
        #expect(fixture.view.selectedRange().length == 0)
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }

    @Test func aRefusedPasteDoesNotRetryOrOfferUndo() async throws {
        let fixture = Composer()
        defer { fixture.board.releaseGlobally() }
        let editor = try fixture.editor(afterPasting: "初稿")
        fixture.acceptsPaste = false
        #expect(await editor.replace("初稿", "终稿") == .uncertain)
        #expect(await editor.locate("初稿", "终稿") == nil)
        #expect(await editor.replace("初稿", "终稿") == .stale)
        #expect(await editor.replace("终稿", "初稿") == .stale)
        #expect(fixture.pastes == 1 && fixture.view.string == "初稿")
        #expect(fixture.board.string(forType: .string) == "clipboard sentinel")
    }
}
