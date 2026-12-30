import AppKit
import Synchronization
import XCTest

@testable import OpenHootDesktop

final class TaskInputTargetsTests: XCTestCase {
    private func origin(_ pid: pid_t?, privacy: FieldPrivacy = .standard) -> CaptureOrigin {
        let field = TextInsertion.FocusedField(
            pid: pid, secure: false, initial: { AXUIElementCreateApplication($0) },
            classify: { _ in .init(privacy: privacy) })
        return CaptureOrigin(pid: pid, field: Task { field })
    }

    @MainActor
    func testPermissionPromptCannotRetargetTheRequest() async {
        var front: pid_t = 11
        let invoked = origin(front, privacy: .sensitive)
        // Only the capture ID becomes available once the permission sheet closes.
        front = 22
        var targets = TaskInputTargets()
        targets.begin(captureID: "approved", origin: invoked)
        targets.acknowledge(captureID: "approved", wakeID: "request", pending: [])
        guard case .capture(let original) = targets.take("request") else { return XCTFail("Lost invocation") }
        XCTAssertEqual(original.pid, 11)
        XCTAssertNotEqual(original.pid, front)
        let checkedOriginalField = await original.privacy
        XCTAssertEqual(checkedOriginalField, .sensitive)
        let secure = CaptureOrigin.current(pid: front, secure: true)
        let wasSecureAtInvocation = await secure.privacy
        XCTAssertEqual(wasSecureAtInvocation, .sensitive)
    }

