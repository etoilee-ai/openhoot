import AppKit
import Testing

@testable import OpenHootDesktop

@MainActor
struct DictationPasteTests {
    @Test func browserDetectionUsesWebSchemesInsteadOfAppNames() {
        #expect(DictationPaste.handlesWebLinks([["CFBundleURLSchemes": ["example", "HTTPS"]]]))
        #expect(DictationPaste.handlesWebLinks([["CFBundleURLSchemes": ["http"]]]))
        #expect(!DictationPaste.handlesWebLinks([["CFBundleURLSchemes": ["example"]]]))
        #expect(!DictationPaste.handlesWebLinks(nil))
        #expect(
            DictationPaste.destination(
                browser: true, role: "AXWebArea", enabled: true, privacy: .unknown, editable: true) == .manualCopy)
    }

    @Test func aBrowserTextRoleAloneDoesNotProveEditability() {
        for browser in [true, false] {
            for role in [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"] {
                #expect(
                    DictationPaste.destination(
                        browser: browser, role: role, enabled: true, privacy: .standard, editable: false)
                        == (browser ? .manualCopy : .editor))
                #expect(
                    DictationPaste.destination(
                        browser: browser, role: role, enabled: true, privacy: .sensitive, editable: false)
                        == (browser ? .manualCopy : .privatePaste))
                #expect(
                    DictationPaste.destination(
                        browser: browser, role: role, enabled: true, privacy: .standard, editable: true) == .editor)
            }
            #expect(
                DictationPaste.destination(
                    browser: browser, role: "AXGroup", enabled: nil, privacy: .standard, editable: true) == .editor)
        }
    }

    @Test func nonEditorsNeverAuthorizeHistoryAndBrowsersRequireAnEditor() {
        for role in [nil, "AXWebArea", "AXButton", "AXGroup", "AXWindow", kAXUnknownRole] {
            for browser in [true, false] {
                let result = DictationPaste.destination(
                    browser: browser, role: role, enabled: nil, privacy: .standard, editable: false)
                #expect(result == (browser ? .manualCopy : .privatePaste))
            }
        }
    }

    @Test(arguments: [true, false])
    func aBrowserWithoutAnEditorGetsNoShortcutEvenForAPrivateStart(sensitive: Bool) async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let result = await DictationPaste.send(
            "sample", board: board, sensitive: sensitive,
            current: { .manualCopy },
            post: {
                Issue.record("Page received a paste event")
                return false
            },
            wait: { _ in }, beforePost: { Issue.record("A manual copy must not bind a review target") })
        #expect(result == .copiedPrivately)
        #expect(board.string(forType: .string) == "sample")
        #expect(board.types?.contains(TextPasteboard.concealedType) == true)
    }

    @Test(arguments: [true, false])
    func keyboardReviewStaysWithTheWindowThatReceivedThePaste(switchWindow: Bool) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var window = 1
        var bindings: [Int] = []
        var draft: DictationKeyboardDraft?
        let result = await DictationPaste.send(
            "sample", board: board, sensitive: true,
            current: {
                window = 2
                return .privatePaste
            },
            post: {
                #expect(bindings == [2])
                if switchWindow { window = 3 }
                return true
            },
            wait: { _ in },
            beforePost: {
                let target = window
                bindings.append(target)
                draft = DictationKeyboardDraft(
                    pid: 11, board: board,
                    commands: .init(
                        active: { window == target }, collapse: { false },
                        copy: { false }, paste: { false }, selectDraft: { _, _ in false }))
            })
        #expect(result == .pasteSent(concealed: true))
        #expect(bindings == [2])
        let bound = try #require(draft)
        let editor = bound.afterPaste("sample", preferred: nil, allowed: { true })
        #expect((editor == nil) == switchWindow)
        window = 4
        #expect(editor?.reviewOwnDraft?() != true)
    }

    @Test func clipboardChangesDuringReviewBindingPreventTheShortcut() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let result = await DictationPaste.send(
            "sample", board: board, sensitive: false, current: { .editor },
            post: {
                Issue.record("Unexpected paste of a newer copy")
                return false
            },
            wait: { _ in },
            beforePost: {
                board.clearContents()
                board.setString("newer", forType: .string)
            })
        #expect(result == .copyFailed(concealed: true))
        #expect(board.string(forType: .string) == "newer")
    }

    @Test(arguments: [true, false])
    func aSinglePasteRestoresTheClipboardOnlyAfterConfirmation(accepted: Bool) async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem()
        first.setString("one", forType: .string)
        first.setString("<b>one</b>", forType: .html)
        let second = NSPasteboardItem()
        second.setString("two", forType: .string)
        #expect(board.writeObjects([first, second]))
        var foreground: pid_t = 11
        var target: pid_t?
        var delays: [Duration] = []
        var recipients: [pid_t] = []
        var postedCopy: Int?
        let result = await DictationPaste.send(
            "你好 🌱", board: board, sensitive: false,
            current: { foreground == 22 ? .editor : .manualCopy },
            post: {
                recipients.append(foreground)
                foreground = 33
                postedCopy = board.changeCount
                #expect(delays == [.milliseconds(60)])
                return true
            },
            confirmed: {
                #expect(recipients == [22])
                #expect(board.string(forType: .string) == "你好 🌱")
                return accepted
            },
            wait: { delay in
                if delays.isEmpty { foreground = 22 }
                delays.append(delay)
                #expect(board.types?.contains(TextPasteboard.concealedType) == true)
                #expect(board.types?.contains(TextPasteboard.transientType) == true)
            }, beforePost: { target = foreground })
        #expect(target == 22)
        #expect(foreground == 33)
        #expect(delays == [.milliseconds(60), .milliseconds(60)])
        #expect(recipients == [22])
        #expect(result == .pasteSent(concealed: false))
        let strings = board.pasteboardItems?.compactMap { $0.string(forType: .string) }
        if accepted {
            #expect(strings == ["one", "two"])
            #expect(board.string(forType: .html) == "<b>one</b>")
        } else {
            #expect(board.changeCount == postedCopy)
            #expect(strings == ["你好 🌱"])
            #expect(board.string(forType: .html) == nil)
        }
    }

    @Test(arguments: [true, false])
    func replacingParagraphsBorrowsAndRestoresEveryClipboardItem(shortcutAvailable: Bool) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem()
        first.setString("one", forType: .string)
        first.setString("<b>one</b>", forType: .html)
        let second = NSPasteboardItem()
        second.setString("two", forType: .string)
        try #require(board.writeObjects([first, second]))
        let revision = "第一段。\n\n第二段 🌱。"
        var posts = 0
        var verified = false
        let result = await DictationPaste.replace(
            revision, board: board,
            verified: {
                verified = true
                return true
            },
            post: {
                posts += 1
                #expect(verified)
                #expect(board.string(forType: .string) == revision)
                #expect(board.string(forType: .html) == nil)
                #expect(board.types?.contains(TextPasteboard.concealedType) == true)
                #expect(board.types?.contains(TextPasteboard.transientType) == true)
                return shortcutAvailable
            })
        #expect(result == (shortcutAvailable ? .sent : .unsupported))
        #expect(posts == 1)
        let strings = board.pasteboardItems?.compactMap { $0.string(forType: .string) }
        #expect(strings == ["one", "two"])
        #expect(board.string(forType: .html) == "<b>one</b>")
    }

    @Test(arguments: [true, false])
    func aCancelledOrStaleReplacementRestoresTheClipboardWithoutPosting(cancel: Bool) async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("previous", forType: .string)
        let result = await Task { @MainActor in
            await DictationPaste.replace(
                "one\ntwo", board: board,
                verified: {
                    guard cancel else { return false }
                    withUnsafeCurrentTask { $0?.cancel() }
                    return true
                },
                post: {
                    Issue.record("Stale selection received a paste")
                    return false
                })
        }.value
        #expect(result == .stale)
        #expect(board.string(forType: .string) == "previous")
    }

    @Test(arguments: [true, false])
    func aNewerCopyWinsBeforeOrDuringAReplacement(beforePost: Bool) async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("previous", forType: .string)
        var posts = 0
        let result = await DictationPaste.replace(
            "one\ntwo", board: board,
            verified: {
                if beforePost {
                    board.clearContents()
                    board.setString("newer", forType: .string)
                }
                return true
            },
            post: {
                posts += 1
                board.clearContents()
                board.setString("newer", forType: .string)
                return true
            })
        #expect(result == (beforePost ? .stale : .sent))
        #expect(posts == (beforePost ? 0 : 1))
        #expect(board.string(forType: .string) == "newer")
    }

    @Test func anIncompleteClipboardSnapshotBlocksReplacementWithoutClearingIt() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let missing = NSPasteboard.PasteboardType("org.openhoot.tests.unavailable")
        board.declareTypes([.string, missing], owner: nil)
        try #require(board.setString("previous", forType: .string))
        try #require(!Clipboard.snapshot(from: board).complete)
        let count = board.changeCount
        let result = await DictationPaste.replace(
            "one\ntwo", board: board, verified: { true },
            post: {
                Issue.record("Replacement needs a complete clipboard snapshot")
                return false
            })
        #expect(result == .unsupported)
        #expect(board.changeCount == count)
        #expect(board.string(forType: .string) == "previous")
        #expect(board.types?.contains(missing) == true)
    }

    @Test func onlyTheExpectedRangeAndTextCanConfirmAReplacement() {
        let selection = CFRange(location: 2, length: 1)
        let cursor = CFRange(location: 6, length: 0)
        for returned in [nil, "你好🌳", "你好🌱"] {
            var reads = 0
            let result = PasteVerification.matches("你好🌱", replacing: selection, cursor: cursor) { range in
                reads += 1
                #expect(range.location == 2)
                #expect(range.length == 4)
                return returned
            }
            #expect(reads == 1)
            #expect(result == (returned == "你好🌱"))
        }
    }

    @Test func anUnexpectedOrUnavailableCaretDoesNotReadTheField() {
        for (start, cursor) in [
            (2, nil), (2, CFRange(location: 2, length: 0)), (2, CFRange(location: 4, length: 1)),
            (-1, CFRange(location: 1, length: 0)), (Int.max, CFRange(location: 0, length: 0)),
        ] {
            let result = PasteVerification.matches(
                "🌱", replacing: CFRange(location: start, length: 0), cursor: cursor
            ) { _ in
                Issue.record("Read unrelated text")
                return nil
            }
            #expect(!result)
        }
    }

    @Test func endMarkerCanMovePastTheDraftOnlyWhenTheFieldGrewAndTheDraftMatches() {
        let text = "试一下 Runecast 的快捷键。"
        let length = text.utf16.count
        let previous = CFRange(location: 1, length: 0)
        let caret = CFRange(location: length, length: 0)
        for count in [nil, 1, length, length + 1] {
            for actual in [nil, text, "另一句话"] {
                let candidate = PasteVerification.keyboardSelection(
                    text, replacing: previous, cursor: caret, originalCount: 1, currentCount: { count },
                    read: { range in
                        #expect(range.location == 0 && range.length == length)
                        return actual
                    })
                let expected = count == length + 1 && actual == text
                #expect(candidate == (expected ? .range(NSRange(location: 0, length: length)) : .rejected))
            }
        }
    }

    @Test func disappearingPlaceholderUsesTheNewCaretForBothReplaceAndUndo() throws {
        let before = CFRange(location: 17, length: 0)
        let original = "OH86测试，试用 Runecast 的快捷键。"
        let revision = "OH86测试，试用 Raycast 的快捷键。"
        let cursor = CFRange(location: 24, length: 0)
        #expect(original.utf16.count == 24)
        #expect(
            PasteVerification.keyboardSelection(
                original, replacing: before, cursor: cursor, originalCount: 22,
                currentCount: { 29 }, read: { _ in original }) == .rejected)
        let anchor = try #require(
            PasteVerification.PasteAnchor(
                before: before, originalCount: 22, cursor: cursor, count: 29, draft: original))
        for text in [original, revision, original] {
            let length = text.utf16.count
            let end = CFRange(location: length, length: 0)
            let result = anchor.selection(for: text, cursor: end, count: length + 5) { range in
                #expect(range.location == 0 && range.length == length)
                return text
            }
            #expect(result == .range(NSRange(location: 0, length: length)))
            #expect(
                anchor.selection(for: text, cursor: end, count: length + 5, read: { _ in nil })
                    == .fromCaret(end: length))
        }
        #expect(anchor.selection(for: original, cursor: cursor, count: 29, read: { _ in "edited" }) == .rejected)
        for (caret, count) in [
            (CFRange(location: 23, length: 0), 28), (CFRange(location: 24, length: 1), 29), (cursor, 30),
        ] {
            let plan = anchor.selection(for: original, cursor: caret, count: count) { _ in
                Issue.record("Never follow a moved caret or a changed document")
                return original
            }
            #expect(plan == .rejected)
        }
    }

    @Test func anUnchangedCaretAndSizeNeedAnIndependentValueChange() {
        let text = "请看 Runecast 的设置。"
        let n = text.utf16.count
        let cursor = CFRange(location: n, length: 0)
        for changed in [false, true] {
            let plan = PasteVerification.PasteAnchor(
                before: cursor, originalCount: n + 5, cursor: cursor, count: n + 5, draft: text,
                valueChanged: changed)
            #expect((plan != nil) == changed)
        }
        for (before, count) in [(CFRange(location: 2, length: 1), 7), (CFRange(location: 2, length: 0), 9)] {
            #expect(
                PasteVerification.PasteAnchor(
                    before: before, originalCount: count, cursor: cursor, count: n + 5,
                    draft: text, valueChanged: true) == nil)
        }
    }

    @Test func aMovingMarkerCanPrecedeOtherAccessibilityNodes() {
        let original = CFRange(location: 17, length: 0)
        for draft in ["试试 Runecast。", "试试 Raycast。", "看 Runecast。\n\n再看 Open Hoot。", "看 Raycast。\n\n再看 OpenHoot。"] {
            let length = draft.utf16.count
            let selected = PasteVerification.keyboardSelection(
                draft, replacing: original, cursor: .init(location: 16 + length, length: 0),
                originalCount: 22, currentCount: { 22 + length },
                read: { range in
                    #expect(range.location == 16 && range.length == length)
                    return draft.replacingOccurrences(of: "\n", with: "\u{200B}")
                })
            #expect(selected == .range(NSRange(location: 16, length: length)))
        }
    }

    @Test func identicalRepeatedUnitsCannotProveAMarkerMoved() {
        for draft in ["哈哈", "111", "AA"] {
            let length = draft.utf16.count
            let selected = PasteVerification.keyboardSelection(
                draft, replacing: .init(location: 1, length: 0),
                cursor: .init(location: length, length: 0), originalCount: 2, currentCount: { 2 + length },
                read: { _ in
                    Issue.record("A one-unit shift could include an identical character from the prefix")
                    return draft
                })
            #expect(selected == .rejected)
        }
    }

    @Test func trailingNodesCannotJustifyAReadIntoAnUnchangedPrefix() {
        let draft = "试试 Runecast。"
        let length = draft.utf16.count
        for count in [nil, 22, 22 + length - 1, 22 + length + 1, NSNotFound] {
            let result = PasteVerification.keyboardSelection(
                draft, replacing: .init(location: 17, length: 0),
                cursor: .init(location: 16 + length, length: 0), originalCount: 22, currentCount: { count },
                read: { _ in
                    Issue.record("A shifted range needs evidence of the full insertion")
                    return draft
                })
            #expect(result == .rejected)
        }
        for actual in [nil, "不是这一句。"] {
            let result = PasteVerification.keyboardSelection(
                draft, replacing: .init(location: 17, length: 0), cursor: .init(location: 16 + length, length: 0),
                originalCount: 22, currentCount: { 22 + length }, read: { _ in actual })
            #expect(result == .rejected)
        }
    }

    @Test func readbackOfAReplacementDoesNotIgnoreChangesToWordsOrWhitespace() {
        let text = "明天看 Raycast。\n\n试试 OpenHoot。"
        #expect(PasteVerification.reflects(text, draft: text))
        #expect(PasteVerification.reflects("明天看 Raycast。\u{200B}\u{200B}试试 OpenHoot。", draft: text))
        #expect(!PasteVerification.reflects("明天看 Runecast。\u{200B}\u{200B}试试 OpenHoot。", draft: text))
        #expect(!PasteVerification.reflects("明天看 Raycast。\n试试 OpenHoot。", draft: text))
        #expect(!PasteVerification.reflects("明天看 Raycast。  试试 OpenHoot。", draft: text))
        #expect(!PasteVerification.reflects("明天看\u{200B}Raycast。\n\n试试 OpenHoot。", draft: text))
    }

    @Test func invisibleParagraphMarkersAreOnlyCandidatesAtLineBreaks() {
        let text = "甲\n\n乙"
        for actual in ["甲\u{200B}\u{200B}乙", "甲\u{200B}\u{200B}丙", "甲  乙", "甲乙\u{200B}\u{200B}"] {
            let candidate = PasteVerification.keyboardSelection(
                text, replacing: .init(location: 1, length: 0), cursor: .init(location: 4, length: 0),
                originalCount: 1, currentCount: { 7 }, read: { _ in actual })
            #expect((candidate == .range(NSRange(location: 0, length: 4))) == (actual == "甲\u{200B}\u{200B}乙"))
        }
    }

    @Test func keyboardFallbackRejectsAnIgnoredPasteEvenWhenTheSameWordsAlreadyPrecedeTheCaret() {
        let original = CFRange(location: 12, length: 0)
        for cursor in [
            original, CFRange(location: 11, length: 0), CFRange(location: 17, length: 0),
            CFRange(location: 16, length: 1),
        ] {
            let allowed = PasteVerification.keyboardSelection("你好🌱", replacing: original, cursor: cursor) { _ in
                Issue.record("Never read pre-existing text around a misplaced caret")
                return "你好🌱"
            }
            #expect(allowed == .rejected)
        }
    }

    @Test func keyboardFallbackChecksOnlyTheExpectedInsertionWhenAXCanReadIt() {
        for actual in [nil, "你好🌱", "他好🌱", "你好🌳"] {
            var reads = 0
            let allowed = PasteVerification.keyboardSelection(
                "你好🌱", replacing: CFRange(location: 8, length: 2), cursor: CFRange(location: 12, length: 0)
            ) { range in
                reads += 1
                #expect(range.location == 8)
                #expect(range.length == 4)
                return actual
            }
            #expect(reads == 1)
            #expect((allowed != .rejected) == (actual == nil || actual == "你好🌱"))
        }
    }

    @Test func missingAXRangesAndParagraphOffsetsStillAllowAnExactKeyboardCheck() {
        let start = CFRange(location: 8, length: 0)
        let cases: [(CFRange?, CFRange?)] = [
            (nil, start), (start, nil), (start, CFRange(location: 10, length: 0)),
            (start, CFRange(location: 12, length: 0)),
        ]
        for (selection, cursor) in cases {
            let allowed = PasteVerification.keyboardSelection("甲\n乙", replacing: selection, cursor: cursor) { _ in
                Issue.record("Never guess a read range across paragraphs")
                return nil
            }
            if let selection, let cursor {
                #expect(
                    allowed
                        == .range(NSRange(location: selection.location, length: cursor.location - selection.location)))
            } else {
                #expect(allowed == .unanchored)
            }
        }
        for actual in ["甲\u{2029}乙", "甲\n丙"] {
            let allowed = PasteVerification.keyboardSelection(
                "甲\n乙", replacing: start, cursor: CFRange(location: 11, length: 0), read: { _ in actual })
            #expect((allowed != .rejected) == (actual == "甲\u{2029}乙"))
        }
    }

    @Test(arguments: [true, false])
    func aNewerCopyDuringVerificationAlwaysWins(accepted: Bool) async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("previous", forType: .string)
        let result = await DictationPaste.send(
            "sample", board: board, sensitive: false, current: { .editor }, post: { true },
            confirmed: {
                board.clearContents()
                board.setString("newer", forType: .string)
                return accepted
            }, wait: { _ in })
        #expect(result == .unconfirmedPaste(concealed: false))
        #expect(board.string(forType: .string) == "newer")
    }

    @Test func anUnidentifiedOrSecureEditorStillGetsOnePasteWithoutHistory() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for privacy in [FieldPrivacy.unknown, .sensitive] {
            var posts = 0
            let result = await DictationPaste.send(
                "sample", board: board, sensitive: false,
                current: {
                    DictationPaste.destination(
                        browser: false, role: privacy == .sensitive ? kAXTextFieldRole : nil,
                        enabled: true, privacy: privacy, editable: false)
                },
                post: {
                    posts += 1
                    #expect(board.string(forType: .string) == "sample")
                    return true
                },
                confirmed: {
                    Issue.record("Read a private destination")
                    return true
                }, wait: { _ in })
            #expect(posts == 1)
            #expect(result == .pasteSent(concealed: true))
            #expect(result.concealed)
            #expect(board.string(forType: .string) == "sample")
            #expect(board.types?.contains(TextPasteboard.concealedType) == true)
            #expect(board.types?.contains(TextPasteboard.transientType) == true)
        }
    }

    @Test func aClipboardManagerReadingBeforePostingDoesNotSuppressPaste() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        var posts = 0
        let result = await DictationPaste.send(
            "你好 🌱", board: board, sensitive: true,
            current: { .editor },
            post: {
                posts += 1
                #expect(board.string(forType: .string) == "你好 🌱")
                return true
            },
            confirmed: {
                Issue.record("Read a private dictation")
                return true
            }, wait: { _ in #expect(board.string(forType: .string) == "你好 🌱") })
        #expect(posts == 1)
        #expect(result == .pasteSent(concealed: true))
        #expect(board.string(forType: .string) == "你好 🌱")
    }

    @Test func aNewerCopyWinsBeforeOrAfterPosting() async {
        for before in [true, false] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            var posts = 0
            let outcome = await DictationPaste.send(
                "sample", board: board, sensitive: false, current: { .editor },
                post: {
                    posts += 1
                    return true
                },
                wait: { _ in
                    if before == (posts == 0) {
                        board.clearContents()
                        board.setString("new copy", forType: .string)
                    }
                })
            #expect(posts == (before ? 0 : 1))
            #expect(outcome == (before ? .copyFailed(concealed: true) : .unconfirmedPaste(concealed: false)))
            #expect(!outcome.countsAsDelivery)
            #expect(board.string(forType: .string) == "new copy")
        }
    }

    @Test(arguments: [true, false])
    func failedClipboardWriteRestoresOnlyIfStillOwned(newCopy: Bool) async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let result = await DictationPaste.send(
            "sample", board: board, sensitive: false, current: { .editor },
            post: {
                Issue.record("Unexpected paste")
                return false
            },
            write: { target, _ in
                if newCopy {
                    target.clearContents()
                    target.setString("new", forType: .string)
                }
                return false
            })
        #expect(result == .copyFailed(concealed: true))
        #expect(board.string(forType: .string) == (newCopy ? "new" : "original"))
    }

    @Test func failedShortcutLeavesOnePrivateManualCopy() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var posts = 0
        let result = await DictationPaste.send(
            "sample", board: board, sensitive: false, current: { .editor },
            post: {
                posts += 1
                return false
            }, wait: { _ in })
        #expect(posts == 1)
        #expect(result == .copiedPrivately)
        #expect(board.string(forType: .string) == "sample")
        #expect(board.types?.contains(TextPasteboard.concealedType) == true)
    }

    @Test func cancelledPasteRestoresTheClipboardWithoutPosting() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let result = await Task { @MainActor in
            await DictationPaste.send(
                "sample", board: board, sensitive: true, current: { .editor },
                post: {
                    Issue.record("Unexpected paste")
                    return false
                },
                wait: { _ in withUnsafeCurrentTask { $0?.cancel() } })
        }.value
        #expect(result == .copyFailed(concealed: true))
        #expect(board.string(forType: .string) == "original")
    }

    @Test(arguments: [true, false], [true, false])
    func incompleteSnapshotsStillAllowPasteAndLeaveAManualCopy(hasText: Bool, review: Bool) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let missing = NSPasteboard.PasteboardType("org.openhoot.tests.unavailable")
        board.declareTypes(hasText ? [.string, missing] : [missing], owner: nil)
        if hasText { #expect(board.setString("previous", forType: .string)) }
        try #require(!Clipboard.snapshot(from: board).complete)
        var posts = 0
        var checks = 0
        let result = await DictationPaste.send(
            "sample", board: board, sensitive: false, current: { .editor },
            post: {
                posts += 1
                return true
            },
            confirmed: {
                checks += 1
                return true
            }, confirmForReview: review, wait: { _ in })
        #expect(posts == 1)
        #expect(checks == (review ? 1 : 0))
        #expect(result == .pasteSent(concealed: false))
        #expect(board.string(forType: .string) == "sample")
    }
}
