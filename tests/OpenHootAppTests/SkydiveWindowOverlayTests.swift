import AppKit
import Testing

@testable import OpenHootDesktop

/// Synthetic window lists only. No screen capture or Accessibility calls.
struct SkydiveWindowOverlayTests {
    private typealias Window = SkydiveLiveFrames.Window
    private let host = Window(pid: getpid() + 1, id: 41, bounds: CGRect(x: -800, y: 100, width: 800, height: 600))
    private let panel = CGRect(x: -760, y: 80, width: 350, height: 300)

    private func row(_ id: CGWindowID, _ bounds: CGRect, pid: pid_t? = nil, layer: Int = 3) -> [String: Any] {
        [
            kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid ?? host.pid,
            kCGWindowBounds as String: [
                "X": bounds.minX, "Y": bounds.minY, "Width": bounds.width, "Height": bounds.height,
            ],
            kCGWindowIsOnscreen as String: true, kCGWindowLayer as String: layer, kCGWindowAlpha as String: 1.0,
        ]
    }

    private func stack(_ layers: [[String: Any]]) throws -> SkydiveWindowOverlay {
        let windows = layers + [row(host.id, host.bounds, layer: 0)]
        return try #require(SkydiveWindowOverlay(host: host, windows: windows, focused: host.bounds))
    }

