import AppKit
import Synchronization
import XCTest

@testable import OpenHootDesktop

@MainActor
final class FieldInsertionTests: XCTestCase {
    // Stand-in AX handles model controls within a single app. Never ask a real app for its focus.
    private func field(
        reads: [pid_t?] = [11, 11], privacy: [FieldPrivacy] = [.standard, .standard]
    ) -> TextInsertion.FocusedField {
        let handles = Mutex(reads)
        let classifications = Mutex(privacy)
        return TextInsertion.FocusedField(
            pid: 11, secure: false, initial: { AXUIElementCreateApplication($0) },
            read: { pid in
                XCTAssertFalse(Thread.isMainThread)
                XCTAssertEqual(pid, 11)
                return handles.withLock { ids in
                    guard !ids.isEmpty else {
                        XCTFail("Unexpected lookup")
                        return nil
                    }
                    return ids.removeFirst().map { AXUIElementCreateApplication($0) }
                }
            },
            classify: { _ in
                XCTAssertFalse(Thread.isMainThread)
                return classifications.withLock { values in
                    guard !values.isEmpty else {
                        XCTFail("Unexpected classification")
                        return .init(privacy: .unknown)
                    }
                    return .init(privacy: values.removeFirst())
                }
            })
    }

    func testConfirmationRequiresTheExpectedUTF16LengthAndCaretAfterReplacingASelection() {
        let selection = CFRange(location: 2, length: 1)
        let end = CFRange(location: 4, length: 0)
        func result(_ status: AXError, _ length: Int?, _ caret: CFRange?) -> FieldTyping {
            FieldTyping.result(
                status: status, typed: "🌱".utf16.count, length: 5, selection: selection, now: length, cursor: caret)
        }
        guard case .inserted(exact: true) = result(.success, 6, end),
            case .unsupported = result(.success, 5, selection)
        else { return XCTFail("A no-op cannot confirm replacement") }
        for uncertain in [
            result(.cannotComplete, 6, end), result(.success, 6, nil), result(.success, nil, end),
            result(.success, 5, end), result(.success, 6, selection),
        ] {
            guard case .inserted(exact: false) = uncertain else { return XCTFail("Unexpected confirmation") }
        }
    }

