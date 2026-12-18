import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication

struct SkydiveControlSpaceTests {
    private func space(_ json: String) -> SkydiveControlSpace? {
        SkydiveControlSpace(data: Data(json.utf8))
    }

    @Test func advertisedKeysAreAcceptedInOrder() throws {
        let definition = SkydiveControlSpace.definition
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

    @Test func pathsAreCompleteBoundedGestures() throws {
        let controls = try #require(space(#"{"mode":"paths","goal":"Trace the outline"}"#))
        #expect(controls.isPaths)
        #expect(!controls.exhausted)
        #expect(try controls.decode("!") == .stop)
        #expect(try controls.decode("P 0,0 1000,500 0,0") == .path([[0, 0], [1000, 500], [0, 0]]))
        for invalid in [
            "", "A", "P 1,1", "P 2,2 2,2", "P 0,0 -1,3", "P 0,0 +1,2", "P 0,0 1001,1", "P 0,0 2,1.5",
            "P 1,1 1,,2", "P 1,1 2,", "P 1,1  2,2", "P 1,1 2,2\n!", "P 0,0 1,1 move",
            "P 0,0" + String(repeating: " 1,1", count: 1024),
        ] {
            #expect((try? controls.decode(invalid)) == nil)
        }
    }
}
