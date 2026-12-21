import Foundation
import Testing

@testable import OpenHootDesktop

@MainActor
struct SkydivePointerEventTests {
    private func reply(_ payload: String) -> Data {
        Data(#"{"ok":true,"command":"test","data":\#(payload)}"#.utf8)
    }

    private func inputReceipt(_ command: String, delivery: String = "delivered_unverified") -> Data {
        Data(
            """
            {"ok":true,"command":"\(command)","data":{"combo":"private","disposition":{"delivery":"\(delivery)"}}}
            """.utf8)
    }

    @Test func translatesWindowCoordinatesAndInvalidatesMovedWindows() {
        let targets = SkydivePointerTargets()
        var events = [SkydivePointerEvent]()
        targets.onPointer = { events.append($0) }
        targets.begin("desktop_list_windows", arguments: Data())
        targets.finish(
            "desktop_list_windows",
            result: reply(
                """
                [
                  {"id":"w-1","visible":true,"bounds":{"x":-420,"y":-30,"width":250,"height":180}},
                  {"id":"w-2","minimized":true,"bounds":{"x":30,"y":30,"width":100,"height":40}}
                ]
                """), home: nil)
        func click(_ id: String, _ xy: String) -> CGPoint? {
            targets.begin("desktop_mouse_click", arguments: Data(#"{"window_id":"\#(id)","window_xy":"\#(xy)"}"#.utf8))
            targets.finish("desktop_mouse_click", result: nil, home: nil)
            return events.last?.point
        }
        #expect(events.last?.kind == .working)
        #expect(click("w-1", "32.5, 55") == CGPoint(x: -387.5, y: 25))
        #expect(events.last?.kind == .move)
        #expect(click("w-1", "250,0") == nil)
        #expect(click("w-2", "10,10") == nil)
        #expect(click("w-3", "10,10") == nil)
        targets.begin("desktop_move_window", arguments: Data())
        targets.finish("desktop_move_window", result: nil, home: nil)
        #expect(click("w-1", "32.5,55") == nil)
    }

    @Test func rendersOnlyGlobalPointsFromValidLatestRefs() async {
        let targets = SkydivePointerTargets()
        var events = [SkydivePointerEvent]()
        targets.onPointer = { events.append($0) }
        let result = reply(
            """
            {"snapshot_id":"test","tree":{"role":"window","children":[
             {"ref_id":"@test:e1","bounds":{"x":-10,"y":30,"width":10,"height":20}},
             {"ref_id":"@other:e2","bounds":{"x":9,"y":3,"width":5,"height":6}},
             {"states":["hidden"],"children":[{"ref_id":"@test:e3","bounds":{"x":9,"y":3,"width":5,"height":6}}]},
             {"ref_id":"@test:e4","role":"SecureTextField","bounds":{"x":1,"y":2,"width":3,"height":4}}
            ]}}
            """)
        targets.begin("desktop_snapshot", arguments: Data())
        targets.finish("desktop_snapshot", result: result, home: nil)
        await targets.observation?.value
        func click(_ ref: String) -> CGPoint? {
            targets.begin("desktop_click", arguments: Data(#"{"ref_id":"\#(ref)"}"#.utf8))
            targets.finish("desktop_click", result: nil, home: nil)
            return events.last?.point
        }
        #expect(click("@test:e1") == CGPoint(x: -5, y: 40))
        #expect(click("@other:e2") == nil)
        #expect(click("@test:e3") == nil)
        #expect(click("@test:e4") == nil)
        targets.begin("desktop_find", arguments: Data())
        targets.finish("desktop_find", result: nil, home: nil)
        #expect(click("@test:e1") == nil)
        targets.begin("desktop_snapshot", arguments: Data())
        targets.finish("desktop_snapshot", result: result, home: nil)
        let stale = targets.observation
        targets.reset()
        await stale?.value
        #expect(click("@test:e1") == nil)
    }

    @Test func supplementsOnlyReturnedFindRefsWithoutFollowingLinksOrReplayingActions() async throws {
        let targets = SkydivePointerTargets()
        var events = [SkydivePointerEvent]()
        targets.onPointer = { events.append($0) }
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = home.appending(path: "snapshots/observed")
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: home) }
        let data = Data(
            """
            {"inner":{"@e1":{"bounds":{"x":-400,"y":2,"width":50,"height":12}},
                      "@e2":{"bounds":{"x":110,"y":2,"width":50,"height":12}}}}
            """.utf8)
        try data.write(to: directory.appending(path: "refmap.json"))
        try files.createSymbolicLink(at: home.appending(path: "snapshots/linked"), withDestinationURL: directory)
        func find(_ id: String) {
            targets.begin("desktop_find", arguments: Data())
            targets.finish(
                "desktop_find",
                result: reply(
                    """
                    {"snapshot_id":"\(id)","matches":[{"ref_id":"@\(id):e1"}]}
                    """), home: home)
        }
        find("observed")
        let args = Data(#"{"ref_id":"@observed:e1"}"#.utf8)
        targets.begin("desktop_click", arguments: args)
        #expect(events.last?.point == nil)
        await targets.observation?.value
        #expect(events.last?.kind == .move)
        #expect(events.last?.point == CGPoint(x: -375, y: 8))
        targets.finish("desktop_click", result: nil, home: nil)
        targets.begin("desktop_click", arguments: Data(#"{"ref_id":"@observed:e2"}"#.utf8))
        #expect(events.last?.point == nil)
        targets.finish("desktop_click", result: nil, home: nil)
        find("linked")
        await targets.observation?.value
        targets.begin("desktop_click", arguments: Data(#"{"ref_id":"@linked:e1"}"#.utf8))
        #expect(events.last?.point == nil)
        targets.finish("desktop_click", result: nil, home: nil)
        find("observed")
        targets.begin("desktop_click", arguments: args)
        targets.finish("desktop_click", result: nil, home: nil)
        let count = events.count
        await targets.observation?.value
        #expect(events.count == count)
    }

    @Test func handlesMouseDragTypingAndKeyStates() {
        let targets = SkydivePointerTargets()
        var events = [SkydivePointerEvent]()
        targets.onPointer = { events.append($0) }
        func send(_ name: String, _ args: String) {
            targets.begin(name, arguments: Data(args.utf8))
            let command = String(name.dropFirst(8)).replacingOccurrences(of: "_", with: "-")
            targets.finish(name, result: inputReceipt(command), home: nil)
        }
        send("desktop_mouse_move", #"{"xy":"-25,40"}"#)
        send("desktop_mouse_wheel", #"{"x":1,"y":2,"dy":10}"#)
        send("desktop_drag", #"{"from_xy":"0,0","to_xy":"8,8"}"#)
        send("desktop_type", #"{"text":"local draft"}"#)
        send("desktop_press", #"{"combo":"Return"}"#)
        send("desktop_mouse_click", #"{"xy":"nan,1"}"#)
        #expect(events.map(\.kind) == [.move, .move, .scroll, .move, .mouse, .move, .typing, .key, .move, .mouse])
        #expect(
            events.compactMap(\.point) == [
                CGPoint(x: -25, y: 40), CGPoint(x: 1, y: 2), CGPoint(x: 1, y: 2), .zero, CGPoint(x: 8, y: 8),
            ])
    }

    @Test func oneToolEventCarriesTheRequestedNumberOfVisualTaps() {
        let targets = SkydivePointerTargets()
        var clicks = [Int]()
        targets.onPointer = { if $0.kind == .click { clicks.append($0.clickCount) } }
        for name in ["desktop_click", "desktop_double_click", "desktop_triple_click", "desktop_mouse_click"] {
            targets.begin(name, arguments: Data(#"{"xy":"220,40","count":2}"#.utf8))
            let command = String(name.dropFirst(8)).replacingOccurrences(of: "_", with: "-")
            targets.finish(name, result: inputReceipt(command), home: nil)
            targets.begin(name, arguments: Data(#"{"xy":"220,40"}"#.utf8))
            targets.finish(name, result: inputReceipt(command, delivery: "not_delivered"), home: nil)
        }
        #expect(clicks == [1, 2, 3, 2])
    }

    @Test func accessibilityActivationNeverClaimsMouseDelivery() {
        let targets = SkydivePointerTargets()
        var events = [SkydivePointerEvent]()
        targets.onPointer = { events.append($0) }
        targets.begin("desktop_click", arguments: Data(#"{"ref_id":"@x:e1"}"#.utf8), headed: false)
        targets.finish("desktop_click", result: inputReceipt("click"), home: nil)
        #expect(events.allSatisfy { $0.mouse == nil })
    }

    @Test func mouseFeedbackNeedsDeliveryAndWorksWithTheProviderCursor() {
        let targets = SkydivePointerTargets()
        var inputs = [SkydivePointerEvent.Mouse]()
        targets.onPointer = { if let mouse = $0.mouse { inputs.append(mouse) } }
        targets.finish(
            "desktop_session_start",
            result: reply(#"{"session_id":"s1","rendered":true,"cursor_overlay":{"enabled":true}}"#), home: nil)
        #expect(targets.nativePointerVisible)
        let args = Data(#"{"button":"right","count":2,"xy":"2,3"}"#.utf8)
        for result in [
            inputReceipt("mouse-up"), inputReceipt("mouse-click", delivery: "not_delivered"),
            inputReceipt("mouse-click", delivery: "unknown"),
        ] {
            targets.begin("desktop_mouse_click", arguments: args)
            targets.finish("desktop_mouse_click", result: result, home: nil)
        }
        targets.begin("desktop_mouse_click", arguments: args)
        #expect(inputs.isEmpty)
        targets.finish("desktop_mouse_click", result: inputReceipt("mouse-click"), home: nil)
        targets.finish("desktop_mouse_click", result: inputReceipt("mouse-click"), home: nil)
        for command in ["mouse-down", "mouse-up"] {
            let name = "desktop_" + command.replacingOccurrences(of: "-", with: "_")
            targets.begin(name, arguments: Data(#"{"button":"middle","xy":"2,3"}"#.utf8))
            targets.finish(name, result: inputReceipt(command), home: nil)
        }
        #expect(inputs == [.click(.right, 2), .down(.middle), .up(.middle)])
    }

    @Test func mouseHintsUseScreenDirectionsAndOnlyTypedArguments() {
        func read(_ tool: String, _ fields: [String: Any] = [:]) -> SkydivePointerEvent.Mouse? {
            SkydivePointerEvent.feedback(for: "desktop_" + tool, fields: fields)?.mouse
        }
        #expect(read("mouse_wheel") == .wheel(dx: 0, dy: 3))
        #expect(read("mouse_wheel", ["dx": 3]) == .wheel(dx: 3, dy: 0))
        #expect(read("mouse_wheel", ["dx": -0.3, "dy": 4]) == .wheel(dx: -1, dy: -4))
        #expect(read("scroll", ["direction": "left", "amount": 5]) == .wheel(dx: -5, dy: 0))
        #expect(read("drag") == .drag(.left))
        #expect(read("mouse_click", ["count": true]) == nil)
        #expect(read("mouse_down", ["button": "private"]) == nil)
        #expect(read("mouse_wheel", ["dx": "private"]) == nil)
    }

    @Test func keyFeedbackRequiresOneMatchingDeliveryReceipt() {
        let targets = SkydivePointerTargets()
        var events = [SkydivePointerEvent]()
        targets.onPointer = { events.append($0) }
        let args = Data(#"{"combo":"Return"}"#.utf8)
        let success = inputReceipt("press", delivery: "delivered_verified")
        let failures: [Data?] = [
            nil, Data(), Data(#"{"ok":false,"command":"press","error":{"code":"ACTION_FAILED"}}"#.utf8),
            Data(#"{"ok":true,"command":"press","data":{}}"#.utf8),
            inputReceipt("press", delivery: "not_delivered"), inputReceipt("press", delivery: "unknown"),
            inputReceipt("key-down"),
        ]
        for result in failures {
            targets.begin("desktop_press", arguments: args)
            targets.finish("desktop_press", result: result, home: nil)
            targets.finish("desktop_press", result: success, home: nil)
        }
        targets.begin("desktop_press", arguments: args)
        targets.reset()
        targets.finish("desktop_press", result: success, home: nil)
        targets.begin("desktop_press", arguments: args)
        targets.close()
        targets.finish("desktop_press", result: success, home: nil)
        targets.begin("desktop_press", arguments: args)
        targets.finish("desktop_key_down", result: inputReceipt("key-down"), home: nil)
        targets.begin("desktop_press", arguments: args)
        #expect(events.isEmpty)
        targets.finish("desktop_press", result: success, home: nil)
        targets.finish("desktop_press", result: success, home: nil)
        #expect(events.map(\.keys) == [["↩"]])
    }

    @Test func keyboardHintsShowEveryDiscreteKeyButNeverEchoFreeText() throws {
        let targets = SkydivePointerTargets()
        var events = [SkydivePointerEvent]()
        targets.onPointer = { events.append($0) }
        func press(_ combo: String) throws -> [String] {
            let args = try JSONEncoder().encode(["combo": combo, "text": "private draft"])
            targets.begin("desktop_press", arguments: args)
            targets.finish("desktop_press", result: inputReceipt("press"), home: nil)
            let event = try #require(events.last)
            #expect(event.kind == .key && !event.held)
            return event.keys
        }
        #expect(try press("ArrowRight") == ["→"])
        #expect(try press("Return") == ["↩"])
        #expect(try press("command+shift+z") == ["⇧", "⌘", "Z"])
        #expect(try press("ctrl+option+left") == ["⌃", "⌥", "←"])
        #expect(try press("F12") == ["F12"])
        #expect(try press("F19") == ["F19"])
        #expect(try press("w") == ["W"])
        #expect(try press("1") == ["1"])
        #expect(try press("Shift+Z") == ["⇧", "Z"])
        #expect(try press("Option+q") == ["⌥", "Q"])
        #expect(try press("shift+/") == ["⇧", "/"])
        #expect(try press("control") == ["⌃"])
        #expect(try press("rshift+left") == ["R⇧", "←"])
        #expect(try press("lcmd+ralt+1") == ["L⌘", "R⌥", "1"])
        #expect(try press("backspace") == ["⌫"])
        #expect(try press("fn+F4") == ["Fn", "F4"])
        for value in ["cmd+private", "private text", "", "one+two", "a+b", "shift++w", "F25"] {
            #expect(try press(value).isEmpty)
        }
        #expect(SkydivePointerEvent(.typing, keys: ["up"], held: true).keys.isEmpty)
        #expect(SkydivePointerEvent(.key, keys: ["private"], held: true).keys.isEmpty)
        #expect(SkydivePointerEvent(.key, keys: ["↑", "→"], held: true).keys == ["↑", "→"])
    }

    @Test func suppressesCustomPointerOnlyWhenNativeOverlayIsRendered() {
        let targets = SkydivePointerTargets()
        var events = [SkydivePointerEvent]()
        targets.onPointer = { events.append($0) }
        func toggle(_ enabled: Bool, rendered: Bool) {
            let name = enabled ? "desktop_cursor_overlay_enable" : "desktop_cursor_overlay_disable"
            targets.begin(name, arguments: Data())
            targets.finish(
                name,
                result: reply(
                    """
                    {"session_id":"session","rendered":\(rendered),"cursor_overlay":{"enabled":\(enabled)}}
                    """), home: nil)
        }
        toggle(true, rendered: false)
        #expect(!targets.nativePointerVisible)
        toggle(true, rendered: true)
        targets.reset()
        #expect(targets.nativePointerVisible)
        targets.begin("desktop_snapshot", arguments: Data())
        #expect(events.last?.kind == .hidden)
        targets.finish("desktop_snapshot", result: nil, home: nil)
        targets.begin("desktop_press", arguments: Data(#"{"combo":"3"}"#.utf8))
        #expect(events.last?.kind == .hidden)
        targets.finish("desktop_press", result: inputReceipt("press"), home: nil)
        #expect(events.last?.keys == ["3"])
        targets.begin("desktop_key_down", arguments: Data(#"{"key":"lctrl"}"#.utf8))
        #expect(events.last?.keys == ["3"])
        targets.finish("desktop_key_down", result: inputReceipt("key-down"), home: nil)
        #expect(events.last?.keys == ["L⌃"])
        targets.begin("desktop_key_up", arguments: Data(#"{"key":"alt"}"#.utf8))
        #expect(events.last?.keys == ["L⌃"])
        targets.finish("desktop_key_up", result: inputReceipt("key_up"), home: nil)
        #expect(events.last?.keys == ["⌥"])
        toggle(false, rendered: false)
        targets.begin("desktop_snapshot", arguments: Data())
        #expect(events.last?.kind == .working)
        targets.close()
        #expect(!targets.nativePointerVisible)
    }
}
