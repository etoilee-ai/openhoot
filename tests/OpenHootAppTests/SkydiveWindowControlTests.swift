import AppKit
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

/// Fabricated window records only. Never activate an app or send an AX action.
struct SkydiveWindowControlTests {
    private typealias Control = SkydiveWindowControl
    private let front = SkydiveLiveFrames.Window(
        pid: 900, id: 56, bounds: CGRect(x: -500, y: 100, width: 320, height: 550))

    @Test func longWindowListsKeepCompleteRecordsAndPrioritizeTheForeground() throws {
        var rows: [[String: Any]] = (1...40).map {
            ["id": "w-\($0)", "pid": 901, "title": String(repeating: "a", count: 80)]
        }
        rows.append(["id": "w-56", "pid": front.pid, "title": String(repeating: "\"长标题", count: 800)])
        let summary = try Control.summary(rows, front: front)
        #expect(summary.count <= 2200)
        let decoded = try #require(try JSONSerialization.jsonObject(with: Data(summary.utf8)) as? [[String: Any]])
        #expect(decoded.first?["id"] as? String == "w-56")
        #expect((decoded.first?["title"] as? String)?.last == "…")
        #expect(decoded.count > 1 && decoded.count < rows.count)
        #expect(decoded.dropFirst().compactMap { $0["id"] as? String } == (1..<decoded.count).map { "w-\($0)" })
        #expect(try Control.summary([], front: nil) == "[]")
    }

    @Test func focusNeedsTheExactIDAndAgreementOfBothWindowSystems() {
        func check(_ fields: [String: String], _ bounds: CGRect?, stillFront: Bool = true) -> SkydiveOutcome? {
            Control.focused(
                fields, front: front, focusedBounds: { $0 == front.pid ? bounds : nil },
                isFront: { $0 == front && stillFront })
        }
        let request = ["window_id": "w-56"]
        guard case .verified = check(request, front.bounds) else {
            Issue.record("An already focused window must not be raised again.")
            return
        }
        #expect(check(request, nil) == nil)
        #expect(check(request, front.bounds.offsetBy(dx: 1, dy: 0)) == nil)
        #expect(check(request, front.bounds, stillFront: false) == nil)
        #expect(check(["window_id": "w-57"], front.bounds) == nil)
        #expect(check(["window_id": "w-56", "title": "Other"], front.bounds) == nil)
        #expect(check(["app": "Editor"], front.bounds) == nil)
    }

    @Test func listingCannotAuthorizeAnotherWindowOrAnOldContext() throws {
        let id = UUID()
        let now = ContinuousClock.now
        var row: [String: Any] = [
            "id": "w-56", "pid": front.pid, "visible": true, "minimized": false, "accessible": true,
            "bounds": ["x": -500, "y": 100, "width": 320, "height": 550],
        ]
        func read() throws -> Control? {
            let body = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: [row]))
            return Control(listed: body, front: front, context: id, now: now)
        }
        let seen = try #require(try read())
        #expect(seen.current(in: front, context: id, now: now))
        #expect(!seen.current(in: front, context: UUID(), now: now))
        #expect(!seen.current(in: front, context: id, now: now + SkydiveObservedPoints.lifetime))
        #expect(!seen.current(in: .init(pid: front.pid, id: 57, bounds: front.bounds), context: id, now: now))
        for (key, value) in ["id": "w-57", "pid": 901, "minimized": true, "visible": false, "accessible": false]
            as [String: Any]
        {
            let original = row.updateValue(value, forKey: key)
            #expect(try read() == nil)
            row[key] = original
        }
        row["bounds"] = nil
        #expect(try read() == nil)
    }

    @Test func closingRequiresOneExactControlAndIndependentEvidenceOfDisappearance() {
        let request = ["window_id": "w-56", "window_control": "close"]
        #expect(Control.destination(request, observed: true, front: front) == front)
        #expect(Control.destination(request, observed: false, front: front) == nil)
        #expect(Control.destination(request, observed: true, front: nil) == nil)
        for (key, value) in ["window_id": "w-57", "window_control": "quit", "ref_id": "item"] {
            var changed = request
            changed[key] = value
            #expect(Control.destination(changed, observed: true, front: front) == nil)
        }
        let other = [kCGWindowNumber as String: CGWindowID(57)]
        let hidden: [String: Any] = [kCGWindowNumber as String: front.id, kCGWindowIsOnscreen as String: false]
        #expect(Control.disappeared(front.id, inventory: [other]))
        #expect(!Control.disappeared(front.id, inventory: [other, hidden]))
        #expect(!Control.disappeared(front.id, inventory: [other, [:]]))
        #expect(!Control.disappeared(front.id, inventory: []))
        #expect(!Control.disappeared(front.id, inventory: nil))
    }

    @Test func sameSizeStackedWindowsCannotShareAnAccessibilityTarget() {
        let target: [String: Any] = [
            kCGWindowNumber as String: front.id, kCGWindowOwnerPID as String: front.pid, kCGWindowLayer as String: 0,
            kCGWindowBounds as String: [
                "X": CGFloat(-500), "Y": CGFloat(100), "Width": CGFloat(320), "Height": CGFloat(550),
            ],
        ]
        var other = target
        other[kCGWindowNumber as String] = front.id + 1
        #expect(Control.unique(front, visible: [target]))
        #expect(!Control.unique(front, visible: [target, other]))
        #expect(!Control.unique(front, visible: [other, target]))
        #expect(!Control.unique(front, visible: [other]))
        #expect(!Control.unique(front, visible: nil))
    }
}
