import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication

struct SkydiveControlSpaceTests {
    private func space(_ json: String) -> SkydiveControlSpace? {
        SkydiveControlSpace(data: Data(json.utf8))
    }

    @Test func advertisedKeysAreAcceptedInOrder() throws {
        let definition = SkydiveControlSpace.definition(pointer: true)
        #expect(JSONSerialization.isValidJSONObject(definition))
        #expect(definition["type"] as? String == "function")
        let function = try #require(definition["function"] as? [String: Any])
        #expect(function["name"] as? String == "desktop_control")
        let schema = try #require(function["parameters"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: [String: Any]])
        let items = try #require(properties["keys"]?["items"] as? [String: Any])
        let keys = try #require(items["enum"] as? [String])
        #expect(Set(keys) == ["up", "down", "left", "right", "tab", "home", "end", "pageup", "pagedown"])
        let data = try JSONSerialization.data(withJSONObject: ["mode": "keys", "goal": "Navigate", "keys": keys])
        let controls = try #require(SkydiveControlSpace(data: data))
        for (letter, key) in zip("ABCDEFGHI", keys) {
            #expect(try controls.decode(String(letter)) == .key(key))
        }
        let taps = try #require(properties["tap_keys"])
        let tapItems = try #require(taps["items"] as? [String: Any])
        let allowed = try #require(tapItems["enum"] as? [String])
        #expect(allowed == "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init) + ["space"])
        #expect(taps["maxItems"] as? Int == 6)
        #expect(taps["minItems"] as? Int == 1)
        #expect(taps["uniqueItems"] as? Bool == true)
    }

    @Test func evidenceIsOptionalBoundedDataAndCannotExpandTheInputMenu() throws {
        let mode = try #require(space(#"{"goal":"Move","mode":"motion","evidence":"Up moves two rows"}"#))
        #expect(mode.evidence == "Up moves two rows")
        #expect(space(#"{"goal":"Move","mode":"motion","evidence":"note","keys":["right"]}"#) == nil)
        for invalid in ["", "  ", "rule\nnext", String(repeating: "a", count: 321)] {
            let data = try JSONSerialization.data(withJSONObject: [
                "goal": "Move", "mode": "motion", "evidence": invalid,
            ])
            #expect(SkydiveControlSpace(data: data) == nil)
        }
    }

    @Test func rejectsMissingExtraOrUnsafeArguments() {
        for input in [
            #"{}"#, #"{"goal":"Navigate"}"#, #"{"mode":"paths"}"#,
            #"{"mode":"paths","goal":"  "}"#, #"{"mode":"paths","goal":"a\nb"}"#,
            #"{"mode":"paths","goal":1}"#, #"{"mode":"paths","goal":"a","keys":[]}"#,
            #"{"mode":"keys","goal":"a","keys":["up"],"extra":true}"#,
            #"{"mode":"keys","goal":"a"}"#, #"{"mode":"keys","goal":"a","keys":[]}"#,
            #"{"mode":"text","goal":"a","keys":["up"]}"#,
            #"{"mode":"keys","goal":"a","keys":"up"}"#,
            #"{"mode":"keys","goal":"a","keys":["up","up"]}"#,
            #"{"mode":"keys","goal":"a","keys":["up",false]}"#,
            #"{"mode":"keys","goal":"a","keys":["cmd+left"]}"#,
            #"{"mode":"keys","goal":"a","keys":["return"]}"#,
            #"{"mode":"keys","goal":"a","keys":["a"]}"#,
        ] {
            #expect(space(input) == nil)
        }
    }

    @Test func ineffectiveChoicesExpireWithTheImageWithoutRenumbering() throws {
        var controls = try #require(space(#"{"mode":"keys","goal":" Navigate ","keys":["left","right"]}"#))
        #expect(controls.goal == "Navigate")
        #expect(!controls.isPaths)
        #expect(try controls.decode("! Layout changed") == .reassess("Layout changed"))
        #expect(try controls.decode("A") == .key("left"))
        controls.record(key: "left", changed: false)
        #expect(!controls.instructions.contains("A=left"))
        #expect(controls.instructions.contains("B=right"))
        #expect(try controls.decode("B") == .key("right"))
        for invalid in ["A", "C", "b", "right", " B", "B\nA", "B B", "Ｂ", "!  ", "P 0,0 1,1"] {
            #expect((try? controls.decode(invalid)) == nil)
        }
        controls.record(key: "right", changed: true)
        #expect(try controls.decode("A") == .key("left"))
        controls.record(key: "left", changed: false)
        controls.record(key: "right", changed: false)
        #expect(controls.exhausted)
        #expect((try? controls.decode("B")) == nil)
        #expect(try controls.decode("!") == .stop)
    }

