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

    func testDraftCanOnlyScrollOneElementWithoutAnyAdditionalEffect() throws {
        let act = try tool("act")
        let live: [String: Any] = ["action": "scroll_to", "element": "e1", "draft": 7]
        XCTAssertEqual(try act.arguments(live).draftNavigation("act"), 7)
        XCTAssertThrowsError(try act.arguments(live).draftNavigation("click"))
        for change: [String: Any] in [
            ["draft": true], ["draft": 0], ["draft": 7.2], ["action": "press"], ["action": "set_value"],
            ["action": "focus"], ["value": "hi"], ["steps": "e1 press"], ["approval": "x"], ["picture": true],
        ] {
            XCTAssertThrowsError(try act.arguments(live.merging(change) { _, new in new }).draftNavigation("act"))
        }
        XCTAssertNil(try act.arguments(["action": "press", "element": "e1"]).draftNavigation("act"))
    }

    func testHomepageOnlyAcceptsHostNamesForAnEmptyTab() throws {
        let empty = BlankTab(window: "w", frame: .zero, document: "about:blank")
        XCTAssertTrue(empty.accepts("about:blank"))
        XCTAssertFalse(empty.accepts("example.com"))
        XCTAssertFalse(empty.accepts(""))
        XCTAssertEqual(try BlankTab.homepage("Example.Com"), "https://example.com/")
        XCTAssertEqual(try BlankTab.homepage("a-b.test.org"), "https://a-b.test.org/")
        for value in [
            "localhost", "a.internal", "a.local", "a.home.arpa", "http://example.com", "host.com:8080",
            "javascript:alert(1)", "name@site.com", "a.com/", "site.org/submit", "site.org?x=1",
            "127.0.0.1", "2130706433", "::1", "a..org", "site.com\n", " example.com", "-site.net", "a.com.",
        ] { XCTAssertThrowsError(try BlankTab.homepage(value)) }
        let homepage = try tool("visit_homepage")
        XCTAssertFalse(homepage.isReadOnly)
        XCTAssertTrue(DesktopComputerUse.usesInput("visit_homepage", source: nil))
        XCTAssertThrowsError(try homepage.arguments(["host": "example.com", "key": "return"]))
    }

    func testDirectionalInputCanOnlyEmitOneUnmodifiedKey() throws {
        let arrows = try ["D", "U", "R", "L"].map { try DirectionalInput($0).arrow }
        XCTAssertEqual(arrows.map(\.key), ["down", "up", "right", "left"])
        XCTAssertTrue(arrows.allSatisfy { $0.modifiers.isEmpty && $0.effect == nil && !$0.presses })
        for input in ["", "LR", "RRR", "R\n", "L U", "Lreturn", "cmd+r", "LEsc", "DR💣", "UDLRUDLRUDLRU"] {
            XCTAssertThrowsError(try DirectionalInput(input))
        }
        let manifest = try tool("steer")
        let raw: [String: Any] = ["view": UUID().uuidString, "direction": "U"]
        XCTAssertNoThrow(try manifest.arguments(raw))
        XCTAssertThrowsError(try manifest.arguments(["direction": "R"]))
        XCTAssertThrowsError(try manifest.arguments(["view": UUID().uuidString, "direction": "LR"]))
        XCTAssertThrowsError(try manifest.arguments(raw.merging(["key": "return"]) { _, v in v }))
        XCTAssertThrowsError(try manifest.arguments(raw.merging(["approval": "fake"]) { _, v in v }))
        XCTAssertFalse(manifest.isReadOnly)
        XCTAssertFalse(SteeringTarget.surfaceRoles.contains("AXTextField"))
        XCTAssertFalse(SteeringTarget.surfaceRoles.contains("AXButton"))
    }

    func testPageDirectionsAllowOnlyPlainNonActivatingButtons() {
        func allowed(
            _ item: AppElement?, subrole: String? = nil, menu: Bool = false, expanded: Bool = false,
            hasValue: Bool = false
        ) -> Bool {
            SteeringTarget.allowsButton(
                item, subrole: subrole, hasPopup: menu, expanded: expanded, hasValue: hasValue)
        }
        var plain = button("New Game")
        plain.states = ["focused"]
        XCTAssertTrue(allowed(plain))
        XCTAssertFalse(allowed(plain, subrole: "AXTabButton"))
        XCTAssertFalse(allowed(plain, menu: true))
        XCTAssertFalse(allowed(plain, expanded: true))
        XCTAssertFalse(allowed(plain, hasValue: true))
        XCTAssertFalse(allowed(button("")))
        XCTAssertFalse(allowed(button("Send message")))
        XCTAssertFalse(allowed(button("删除")))
        XCTAssertFalse(allowed(nil))
        plain.states.append("disabled")
        XCTAssertFalse(allowed(plain))
        plain.states = ["selected"]
        XCTAssertFalse(allowed(plain))
        plain.states = []
        plain.kind = "tab"
        XCTAssertFalse(allowed(plain))
    }

    func testTheManifestDeclaresWhatTheDeviceImplements() throws {
        let definition = try definition()
        let tools = definition.tools.declarations
        XCTAssertEqual(
            Set(tools.map(\.name)),
            [
                "observe", "find_elements", "act", "type_text", "press_key", "read_content",
                "write_content", "open", "steer", "visit_homepage",
                "wait_for", "inspect", "computer_commands", "preview_commands", "gesture", "confirm",
            ])
        // External MCP clients always need review for pixel gestures.
        XCTAssertEqual(
            Set(tools.filter(\.policy.requiresConfirmation).map(\.name)), ["computer_commands", "gesture", "confirm"])
        func input(_ name: String) throws -> [String: Any] {
            try XCTUnwrap(try tool(name).schema["inputSchema"] as? [String: Any])
        }
        XCTAssertEqual(
            try input("act")["required"] as? [String], [], "act takes element and action, or steps")
        XCTAssertNotNil((try input("act")["properties"] as? [String: Any])?["steps"])
        XCTAssertNotNil((try input("observe")["properties"] as? [String: Any])?["within"])
    }

    func testVisualFeedbackIsOptionalAndMCPGesturesRequireExplicitReview() throws {
        for name in ["observe", "act", "press_key", "type_text"] {
            var args: [String: Any] = ["picture": true]
            if name == "press_key" { args["key"] = "tab" }
            if name == "type_text" { args["text"] = "x" }
            let tool = try tool(name)
            XCTAssertTrue(try tool.arguments(args).flags["picture"] == true)
            args["picture"] = 1
            XCTAssertThrowsError(try tool.arguments(args))
        }
        XCTAssertFalse(try tool("inspect").policy.requiresConfirmation)
        XCTAssertTrue(try tool("gesture").policy.requiresConfirmation)
        XCTAssertFalse(DesktopComputerUse.usesInput("inspect", source: nil))
        XCTAssertFalse(DesktopComputerUse.usesInput("read_content", source: "element"))
        for name in [
            "act", "type_text", "press_key", "steer", "write_content", "read_content", "computer_commands", "gesture",
            "open",
        ] {
            XCTAssertTrue(DesktopComputerUse.usesInput(name, source: nil))
        }
    }

    func testNoReadyMutationCanBeDispatchedByPreview() throws {
        let window = view()
        var stream = DesktopCommands(viewID: window.id)
        let start = #"[{"id":"t","phase":"begin","action":"type","element":"e5","text":"Hello"}]"#
        let delta = #"[{"id":"t","phase":"delta","text":" world"}]"#
        let ready = #"[{"id":"t","phase":"ready"}]"#
        XCTAssertEqual(try stream.preview(batch: 1, updates: start, for: window), [])
        XCTAssertThrowsError(try stream.preview(batch: 3, updates: delta, for: window))
        XCTAssertEqual(try stream.preview(batch: 2, updates: delta, for: window), [])
        XCTAssertThrowsError(try stream.preview(batch: 3, updates: ready, for: window))
        XCTAssertEqual(stream.nextBatch, 3)
        let commands = try stream.accept(batch: 3, updates: ready, for: window)
        XCTAssertEqual(commands, [.init(id: "t", action: .type(element: "e5", text: "Hello world"))])
        XCTAssertThrowsError(try stream.accept(batch: 4, updates: ready, for: window))
        XCTAssertTrue(try tool("computer_commands").policy.requiresConfirmation)
        XCTAssertFalse(try tool("preview_commands").policy.requiresConfirmation)
    }

    func testWholeCommandBatchRejectsOverlapsBadTypesAndStepsAfterNavigation() throws {
        let window = view()
        let good = #"{"id":"start","phase":"ready","action":"focus","element":"e7"}"#
        var stream = DesktopCommands(viewID: window.id)
        for invalid in [
            #"{"id":"start","phase":"ready","action":"move","x":30,"y":32}"#,
            #"{"id":"x","phase":"ready","action":"focus","element":"e5","extra":true}"#,
            #"{"id":"x","phase":"ready","action":"set_value","element":"e5"}"#,
            #"{"id":"x","phase":"ready","action":"move","x":1200,"y":0}"#,
            #"{"id":"x","phase":"ready","action":"wait","ms":false}"#,
            #"{"id":"x","phase":"ready","action":"wait","ms":2000}"#,
            #"{"id":"x","phase":"delta","text":"x"}"#,
            #"{"id":"x","phase":"begin","action":"type","element":"e1"},{"id":"u","phase":"ready","action":"wait","ms":100}"#,
            #"{"id":"x","phase":"ready","action":"press","element":"e1"},{"id":"u","phase":"ready","action":"press","element":"e2"}"#,
        ] {
            XCTAssertThrowsError(try stream.accept(batch: 1, updates: "[\(good),\(invalid)]", for: window))
            XCTAssertEqual(stream.nextBatch, 1)
        }
        XCTAssertThrowsError(try stream.accept(batch: 1, updates: "[\(good)]", for: view()))
        XCTAssertEqual(try stream.accept(batch: 1, updates: "[\(good)]", for: window).count, 1)
    }

    func testPreviewCancelClearsDraftAndInkUsesTheActualDisplayScale() throws {
        let window = view()
        var stream = DesktopCommands(viewID: window.id)
        let staged =
            #"[{"id":"a","phase":"ready","action":"focus","element":"e1"},{"id":"b","phase":"begin","action":"type","element":"e1"}]"#
        let cancelled = #"[{"id":"b","phase":"cancelled"}]"#
        XCTAssertTrue(try stream.preview(batch: 1, updates: staged, for: window).isEmpty)
        XCTAssertTrue(try stream.preview(batch: 2, updates: cancelled, for: window).isEmpty)
        let ink =
            #"[{"id":"c","phase":"begin","action":"ink","x":30,"y":40},{"id":"c","phase":"delta","x":50,"y":70},{"id":"c","phase":"ready"}]"#
        let paths = try stream.preview(batch: 3, updates: ink, for: window)
        XCTAssertEqual(paths, [[try window.point(x: 30, y: 40), try window.point(x: 50, y: 70)]])
        XCTAssertEqual(stream.nextBatch, 4)
        XCTAssertThrowsError(try stream.preview(batch: 4, updates: ink, for: window))
        let ready = #"[{"id":"d","phase":"ready","action":"press","element":"e4"}]"#
        XCTAssertEqual(try stream.accept(batch: 4, updates: ready, for: window).map(\.id), ["d"])
    }

    @MainActor func testMCPRequiresActualReviewBeforeCommitAndSendsApprovedFeedback() async throws {
        actor Device: LocalToolDevice {
            private(set) var committed = 0
            func checkAccess() {}
            func perform(_ tool: String, _ args: LocalToolArguments, check: LocalAccessCheck) throws -> Data {
                XCTFail("The command tool cannot use the unreviewed path")
                throw LocalToolError("Unexpected dispatch")
            }
            func prepare(_ tool: String, _ args: LocalToolArguments) -> LocalToolMutation {
                let review = LocalActionReview(title: "Review", detail: "Focus field")
                return LocalToolMutation(reviewWithPictures: review) { check in
                    try check()
                    return await self.finish()
                }
            }
            func finish() -> LocalToolOutput {
                committed += 1
                return LocalToolOutput(
                    data: Data("Step complete".utf8), pictures: [.init(data: Data([1, 2, 3]), mimeType: "image/jpeg")])
            }
        }
        let device = Device()
        let tool = try tool("computer_commands")
        let args: [String: Any] = [
            "view": UUID().uuidString, "batch": 1,
            "updates": #"[{"id":"a","phase":"ready","action":"focus","element":"e1"}]"#,
        ]
        let call = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool.name, "arguments": args],
        ])
        for approved in [false, true] {
            let response = await LocalMCPServer.respond(
                to: call, connector: .official("computer-use"), serverName: "openhoot_computer_use",
                instructions: "", tools: [tool], device: device, check: {}, verifyAccess: {},
                review: { review in
                    XCTAssertEqual(review.detail, "Focus field")
                    return approved ? .approved : .declined(userReply: nil)
                })
            let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: response.data) as? [String: Any])
            let result = try XCTUnwrap(body["result"] as? [String: Any])
            let content = try XCTUnwrap(result["content"] as? [[String: String]])
            let committed = await device.committed
            XCTAssertEqual(committed, approved ? 1 : 0)
            XCTAssertEqual(content.last?["type"], approved ? "image" : "text")
            XCTAssertEqual(content.last?["data"], approved ? "AQID" : nil)
        }
    }

    private func picture() -> WindowPicture {
        WindowPicture(
            jpeg: Data([1, 2, 3]), width: 1200, height: 600, windowID: 17,
            frame: CGRect(x: -800, y: 120, width: 600, height: 300))
    }

    private func view() -> DesktopView {
        DesktopView(
            picture: picture(), app: RunningApp(pid: 42, name: "Canvas", bundleID: nil),
            title: "Study", ticket: 7)
    }

    func testLatestSpokenPictureCanBeClaimedOnlyOnceAfterTheMatchingHold() throws {
        let control = ComputerUseControl()
        let app = RunningApp(pid: 42, name: "Canvas", bundleID: nil)
        XCTAssertNil(control.sampleTicket)
        control.hold(true)
        let ticket = try XCTUnwrap(control.sampleTicket)
        let first = DesktopView(picture: picture(), app: app, title: "Canvas", ticket: ticket, liveSample: true)
        let last = DesktopView(picture: picture(), app: app, title: "Canvas", ticket: ticket, liveSample: true)
        XCTAssertTrue(control.offer(first))
        XCTAssertNil(control.takeSample(first.id))
        XCTAssertTrue(control.offer(last))
        control.hold(false)
        XCTAssertNil(control.takeSample(first.id))
        XCTAssertNil(control.takeSample("fake"))
        let sample = try XCTUnwrap(control.takeSample(last.id))
        XCTAssertNil(control.takeSample(last.id))
        try sample.validate(id: last.id, ticket: control.ticket())
        XCTAssertTrue(sample.liveSample && sample.matches(picture()))
        control.hold(true)
        let next = DesktopView(
            picture: picture(), app: app, title: "Canvas", ticket: try XCTUnwrap(control.sampleTicket), liveSample: true
        )
        XCTAssertFalse(control.offer(last))
        XCTAssertTrue(control.offer(next))
        control.invalidate()
        control.hold(false)
        XCTAssertNil(control.takeSample(next.id))
        XCTAssertThrowsError(try sample.validate(id: last.id, ticket: control.ticket()))
    }

    func testVisualTargetsExpireOnChangesInScreenWindowPixelsOrInstruction() throws {
        let view = view()
        try view.validate(id: view.id, ticket: 7, at: view.captured + .seconds(29))
        XCTAssertThrowsError(try view.validate(id: UUID().uuidString, ticket: 7))
        XCTAssertThrowsError(try view.validate(id: view.id, ticket: 8))
        XCTAssertThrowsError(try view.validate(id: view.id, ticket: 7, at: view.captured + .seconds(30)))
        var other = picture()
        XCTAssertTrue(view.matches(other))
        other.frame.origin.x += 1
        XCTAssertFalse(view.matches(other))
        other = picture()
        other.windowID += 1
        XCTAssertFalse(view.matches(other))
        other = picture()
        other.jpeg.append(4)
        XCTAssertFalse(view.matches(other))
        other = picture()
        other.width += 1
        XCTAssertFalse(view.matches(other))
    }

    func testVisualWaitIsBoundedAndOnlyReturnsChangedImagesFromTheSameWindow() throws {
        let tool = try tool("inspect")
        let view = view()
        let args = try tool.arguments(["app": "Canvas", "after": view.id, "timeout_ms": 2000])
        XCTAssertEqual(args.strings["after"], view.id)
        XCTAssertEqual(args.integers["timeout_ms"], 2000)
        for invalid in [-1, 2001] {
            XCTAssertThrowsError(try tool.arguments(["after": view.id, "timeout_ms": invalid]))
        }
        let same = picture()
        XCTAssertEqual(try view.compare(same, remaining: .seconds(1)), .wait(.milliseconds(120)))
        XCTAssertEqual(try view.compare(same, remaining: .milliseconds(10)), .wait(.milliseconds(10)))
        XCTAssertEqual(try view.compare(same, remaining: .zero), .unchanged)
        var next = same
        next.jpeg.append(4)
        XCTAssertEqual(try view.compare(next, remaining: .zero), .changed)
        next.windowID += 1
        XCTAssertThrowsError(try view.compare(next, remaining: .seconds(1)))
        next = same
        next.frame.origin.x += 1
        XCTAssertThrowsError(try view.compare(next, remaining: .seconds(1)))
    }

    func testDirectVoiceGesturesCheckTheActualControlIncludingAnIconInsideIt() throws {
        let deviceView = view()
        let item = try tool("gesture")
        var raw: [String: Any] = [
            "view": deviceView.id, "action": "click", "x": 85, "y": 65, "summary": "Switch tabs",
        ]
        let click = try DesktopGesture(item.arguments(raw), view: deviceView)
        let tab = AppElement(ref: "t1", kind: "tab", label: "Blank tab")
        let icon = AppElement(ref: "i", kind: "image", label: "Arrow")
        XCTAssertTrue(click.allowsDirectVoiceInput(targets: [[tab]], summary: "Switch tabs"))
        XCTAssertTrue(click.allowsDirectVoiceInput(targets: [[button("Play")]], summary: "Start"))
        XCTAssertFalse(click.allowsDirectVoiceInput(targets: [[]], summary: "Start"))
        XCTAssertFalse(click.allowsDirectVoiceInput(targets: [[icon]], summary: "Start"))
        for label in ["Send", "Delete file", "付款", "发布", "购买"] {
            XCTAssertFalse(click.allowsDirectVoiceInput(targets: [[icon, button(label)]], summary: "Switch tabs"))
            XCTAssertFalse(click.allowsDirectVoiceInput(targets: [[button("OK")]], summary: label))
        }
        raw["action"] = "scroll"
        raw["lines"] = -3
        let scroll = try DesktopGesture(item.arguments(raw), view: deviceView)
        XCTAssertTrue(scroll.allowsDirectVoiceInput(targets: [[]], summary: "Read the next part"))
        raw["action"] = "drag"
        raw["lines"] = nil
        raw["end_x"] = 128
        raw["end_y"] = 105
        let drag = try DesktopGesture(item.arguments(raw), view: deviceView)
        XCTAssertFalse(drag.allowsDirectVoiceInput(targets: [[tab]], summary: "Move tab"))
        XCTAssertTrue(drag.allowsDirectVoiceInput(targets: [[tab], [tab]], summary: "Move tab"))
        XCTAssertFalse(drag.allowsDirectVoiceInput(targets: [[tab], [button("Delete")]], summary: "Move tab"))
    }

    @MainActor func testOnlyInProcessVoiceCanUseDirectGesturesAndNativeReviewCanStillDecline() async throws {
        actor Device: VoiceGestureDevice {
            private(set) var sent = 0
            func checkAccess() {}
            func perform(_ tool: String, _ args: LocalToolArguments, check: LocalAccessCheck) throws -> Data {
                throw LocalToolError("Unexpected direct dispatch")
            }
            func voiceGesture(_ args: LocalToolArguments, check: LocalAccessCheck) throws -> LocalToolOutput? {
                try check()
                guard args.integers["x"] == 85 else { return nil }
                sent += 1
                return .init(data: Data("Verified tab".utf8))
            }
            func prepare(_ tool: String, _ args: LocalToolArguments) -> LocalToolMutation {
                let review = LocalActionReview(title: "Review", detail: "Sensitive action")
                return LocalToolMutation(review: review) { _ in throw LocalToolError("No approval") }
            }
        }
        let device = Device()
        let provider = LocalToolProvider(definition: try definition(), device: device) {
            ConnectorAccount(userID: "local", grantID: "device")
        }
        var reviews = 0
        provider.review = { _ in
            reviews += 1
            return .declined(userReply: nil)
        }
        provider.start()
        defer { provider.reset() }
        let generation = try XCTUnwrap(provider.activeGeneration)
        var args: [String: Any] = [
            "view": UUID().uuidString, "action": "click", "x": 85, "y": 65, "summary": "Switch tabs",
        ]
        let direct = try await provider.invoke("gesture", arguments: args, generation: generation)
        XCTAssertEqual(String(decoding: direct.data, as: UTF8.self), "Verified tab")
        XCTAssertEqual(reviews, 0)
        var externalReviews = 0
        _ = await LocalMCPServer.call(
            try tool("gesture"), raw: args, connector: .official("computer-use"),
            device: device, check: {}, verifyAccess: {},
            review: { _ in
                externalReviews += 1
                return .declined(userReply: nil)
            })
        XCTAssertEqual(externalReviews, 1)
        args["x"] = 40
        let held = try await provider.invoke("gesture", arguments: args, generation: generation)
        XCTAssertEqual(held.outcome, .declined)
        XCTAssertEqual(reviews, 1)
        provider.reset()
        args["x"] = 85
        do {
            _ = try await provider.invoke("gesture", arguments: args, generation: generation)
            XCTFail("Disconnected device cannot send a gesture")
        } catch is LocalToolError {}
        let sent = await device.sent
        XCTAssertEqual(sent, 1)
    }

    func testReviewedGestureUsesPixelsOfThatWindowOnARetinaDisplay() throws {
        let view = view()
        let gesture = try tool("gesture")
        var args: [String: Any] = ["view": view.id, "action": "click", "x": 400, "y": 200, "summary": "Choose blue"]
        func parsed() throws -> DesktopGesture { try DesktopGesture(gesture.arguments(args), view: view) }
        let click = try parsed()
        XCTAssertEqual(click.start, CGPoint(x: -599.75, y: 220.25))
        XCTAssertEqual(click.kind, .click)
        args["x"] = 1200
        XCTAssertThrowsError(try parsed())
        args["x"] = 0
        args["action"] = "drag"
        XCTAssertThrowsError(try parsed())
        args["end_x"] = 1199
        args["end_y"] = 599
        XCTAssertEqual(try parsed().kind, .drag(CGPoint(x: -200.25, y: 419.75)))
        args["lines"] = -3
        XCTAssertThrowsError(try parsed())
        args["action"] = "scroll"
        XCTAssertThrowsError(try parsed())
        args["end_x"] = nil
        args["end_y"] = nil
        XCTAssertEqual(try parsed().kind, .scroll(-3))
        args["lines"] = 0
        XCTAssertThrowsError(try parsed())
        args["lines"] = 13
        XCTAssertThrowsError(try parsed())
    }

    func testCoveringWindowOfSameProcessRejectsGesture() throws {
        let view = view()
        let point = try view.point(x: 40, y: 20)
        let row: [String: Any] = [
            kCGWindowOwnerPID as String: view.app.pid, kCGWindowNumber as String: view.window,
            kCGWindowBounds as String: view.frame.dictionaryRepresentation,
        ]
        XCTAssertTrue(DesktopGesture.visible(point, in: view, windows: [row]))
        var overlay = row
        overlay[kCGWindowNumber as String] = CGWindowID(21)
        XCTAssertFalse(DesktopGesture.visible(point, in: view, windows: [overlay, row]))
        XCTAssertFalse(DesktopGesture.visible(point, in: view, windows: []))
    }

    @MainActor
    func testPointerAndVerificationBudgetForFiveReadBackValues() {
        let first = PointerScene.travelTime(distance: 700, first: true, reduceMotion: false)
        let repeated = PointerScene.travelTime(distance: 0, first: false, reduceMotion: false)
        let far = PointerScene.travelTime(distance: 3_000, first: false, reduceMotion: false)
        let reduced = PointerScene.travelTime(distance: 500, first: true, reduceMotion: true)
        XCTAssertEqual(repeated, 0)
        XCTAssertEqual(reduced, 0)
        XCTAssertNil(ActionPacing.after("set_value"))
        XCTAssertEqual(ActionPacing.after("press"), .milliseconds(150))
        let five =
            Duration.seconds(first + far * 4) + ActionPacing.firstRead(quick: true)
            + ActionPacing.nextRead(quick: true, index: 0)
        XCTAssertLessThan(five, .milliseconds(900))
        XCTAssertEqual(ActionPacing.nextRead(quick: false, index: 3), .milliseconds(150))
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

    func testContinuousVoiceReviewBelongsOnlyToTheLocalInvocation() async throws {
        let key = try tool("press_key")
        XCTAssertThrowsError(try key.arguments(["key": "return", "continuousVoice": true]))
        var args = try key.arguments(["key": "return", "approval": "existing"])
        XCTAssertEqual(DesktopComputerUse.InputReview(args), .token("existing"))
        args.continuousVoice = true
        XCTAssertEqual(DesktopComputerUse.InputReview(args), .continuousVoice)
        XCTAssertNil(args.jsonObject["continuousVoice"])
        XCTAssertEqual(DesktopComputerUse.InputReview(try key.arguments(args.jsonObject)), .token("existing"))

        let device = DesktopComputerUse(trusted: { false })
        do {
            _ = try await device.perform("press_key", args, check: {})
            XCTFail("Continuous voice still requires Accessibility")
        } catch let error as LocalToolError {
            let text = error.localizedDescription
            XCTAssertTrue(text.contains("Accessibility") || text.contains("辅助功能"), text)
        }

        var confirmation = try tool("confirm").arguments(["summary": "Send the draft", "key": "return"])
        confirmation.continuousVoice = true
        do {
            _ = try await device.prepare("confirm", confirmation)
            XCTFail("Continuous voice must never issue an approval")
        } catch let error as LocalToolError {
            XCTAssertEqual(error.localizedDescription, "Unknown Computer Use action.")
        }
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
