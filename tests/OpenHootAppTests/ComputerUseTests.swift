import Carbon.HIToolbox
import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import OpenHootMCP
import XCTest

@testable import OpenHootDesktop
@testable import OpenHootViews

/// OpenHoot Computer Use's parts that need no other app on screen.
/// Reading and operating real apps is verified by hand.
final class ComputerUseTests: XCTestCase {
    private func definition() throws -> ConnectorDefinition {
        try XCTUnwrap(ConnectorRegistry.definitions.first { $0.id == .official("computer-use") })
    }

    private func tool(_ name: String) throws -> LocalConnectorTool {
        let tools = try definition().tools.declarations
        return try XCTUnwrap(tools.first { $0.name == name })
    }

    private func button(_ label: String) -> AppElement {
        AppElement(ref: "e1", kind: "button", label: label)
    }
    private func field() -> AppElement {
        AppElement(ref: "e2", kind: "text_field", label: "Message")
    }

    func testTheManifestDeclaresWhatTheDeviceImplements() throws {
        let definition = try definition()
        let tools = definition.tools.declarations
        XCTAssertEqual(
            Set(tools.map(\.name)),
            [
                "observe", "find_elements", "act", "type_text", "press_key", "read_content",
                "write_content", "open",
                "wait_for", "confirm",
            ])
        // Only confirm asks the person; the device itself refuses the irreversible actions without it.
        XCTAssertEqual(tools.filter(\.policy.requiresConfirmation).map(\.name), ["confirm"])
        func input(_ name: String) throws -> [String: Any] {
            try XCTUnwrap(try tool(name).schema["inputSchema"] as? [String: Any])
        }
        XCTAssertEqual(
            try input("act")["required"] as? [String], [], "act takes element and action, or steps")
        XCTAssertNotNil((try input("act")["properties"] as? [String: Any])?["steps"])
        XCTAssertNotNil((try input("observe")["properties"] as? [String: Any])?["within"])
    }

    /// The picture is of the window Accessibility read: the same frame, a few points either way, and
    /// the title when two windows overlap; by title alone only when that names one window.
    func testThePictureIsOfTheWindowThatWasRead() {
        let frame = CGRect(x: 100, y: 50, width: 1200, height: 800)
        let windows: [(frame: CGRect, title: String?)] = [
            (CGRect(x: 0, y: 0, width: 400, height: 300), "Downloads"),
            (frame.offsetBy(dx: 2, dy: -1), "X"),
            (frame, "Home / X"),
        ]
        XCTAssertEqual(WindowPictures.closest(windows, to: frame, title: "Home / X"), 2)
        XCTAssertEqual(WindowPictures.closest(windows, to: frame, title: nil), 2)
        XCTAssertEqual(
            WindowPictures.closest(
                windows, to: CGRect(x: 9, y: 9, width: 9, height: 9), title: "Downloads"), 0)
        XCTAssertNil(
            WindowPictures.closest(
                windows, to: CGRect(x: 9, y: 9, width: 9, height: 9), title: "Mail"))
    }

    /// A part's picture is its place in the window's pixels, cut to what is in view.
    func testAPartIsCutFromTheWindowsPicture() {
        let window = CGRect(x: 100, y: 50, width: 1000, height: 500)
        let pixels = CGSize(width: 2000, height: 1000)
        XCTAssertEqual(
            WindowPictures.crop(
                CGRect(x: 200, y: 100, width: 300, height: 200), window: window, pixels: pixels),
            CGRect(x: 200, y: 100, width: 600, height: 400))
        XCTAssertEqual(
            WindowPictures.crop(
                CGRect(x: 900, y: 400, width: 400, height: 400), window: window, pixels: pixels),
            CGRect(x: 1600, y: 700, width: 400, height: 300), "Only what is inside the window")
        XCTAssertNil(
            WindowPictures.crop(
                CGRect(x: 100, y: 900, width: 50, height: 50), window: window, pixels: pixels),
            "Scrolled out of view")
        XCTAssertTrue(WindowPictures.fitted(width: 2880, height: 1800) == (1600, 1000))
        XCTAssertTrue(WindowPictures.fitted(width: 600, height: 400) == (600, 400))
    }