    @Test func motionRequiresOneCompleteBoundedChord() throws {
        let controls = try #require(space(#"{"mode":"motion","goal":"Move to target"}"#))
        #expect(!controls.isPaths && !controls.exhausted)
        #expect((try? controls.decode("tap space")) == nil)
        #expect(space(#"{"mode":"motion","goal":"Move","keys":["tab"]}"#) == nil)
        let hold = try #require(SkydiveKeyHold(keys: ["right", "down"], durationMS: 2500))
        #expect(try controls.decode("right+down 2500") == .hold(hold))
        #expect(try controls.decode("right+down 2500 ms") == .hold(hold))
        #expect(try controls.decode("right 252ms") == controls.decode("right 252"))
        #expect(try controls.decode("!") == .stop)
        for invalid in [
            "up", "up+down 40", "tab 300", "left 39", "down 2501", "up 300\nright 300", "up 1.5",
            "up +50", "right+ 55", "left+left 50", "left  200", "right 500!",
            "right 500msms", "up 25ms", "down 3000 ms", "left 50s", "up 500ms more", "left 500.1ms",
        ] {
            #expect((try? controls.decode(invalid)) == nil)
        }
    }

    @Test func motionAlternatesHoldsWithOnlyObservedShortcutChoices() throws {
        let input = #"{"goal":"Move","mode":"motion","evidence":"Visible shortcuts","tap_keys":["p","2","space"]}"#
        var controls = try #require(space(input))
        #expect(controls.inputScope.contains("p, 2, space"))
        #expect(controls.instructions.contains("tap <key>"))
        for key in ["p", "2", "space"] {
            #expect(try controls.decode("tap " + key) == .key(key))
            controls.record(key: key, changed: false)
            #expect((try? controls.decode("tap " + key)) == nil)
        }
        #expect(!controls.exhausted)
        #expect(controls.inputScope == "Timed arrow keys")
        #expect(!controls.instructions.contains("tap <key>"))
        let hold = try #require(SkydiveKeyHold(keys: ["left"], durationMS: 80))
        #expect(try controls.decode("left 80") == .hold(hold))
        controls.record(key: "left", changed: true)
        #expect(try controls.decode("tap p") == .key("p"))
        for invalid in ["tap x", "p", "p 80", "tap P", "tap  p", "tap p ", "tap p+2", "tap p 50", "tap p\n!", "tap up"]
        {
            #expect((try? controls.decode(invalid)) == nil)
        }
    }

