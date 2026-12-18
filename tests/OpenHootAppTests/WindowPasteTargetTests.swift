import AppKit
import Synchronization
import Testing

@testable import OpenHootDesktop

/// AX application handles stand in for distinct controls. No test reads another app
/// or posts real keys. The window and menu bar use the simulated app's PID.
@MainActor
struct WindowPasteTargetTests {
    private struct Editor: Sendable {
        var focus: AXError = .noValue
        var window: pid_t = 11
        var subrole = kAXStandardWindowSubrole
        var main = true
        var modal = false
        var minimized = false
        var content = false
        var cut = "X"
        var copy = "C"
        var paste = "V"
        var modifiers = 0
        var enabled = true

        func read(_ element: AXUIElement, _ names: [String]) -> [AnyObject]? {
            func handle(_ id: pid_t) -> AXUIElement { AXUIElementCreateApplication(id) }
            var id: pid_t = 0
            guard AXUIElementGetPid(element, &id) == .success else { return nil }
            switch names.first {
            case kAXFocusedUIElementAttribute:
                if focus == .success { return [handle(11), handle(window)] }
                var error = focus
                return [AXValueCreate(.axError, &error)!, handle(window)]
            case kAXSubroleAttribute:
                let children = content ? [handle(21), handle(22), handle(23)] : [handle(21), handle(22)]
                return [
                    subrole as NSString, main as NSNumber, modal as NSNumber, minimized as NSNumber,
                    children as NSArray, handle(21), handle(22), NSNull(), NSNull(),
                ]
            case kAXMenuBarAttribute: return [handle(11)]
            case kAXChildrenAttribute:
                switch id {
                case 11: return [[handle(12)] as NSArray]
                case 12: return [[handle(13)] as NSArray]
                case 13: return [[handle(14), handle(15), handle(16)] as NSArray]
                default: return nil
                }
            case kAXMenuItemCmdCharAttribute:
                switch id {
                case 14: return [cut as NSString, 0 as NSNumber]
                case 15: return [copy as NSString, 0 as NSNumber]
                case 16:
                    var values: [AnyObject] = [paste as NSString, modifiers as NSNumber]
                    if names.contains(kAXEnabledAttribute) { values.append(enabled as NSNumber) }
                    return values
                default: return nil
                }
            default: return nil
            }
        }
    }

    private final class Fixture: Sendable {
        let state: Mutex<Editor>

        init(_ editor: Editor = Editor()) {
            state = Mutex(editor)
        }

        @MainActor func capture() -> CaptureOrigin {
            CaptureOrigin.capture(pid: 11, secure: false) { [self] element, names, _ in
                state.withLock { $0 }.read(element, names)
            }
        }
    }

    @Test func aCustomEditorCanReceiveOnePrivatePasteWithoutBecomingATaskTarget() async {
        let editor = Fixture()
        let origin = editor.capture()
        let field = await origin.field.value
        #expect(await origin.privacy == .unknown)
        #expect(await field.stillCurrent() == false)
        #expect(await field.readScreen { _ in true } == nil)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("previous", forType: .string)
        var posts = 0
        let outcome = await DictationPaste.send(
            "明天三点见", to: 11, app: "Editor", board: board, ifStill: board.changeCount,
            privateOrigin: true, active: { true }, verified: { await field.windowPasteStillCurrent(for: $0) },
            post: { pid in
                #expect(pid == 11)
                #expect(board.string(forType: .string) == "明天三点见")
                #expect(board.types?.contains(TextPasteboard.concealedType) == true)
                posts += 1
                return true
            }, restoreDelay: .zero)
        #expect(outcome == .inserted(app: "Editor"))
        #expect(posts == 1)
        #expect(board.string(forType: .string) == "previous")
    }

