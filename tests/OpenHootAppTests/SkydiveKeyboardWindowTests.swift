import AppKit
import Carbon.HIToolbox
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

struct SkydiveKeyboardWindowTests {
    private typealias Window = SkydiveLiveFrames.Window
    private typealias Row = [String: Any]
    private let pid = getpid() + 1
    private let host = CGRect(x: -1100, y: 80, width: 1000, height: 720)
    private let field = CGRect(x: -980, y: 130, width: 670, height: 30)
    private let list = CGRect(x: -1000, y: 114, width: 720, height: 190)
    private let status = CGRect(x: -1101, y: 780, width: 160, height: 21)

    @Test func directDispatchNeedsASupportedKeyAndAUniqueTarget() {
        let window = Window(pid: pid, id: 3, bounds: host)
        let action = SkydiveAction(target: "desktop_press")
        func key(_ combo: String, _ fields: Row = ["window_id": "w-3"]) -> CGKeyCode? {
            var args = fields
            args["combo"] = combo
            let key = SkydiveWindowKey(action, fields: args) {
                [.init(pid, "Editor"), .init(pid + 1, "Other"), .init(pid + 2, "Other")]
            }
            return key?.targets(window) == true ? key?.code : nil
        }
        #expect(key("Enter") == CGKeyCode(kVK_Return))
        #expect(key("Return", ["app": "Editor"]) == key("Enter"))
        #expect(key("Tab") == CGKeyCode(kVK_Tab))
        #expect(key("left") == CGKeyCode(kVK_LeftArrow))
        #expect(key("Space") == CGKeyCode(kVK_Space))
        #expect(key("Esc") == CGKeyCode(kVK_Escape))
        #expect(key("cmd+l") == CGKeyCode(kVK_ANSI_L))
        #expect(key("cmd+f") == CGKeyCode(kVK_ANSI_F))
        #expect(key("cmd++a") == nil)
        for combo in ["cmd+q", "a", "shift+enter", "cmd+return", "return+", "F1", "delete"] {
            #expect(key(combo) == nil)
        }
        #expect(key("return", [:]) == nil)
        #expect(key("return", ["window_id": "w-4"]) == nil)
        #expect(key("return", ["app": "Other"]) == nil)
        #expect(key("return", ["app": "Unknown"]) == nil)
        #expect(key("return", ["window_id": "w-3", "app": "Other"]) == nil)
        #expect(key("return", ["app": "Editor", "force": true]) == nil)
        #expect(key("return", ["window_id": "w-3", "count": 2]) == nil)
    }

    @Test func aNamedKeyCanPickTheFrontProcessOfOneInstallationOnly() {
        typealias Owner = SkydiveApplications.Owner
        func owner(_ pid: pid_t, _ path: String = "/Applications/Editor.app", _ identifier: String = "test.editor")
            -> Owner
        {
            let app = SkydiveApplications.Candidate(
                url: URL(fileURLWithPath: path), identifier: identifier, title: "Editor")
            return Owner(pid, "Editor", identifier: identifier, candidate: app)
        }
        func target(_ owners: [Owner]) -> Bool {
            let key = SkydiveWindowKey(
                .init(target: "desktop_press"), fields: ["app": "Editor", "combo": "Enter"],
                foregroundPID: pid, owners: { owners })
            return key?.targets(.init(pid: pid, id: 3, bounds: host)) == true
        }
        let instances = [owner(pid), owner(pid + 1)]
        #expect(Owner.unique("Editor", in: instances) == nil)
        #expect(target(instances))
        #expect(target(instances.reversed()))
        #expect(!target([owner(pid + 1), owner(pid + 2)]))
        #expect(!target([owner(pid), Owner(pid + 1, "Editor")]))
        #expect(!target([owner(pid), owner(pid + 1, "/Volumes/Other/Editor.app")]))
        #expect(!target([owner(pid), owner(pid + 1, "/Applications/Editor.app", "test.other")]))
    }

    @Test @MainActor func onlyShortLiteralTypingAtTheObservedEditorUsesDirectInput() {
        func eligible(_ text: String, extra: Row = [:], editor: String? = "@s:e1") -> Bool {
            var fields: Row = ["ref_id": "@s:e1", "text": text]
            fields.merge(extra) { _, new in new }
            return SkydiveWindowTyping.literal(.init(target: "desktop_type"), fields: fields, editor: editor) == text
        }
        #expect(eligible("søk / 文档 🎶"))
        #expect(!eligible("value", editor: nil))
        #expect(!eligible("value", editor: "@s:e2"))
        #expect(!eligible("value", extra: ["interval_ms": 100]))
        #expect(!eligible("value", extra: ["window_id": "w-1"]))
        #expect(!eligible("line\nbreak"))
        #expect(!eligible(""))
        #expect(!eligible(String(repeating: "a", count: 257)))
    }

    @Test func dedicatedProtocolsNeverTakeTheDirectKeyPath() {
        let fields = ["combo": "return", "window_id": "w-3"]
        var plan = SkydiveAction(target: "desktop_press")
        plan.planID = UUID()
        var frame = SkydiveAction(target: "desktop_press")
        frame.frameID = "frame"
        for action in [
            plan, frame, .init(target: "desktop_batch"), .init(target: "desktop_press", continuousID: UUID()),
            .init(target: "desktop_press", focusID: UUID()),
        ] {
            #expect(SkydiveWindowKey(action, fields: fields, owners: { [] }) == nil)
        }
    }

