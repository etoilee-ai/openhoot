import AppKit
import Carbon.HIToolbox
import Testing

@testable import OpenHootDesktop

@MainActor
struct DictationPasteTests {
    /// Only the simulated receiver can see these keystrokes and this pasteboard.
    private func send(
        _ board: NSPasteboard, active: () -> Bool = { true }, verified: () async -> Bool = { true },
        post: (pid_t) -> Bool
    ) async -> TextInsertion.Outcome {
        await DictationPaste.send(
            "你好 🌱", to: 11, app: "Editor", board: board, ifStill: board.changeCount,
            privateOrigin: false, active: active, verified: { _ in await verified() }, post: post,
            timing: .init(
                minimumWait: .zero, answeringSpan: .zero, maximumWait: .seconds(1), probe: .zero, poll: .zero),
            restoreDelay: .zero, answers: { _ in true })
    }

    @Test func aBrowserEditorDoesNotNeedWritableSelectedText() {
        for role in [kAXTextFieldRole, kAXTextAreaRole, "AXSearchField", kAXComboBoxRole] {
            #expect(DictationPaste.acceptsText(role: role, enabled: nil, editable: false))
        }
        #expect(DictationPaste.acceptsText(role: "AXGroup", enabled: true, editable: true))
        #expect(!DictationPaste.acceptsText(role: "AXGroup", enabled: true, editable: false))
        #expect(!DictationPaste.acceptsText(role: kAXButtonRole, enabled: true, editable: false))
        #expect(!DictationPaste.acceptsText(role: kAXTextAreaRole, enabled: false, editable: true))
        for role in [nil, "AXWebArea", kAXUnknownRole] {
            #expect(!DictationPaste.acceptsText(role: role, enabled: true, editable: true))
        }
    }