    /// observe's picture reaches the agent as MCP image content after the text.
    @MainActor func testAToolsPictureFollowsItsTextAsImageContent() async throws {
        actor Device: LocalToolDevice {
            func checkAccess() {}
            func perform(_ tool: String, _ args: LocalToolArguments, check: LocalAccessCheck)
                -> Data
            {
                Data("text only".utf8)
            }
            func output(_ tool: String, _ args: LocalToolArguments, check: LocalAccessCheck)
                -> LocalToolOutput
            {
                LocalToolOutput(
                    data: Data("App: Fixture".utf8),
                    pictures: [LocalToolPicture(data: Data([1, 2, 3]), mimeType: "image/jpeg")])
            }
            func prepare(_ tool: String, _ args: LocalToolArguments) throws -> LocalToolMutation {
                throw LocalToolError("Unused")
            }
        }
        let call = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "observe", "arguments": [String: Any]()],
        ])
        let response = await LocalMCPServer.respond(
            to: call, connector: .official("computer-use"), serverName: "openhoot_computer_use",
            instructions: "",
            tools: [try tool("observe")], device: Device(), check: {}, verifyAccess: {}, review: nil
        )
        let body = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: response.data) as? [String: Any])
        let result = try XCTUnwrap(body["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: String]])
        XCTAssertEqual(
            content,
            [
                ["type": "text", "text": "App: Fixture"],
                ["type": "image", "data": "AQID", "mimeType": "image/jpeg"],
            ])
    }

    @MainActor func testConfirmationReturnsTheReplyWithoutAuthorizingTheAction() async throws {
        struct Device: LocalToolDevice {
            let expectApproval: Bool
            func checkAccess() {}

            func perform(_ tool: String, _ arguments: LocalToolArguments, check: LocalAccessCheck) throws -> Data {
                throw LocalToolError("Unexpected direct action")
            }

            func prepare(_ tool: String, _ arguments: LocalToolArguments) -> LocalToolMutation {
                LocalToolMutation(review: .init(title: "Send", detail: "Send a draft")) { check in
                    try check()
                    XCTAssertTrue(expectApproval, "Only approval may commit the prepared action")
                    return Data("fixture approval".utf8)
                }
            }
        }
        let request = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "confirm", "arguments": ["summary": "Send a draft", "element": "e1"]],
        ])
        let confirm = try tool("confirm")
        func result(_ decision: LocalActionDecision?) async throws -> (isError: Bool, text: String) {
            let response = await LocalMCPServer.respond(
                to: request, connector: .official("computer-use"), serverName: "openhoot_computer_use",
                instructions: "", tools: [confirm], device: Device(expectApproval: decision == .approved),
                check: {}, verifyAccess: {}, review: { _ in decision })
            XCTAssertEqual(response.receipt != nil, decision == .approved)
            let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: response.data) as? [String: Any])
            let result = try XCTUnwrap(body["result"] as? [String: Any])
            let content = try XCTUnwrap(result["content"] as? [[String: String]])
            return try (XCTUnwrap(result["isError"] as? Bool), XCTUnwrap(content.first?["text"]))
        }

        for reply in ["先填邮编", "给谁发？", "不要发送。\n请修改\"图标\"。"] {
            let response = try await result(.reply(reply))
            XCTAssertFalse(response.isError)
            let value = try JSONDecoder().decode([String: String].self, from: Data(response.text.utf8))
            XCTAssertEqual(value, ["status": "user_reply", "userReply": reply])
        }
        for reply in [nil, "不用了"] {
            let response = try await result(.declined(userReply: reply))
            XCTAssertFalse(response.isError)
            var expected = ["status": "action_declined"]
            expected["userReply"] = reply
            XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: Data(response.text.utf8)), expected)
        }
        let withdrawn = try await result(nil)
        XCTAssertTrue(withdrawn.isError)
        XCTAssertEqual(withdrawn.text, "Cancelled in OpenHoot. No changes were made.")

        let approved = try await result(.approved)
        XCTAssertFalse(approved.isError)
        XCTAssertEqual(approved.text, "fixture approval")
    }

    func testKeysParseWithModifiersAndAliases() throws {
        let chord = try KeyChord("Cmd+Shift+A")
        XCTAssertEqual(chord.key, "a")
        XCTAssertEqual(chord.modifiers, ["cmd", "shift"])
        XCTAssertEqual(chord.code, CGKeyCode(kVK_ANSI_A))
        XCTAssertEqual(chord.flags, [.maskCommand, .maskShift])
        XCTAssertEqual(try KeyChord("esc").key, "escape")
        XCTAssertEqual(try KeyChord("option+f5").code, CGKeyCode(kVK_F5))
        XCTAssertEqual(try KeyChord("7").code, CGKeyCode(kVK_ANSI_7))
        XCTAssertTrue(try KeyChord("shift+return").insertsLine)
        XCTAssertFalse(try KeyChord("cmd+return").insertsLine)
        XCTAssertThrowsError(try KeyChord("hyper+a"))
        XCTAssertThrowsError(try KeyChord("cmd+"))
        XCTAssertThrowsError(try KeyChord("launch"))
    }

    func testIrreversibleNamesInBothLanguages() {
        for name in [
            "Send", "发送", "Delete account", "立即付款", "Place order", "Submit", "确认转账", "Don’t Save",
            "Don't save", "不存储", "Move to Trash", "移到废纸篓", "Empty Trash", "清倒废纸篓",
        ] {
            XCTAssertTrue(DesktopComputerUse.irreversible(button(name)), name)
        }
        for name in [
            "Sender", "Posted 2h ago", "Search", "Reply", "Cancel", "草稿", "Save", "存储", "Trash",
        ] {
            XCTAssertFalse(DesktopComputerUse.irreversible(button(name)), name)
        }
        XCTAssertTrue(
            DesktopComputerUse.irreversible(AppElement(ref: "e3", kind: "text", value: "发送")))
    }

    func testReturnNeedsApprovalWhereItSendsOrPressesAnIrreversibleButton() throws {
        let enter = try KeyChord("return")
        // A chat input: Return sends, with or without Command.
        XCTAssertNotNil(
            DesktopComputerUse.keyNeedsApproval(
                enter, focused: field(), multiline: true, defaultButton: nil))
        XCTAssertNotNil(
            DesktopComputerUse.keyNeedsApproval(
                try KeyChord("cmd+enter"), focused: field(), multiline: true, defaultButton: nil))
        XCTAssertNil(
            DesktopComputerUse.keyNeedsApproval(
                try KeyChord("shift+return"), focused: field(), multiline: true, defaultButton: nil)
        )
        // Return in a single-line field of a dialog presses its default button.
        XCTAssertNotNil(
            DesktopComputerUse.keyNeedsApproval(
                enter, focused: field(), multiline: false, defaultButton: button("Delete")))
        XCTAssertNil(
            DesktopComputerUse.keyNeedsApproval(
                enter, focused: field(), multiline: false, defaultButton: button("Rename")))
        // Otherwise Return presses the focused or the default button.
        XCTAssertNotNil(
            DesktopComputerUse.keyNeedsApproval(
                enter, focused: nil, multiline: false, defaultButton: button("Delete")))
        XCTAssertNil(
            DesktopComputerUse.keyNeedsApproval(
                enter, focused: nil, multiline: false, defaultButton: button("OK")))
        XCTAssertNotNil(
            DesktopComputerUse.keyNeedsApproval(
                enter, focused: button("发送"), multiline: false, defaultButton: nil))
        XCTAssertNotNil(
            DesktopComputerUse.keyNeedsApproval(
                enter, focused: button("OK"), multiline: false, defaultButton: button("Delete")))
        XCTAssertNotNil(
            DesktopComputerUse.keyNeedsApproval(
                enter, focused: AppElement(ref: "e6", kind: "link", label: "Delete conversation"),
                multiline: false, defaultButton: nil))
        XCTAssertNil(
            DesktopComputerUse.keyNeedsApproval(
                try KeyChord("tab"), focused: field(), multiline: true, defaultButton: nil))
        // Apps that draw their own chat input show no focused field, yet Return sends there.
        XCTAssertNotNil(
            DesktopComputerUse.keyNeedsApproval(
                enter, focused: nil, multiline: false, defaultButton: nil))
        XCTAssertNotNil(
            DesktopComputerUse.keyNeedsApproval(
                enter, focused: AppElement(ref: "e4", kind: "group"), multiline: false,
                defaultButton: nil))
        XCTAssertNil(
            DesktopComputerUse.keyNeedsApproval(
                enter, focused: AppElement(ref: "e5", kind: "row", label: "Notes"),
                multiline: false, defaultButton: nil))
    }

    /// Space presses the focused control, so focusing a send button and pressing Space needs the
    /// same approval as pressing it; in a field it only types a space.
    func testSpaceNeedsApprovalWhereItPressesAnIrreversibleControl() throws {
        let space = try KeyChord("space")
        XCTAssertNotNil(
            DesktopComputerUse.keyNeedsApproval(
                space, focused: button("Send"), multiline: false, defaultButton: nil))
        XCTAssertNotNil(
            DesktopComputerUse.keyNeedsApproval(
                space, focused: AppElement(ref: "e7", kind: "menu_item", label: "删除"),
                multiline: false, defaultButton: nil))
        for focused in [button("Reply"), field(), nil] {
            XCTAssertNil(
                DesktopComputerUse.keyNeedsApproval(
                    space, focused: focused, multiline: true, defaultButton: button("Send")))
        }
    }

    func testShortcutsThatQuitLogOutOrEmptyTheTrashNeedApproval() throws {
        for key in ["cmd+q", "cmd+shift+q", "ctrl+cmd+q", "cmd+option+esc", "cmd+shift+delete"] {
            XCTAssertNotNil(
                DesktopComputerUse.keyNeedsApproval(
                    try KeyChord(key), focused: field(), multiline: false, defaultButton: nil), key)
        }
        for key in ["cmd+w", "cmd+a", "q", "shift+q", "cmd+delete", "escape"] {
            XCTAssertNil(
                DesktopComputerUse.keyNeedsApproval(
                    try KeyChord(key), focused: field(), multiline: false, defaultButton: nil), key)
        }
        XCTAssertEqual(try KeyChord("Shift+Cmd+Q").name, "shift+cmd+q")
    }

    func testOnlyKeysWithoutCommandOptionOrControlGoToABackgroundApp() throws {
        for key in ["a", "shift+a", "return", "tab", "down", "escape"] {
            XCTAssertTrue(try KeyChord(key).reachesBackground, key)
        }
        for key in ["cmd+a", "option+left", "ctrl+e", "cmd+shift+z"] {
            XCTAssertFalse(try KeyChord(key).reachesBackground, key)
        }
    }

    func testActTakesOneActionOrSeveralStepsOnePerLine() throws {
        let act = try tool("act")
        XCTAssertEqual(
            try ActStep.list(act.arguments(["element": "e3", "action": "press"])),
            [ActStep(element: "e3", action: "press")])
        XCTAssertEqual(
            try ActStep.list(
                act.arguments([
                    "steps": "e5 set_value Alice Zhang\n\n  e7 focus  \ne9 press", "approval": "a",
                ])),
            [
                ActStep(element: "e5", action: "set_value", value: "Alice Zhang"),
                ActStep(element: "e7", action: "focus"),
                ActStep(element: "e9", action: "press"),
            ])
        XCTAssertThrowsError(try ActStep.list(act.arguments(["steps": "e5 click"])))
        XCTAssertThrowsError(try ActStep.list(act.arguments(["steps": "e5"])))
        XCTAssertThrowsError(
            try ActStep.list(act.arguments(["steps": "e5 press", "element": "e5"])))
        XCTAssertThrowsError(try ActStep.list(act.arguments(["element": "e5"])))
        let many = Array(repeating: "e1 press", count: 21).joined(separator: "\n")
        XCTAssertThrowsError(try ActStep.list(act.arguments(["steps": many])))
    }

    private func window(
        _ elements: [AppElement], title: String = "Inbox", focused: AppElement? = nil,
        truncated: Bool = false, window: String = "e100"
    ) -> WindowState {
        WindowState(
            window: window, keyWindow: window, title: title, focused: focused, elements: elements,
            truncated: truncated)
    }

    func testAnActionReportsWhatItAddedChangedAndRemoved() {
        let like = AppElement(ref: "e1", kind: "checkbox", label: "Like", value: "off")
        var liked = like
        liked.value = "on"
        let loading = AppElement(ref: "e2", kind: "text", value: "Loading…")
        let undo = AppElement(ref: "e3", kind: "button", label: "Undo")
        let change = WindowChange.between(window([like, loading]), window([liked, undo]))
        XCTAssertTrue(change.changed)
        XCTAssertTrue(change.compared)
        XCTAssertEqual(
            Array(change.lines.suffix(4)),
            [
                "Changes (+ new, ~ changed, - gone):",
                #"~ e1 checkbox "Like" value="on", was checkbox "Like" value="off""#,
                #"+ e3 button "Undo""#,
                #"- e2 text value="Loading…""#,
            ])

        let same = WindowChange.between(window([like]), window([like]))
        XCTAssertFalse(same.changed)
        XCTAssertEqual(same.lines, ["Focused: nothing", "No change in the window."])
    }

    func testAMoveOfTheFocusAloneIsNotAChange() {
        var field = self.field()
        let before = window([field])
        field.states = ["focused"]
        let change = WindowChange.between(before, window([field], focused: field))
        XCTAssertFalse(change.changed)
        XCTAssertEqual(change.focused, "e2")
        XCTAssertEqual(
            change.lines,
            [#"Focused: e2 text_field "Message" (focused)"#, "No change in the window."])
    }

    func testACutOffReadingDoesNotReportUnreadElementsAsNewOrGone() {
        let rows = (1...4).map { AppElement(ref: "e\($0)", kind: "row", label: "Row \($0)") }
        let added = AppElement(ref: "e9", kind: "button", label: "Reply")
        // Something new at the top pushed e4 past what the second reading could hold.
        let change = WindowChange.between(
            window(Array(rows.prefix(3)), truncated: true),
            window([added] + Array(rows.prefix(2)), truncated: true), kept: ["e3"])
        XCTAssertEqual(
            change.lines.suffix(2),
            ["Changes (+ new, ~ changed, - gone):", #"+ e9 button "Reply""#])
    }

    func testAnotherWindowIsShownWhole() {
        let field = AppElement(ref: "e7", kind: "text_field", label: "To")
        let change = WindowChange.between(
            window([button("Compose")]), window([field], title: "New Message", window: "e200"))
        XCTAssertTrue(change.changed)
        XCTAssertEqual(
            change.lines,
            [
                #"Now in window: "New Message""#, "Focused: nothing", "Elements in view:",
                #"e7 text_field "To""#,
            ])
        let unread = WindowChange.between(nil, window([field]))
        XCTAssertFalse(unread.compared)
        XCTAssertEqual(unread.lines.first, #"Window: "Inbox""#)
    }

    func testAnApprovalLetsTheOneActionItNamesThroughOnceBeforeItExpires() throws {
        var book = ApprovalBook()
        let now = ContinuousClock.now
        let send = ApprovalScope.element("e12")
        let token = book.issue(for: send, at: now)
        XCTAssertEqual(book.check(nil, for: send, at: now), .missing)
        XCTAssertEqual(book.check("approval-unknown", for: send, at: now), .missing)
        // An approval to send a draft never deletes a conversation or presses a key.
        XCTAssertEqual(book.check(token, for: .element("e13"), at: now), .other(send))
        XCTAssertEqual(book.check(token, for: .key("return", 42), at: now), .other(send))
        XCTAssertEqual(book.check(token, for: send, at: now + .seconds(5)), .valid)
        let spent = try XCTUnwrap(book.spend(token))
        XCTAssertEqual(book.check(token, for: send, at: now + .seconds(6)), .missing, "Used once")
        // A click that never happened gives it back, still with its first expiry.
        book.restore(spent)
        XCTAssertEqual(book.check(token, for: send, at: now + .seconds(7)), .valid)
        XCTAssertEqual(
            book.check(token, for: send, at: now + ApprovalBook.lifetime + .seconds(1)), .missing)
        let key = book.issue(for: .key("return", 42), at: now)
        XCTAssertEqual(
            book.check(key, for: .key("return", 43), at: now), .other(.key("return", 42)))
        XCTAssertEqual(
            book.check(key, for: .key("return", 42), at: now + ApprovalBook.lifetime + .seconds(1)),
            .missing, "An approval expires")
    }

    func testConfirmShowsTheSummaryAndHandsOutAnApproval() async throws {
        let device = DesktopComputerUse(trusted: { true })
        let summary = "在微信里把「明天三点开会」发给张三"
        let mutation = try await device.prepare(
            "confirm",
            try tool("confirm").arguments([
                "summary": summary, "key": "return", "app": "com.apple.finder",
            ]))
        // The person also sees what is pressed, in words the agent did not write.
        XCTAssertTrue(mutation.review.detail.hasPrefix(summary + "\n"), mutation.review.detail)
        XCTAssertTrue(
            mutation.review.detail.hasSuffix(" return")
                || mutation.review.detail.contains("return in"), mutation.review.detail)
        let result = String(decoding: try await mutation.commit({}), as: UTF8.self)
        XCTAssertTrue(result.contains(summary))
        XCTAssertNotNil(
            result.range(of: #"Approval: approval-[0-9a-f]{8}"#, options: .regularExpression),
            result)
        for arguments in [
            ["summary": summary], ["summary": summary, "element": "e1", "key": "return"],
        ] {
            do {
                _ = try await device.prepare("confirm", try tool("confirm").arguments(arguments))
                XCTFail("An approval names one element or key: \(arguments)")
            } catch let error as LocalToolError {
                XCTAssertTrue(
                    error.localizedDescription.contains("element"), error.localizedDescription)
            }
        }
    }

    func testOpenRejectsLinksBeforeCallingOtherApps() async throws {
        let device = DesktopComputerUse(trusted: { true })
        for target in ["https://example.invalid", "custom://open", "file://remote.invalid/share"] {
            let args = try tool("open").arguments(["target": target])
            do {
                _ = try await device.perform("open", args, check: {})
                XCTFail("Accepted link \(target)")
            } catch let error as LocalToolError {
                XCTAssertTrue(error.localizedDescription.contains("Links are disabled"))
            }
        }
    }

    func testWithoutAccessibilityNothingIsReadOrDone() async throws {
        let device = DesktopComputerUse(trusted: { false })
        do {
            try await device.checkAccess()
            XCTFail("Usable without the permission")
        } catch let required as LocalToolError {
            let text = required.localizedDescription
            XCTAssertTrue(text.contains("Accessibility") || text.contains("辅助功能"), text)
        }
        for (name, arguments) in [("observe", [:]), ("type_text", ["text": "hi"])]
            as [(String, [String: Any])]
        {
            do {
                _ = try await device.perform(name, try tool(name).arguments(arguments), check: {})
                XCTFail("\(name) ran without the permission")
            } catch is LocalToolError {}
        }
    }

    func testElementLinesQuoteTextAndNameTheirKind() {
        XCTAssertEqual(AppElement.kind(role: "AXButton", subrole: nil), "button")
        XCTAssertEqual(
            AppElement.kind(role: "AXTextField", subrole: "AXSecureTextField"), "password_field")
        XCTAssertEqual(AppElement.kind(role: "AXRadioButton", subrole: "AXTabButton"), "tab")
        XCTAssertEqual(AppElement.kind(role: "AXGroup", subrole: nil), "group")
        var element = AppElement(
            ref: "e12", kind: "text_field", label: "Message", value: "say \"hi\"\nthen go")
        element.states = ["focused"]
        XCTAssertEqual(
            element.line, #"e12 text_field "Message" value="say \"hi\"\nthen go" (focused)"#)
        XCTAssertEqual(
            AppElement(ref: "e3", kind: "text_field", placeholder: "Search").summary,
            #"text_field placeholder="Search""#)
        XCTAssertEqual(
            AppElement(ref: "e9", kind: "menu_item", label: "Export…", menu: "File").line,
            #"e9 menu_item "Export…" in "File""#)
    }
}

/// Every task on this Mac gets OpenHoot Computer Use, and nothing else from OpenHoot: there is nothing to
/// connect. Without Accessibility each call says how to turn it on, and the tools stay served.
@MainActor final class ComputerUseServingTests: LocalConnectorTestCase {
    func testTasksGetComputerUseWithoutConnectingIt() async throws {
        XCTAssertEqual(ConnectorRegistry.definitions.map(\.id), [.official("computer-use")])
        let library = ConnectorLibrary(computerUse: DesktopComputerUse(trusted: { false }))
        var bindings: ConnectorBindings?
        library.onBindings = { bindings = $0 }
        library.activate()
        try await settle(library)
        XCTAssertEqual(bindings?.userID, "local")
        XCTAssertEqual(bindings?.grantID, "local")
        XCTAssertEqual(bindings?.servers.map(\.name), ["openhoot_computer_use"])
        let provider = try XCTUnwrap(library.computerUse)

        let call = try await rpc(try XCTUnwrap(bindings?.servers.first), name: "observe")
        let reason = call.text ?? call.errorMessage ?? ""
        XCTAssertTrue(call.failed || call.errorMessage != nil, reason)
        XCTAssertTrue(reason.contains("Accessibility") || reason.contains("辅助功能"), reason)
        XCTAssertTrue(provider.connected, "A refused call leaves the tools served")
        XCTAssertEqual(bindings?.servers.map(\.name), ["openhoot_computer_use"])

        library.setAccount(nil)
        XCTAssertNil(bindings, "Revoking the local binding removes access")
        XCTAssertFalse(provider.connected)
    }
}