    @MainActor @Test func pointerFeedbackPreservesTextAndRealCoversStillBlockInput() throws {
        let display = CGRect(x: -1200, y: 0, width: 1200, height: 900)
        let layer = NSWindow.Level.popUpMenu.rawValue
        let pointer = row(42, display, pid: getpid(), layer: layer)
        let text = SkydiveWindowText(
            size: host.bounds.size,
            labels: [.init(text: "Draft", rect: CGRect(x: 100, y: 130, width: 80, height: 18))])
        let fields = ["window_id": "w-41", "window_xy": "120,140"]
        func scene(_ top: [[String: Any]]) throws -> SkydiveWindowOverlay {
            let windows = top + [row(host.id, host.bounds, layer: 0)]
            return try #require(
                SkydiveWindowOverlay(host: host, windows: windows, focused: host.bounds, isPointerPanel: { $0 == 42 }))
        }
        let visible = try scene([pointer])
        let unobscured = try stack([])
        #expect(visible == unobscured)
        #expect(visible.permits(fields))
        #expect(visible.merge(text, with: nil)?.labels.map(\.text) == ["Draft"])
        let cover = CGRect(x: -700, y: 220, width: 100, height: 50)
        for blocked in [
            try scene([pointer, row(43, cover, pid: getpid(), layer: layer)]),
            try scene([row(42, display, pid: host.pid + 1, layer: layer)]),
            try stack([pointer]),
        ] {
            #expect(blocked != visible)
            #expect(!blocked.permits(fields))
            #expect(blocked.merge(text, with: nil)?.labels.isEmpty == true)
        }
    }

    @Test func focusedTitleAccessoryMasksOnlyTheObscuredText() throws {
        let box = CGRect(x: -790, y: 104, width: 66, height: 22)
        let scene = try stack([row(42, box, layer: 0)])
        let text = SkydiveWindowText(
            size: host.bounds.size,
            labels: [
                .init(text: "Covered", rect: CGRect(x: 15, y: 10, width: 100, height: 18)),
                .init(text: "Visible", rect: CGRect(x: 140, y: 310, width: 80, height: 20)),
            ])
        #expect(scene.merge(text, with: nil)?.labels.map(\.text) == ["Visible"])
        #expect(scene.masks == [box])
        #expect(!scene.permits(["xy": "-752,112"]))
    }

    @Test func panelCoordinatesTakePriorityAndCoveredLabelsAreRemovedEvenOnRecognitionFailure() throws {
        let scene = try stack([row(42, panel)])
        #expect(scene.panel?.id == 42)
        let background = SkydiveWindowText(
            size: host.bounds.size,
            labels: [
                .init(text: "Uncovered", rect: CGRect(x: 410, y: 60, width: 100, height: 20)),
                .init(text: "Hidden", rect: CGRect(x: 85, y: 85, width: 25, height: 20)),
                .init(text: "Partially hidden", rect: CGRect(x: 385, y: 80, width: 100, height: 20)),
            ])
        let foreground = SkydiveWindowText(
            size: panel.size,
            labels: [
                .init(text: "Outside", rect: CGRect(x: 25, y: 5, width: 60, height: 15)),
                .init(text: "Visible", rect: CGRect(x: 25, y: 40, width: 60, height: 15)),
            ])
        let merged = try #require(scene.merge(background, with: foreground))
        #expect(merged.labels.map(\.text) == ["Visible", "Uncovered"])
        #expect(merged.labels.first?.rect == CGRect(x: 65, y: 20, width: 60, height: 15))
        let evidence = try #require(
            SkydiveScreenshotEvidence(
                window: host, text: merged, region: host.bounds, capturedAt: .now))
        let decoded = try JSONSerialization.jsonObject(with: Data(evidence.text.utf8)) as? [String: Any]
        #expect(decoded?["window_id"] as? String == "w-41")
        let overlay = try #require(decoded?["overlay"] as? [String: Any])
        #expect(overlay["window_id"] as? String == "w-42")
        #expect(overlay["bounds"] as? [Int] == [-760, 80, 350, 300])
        #expect((decoded?["xy"] as? [[String]])?.first == ["-705,128", "Visible"])
        #expect(scene.merge(background, with: nil)?.labels.map(\.text) == ["Uncovered"])
        #expect(scene.merge(background, with: background) == nil)
    }

    @Test func foreignOverlappingHiddenAndOffWindowPanelsAreNeverSelected() throws {
        let stranger = row(43, panel, pid: host.pid + 1)
        let secondary = row(42, panel)
        let hidden = try stack([stranger, secondary])
        #expect(hidden.panel == nil)
        #expect(!hidden.permits(["xy": "-738,128"]))
        #expect(!hidden.permits(["x": -738, "y": 128, "dy": -1]))
        #expect(!hidden.permits(["commands_json": #"[{"command":"mouse-wheel","args":{"x":-738,"y":128,"dy":-2}}]"#]))
        #expect(hidden.permits(["xy": "-28,400"]))
        #expect(try stack([secondary]).masks == nil)
        let cursor = row(
            47, CGRect(x: -715, y: 98, width: 9, height: 15), pid: host.pid + 1,
            layer: Int(CGWindowLevelForKey(.cursorWindow)))
        #expect(try stack([cursor, secondary]) == stack([secondary]))
        #expect(try stack([cursor, stranger, secondary]).panel == nil)
        #expect(try stack([secondary, stranger]).panel?.id == 42)
        #expect(try stack([stranger]).panel == nil)
        #expect(try stack([row(42, panel, layer: 8)]).panel == nil)
        #expect(try stack([row(42, panel.offsetBy(dx: -100, dy: 0))]).panel == nil)
        #expect(try stack([row(42, panel.offsetBy(dx: 0, dy: -100))]).panel == nil)
        #expect(try stack([row(42, host.bounds)]).panel == nil)
        let original = try stack([secondary])
        #expect(try stack([row(42, panel.offsetBy(dx: 0, dy: 3))]) != original)
        #expect(try stack([row(44, panel)]) != original)
        #expect(try stack([]) != original)
        let windows = [secondary, row(host.id, host.bounds, layer: 0)]
        #expect(SkydiveWindowOverlay(host: host, windows: windows, focused: nil) == nil)
        #expect(SkydiveWindowOverlay(host: host, windows: windows, focused: panel) == nil)
    }

    @Test func missingOrMovedPanelBlocksDispatchOnlyInsideItsFormerBounds() throws {
        let scene = try stack([row(42, panel)])
        let base = SkydiveWindowText(size: host.bounds.size, labels: [])
        let merged = try #require(scene.merge(base, with: nil))
        let evidence = try #require(
            SkydiveScreenshotEvidence(
                window: host, text: merged, region: host.bounds, capturedAt: .now))
        let moved = Window(pid: host.pid, id: 42, bounds: panel.offsetBy(dx: 1, dy: 0))
        let inputs: [[String: Any]] = [
            ["xy": "-725,125"], ["window_id": "w-41", "window_xy": "75,25"],
            ["window_id": "w-42", "window_xy": "35,45"],
            ["commands_json": #"[{"command":"mouse-click","args":{"xy":"-725,125"}}]"#],
        ]
        for fields in inputs {
            #expect(evidence.permitsPanelInput(fields) { $0 == host ? scene.panel : nil })
            #expect(!evidence.permitsPanelInput(fields) { _ in nil })
            #expect(!evidence.permitsPanelInput(fields) { _ in moved })
        }
        #expect(
            evidence.permitsPanelInput(["xy": "-80,125"]) { _ in
                Issue.record("Unrelated coordinates must not rescan the desktop")
                return nil
            })
    }

    @Test func caretMovementRetainsOnlyUnchangedRowsInTheSameWindow() async throws {
        let layers = try stack([row(42, panel)])
        let bitmap = try #require(
            CGContext(
                data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 3200,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let original = try #require(bitmap.makeImage())
        let text = SkydiveWindowText(
            size: host.bounds.size,
            labels: [
                .init(text: "Stable", rect: CGRect(x: 460, y: 60, width: 50, height: 20)),
                .init(text: "Obsolete", rect: CGRect(x: 460, y: 300, width: 50, height: 20)),
            ])
        let result = SkydiveLiveText(text: text, bands: .init(original))
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 470, y: 283, width: 1, height: 17))
        let blink = try #require(bitmap.makeImage())
        func frame(_ id: CGWindowID) -> SkydiveLiveFrames.Frame {
            .init(image: blink, pid: host.pid, windowID: id, bounds: host.bounds, capturedAt: .now)
        }
        let preserved = await layers.unchangedText(from: result, on: frame(host.id))
        #expect(preserved?.labels.map(\.text) == ["Stable"])
        #expect(await layers.unchangedText(from: result, on: frame(host.id + 1)) == nil)
    }
}
