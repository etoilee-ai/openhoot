import AppKit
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