    @Test func pasteCanBecomeEnabledOnlyWhileTheTranscriptIsOnTheClipboard() async {
        let editor = Fixture(Editor(enabled: false))
        let field = await editor.capture().field.value
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var posts = 0
        let result = await DictationPaste.send(
            "sample", to: 11, app: "Editor", board: board, ifStill: board.changeCount,
            privateOrigin: true, active: { true },
            verified: { check in
                let available = board.types?.contains(.string) == true
                editor.state.withLock { $0.enabled = available }
                return await field.windowPasteStillCurrent(for: check)
            },
            post: { _ in
                posts += 1
                #expect(board.string(forType: .string) == "sample")
                return true
            }, restoreDelay: .zero)
        #expect(posts == 1)
        #expect(result == .inserted(app: "Editor"))
        #expect(board.types?.contains(.string) != true)
    }

    @Test func aDisabledPasteCommandWithTextAvailableStillBlocksPosting() async {
        let editor = Fixture(Editor(enabled: false))
        let field = await editor.capture().field.value
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var checkedWithText = false
        let result = await DictationPaste.send(
            "sample", to: 11, app: "Editor", board: board, ifStill: board.changeCount,
            privateOrigin: true, active: { true },
            verified: { check in
                if check == .beforePosting { checkedWithText = board.types?.contains(.string) == true }
                return await field.windowPasteStillCurrent(for: check)
            },
            post: { _ in
                Issue.record("Never post when Paste is disabled")
                return false
            })
        #expect(checkedWithText)
        #expect(result == .copiedPrivately)
        #expect(board.types?.contains(TextPasteboard.concealedType) == true)
        #expect(board.string(forType: .string) == "sample")
    }

    @Test func anAccessibilityFailureIsNotAnAbsentControl() async {
        for error in [AXError.cannotComplete, .attributeUnsupported, .invalidUIElement, .apiDisabled, .failure] {
            let editor = Fixture(Editor(focus: error))
            let origin = editor.capture()
            editor.state.withLock { $0 = Editor() }
            #expect(await origin.field.value.windowPasteStillCurrent() == false)
        }
    }

    @Test func anExposedControlKeepsItsOriginalClassificationAndNeverUsesTheWindow() async {
        for privacy in [FieldPrivacy.standard, .sensitive, .unknown] {
            let field = TextInsertion.FocusedField(
                pid: 11, secure: false,
                capture: { element, names, _ in Editor(focus: .success).read(element, names) },
                classify: { element in
                    #expect(element != nil)
                    return .init(privacy: privacy)
                })
            #expect(await field.privacy == privacy)
            #expect(await field.windowPasteStillCurrent() == false)
        }
    }

    @Test func onlyAnOpaqueMainWindowWithAnEditingMenuQualifies() async {
        for invalid in [
            Editor(window: 22), Editor(subrole: kAXDialogSubrole), Editor(main: false), Editor(modal: true),
            Editor(minimized: true), Editor(content: true), Editor(cut: "A"), Editor(copy: "A"),
            Editor(paste: "B"), Editor(modifiers: 1),
        ] {
            let editor = Fixture(invalid)
            let field = await editor.capture().field.value
            #expect(await field.windowPasteStillCurrent() == false)
            editor.state.withLock { $0 = Editor() }
            #expect(await field.windowPasteStillCurrent() == false)
        }
    }

    @Test func aChangedTargetAtTheLastCheckLeavesAPrivateCopy() async {
        for change in [
            Editor(focus: .success), Editor(window: 22), Editor(content: true), Editor(cut: "A"),
            Editor(enabled: false),
        ] {
            let editor = Fixture()
            let field = await editor.capture().field.value
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            var checks = 0
            let result = await DictationPaste.send(
                "sample", to: 11, app: "Editor", board: board, ifStill: board.changeCount,
                privateOrigin: true, active: { true },
                verified: { check in
                    checks += 1
                    if check == .beforePosting { editor.state.withLock { $0 = change } }
                    return await field.windowPasteStillCurrent(for: check)
                },
                post: { _ in
                    Issue.record("Must not post after the window, focus or command changes")
                    return false
                })
            #expect(checks == 3)
            #expect(result == .copiedPrivately)
            #expect(board.string(forType: .string) == "sample")
        }
    }
}