    @MainActor
    func testUnknownOrSensitiveInvocationOnlyMakesAConcealedCopy() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var targets = TaskInputTargets()
        targets.begin(captureID: "unknown", origin: origin(11))
        targets.acknowledge(captureID: nil, wakeID: "legacy", pending: [])
        let unreadable = origin(11, privacy: .unknown)
        for target in [
            targets.take("legacy"), .capture(origin(nil)), .capture(origin(11, privacy: .sensitive)),
            .capture(unreadable),
        ] {
            board.clearContents()
            let outcome = await TextInsertion.deliverTask("sample", to: target, board: board)
            XCTAssertEqual(outcome, .copiedPrivately)
            XCTAssertTrue(outcome?.concealed == true)
            XCTAssertTrue(board.types?.contains(TextPasteboard.concealedType) == true)
            XCTAssertTrue(board.types?.contains(TextPasteboard.transientType) == true)
            let failed = await TextInsertion.deliverTask("", to: target, board: board)
            XCTAssertEqual(failed, .copyFailed(concealed: true))
        }
        let cancelled = await TextInsertion.deliverTask("cancelled", to: .cancelled, board: board)
        XCTAssertNil(cancelled)
        XCTAssertEqual(board.string(forType: .string), "sample")
    }

    @MainActor
    func testDictationKeepsTheInitialPrivacyWhenFocusChangesDuringAuthorization() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for initial in [FieldPrivacy.unknown, .sensitive, .standard] {
            let current = Mutex(initial)
            let field = TextInsertion.FocusedField(
                pid: 11, secure: false, initial: { AXUIElementCreateApplication($0) },
                classify: { _ in .init(privacy: current.withLock { $0 }) })
            let invocation = CaptureOrigin(pid: 11, field: Task { field })
            let inspected = await field.inspection
            XCTAssertEqual(inspected.privacy, initial)
            // The permission sheet closes with an ordinary field focused in the same app.
            current.withLock { $0 = .standard }
            let sensitive = await invocation.privacy.requiresPrivateDictation
            XCTAssertEqual(sensitive, initial != .standard)
            board.clearContents()
            var posts = 0
            let outcome = await DictationPaste.send(
                "sample", board: board, sensitive: sensitive, current: { .editor },
                post: {
                    posts += 1
                    XCTAssertEqual(board.string(forType: .string), "sample")
                    XCTAssertTrue(board.types?.contains(TextPasteboard.concealedType) == true)
                    return true
                }, wait: { _ in })
            XCTAssertEqual(posts, 1)
            XCTAssertEqual(outcome, .pasteSent(concealed: sensitive))
            XCTAssertEqual(board.string(forType: .string), "sample")
        }
    }

    @MainActor
    func testDelayedDraftDoesNotPasteIntoAnotherEditorDuringShortcutWait() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var originalField = true
        let outcome = await DictationPaste.send(
            "ready", board: board, sensitive: false, current: { .editor },
            post: {
                XCTFail("Do not send a paste shortcut")
                return false
            },
            wait: { _ in originalField = false },
            stillCurrent: { originalField }, beforePost: { XCTFail("Do not prepare a keyboard replacement") })
        XCTAssertEqual(outcome, .copiedPrivately)
        XCTAssertEqual(board.string(forType: .string), "ready")
    }

    @MainActor
    func testClipboardCanChangeWhileOriginalFieldIsBeingChecked() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let pending = Task { @MainActor in
            board.clearContents()
            board.setString("newer", forType: .string)
            return TextInsertion.FocusedField(pid: nil, secure: false)
        }
        let target = CaptureOrigin(pid: 11, field: pending)
        let outcome = await TextInsertion.deliverTask("sample", to: .capture(target), board: board)
        XCTAssertEqual(outcome, .copyFailed(concealed: true))
        XCTAssertEqual(board.string(forType: .string), "newer")
    }

    func testMissingOrFailedAccessibilityResultsAreNotProofOfAnOrdinaryField() {
        for status in [AXError.noValue, .attributeUnsupported, .success] {
            XCTAssertEqual(TextInsertion.inspection(role: "AXWebArea", subrole: nil, status: status).privacy, .unknown)
        }
        for error in [AXError.cannotComplete, .invalidUIElement, .apiDisabled, .failure] {
            XCTAssertEqual(
                TextInsertion.inspection(role: kAXTextFieldRole, subrole: nil, status: error).privacy, .unknown)
        }
        XCTAssertEqual(TextInsertion.inspection(role: nil, subrole: nil, status: .noValue).privacy, .unknown)
        XCTAssertEqual(
            TextInsertion.inspection(role: kAXTextFieldRole, subrole: nil, status: .success).privacy, .unknown)
        XCTAssertEqual(
            TextInsertion.inspection(role: nil, subrole: kAXSecureTextFieldSubrole, status: .success).privacy,
            .sensitive)
        XCTAssertEqual(
            TextInsertion.inspection(role: kAXTextAreaRole, subrole: nil, status: .attributeUnsupported).privacy,
            .standard)
    }

    func testOnlyAConfirmedPageFocusCanRequestAScreenRetry() {
        for status in [AXError.noValue, .attributeUnsupported] {
            XCTAssertTrue(TextInsertion.inspection(role: "AXWebArea", subrole: nil, status: status).isWebArea)
        }
        for status in [AXError.failure, .cannotComplete, .success, .apiDisabled] {
            XCTAssertFalse(TextInsertion.inspection(role: "AXWebArea", subrole: nil, status: status).isWebArea)
        }
        XCTAssertFalse(
            TextInsertion.inspection(
                role: "AXWebArea", subrole: kAXSecureTextFieldSubrole, status: .success
            ).isWebArea)
    }

    @MainActor
    func testInitialLookupFinishesBeforeTheShortcutReturnsAndCannotBeReplaced() async {
        let reads = Mutex(0)
        let origin = CaptureOrigin.capture(pid: 11, secure: false) { app, name, timeout in
            XCTAssertTrue(CFEqual(app, AXUIElementCreateApplication(11)))
            XCTAssertEqual(name, kAXFocusedUIElementAttribute)
            XCTAssertEqual(timeout, 0.03)
            XCTAssertTrue(Thread.isMainThread)
            reads.withLock { $0 += 1 }
            return nil
        }
        XCTAssertEqual(reads.withLock { $0 }, 1)
        let current = await origin.field.value.stillCurrent()
        XCTAssertFalse(current)
        XCTAssertEqual(reads.withLock { $0 }, 1)
        _ = CaptureOrigin.capture(pid: 11, secure: true) { _, _, _ in
            XCTFail("Secure input must not inspect the control")
            return nil
        }
    }

    @MainActor
    func testMissingOrForeignControlCannotBecomeAVoiceAssistantTarget() async {
        for missing in [true, false] {
            let origin = CaptureOrigin.capture(pid: 11, secure: false) { _, _, _ in
                var error = AXError.noValue
                let control: AnyObject = missing ? AXValueCreate(.axError, &error)! : AXUIElementCreateApplication(22)
                return control
            }
            let privacy = await origin.privacy
            XCTAssertEqual(privacy, .unknown)
            let field = await origin.field.value
            let matches = await field.stillCurrent()
            XCTAssertFalse(matches)
        }
    }

    func testOverlappingRequestsKeepTheirOwnAppEvenWhenResultsArriveInReverseOrder() {
        var targets = TaskInputTargets()
        let first = origin(11)
        let second = origin(22)
        targets.begin(captureID: "first", origin: first)
        targets.begin(captureID: "second", origin: second)
        targets.acknowledge(captureID: "first", wakeID: "one", pending: [])
        targets.acknowledge(captureID: "second", wakeID: "two", pending: ["one"])
        XCTAssertEqual(targets.take("two"), .capture(second))
        XCTAssertEqual(targets.take("one"), .capture(first))
        XCTAssertEqual(targets.take("one"), .privateCopy)
    }

    func testUnknownOriginsAndAbandonedRequestsCannotPaste() {
        var targets = TaskInputTargets()
        targets.begin(captureID: "local", origin: origin(11))
        targets.acknowledge(captureID: nil, wakeID: "legacy", pending: [])
        targets.acknowledge(captureID: "other", wakeID: "remote", pending: [])
        XCTAssertEqual(targets.take("legacy"), .privateCopy)
        XCTAssertEqual(targets.take("remote"), .privateCopy)
        targets.acknowledge(captureID: "local", wakeID: "one", pending: [])
        let unknown = origin(nil)
        targets.begin(captureID: "second", origin: unknown)
        targets.acknowledge(captureID: "second", wakeID: "two", pending: [])
        XCTAssertEqual(targets.take("one"), .privateCopy)
        XCTAssertEqual(targets.take("two"), .capture(unknown))
    }

    func testCancelBeforeOrAfterWakeDropsLateText() {
        var targets = TaskInputTargets()
        targets.begin(captureID: "first", origin: origin(11))
        targets.cancel(captureID: "first", wakeID: nil)
        targets.begin(captureID: "second", origin: origin(22))
        targets.acknowledge(captureID: "first", wakeID: "one", pending: [])
        targets.acknowledge(captureID: "second", wakeID: "two", pending: ["one"])
        targets.cancel(captureID: "second", wakeID: "two")
        XCTAssertEqual(targets.take("one"), .cancelled)
        XCTAssertEqual(targets.take("two"), .cancelled)
    }
}