    @Test func shortcutsRequireAFocusedInteractionSurface() throws {
        let mode = try #require(
            space(#"{"mode":"motion","goal":"Move","tap_keys":["space","g"],"evidence":"Two shortcuts"}"#))
        for role in ["text_field", "password_field", "search_field", "button", "menu_item", "link", "unknown"] {
            let context = SkydiveScreenContext(id: UUID(), app: "Editor", focus: role)
            #expect(!mode.allowsTap("space", on: context))
            #expect(!mode.allowsTap("g", on: context))
        }
        let context = SkydiveScreenContext(id: UUID(), app: "Browser", focus: "webarea")
        #expect(mode.allowsTap("g", on: context))
        #expect(!mode.allowsTap("z", on: context))
        #expect(!mode.allowsTap("space", on: nil))
    }

    @Test @MainActor func pointerChoicesRequireAnEvidencedScopeAndACompleteDecision() throws {
        let data = #"{"mode":"motion","goal":"Inspect","evidence":"Panel visible","click_scope":"Panel filters"}"#
        var scoped = try #require(space(data))
        #expect(scoped.inputScope.contains("Panel filters"))
        #expect(scoped.instructions.contains("contentPixels"))
        #expect(try scoped.decode("click 1279,0") == .click(1279, 0))
        let unscoped = try #require(space(#"{"mode":"motion","goal":"Inspect"}"#))
        #expect(throws: SkydiveControlSpace.InvalidCommand.self) { try unscoped.decode("click 1,2") }
        #expect(space(#"{"mode":"motion","goal":"Inspect","click_scope":"Panel filters"}"#) == nil)
        #expect(space(#"{"mode":"paths","goal":"Inspect","evidence":"Panel","click_scope":"Panel filters"}"#) == nil)
        #expect(space(#"{"mode":"motion","goal":"Inspect","evidence":"Panel","click_scope":" "}"#) == nil)
        for line in ["click 1,2\nup 100", "left 90\nclick 1,2", "click 1,2\nclick 2,3", "click 1,-2", "click 10000,1"] {
            let decoder = SkydiveControlDecoder(space: scoped) { _ in Issue.record("Unexpected dispatch") }
            #expect(throws: SkydiveControlSpace.InvalidCommand.self) { try decoder.finish(line) }
        }
        scoped.anticipating = true
        #expect(!scoped.inputScope.contains("Panel filters"))
        #expect(throws: SkydiveControlSpace.InvalidCommand.self) { try scoped.decode("click 1,2") }
    }

    @Test func motionRejectsUnscopedUnsafeOrAmbiguousShortcuts() throws {
        for input in [
            #"{"goal":"Move","mode":"motion","tap_keys":["p"]}"#,
            #"{"goal":"Move","mode":"motion","evidence":"rule","tap_keys":["p"],"keys":["up"]}"#,
            #"{"goal":"Move","mode":"keys","keys":["up"],"tap_keys":["p"]}"#,
            #"{"goal":"Move","mode":"paths","evidence":"rule","tap_keys":["p"]}"#,
        ] {
            #expect(space(input) == nil)
        }
        let invalid: [Any] = [
            "p", [1], [], ["p", "p"], ["a", "b", "c", "d", "e", "f", "g"],
            ["cmd+p"], ["shift"], ["tab"], ["escape"], ["return"], ["enter"], ["delete"], ["f1"],
            ["p\ntap q"], ["P"], ["ｐ"], [" "], ["a", "0", "!"],
        ]
        for shortcuts in invalid {
            let data = try JSONSerialization.data(withJSONObject: [
                "goal": "Move", "mode": "motion", "evidence": "rule", "tap_keys": shortcuts,
            ])
            #expect(SkydiveControlSpace(data: data) == nil)
        }
    }

    @MainActor
    @Test func motionValidatesTheWholeDecisionBeforeEmittingAShortcut() throws {
        let input = #"{"goal":"Move","mode":"motion","evidence":"Visible shortcut","tap_keys":["p"]}"#
        let controls = try #require(space(input))
        var sent = [SkydiveControlSpace.Command]()
        for answer in ["tap p\ntap p", "tap p\nleft 100", "left 100\ntap p", "tap p\n!"] {
            let parser = SkydiveControlDecoder(space: controls) { sent.append($0) }
            try parser.append(answer)
            #expect(throws: (any Error).self) { try parser.finish(answer) }
            #expect(sent.isEmpty)
        }
        let parser = SkydiveControlDecoder(space: controls) { sent.append($0) }
        try parser.append("tap p")
        #expect(sent.isEmpty)
        try parser.finish("tap p")
        #expect(sent == [.key("p")])
    }

    @Test func pathsAreCompleteBoundedGestures() throws {
        let controls = try #require(space(#"{"mode":"paths","goal":"Trace the outline"}"#))
        #expect(controls.isPaths)
        #expect(!controls.exhausted)
        #expect(try controls.decode("!") == .stop)
        #expect(controls.instructions.contains("contentPixels"))
        #expect(try controls.decode("P 0,0 1279,500 0,0") == .path([[0, 0], [1279, 500], [0, 0]]))
        for invalid in [
            "", "A", "P 1,1", "P 2,2 2,2", "P 0,0 -1,3", "P 0,0 +1,2", "P 0,0 10000,1", "P 0,0 2,1.5",
            "P 1,1 1,,2", "P 1,1 2,", "P 1,1  2,2", "P 1,1 2,2\n!", "P 0,0 1,1 move",
            "P 0,0" + String(repeating: " 1,1", count: 1024),
        ] {
            #expect((try? controls.decode(invalid)) == nil)
        }
    }
}