    func testChangedOrUnverifiedFieldsOnlyMakeAPrivateCopy() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for focus in [
            field(reads: [22]), field(reads: [11, 22]), field(reads: [nil]), field(reads: [11, nil]),
            field(privacy: [.standard, .sensitive]), field(privacy: [.standard, .unknown]),
            field(privacy: [.unknown]), field(privacy: [.sensitive]),
        ] {
            let result = await TextInsertion.deliver("sample", app: "Editor", board: board, ifStill: board.changeCount)
            {
                await focus.replace("sample", allowed: { true }) { _, _, verified in
                    XCTAssertFalse(verified())
                    return .unsupported
                }
            }
            XCTAssertEqual(result, .copiedPrivately)
            XCTAssertTrue(result.concealed)
            XCTAssertTrue(board.types?.contains(TextPasteboard.concealedType) == true)
        }
    }

    func testLastInstantFocusSwitchCannotRedirectTheWriteOrChangeTheClipboard() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)
        let previous = board.changeCount
        let front = Mutex<pid_t>(11)
        let focus = TextInsertion.FocusedField(
            pid: 11, secure: false, initial: { _ in AXUIElementCreateApplication(front.withLock { $0 }) },
            read: { _ in AXUIElementCreateApplication(front.withLock { $0 }) },
            classify: { _ in .init(privacy: .standard) })
        let result = await TextInsertion.deliver("sample", app: "Editor", board: board, ifStill: previous) {
            await focus.replace("sample", allowed: { true }) { text, element, verified in
                XCTAssertFalse(Thread.isMainThread)
                XCTAssertTrue(verified())
                front.withLock { $0 = 22 }
                XCTAssertTrue(CFEqual(element, AXUIElementCreateApplication(11)))
                XCTAssertFalse(CFEqual(element, AXUIElementCreateApplication(22)))
                XCTAssertEqual(text, "sample")
                return .inserted(exact: true)
            }
        }
        XCTAssertEqual(result, .inserted(app: "Editor"))
        XCTAssertEqual(board.changeCount, previous)
        XCTAssertEqual(board.string(forType: .string), "before")
    }

    func testAppAndSecureInputAreRecheckedBeforeWriting() async {
        let allowed = Mutex(true)
        let isAllowed: @Sendable () -> Bool = { allowed.withLock { $0 } }
        let inserted = await field().replace("sample", allowed: isAllowed) { _, _, verified in
            allowed.withLock { $0 = false }
            XCTAssertFalse(verified())
            return .unsupported
        }
        XCTAssertFalse(inserted)
    }

    func testUnsupportedAndUnconfirmedWritesAreNotRetriedOrCountedAsInserted() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for verdict in [FieldTyping.unsupported, .inserted(exact: false)] {
            let writes = Mutex(0)
            let outcome = await TextInsertion.deliver("sample", app: "Editor", board: board, ifStill: board.changeCount)
            {
                await field().replace("sample", allowed: { true }) { _, _, verified in
                    XCTAssertTrue(verified())
                    writes.withLock { $0 += 1 }
                    return verdict
                }
            }
            XCTAssertEqual(writes.withLock { $0 }, 1)
            XCTAssertEqual(outcome, .copiedPrivately)
            XCTAssertEqual(board.string(forType: .string), "sample")
        }
    }

    func testFallbackProtectsANewerCopyBeforeAndDuringLookup() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let previous = board.changeCount
        board.clearContents()
        board.setString("new", forType: .string)
        let failed = await TextInsertion.deliver("sample", app: "Editor", board: board, ifStill: previous) {
            XCTFail("Should skip stale clipboard requests")
            return false
        }
        XCTAssertEqual(failed, .copyFailed(concealed: true))
        XCTAssertEqual(board.string(forType: .string), "new")
        let replaced = await TextInsertion.deliver("sample", app: "Editor", board: board, ifStill: board.changeCount) {
            board.clearContents()
            board.setString("newer", forType: .string)
            return false
        }
        XCTAssertEqual(replaced, .copyFailed(concealed: true))
        XCTAssertEqual(board.string(forType: .string), "newer")
    }

    func testOnlyAnEditableLocalResponderCanReceiveDictation() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        _ = NSApplication.shared
        let view = NSTextView(frame: .zero)
        view.isEditable = false
        for candidate in [nil, view] {
            // Stopping in the main window leaves no editor: an ordinary dictation still enters History.
            for (sensitive, secure) in [(false, false), (true, false), (false, true)] {
                let result = TextInsertion.insertHere(
                    "words", view: candidate, board: board, sensitive: sensitive, secure: secure)
                XCTAssertEqual(result, sensitive || secure ? .copiedPrivately : .copied)
                XCTAssertTrue(result.countsAsDelivery)
                XCTAssertEqual(board.types?.contains(TextPasteboard.concealedType) == true, sensitive || secure)
            }
            XCTAssertEqual(view.string, "")
        }
        view.isEditable = true
        view.isFieldEditor = true
        XCTAssertEqual(
            TextInsertion.insertHere("private", view: view, board: board, sensitive: false), .copiedPrivately)
    }

    func testLocalInsertionConcealsSensitiveCaptureOrSecureDeliveryWithoutUsingTheClipboard() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        _ = NSApplication.shared
        let before = board.changeCount
        let app = NSRunningApplication.current.localizedName ?? ""
        for (sensitive, secure, concealed) in [
            (false, false, false), (true, false, true), (false, true, true), (true, true, true),
        ] {
            let view = NSTextView(frame: .zero)
            view.isEditable = true
            let result = TextInsertion.insertHere(
                "sample", view: view, board: board, sensitive: sensitive, secure: secure)
            XCTAssertEqual(result, .inserted(app: app, concealed: concealed))
            XCTAssertEqual(result.concealed, concealed)
            XCTAssertTrue(result.countsAsDelivery)
            XCTAssertEqual(view.string, "sample")
        }
        XCTAssertEqual(board.changeCount, before)
    }
}
