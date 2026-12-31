import AppKit
import XCTest

@testable import OpenHootDesktop

@MainActor
final class InlineDictationTests: XCTestCase {
    private func editor() -> NSTextView {
        _ = NSApplication.shared
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 64))
        view.string = "A|B"
        view.setSelectedRange(NSRange(location: 1, length: 0))
        return view
    }

    func testDefersRevisionsUntilFinishThenHandsFinalTextToProofreading() async throws {
        let view = editor()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let target = try XCTUnwrap(InlineDictation.Target.local(view) { _ in true })
        let session = InlineDictation { target }
        let generation = board.changeCount
        session.preview("周四")
        try await waitForLayout(in: view) { view.string == "A周四|B" }
        session.preview("周五 🌱")
        try await waitForLayout(in: view) { view.string == "A周四 🌱|B" }
        session.stopUpdating()
        session.preview("late")
        let result = await session.finish("周五见", review: true, board: board)
        XCTAssertEqual(result?.0, .inserted(app: target.app))
        XCTAssertEqual(view.string, "A周五见|B")
        let reviewer = try XCTUnwrap(result?.1)
        let verified = await reviewer.confirmsDraft("周五见")
        XCTAssertTrue(verified)
        let replacement = await reviewer.replace("周五见", "周五见！")
        XCTAssertEqual(replacement, .changed)
        XCTAssertEqual(view.string, "A周五见！|B")
        XCTAssertEqual(board.changeCount, generation)
    }

    func testALateFirstPasteCanGrowAndBeReplacedWithoutDuplicatingThePrefix() async throws {
        let view = editor()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setString("keep me", forType: .string))
        let local = try XCTUnwrap(InlineDictation.Target.local(view) { _ in true })
        let start = try XCTUnwrap(InlineField(start: CFRange(location: 1, length: 0), text: "", count: 3))
        var pastes: [String] = []
        var selections: [NSRange] = []
        var delayed = false

        @MainActor func paste(_ before: String, _ after: String) async -> InlineDictation.Update {
            guard let draft = start.replacing(with: before), let edit = draft.edit(to: after),
                view.selectedRange() == draft.caret, view.string == "A\(before)|B"
            else { return .rejected }
            if before == "周五", !delayed {
                delayed = true
                return .deferred
            }
            if edit.selection.length > 0 {
                selections.append(edit.selection)
                view.setSelectedRange(edit.selection)
            }
            let result = await DictationPaste.replace(
                edit.text, board: board,
                verified: { view.selectedRange() == edit.selection && view.string == "A\(before)|B" },
                post: {
                    guard let pasted = board.string(forType: .string) else { return false }
                    pastes.append(pasted)
                    return view.readSelection(from: board, type: .string)
                })
            guard result == .sent else { return .rejected }
            return before.isEmpty ? .posted : .verified
        }

        let reviewer = DictationEditor(
            locate: local.editor.locate,
            replace: { await paste($0, $1) == .verified ? .changed : .stale })
        let session = InlineDictation {
            .init(app: local.app, bundleID: nil, editor: reviewer) { await paste($0, $1) }
        }
        session.preview("周五")
        try await waitForLayout(in: view) { view.string == "A周五|B" }
        session.preview("周五开")
        try await waitForLayout(in: view) { delayed }
        session.preview("周五开会")
        try await waitForLayout(in: view) { view.string == "A周五开会|B" }
        session.preview("周四开会，上午。")
        try await waitForLayout(in: view) { view.string == "A周五开会，上午|B" }
        session.preview("周四开会，上午十点。")
        try await waitForLayout(in: view) { view.string == "A周五开会，上午十点|B" }
        XCTAssertTrue(selections.isEmpty)
        XCTAssertEqual(pastes, ["周五", "开会", "，上午", "十点"])
        let final = "周四见。\n通知大家。"
        let result = await session.finish(final, review: true, board: board)
        XCTAssertEqual(result?.0, .inserted(app: local.app))
        XCTAssertEqual(view.string, "A\(final)|B")
        XCTAssertEqual(selections, [NSRange(location: 1, length: "周五开会，上午十点".utf16.count)])
        let review = try XCTUnwrap(result?.1)
        let polished = "周四见。\n请通知大家。"
        let applied = await review.replace(final, polished)
        XCTAssertEqual(applied, .changed)
        XCTAssertEqual(view.string, "A\(polished)|B")
        let undone = await review.replace(polished, final)
        XCTAssertEqual(undone, .changed)
        XCTAssertEqual(view.string, "A\(final)|B")
        XCTAssertEqual(pastes, ["周五", "开会", "，上午", "十点", final, polished, final])
        XCTAssertEqual(board.string(forType: .string), "keep me")
    }

    func testPartialPunctuationAndEarlierEditsNeverReselectOrDuplicateTheDraft() async throws {
        let view = editor()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let local = try XCTUnwrap(InlineDictation.Target.local(view) { _ in true })
        var appends: [String] = []
        let session = InlineDictation {
            .init(app: local.app, bundleID: nil, editor: local.editor) { before, after in
                XCTAssertTrue(after.hasPrefix(before))
                appends.append(String(after.dropFirst(before.count)))
                return await local.update(before, after)
            }
        }
        session.preview("今天。")
        try await waitForLayout(in: view) { view.string == "A今天|B" }
        session.preview("今天开会。")
        try await waitForLayout(in: view) { view.string == "A今天开会|B" }
        session.preview("今天")
        session.preview("")
        session.preview("今天再开会，下午。")
        try await waitForLayout(in: view) { view.string == "A今天开会，下午|B" }
        session.preview("今天开会，下午三点。")
        try await waitForLayout(in: view) { view.string == "A今天开会，下午三点|B" }
        let result = await session.finish("今天开会，下午三点。", review: true, board: board)
        XCTAssertEqual(result?.0, .inserted(app: local.app))
        XCTAssertEqual(appends, ["今天", "开会", "，下午", "三点", "。"])
        XCTAssertEqual(view.string, "A今天开会，下午三点。|B")
    }

    func testEqualLengthCorrectionsAndRepeatedPacketsCanOnlyAppendTheNextWords() async throws {
        let view = editor()
        let local = try XCTUnwrap(InlineDictation.Target.local(view) { _ in true })
        var writes: [String] = []
        let session = InlineDictation {
            .init(app: local.app, bundleID: nil, editor: local.editor) { before, after in
                writes.append(after)
                return await local.update(before, after)
            }
        }
        session.preview("one two.")
        try await waitForLayout(in: view) { view.string == "Aone two|B" }
        for packet in ["one two!", "one one", "one", ""] {
            session.preview(packet)
        }
        session.preview("one one more 👩🏽‍💻")
        try await waitForLayout(in: view) { view.string == "Aone two more 👩🏽‍💻|B" }
        XCTAssertEqual(writes, ["one two", "one two more 👩🏽‍💻"])
        await session.discard()
        XCTAssertEqual(view.string, "A|B")
    }

    func testRepeatedPartialRetriesOnlyAnUnsentDraft() async throws {
        let view = editor()
        let local = try XCTUnwrap(InlineDictation.Target.local(view) { _ in true })
        var attempts: [String] = []
        let session = InlineDictation {
            .init(app: local.app, bundleID: nil, editor: local.editor) { before, after in
                attempts.append(after)
                if attempts.count == 1 { return .deferred }
                let result = await local.update(before, after)
                return result == .verified ? .posted : result
            }
        }
        session.preview("欢迎。")
        try await waitForLayout(in: view) { attempts.count == 1 }
        XCTAssertEqual(view.string, "A|B")
        session.preview("欢迎！")
        try await waitForLayout(in: view, timeout: .milliseconds(400)) { view.string == "A欢迎|B" }
        session.preview("欢迎。")
        session.preview("欢迎大家。")
        try await waitForLayout(in: view) { view.string == "A欢迎大家|B" }
        XCTAssertEqual(attempts, ["欢迎", "欢迎", "欢迎大家"])
    }

    func testUnconfirmedFinalPasteIsNeverRepeatedOrLeftOnTheClipboard() async throws {
        let view = editor()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setString("keep me", forType: .string))
        let local = try XCTUnwrap(InlineDictation.Target.local(view) { _ in true })
        var attempts: [String] = []
        let session = InlineDictation {
            .init(app: local.app, bundleID: nil, editor: local.editor) { _, text in
                attempts.append(text)
                return .posted
            }
        }
        session.preview("draft")
        try await waitForLayout(in: view) { !attempts.isEmpty }
        let result = await session.finish("final", review: true, board: board)
        XCTAssertEqual(result?.0, .unconfirmedPaste(concealed: true))
        XCTAssertNil(result?.1)
        XCTAssertEqual(attempts, ["draft", "final"])
        XCTAssertEqual(board.string(forType: .string), "keep me")
    }

    func testDraftKeepsUpdatingAcrossParagraphsUntilFinishOrCancel() async throws {
        for cancel in [true, false] {
            let view = editor()
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let generation = board.changeCount
            let local = try XCTUnwrap(InlineDictation.Target.local(view) { _ in true })
            let session = InlineDictation { local }
            session.preview("First")
            try await waitForLayout(in: view) { view.string == "AFirst|B" }
            session.preview("First\n\nSecond")
            try await waitForLayout(in: view) { view.string == "AFirst\n\nSecond|B" }
            session.preview("First\n\nSecond\n\nNext.")
            try await waitForLayout(in: view) { view.string == "AFirst\n\nSecond\n\nNext|B" }
            XCTAssertEqual(board.changeCount, generation)
            if cancel {
                await session.discard()
                XCTAssertEqual(view.string, "A|B")
            } else {
                let outcome = await session.finish("First\n\nNext.", review: true, board: board)
                XCTAssertEqual(outcome?.0, .inserted(app: local.app))
                XCTAssertEqual(view.string, "AFirst\n\nNext.|B")
                XCTAssertNotNil(outcome?.1)
            }
        }
    }

    func testAChangedSelectionOrEditNeverReceivesAnotherWrite() async throws {
        for moveOnly in [true, false] {
            let view = editor()
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let session = InlineDictation { .local(view) { _ in true } }
            session.preview("draft")
            try await waitForLayout(in: view) { view.string == "Adraft|B" }
            if moveOnly {
                view.setSelectedRange(NSRange(location: 0, length: 0))
            } else {
                view.insertText("other", replacementRange: NSRange(location: 1, length: 5))
            }
            let unchanged = view.string
            let selection = view.selectedRange()
            let result = await session.finish("final", review: true, board: board)
            XCTAssertEqual(result?.0, .copiedPrivately)
            XCTAssertNil(result?.1)
            XCTAssertEqual(view.string, unchanged)
            XCTAssertEqual(view.selectedRange(), selection)
            XCTAssertEqual(board.string(forType: .string), "final")
        }
    }

    func testDiscardRemovesTheVerifiedRangeAndRestoresTheCaret() async throws {
        let view = editor()
        let session = InlineDictation { .local(view) { _ in true } }
        session.preview("Hello")
        try await waitForLayout(in: view) { view.string == "AHello|B" }
        await session.discard()
        session.preview("late")
        XCTAssertEqual(view.string, "A|B")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 0))
    }

    func testUnsupportedOrUntouchedEditorsKeepNormalInsertion() async throws {
        let view = editor()
        view.setSelectedRange(NSRange(location: 0, length: 1))
        XCTAssertNil(InlineDictation.Target.local(view) { _ in true })
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = InlineDictation { nil }
        session.preview("draft")
        let result = await session.finish("final", review: false, board: board)
        XCTAssertNil(result)
        XCTAssertEqual(view.string, "A|B")
    }

    func testOnlyARejectedFirstWriteKeepsNormalFinalInsertion() async throws {
        for attempted in [false, true] {
            let view = editor()
            let local = try XCTUnwrap(InlineDictation.Target.local(view) { _ in true })
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let generation = board.changeCount
            var called = false
            let session = InlineDictation {
                .init(app: local.app, bundleID: nil, editor: local.editor) { before, after in
                    called = true
                    if attempted { return .uncertain }
                    return await local.update(before, after)
                }
            }
            view.setSelectedRange(NSRange(location: 0, length: 0))
            session.preview("draft")
            try await waitForLayout(in: view) { called }
            let result = await session.finish("final", review: false, board: board)
            if attempted {
                XCTAssertEqual(result?.0, .copiedPrivately)
                XCTAssertEqual(board.string(forType: .string), "final")
            } else {
                XCTAssertNil(result)
                XCTAssertEqual(board.changeCount, generation)
            }
            XCTAssertEqual(view.string, "A|B")
        }
    }

    func testDiscardWaitsForAnOutstandingWriteBeforeRemovingIt() async throws {
        let view = editor()
        let local = try XCTUnwrap(InlineDictation.Target.local(view) { _ in true })
        var unblock: CheckedContinuation<Void, Never>?
        let session = InlineDictation {
            .init(app: local.app, bundleID: nil, editor: local.editor) { before, after in
                if before.isEmpty { await withCheckedContinuation { unblock = $0 } }
                return await local.update(before, after)
            }
        }
        session.preview("draft")
        try await waitForLayout(in: view) { unblock != nil }
        Task { unblock?.resume() }
        await session.discard()
        XCTAssertEqual(view.string, "A|B")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 0))
    }

    func testQuitOnlyWaitsUntilTheLastQueuedDraftIsRemoved() async throws {
        let cleanup = InlineDictation.Cleanup()
        cleanup.discard(InlineDictation { nil })
        XCTAssertNil(cleanup.pending)

        let views = [editor(), editor()]
        var gates = [CheckedContinuation<Void, Never>]()
        for view in views {
            let local = try XCTUnwrap(InlineDictation.Target.local(view) { _ in true })
            let session = InlineDictation {
                .init(app: local.app, bundleID: nil, editor: local.editor) { before, after in
                    if after.isEmpty { await withCheckedContinuation { gates.append($0) } }
                    return await local.update(before, after)
                }
            }
            session.preview("draft")
            try await waitForLayout(in: view) { view.string == "Adraft|B" }
            cleanup.discard(session)
        }
        let pending = try XCTUnwrap(cleanup.pending)
        try await waitForLayout(in: views[0]) { gates.count == 1 }
        gates.removeFirst().resume()
        try await waitForLayout(in: views[1]) { gates.count == 1 }
        XCTAssertEqual(views[0].string, "A|B")
        XCTAssertEqual(views[1].string, "Adraft|B")
        XCTAssertEqual(cleanup.pending, pending)
        gates.removeFirst().resume()
        await pending.value
        XCTAssertEqual(views[1].string, "A|B")
        XCTAssertNil(cleanup.pending)
    }

    func testFinishingWaitsForAnInFlightEditAndDropsSupersededPackets() async throws {
        let view = editor()
        let local = try XCTUnwrap(InlineDictation.Target.local(view) { _ in true })
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var unblock: CheckedContinuation<Void, Never>?
        var writes = [String]()
        let session = InlineDictation {
            .init(app: local.app, bundleID: nil, editor: local.editor) { before, after in
                writes.append(after)
                if before.isEmpty { await withCheckedContinuation { unblock = $0 } }
                return await local.update(before, after)
            }
        }
        session.preview("one")
        try await waitForLayout(in: view) { unblock != nil }
        session.preview("one two")
        session.stopUpdating()
        unblock?.resume()
        let result = await session.finish("one", review: false, board: board)
        XCTAssertEqual(result?.0, .inserted(app: local.app))
        XCTAssertNil(result?.1)
        XCTAssertEqual(writes, ["one", "one"])
        XCTAssertEqual(view.string, "Aone|B")
    }
}
