import ApplicationServices
import Foundation
import Testing

@testable import OpenHootDesktop

/// Pure metadata tests. No accessibility clients, windows, permission prompts or user data.
struct SkydiveFocusContextTests {
    private typealias Info = SkydiveFocusContext.Info
    private typealias Role = SkydiveFocusContext.Role
    private let pid = getpid() &+ 1

    @Test func keepsShortDistinctLabelsAndRejectsMultilineAndOversizedText() {
        let expected = (1...10).map { "Action \($0)" }
        let raw = ["  Action 1 ", "Action 1", "", " \n", "line\nline", "a\0b", String(repeating: "a", count: 49)]
        let info = Info(
            pid: pid, app: "Demo", bundle: nil, title: " Sample ", focus: "button Search",
            controls: raw + expected + ["Another"])
        #expect(info.title == "Sample")
        #expect(info.focus == "button Search")
        #expect(info.controls == expected)
        let invalid = Info(pid: pid, app: "Demo", bundle: nil, title: String(repeating: "A", count: 97), focus: "a\nb")
        #expect(invalid.title == nil && invalid.focus == nil)
    }

    @Test func usesOnlyALocalDocumentLeafWhenTheTitleIsMissing() {
        let file = "file:///Users/sample/Documents/project/Meeting%20Notes.txt"
        #expect(Info.windowTitle("Visible title", document: file) == "Visible title")
        #expect(Info.windowTitle(nil, document: file) == "Meeting Notes.txt")
        for document in [
            "https://example.invalid/?token=secret", "file://remote/share/demo.txt",
            "file:///tmp/.hidden", "file:///Users/sample/", "file:///tmp/new%0Aline.txt",
            "file:///tmp/name.txt?private", "file:///tmp/sample@example.invalid",
            "file:///tmp/" + String(repeating: "x", count: 97),
        ] {
            #expect(Info.windowTitle(nil, document: document) == nil)
        }
    }

    @Test func nearbyControlsRefreshMoreOftenDuringSpeechAndExpireWithTheirSurface() {
        let id = UUID()
        let now = ContinuousClock.now
        let snapshot = SkydiveLiveObserver.Nearby(context: id, controls: ["Save"], sampled: now)
        let active = now + .milliseconds(300)
        #expect(!snapshot.due(for: id, speaking: true, now: now))
        #expect(snapshot.due(for: id, speaking: true, now: active))
        #expect(!snapshot.due(for: id, speaking: false, now: active))
        #expect(snapshot.due(for: id, speaking: false, now: now + .seconds(1)))
        #expect(snapshot.fresh(for: id, now: active))
        #expect(!snapshot.fresh(for: id, now: now + .seconds(2)))
        let other = UUID()
        #expect(!snapshot.fresh(for: other, now: now))
        #expect(snapshot.due(for: other, speaking: false, now: now))
    }

    @Test func controlChangesDoNotRetargetAnOngoingAction() {
        let original = Info(pid: pid, app: "Demo", bundle: nil, title: "Page", focus: "button", controls: ["Back"])
        let changed = Info(pid: pid, app: "Demo", bundle: nil, title: "Page", focus: "button", controls: ["Next"])
        #expect(original != changed)
        #expect(original.sameFocus(as: changed))
        #expect(!original.sameFocus(as: Info(pid: pid, app: "Demo", bundle: nil, title: "Other", focus: "button")))
        #expect(!original.sameFocus(as: Info(pid: pid, app: "Demo", bundle: nil, title: "Page", focus: "text_field")))
        #expect(!original.sameFocus(as: Info(pid: pid, app: "Demo", bundle: nil, secure: true)))
    }

