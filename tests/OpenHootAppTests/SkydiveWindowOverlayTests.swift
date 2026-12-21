import AppKit
import Testing

@testable import OpenHootDesktop
@testable import OpenHootPresentation
@testable import OpenHootViews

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

    @MainActor @Test func pointerFeedbackPreservesPixelsAndRealCoversStillBlockInput() throws {
        let display = CGRect(x: -1200, y: 0, width: 1200, height: 900)
        let layer = NSWindow.Level.popUpMenu.rawValue
        let pointer = row(42, display, pid: getpid(), layer: layer)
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
        let cover = CGRect(x: -700, y: 220, width: 100, height: 50)
        for blocked in [
            try scene([pointer, row(43, cover, pid: getpid(), layer: layer)]),
            try scene([row(42, display, pid: host.pid + 1, layer: layer)]),
            try stack([pointer]),
        ] {
            #expect(blocked != visible)
            #expect(!blocked.permits(fields))
        }
    }

    @Test @MainActor func compactIslandOnlyMasksItsVisibleRows() throws {
        let geometry = NotchGeometry(
            hasNotch: true, notchWidth: 184, rowHeight: 32, topInset: 0,
            centerX: -400, topY: 900, screenWidth: 800)
        let model = ActivityOverlayModel(geometry: geometry)
        let canvas = CGRect(origin: CGPoint(x: -694, y: 40), size: geometry.canvasSize)
        let island = ActivityOverlayPanel(
            contentRect: canvas, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        island.overlayModel = model
        island.isOpaque = false
        island.ignoresMouseEvents = true
        func scene(pid: pid_t = getpid(), y: CGFloat = 40) throws -> SkydiveWindowOverlay {
            var bounds = canvas
            bounds.origin.y = y
            let windows = [row(42, bounds, pid: pid), row(host.id, host.bounds, layer: 0)]
            return try #require(
                SkydiveWindowOverlay(
                    host: host, windows: windows, focused: host.bounds,
                    compactMaskHeight: { _ in island.compactMaskHeight }))
        }
        let fields = ["window_id": "w-41", "window_xy": "400,240"]
        let compact = try scene()
        #expect(compact.masks == [CGRect(x: -694, y: 100, width: canvas.width, height: 20)])
        #expect(!compact.permits(["xy": "-400,110"]))
        #expect(compact.permits(fields))
        #expect(try scene(y: 0).masks == [])
        #expect(try !scene(pid: host.pid + 1).permits(fields))
        island.ignoresMouseEvents = false
        #expect(try !scene().permits(fields))
        island.ignoresMouseEvents = true
        island.reviewing = true
        #expect(try !scene().permits(fields))
        island.reviewing = false
        model.menuOpen = true
        #expect(try !scene().permits(fields))
    }

    @Test func onlyVerifiedRecordingLayerIsExcludedFromWindowMask() throws {
        let display = CGRect(x: -1200, y: 0, width: 1200, height: 900)
        let level = Int(CGWindowLevelForKey(.mainMenuWindow))
        let system = host.pid + 1
        let indicator = row(42, display, pid: system, layer: level)
        let toolbar = CGRect(x: -700, y: 220, width: 100, height: 50)
        func scene(_ layers: [[String: Any]]) throws -> SkydiveWindowOverlay {
            let windows = layers + [row(host.id, host.bounds, layer: 0)]
            return try #require(
                SkydiveWindowOverlay(
                    host: host, windows: windows, focused: host.bounds,
                    isRecordingOverlay: { $0 == system && $1 == display }))
        }
        #expect(try stack([indicator]).masks == nil)
        #expect(try scene([indicator]).masks == [])
        #expect(try scene([indicator, row(43, toolbar, pid: system, layer: level)]).masks == [toolbar])
        #expect(try scene([indicator, row(44, display, pid: system + 1, layer: level)]).masks == nil)
        #expect(try scene([row(45, display, pid: system, layer: level + 1)]).masks == nil)
    }

    @Test func focusedTitleAccessoryMasksOnlyTheObscuredRegion() throws {
        let box = CGRect(x: -790, y: 104, width: 66, height: 22)
        let scene = try stack([row(42, box, layer: 0)])
        #expect(scene.masks == [box])
        #expect(!scene.permits(["xy": "-752,112"]))
    }

    @Test func targetComparisonRequiresVisibilityInBothViews() throws {
        let left = CGRect(x: -790, y: 104, width: 66, height: 22)
        let right = left.offsetBy(dx: 200, dy: 0)
        let earlier = try stack([row(42, left, layer: 0)])
        let later = try stack([row(42, right, layer: 0)])
        #expect(later.comparisonMasks(with: earlier) == [left, right])
        #expect(later.comparisonMasks(with: later) == [right])
        let modal = try stack([row(44, panel)])
        #expect(modal.comparisonMasks(with: later) == nil)
        #expect(later.comparisonMasks(with: modal) == nil)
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
}