    @Test func insertionCannotMigrateOrFallThroughToAnotherTransport() throws {
        let action = SkydiveAction(target: "desktop_press")
        let original = Window(pid: pid, id: 3, bounds: host)
        let other = Window(pid: pid, id: 4, bounds: host)
        let popup = Window(pid: pid, id: 1, bounds: list)
        let app = try #require(
            SkydiveWindowKey(action, fields: ["app": "Editor", "combo": "return"], owners: { [.init(pid, "Editor")] }))
        let exact = try #require(
            SkydiveWindowKey(action, fields: ["window_id": "w-3", "combo": "return"], owners: { [] }))
        for key in [app, exact] {
            #expect(key.candidate(front: popup, following: original) == original)
            #expect(key.candidate(front: popup, following: nil) == popup)
            #expect(key.candidate(front: other, following: original) == other)
            let foreign = Window(pid: pid + 1, id: 5, bounds: list)
            #expect(key.candidate(front: foreign, following: original) == foreign)
            #expect(key.route(front: original, following: original) { _ in host } == .direct)
            #expect(key.route(front: original, following: nil) { _ in host } == .direct)
            #expect(key.route(front: original, following: nil) { _ in nil } == .changed)
            #expect(key.route(front: original, following: original) { _ in list } == .changed)
            #expect(key.route(front: other, following: original) { _ in host } == .changed)
            #expect(key.route(front: nil, following: original) { _ in host } == .changed)
        }
        #expect(app.route(front: popup, following: nil) { _ in host } == .standard)
        #expect(exact.route(front: other, following: nil) { _ in host } == .standard)
        #expect(exact.route(front: other, following: other) { _ in host } == .changed)
    }

    @Test func foregroundDeliveryRejectsObscuredOrChangedTargets() {
        let window = Window(pid: pid, id: 3, bounds: host)
        let target = row(3, host)
        func current(_ rows: [Row]) -> Bool {
            SkydiveWindowKey.current(window, visible: rows)
        }
        #expect(current([target]))
        #expect(SkydiveWindowKey.soleDestination(window, visible: [target]))
        #expect(!SkydiveWindowKey.soleDestination(window, visible: [target, row(4, list)]))
        #expect(!SkydiveWindowKey.soleDestination(window, visible: [row(4, list), target]))
        #expect(!SkydiveWindowKey.soleDestination(window, visible: [row(4, list, owner: pid + 1), target]))
        #expect(!current([target, row(4, host)]))
        #expect(!current([row(3, host, owner: pid + 1)]))
        #expect(!current([row(4, list), target]))
        #expect(!current([row(4, host)]))
    }

    private func row(_ id: CGWindowID, _ box: CGRect, owner: pid_t? = nil) -> Row {
        [
            kCGWindowOwnerPID as String: owner ?? pid, kCGWindowNumber as String: id, kCGWindowLayer as String: 0,
            kCGWindowIsOnscreen as String: true,
            kCGWindowBounds as String: ["X": box.minX, "Y": box.minY, "Width": box.width, "Height": box.height],
        ]
    }

    private func resolve(_ rows: [Row], peers: [CGRect] = []) -> Window? {
        Window.keyboard(pid: pid, bounds: host, editor: field, peers: peers, windows: rows)
    }

    @Test func onlyNonKeyAccessoryMetadataCanPassGeometryChecks() {
        func accessory(_ role: String, _ subrole: String, _ flags: [Bool]) -> Bool {
            Window.inactiveAccessory([role as NSString, subrole as NSString] + flags.map { NSNumber(value: $0) })
        }
        let inactive = [false, false, false]
        #expect(accessory("AXHelpTag", "AXUnknown", inactive))
        #expect(accessory("AXWindow", "AXUnknown", inactive))
        #expect(!accessory("AXWindow", "AXStandardWindow", inactive))
        #expect(!accessory("AXWindow", "AXDialog", inactive))
        #expect(!accessory("AXSheet", "AXUnknown", inactive))
        for index in inactive.indices {
            var flags = inactive
            flags[index] = true
            #expect(!accessory("AXWindow", "AXUnknown", flags))
        }
        #expect(!Window.inactiveAccessory([]))
    }

    @Test func completionAndStatusAreNotKeyboardDestinations() {
        let rows = [row(1, list), row(2, status), row(3, host)]
        #expect(resolve(rows) == Window(pid: pid, id: 3, bounds: host))
        let top = Window.front(pid: pid, windows: rows)
        #expect(top?.id == 1)
        #expect(top?.obstruction(focused: host)?.contains("smaller window") == true)
        #expect(top?.obstruction(focused: host.offsetBy(dx: 140, dy: 0))?.contains("separate window") == true)
        #expect(top?.obstruction(focused: list) == nil)
        #expect(top?.obstruction(focused: nil) == nil)
        #expect(top?.obstruction(focused: host.offsetBy(dx: host.width, dy: 0)) == nil)
        #expect(resolve(rows, peers: [list]) == nil)
        #expect(resolve(rows, peers: [host]) == nil)
    }

    @Test func ambiguousOrUnrelatedWindowsDoNotGrantKeyboardAccess() {
        let target = row(3, host)
        #expect(resolve([row(1, list, owner: pid + 1), target]) == nil)
        #expect(resolve([row(1, list), row(2, status, owner: pid + 1), target]) == nil)
        #expect(resolve([row(1, list), target, row(4, host)]) == nil)
        #expect(resolve([row(1, list.offsetBy(dx: 0, dy: 210)), target]) == nil)
        #expect(resolve([row(1, list), row(2, list), target]) == nil)
        #expect(resolve([row(1, status.offsetBy(dx: 0, dy: -100)), target]) == nil)
        #expect(resolve([row(1, list)]) == nil)
    }
}
