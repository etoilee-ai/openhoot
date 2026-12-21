import AppKit
import Testing

@testable import OpenHootDesktop

@MainActor
struct DictationPasteTests {
    private func destination(_ privacy: FieldPrivacy = .standard, pid: pid_t = 11) -> CaptureOrigin {
        let field = TextInsertion.FocusedField(
            pid: pid, secure: privacy == .sensitive, initial: { _ in nil },
            classify: { _ in .init(privacy: privacy) })
        return CaptureOrigin(pid: pid, field: Task { field })
    }

    @Test func aSinglePasteUsesCurrentFocusAndRestoresAllClipboardItemsWithoutARead() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem()
        first.setString("one", forType: .string)
        first.setString("<b>one</b>", forType: .html)
        let second = NSPasteboardItem()
        second.setString("two", forType: .string)
        #expect(board.writeObjects([first, second]))
        var foreground: pid_t = 11
        var delays: [Duration] = []
        var recipients: [pid_t] = []
        let result = await DictationPaste.send(
            "你好 🌱", board: board, sensitive: false,
            current: { destination(pid: foreground) },
            post: {
                recipients.append(foreground)
                #expect(delays == [.milliseconds(60)])
                return true
            },
            wait: { delay in
                foreground = 22
                delays.append(delay)
                #expect(board.types?.contains(TextPasteboard.concealedType) == true)
                #expect(board.types?.contains(TextPasteboard.transientType) == true)
            })
        #expect(delays == [.milliseconds(60), .milliseconds(60)])
        #expect(recipients == [22])
        #expect(result == .pasteSent(concealed: false))
        #expect(board.pasteboardItems?.compactMap { $0.string(forType: .string) } == ["one", "two"])
        #expect(board.string(forType: .html) == "<b>one</b>")
    }

    @Test func anUnidentifiedOrSecureEditorStillGetsOnePasteWithoutHistory() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for privacy in [FieldPrivacy.unknown, .sensitive] {
            var posts = 0
            let result = await DictationPaste.send(
                "sample", board: board, sensitive: false, current: { destination(privacy) },
                post: {
                    posts += 1
                    #expect(board.string(forType: .string) == "sample")
                    return true
                }, wait: { _ in })
            #expect(posts == 1)
            #expect(result == .pasteSent(concealed: true))
            #expect(result.concealed)
            #expect(board.string(forType: .string) == nil)
        }
    }

    @Test func aClipboardManagerReadingBeforePostingDoesNotSuppressPaste() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        var posts = 0
        let result = await DictationPaste.send(
            "你好 🌱", board: board, sensitive: true,
            current: {
                Issue.record("A private start needs no further checks")
                return destination()
            },
            post: {
                posts += 1
                #expect(board.string(forType: .string) == "你好 🌱")
                return true
            }, wait: { _ in #expect(board.string(forType: .string) == "你好 🌱") })
        #expect(posts == 1)
        #expect(result == .pasteSent(concealed: true))
        #expect(board.string(forType: .string) == "original")
    }

    @Test func aNewerCopyWinsBeforeOrAfterPosting() async {
        for before in [true, false] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            var posts = 0
            let outcome = await DictationPaste.send(
                "sample", board: board, sensitive: false, current: { destination() },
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
            "sample", board: board, sensitive: false, current: { destination() },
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
            "sample", board: board, sensitive: false, current: { destination() },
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
                "sample", board: board, sensitive: true, current: { destination() },
                post: {
                    Issue.record("Unexpected paste")
                    return false
                },
                wait: { _ in withUnsafeCurrentTask { $0?.cancel() } })
        }.value
        #expect(result == .copyFailed(concealed: true))
        #expect(board.string(forType: .string) == "original")
    }

    @Test(arguments: [true, false])
    func aMissingFormatStillAllowsRestoringReadableText(hasText: Bool) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let missing = NSPasteboard.PasteboardType("org.openhoot.tests.unavailable")
        board.declareTypes(hasText ? [.string, missing] : [missing], owner: nil)
        if hasText { #expect(board.setString("previous", forType: .string)) }
        try #require(!Clipboard.snapshot(from: board).complete)
        let previous = board.changeCount
        var posts = 0
        let result = await DictationPaste.send(
            "sample", board: board, sensitive: false, current: { destination() },
            post: {
                posts += 1
                return true
            }, wait: { _ in })
        #expect(posts == (hasText ? 1 : 0))
        if hasText {
            #expect(result == .pasteSent(concealed: false))
            #expect(board.string(forType: .string) == "previous")
        } else {
            #expect(result == .copyFailed(concealed: true))
            #expect(board.changeCount == previous)
        }
    }
}