    @Test func rechecksForegroundAndRevokesHintsOnPermissionLoss() {
        let info = Info(pid: pid, app: "Demo", bundle: "test.demo", title: "Inbox", focus: "button", controls: ["Back"])
        #expect(info.validated(front: pid, trusted: true, secureInput: false) == info)
        #expect(info.validated(front: nil, trusted: true, secureInput: false) == nil)
        #expect(info.validated(front: pid + 1, trusted: true, secureInput: false) == nil)
        #expect(
            info.validated(front: pid, trusted: false, secureInput: false)
                == Info(pid: pid, app: "Demo", bundle: "test.demo"))
        let own = Info(pid: getpid(), app: "OpenHoot", bundle: nil)
        #expect(own.validated(front: getpid(), trusted: true, secureInput: false) == nil)
    }

    @Test func secureInputSuppressesAllWindowDetailsRegardlessOfPermission() {
        let secure = Info(pid: pid, app: "Demo", bundle: nil, secure: true)
        let info = Info(pid: pid, app: "Demo", bundle: nil, title: "Demo", focus: "button", controls: ["Try"])
        for trusted in [true, false] {
            #expect(info.validated(front: pid, trusted: trusted, secureInput: true) == secure)
            #expect(secure.validated(front: pid, trusted: trusted, secureInput: false) == secure)
        }
        #expect(
            Info(pid: pid, app: "Demo", bundle: nil, title: "Demo", focus: "button", controls: ["Try"], secure: true)
                == secure)
    }

    @Test func inspectsSemanticNamesOnlyOnControlsAndSkipsTextAndHiddenNodes() {
        for role in [
            Role("AXStaticText"), Role("AXRow"), Role("AXCell"), Role("AXWebArea"),
            Role("AXGroup", hidden: true), Role("AXButton", hidden: true),
        ] {
            #expect(role.attributes.isEmpty && !role.container)
        }
        for role in [
            Role("AXTextField", subrole: "AXSecureTextField"), Role("AXPasswordField"),
            Role("AXGroup", protected: true),
        ] {
            #expect(role.secure && role.attributes.isEmpty && !role.container)
        }
        for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"] {
            #expect(Role(role).attributes == [kAXPlaceholderValueAttribute])
        }
        #expect(Role("AXTextField", subrole: "AXSearchField").kind == "search_field")
        #expect(Role("AXButton").attributes == [kAXTitleAttribute, kAXDescriptionAttribute])
        #expect(Role("AXToolBar").container)
    }

    @Test func nativePreviewRequiresAVisibleNonEditableDrawingSurface() throws {
        for role in ["AXWindow", "AXGroup", "AXLayoutArea", "AXCanvas", "AXUnknown"] {
            #expect(Role(role).drawingContainer)
            #expect(!Role(role, protected: true).drawingContainer)
            #expect(!Role(role, hidden: true).drawingContainer)
        }
        for role in ["AXTextArea", "AXTextField", "AXSearchField", "AXWebArea", "AXDocument", "AXButton"] {
            #expect(!Role(role).drawingContainer)
        }
        typealias Reader = SkydiveFocusContext.Reader
        var absent = AXError.attributeUnsupported
        var timeout = AXError.cannotComplete
        let unsupported = try #require(AXValueCreate(.axError, &absent))
        let failed = try #require(AXValueCreate(.axError, &timeout))
        #expect(Reader.absentOrFalse(unsupported))
        #expect(Reader.absentOrFalse(false as NSNumber))
        #expect(!Reader.absentOrFalse(true as NSNumber))
        #expect(!Reader.absentOrFalse(failed))
        var info = Info(pid: pid, app: "Demo", bundle: nil, focus: "window")
        let window = AXUIElementCreateApplication(pid)
        info.anchor = .init(window: window, field: window)
        #expect(!info.nativeWindowCandidate)
        info.drawingSurface = true
        #expect(info.nativeWindowCandidate)
        #expect(info.validated(front: pid, trusted: true, secureInput: true)?.nativeWindowCandidate == false)
        info.webScope = .init(pid: pid, navigation: 7, viewport: .init(x: 0, y: 0, width: 300, height: 400))
        #expect(!info.nativeWindowCandidate)
    }

    @Test func centersAreScreenPointsAndMustBeInsideTheSameWindow() {
        let window = CGRect(x: -600, y: 40, width: 400, height: 300)
        let item = CGRect(x: -560, y: 70, width: 50, height: 24)
        typealias Reader = SkydiveFocusContext.Reader
        #expect(Reader.center(item, in: window) == "-535,82")
        #expect(Reader.center(item, in: nil) == nil)
        #expect(Reader.center(item.offsetBy(dx: -42, dy: 0), in: window) == nil)
    }
}