    @Test func bothKeyEventsGoToTheVerifiedProcessAndAllClipboardItemsReturn() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem()
        first.setString("one", forType: .string)
        first.setString("<b>one</b>", forType: .html)
        let second = NSPasteboardItem()
        second.setString("two", forType: .string)
        #expect(board.writeObjects([first, second]))
        var events: [CGEventType] = []
        let outcome = await send(board) { pid in
            #expect(pid == 11)
            return DictationPaste.postPaste(to: pid) { event, destination in
                #expect(destination == 11)
                #expect(event.flags.contains(.maskCommand))
                #expect(event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_V))
                events.append(event.type)
                if event.type == .keyDown {
                    #expect(board.string(forType: .string) == "你好 🌱")
                    #expect(board.types?.contains(TextPasteboard.concealedType) == true)
                }
            }
        }
        #expect(events == [.keyDown, .keyUp])
        #expect(outcome == .inserted(app: "Editor"))
        #expect(board.pasteboardItems?.compactMap { $0.string(forType: .string) } == ["one", "two"])
        #expect(board.string(forType: .html) == "<b>one</b>")
    }

    @Test(arguments: [false, true])
    func anIncompleteSnapshotOnlyFallsBackToCopyForAPrivateOrigin(privateOrigin: Bool) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.declareTypes([.string, .init("org.openhoot.tests.unavailable")], owner: nil)
        #expect(board.setString("previous", forType: .string))
        try #require(!Clipboard.snapshot(from: board).complete)
        let outcome = await DictationPaste.send(
            "sample", to: 11, app: "Editor", board: board, ifStill: board.changeCount,
            privateOrigin: privateOrigin, active: { true }, verified: { _ in true },
            post: { _ in
                Issue.record("Never post when a previous representation is unavailable")
                return false
            })
        #expect(outcome == (privateOrigin ? .copiedPrivately : .copyFailed(concealed: true)))
        #expect(board.string(forType: .string) == (privateOrigin ? "sample" : "previous"))
        #expect((board.types?.contains(TextPasteboard.concealedType) == true) == privateOrigin)
        #expect(board.types?.contains(PasteRead.generatedType) != true)
    }

    @Test func aChangeDuringTheFinalCheckPreventsBothKeyEvents() async {
        for changeApp in [true, false] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            var active = true
            let outcome = await send(
                board, active: { active },
                verified: {
                    guard board.types?.contains(PasteRead.generatedType) == true else { return true }
                    if changeApp { active = false }
                    return changeApp
                },
                post: { _ in
                    Issue.record("Should never post after an app, field or privacy change")
                    return false
                })
            #expect(outcome == .copiedPrivately)
            #expect(board.types?.contains(TextPasteboard.concealedType) == true)
            #expect(board.types?.contains(PasteRead.generatedType) != true)
            #expect(board.string(forType: .string) == "你好 🌱")
        }
    }

    @Test func aNewerCopyWinsBeforeOrAfterPosting() async {
        for before in [true, false] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            func replace() {
                board.clearContents()
                board.setString("new copy", forType: .string)
            }
            var posts = 0
            let outcome = await send(
                board,
                verified: {
                    if before, board.types?.contains(PasteRead.generatedType) == true { replace() }
                    return true
                },
                post: { _ in
                    posts += 1
                    _ = board.string(forType: .string)
                    replace()
                    return true
                })
            #expect(posts == (before ? 0 : 1))
            #expect(outcome == (before ? .copyFailed(concealed: true) : .inserted(app: "Editor")))
            #expect(outcome.deliveryConfirmed == !before)
            #expect(outcome.concealed == before)
            #expect(board.string(forType: .string) == "new copy")
        }
    }

    @Test func anEarlyReadLeavesAManualCopyWithoutPostingOrRestoringOldText() async {
        for newerCopy in [false, true] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("previous private text", forType: .string)
            let result = await send(
                board,
                verified: {
                    if board.types?.contains(PasteRead.generatedType) == true {
                        _ = board.string(forType: .string)
                        if newerCopy {
                            board.clearContents()
                            board.setString("new copy", forType: .string)
                        }
                    }
                    return true
                },
                post: { _ in
                    Issue.record("An early clipboard read must block both paste events")
                    return false
                })
            #expect(result == (newerCopy ? .copyFailed(concealed: true) : .copiedPrivately))
            #expect(board.string(forType: .string) == (newerCopy ? "new copy" : "你好 🌱"))
            #expect(board.types?.contains(PasteRead.generatedType) != true)
            if !newerCopy { #expect(board.types?.contains(TextPasteboard.concealedType) == true) }
        }
    }

    @Test func anUnreadPasteWithANewerCopyKeepsTheOriginalPrivacyDecision() async {
        for stillVerified in [false, true] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            var active = true
            let outcome = await send(
                board, active: { active },
                post: { _ in
                    board.clearContents()
                    board.setString("new copy", forType: .string)
                    active = stillVerified
                    return true
                })
            #expect(outcome == .unconfirmedPaste(concealed: !stillVerified))
            #expect(!outcome.deliveryConfirmed)
            #expect(board.string(forType: .string) == "new copy")
        }
    }

    @Test func aLateFocusSwitchCannotConfirmDelivery() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)
        var unchanged = true
        let result = await send(
            board, verified: { unchanged },
            post: { _ in
                _ = board.string(forType: .string)
                unchanged = false
                return true
            })
        #expect(result == .unconfirmedPaste(concealed: true))
        #expect(!result.deliveryConfirmed)
        #expect(board.string(forType: .string) == "before")
    }

    @Test func aFailedPostOrUnreadPasteLeavesOnePrivateManualCopy() async {
        for posted in [true, false] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            var attempts = 0
            let outcome = await send(board) { _ in
                attempts += 1
                return posted
            }
            #expect(attempts == 1)
            #expect(outcome == .copiedPrivately)
            #expect(board.string(forType: .string) == "你好 🌱")
            #expect(board.types?.contains(TextPasteboard.concealedType) == true)
        }
    }
}
