import AppKit
import Testing

@testable import OpenHootDesktop

/// Window-local coordinates only. No personal data, keyboard events or screen capture.
struct SkydiveWindowTextTests {
    private typealias Evidence = SkydiveScreenshotEvidence
    private let window = SkydiveLiveFrames.Window(
        pid: 17, id: 42, bounds: CGRect(x: -240, y: 11, width: 400, height: 300))

    @Test func sampledChangesAreLocalToOneWindowAndRegion() throws {
        let bitmap = try #require(
            CGContext(
                data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func observation() throws -> SkydiveFrameChange {
            let image = try #require(bitmap.makeImage())
            return try #require(SkydiveFrameChange(window: window, region: window.bounds, image: image))
        }
        let initial = try observation()
        #expect(initial.difference(from: nil) == nil)
        let same = try observation()
        #expect(same.difference(from: initial)?.contains("No visible changes") == true)
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 5, y: 285, width: 10, height: 10))
        let changed = try observation()
        #expect(changed.difference(from: same)?.contains("[-240,11,20,20]") == true)
        bitmap.fill(CGRect(x: 385, y: 5, width: 10, height: 10))
        bitmap.fill(CGRect(x: 25, y: 265, width: 10, height: 10))
        let separate = try observation()
        let regions = try #require(separate.difference(from: same))
        #expect(regions.contains("in 2 regions"))
        #expect(regions.contains("[-240,11,40,40] x2"))
        #expect(regions.contains("[140,291,20,20] x1"))
        let other = SkydiveLiveFrames.Window(pid: 18, id: 99, bounds: window.bounds)
        let frame = try #require(SkydiveFrameChange(window: other, region: other.bounds, image: bitmap.makeImage()!))
        #expect(frame.difference(from: changed) == nil)
    }

    @Test func measuredAppearanceUsesTheActualRegionAndSkipsEdgesAndDuplicates() throws {
        let bitmap = try #require(
            CGContext(
                data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 150, width: 400, height: 150))
        let image = try #require(bitmap.makeImage())
        let frame = try #require(
            SkydiveFrameChange(
                window: window, region: window.bounds, image: image,
                centers: [
                    CGPoint(x: -40, y: 60), CGPoint(x: 60, y: 100), CGPoint(x: 20, y: 161), CGPoint(x: 25, y: 263),
                ], measureRegions: true))
        let sample = try #require(
            Evidence(
                window: window, text: .init(size: window.bounds.size, labels: []), region: window.bounds,
                capturedAt: .now, frame: frame))
        let data = try #require(JSONSerialization.jsonObject(with: Data(sample.text.utf8)) as? [String: Any])
        #expect(data["uniform_center_rgb"] as? [String: String] == ["-40,60": "#F00", "25,263": "#00F"])
        #expect(sample.targets.references(["xy": "-40,60"]))
        #expect((data["approx_flat_regions_rgb_xywh"] as? [[Any]])?.count == 2)
    }

    @MainActor private final class FrontWindow {
        var current: SkydiveLiveFrames.Window?
        var recordingAllowed = true
        var accessibilityAllowed = true
    }

    @MainActor @Test func localTextRecognitionMapsAnAsymmetricShadowToWindowPoints() async throws {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 920, pixelsHigh: 680,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.clear(CGRect(x: 0, y: 0, width: 920, height: 680))
        NSColor.white.withAlphaComponent(0.85).setFill()
        NSRect(x: 59, y: 69, width: 802, height: 602).fill()
        NSColor.white.setFill()
        NSRect(x: 60, y: 70, width: 800, height: 600).fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.black, .font: NSFont.systemFont(ofSize: 32),
        ]
        let word = "Sample" as NSString
        let width = word.size(withAttributes: attrs).width
        word.draw(at: .init(x: 220 - width / 2, y: 350), withAttributes: attrs)
        word.draw(at: .init(x: 560 - width / 2, y: 590), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let front = FrontWindow()
        front.current = window
        let operation = SkydiveScreenshot(
            front: { 17 }, allowed: { front.recordingAllowed }, accessible: { front.accessibilityAllowed },
            binding: { _ in nil },
            frontWindow: { front.current })
        let call: SkydiveScreenshot.Call = { name, arguments in
            let body: Any
            let command: String
            if name == "desktop_list_windows" {
                command = "list-windows"
                body = [
                    [
                        "app_name": "Fixture", "id": "w-42", "pid": 17, "process_instance": "fixture-instance",
                        "is_focused": true, "visible": true, "minimized": false, "accessible": true,
                        "bounds": ["x": -240, "y": 11, "width": 400, "height": 300],
                    ] as [String: Any]
                ]
            } else {
                try #require(name == "desktop_screenshot")
                let fields = try #require(JSONSerialization.jsonObject(with: arguments) as? [String: Any])
                let path = try #require(fields["output_path"] as? String)
                try png.write(to: URL(fileURLWithPath: path))
                command = "screenshot"
                body = ["width": 920, "height": 680, "format": "png", "path": path]
            }
            return try JSONSerialization.data(withJSONObject: ["ok": true, "command": command, "data": body])
        }
        let beforeCapture = ContinuousClock.now
        let result = await operation.perform(
            ["window_id": "w-42"], isCurrent: { true }, temporaryRoot: { FileManager.default.temporaryDirectory },
            call: call)
        guard case .screenshot(let captured) = result else {
            Issue.record("Missing screenshot")
            return
        }
        #expect(captured == png)
        let evidence = try #require(operation.evidenceText)
        let data = try #require(JSONSerialization.jsonObject(with: Data(evidence.utf8)) as? [String: Any])
        #expect(data["window_id"] as? String == "w-42")
        #expect(data["bounds"] as? [Int] == [-240, 11, 400, 300])
        let rows = try #require(data["xy"] as? [[String]])
        let xy = try #require(rows.first { $0[1] == "Sample" && $0[0].hasPrefix("-") }?.first)
        let point = xy.split(separator: ",").compactMap { Int($0) }
        try #require(point.count == 2)
        #expect(abs(point[0] + 160) < 5 && abs(point[1] - 161) < 5)
        #expect(operation.canUseCoordinates(["xy": xy]))
        let command = #"{"command":"mouse-click","args":{"xy":"\#(xy)"}}"#
        #expect(operation.canUseCoordinates(["commands_json": "[\(command)]"]))
        #expect(!operation.canUseCoordinates(["commands_json": "[\(command),\(command)]"]))
        let position = CGPoint(x: point[0], y: point[1])
        let click = ["xy": xy]
        var previous = SkydiveObservedPoints(window: window, points: [position], capturedAt: beforeCapture)
        previous.invalidate()
        #expect(operation.canUseCoordinates(click, tool: "desktop_mouse_click", controls: previous))
        #expect(!operation.canUseCoordinates(click, tool: "desktop_mouse_move", controls: previous))
        front.current = .init(pid: 17, id: 43, bounds: window.bounds)
        #expect(!operation.canUseCoordinates(["xy": xy]))
        #expect(!operation.canUseCoordinates(["commands_json": "[\(command)]"]))
        #expect(operation.evidenceText == nil)
        front.current = window
        operation.invalidatePoints()
        #expect(!operation.canUseCoordinates(click, tool: "desktop_mouse_click", controls: previous))
        let refreshed = SkydiveObservedPoints(window: window, points: [position])
        #expect(operation.canUseCoordinates(click, tool: "desktop_mouse_click", controls: refreshed))
        #expect(
            !operation.canUseCoordinates(["commands_json": "[\(command)]"], tool: "desktop_batch", controls: refreshed))
        front.recordingAllowed = false
        #expect(!operation.canUseCoordinates(click, tool: "desktop_mouse_click", controls: refreshed))
        front.recordingAllowed = true
        front.accessibilityAllowed = false
        #expect(!operation.canUseCoordinates(click, tool: "desktop_mouse_click", controls: refreshed))
        front.accessibilityAllowed = true
        front.current = .init(pid: 17, id: 43, bounds: window.bounds)
        #expect(!operation.canUseCoordinates(click, tool: "desktop_mouse_click", controls: refreshed))
        _ = await operation.perform(
            ["window_id": "w-42"], isCurrent: { true }, temporaryRoot: { FileManager.default.temporaryDirectory },
            call: call)
        let mismatch = try #require(operation.evidenceText)
        #expect(mismatch.contains("w-42") && mismatch.contains("w-43"))
        #expect(!mismatch.contains("Sample") && !operation.canUseCoordinates(["xy": xy]))
        front.current = window
        #expect(!operation.canUseCoordinates(click, tool: "desktop_mouse_click", controls: refreshed))
        #expect(operation.evidenceText == nil)
        _ = await operation.perform(
            ["window_id": "w-42"], isCurrent: { false },
            temporaryRoot: { FileManager.default.temporaryDirectory },
            call: call)
        #expect(operation.evidenceText == nil)
        #expect(!operation.canUseCoordinates(["xy": xy]))
        operation.resetTurn()
        #expect(operation.evidenceText == nil)
        #expect(operation.canUseCoordinates(["xy": xy]))
    }

    @Test func onlyAnExactNewerObservationCanRefreshASharedClick() throws {
        let point = CGPoint(x: -180, y: 41)
        let now = ContinuousClock.now
        let old = SkydiveObservedPoints(window: window, points: [point], capturedAt: now - .seconds(15))
        var latest = SkydiveObservedPoints(window: window, points: [point], capturedAt: now)
        let relative = ["window_id": "w-42", "window_xy": "60,30"]
        let screen = ["xy": "-180,41"]
        let renewed = try #require(old.latestSharedClick(relative, other: latest))
        #expect(renewed.fresh(in: window, now: now))
        #expect(!renewed.fresh(in: window, now: now + .seconds(12)))
        #expect(!old.fresh(in: window, now: now))
        #expect(old.latestSharedClick(["xy": "-181,41"], other: latest) == nil)
        #expect(old.latestSharedClick(["xy": "-180,41", "window_id": "w-43"], other: latest) == nil)
        #expect(old.latestSharedClick(["window_xy": "60,30", "window_id": "w-43"], other: latest) == nil)
        let replacement = SkydiveObservedPoints(window: .init(pid: 17, id: 43, bounds: window.bounds), points: [point])
        #expect(old.latestSharedClick(screen, other: replacement) == nil)
        latest.invalidate()
        let consumed = try #require(latest.latestSharedClick(screen, other: old))
        #expect(!consumed.fresh(in: window, now: now))
    }

    @Test func supersededPointsNeedFreshEvidenceForEachEndpoint() {
        let old = SkydiveObservedPoints(window: window, points: [.init(x: -180, y: 41), .init(x: 0, y: 55)])
        var retired = SkydiveObservedPoints.Retired()
        retired.insert(old)
        let latest = SkydiveObservedPoints(window: window, points: [.init(x: 0, y: 55)])
        #expect(retired.allows(["xy": "0,55"], current: latest))
        #expect(retired.allows(["xy": "72,72"], current: latest))
        #expect(!retired.allows(["xy": "-180,41"], current: latest))
        #expect(!retired.allows(["window_id": "w-42", "window_xy": "60,30"], current: latest))
        #expect(!retired.allows(["from_xy": "0,55", "to_xy": "-180,41"], current: latest))
        let batch = #"[{"command":"mouse-click","args":{"xy":"-180,41"}}]"#
        #expect(!retired.allows(["commands_json": batch], current: latest))
        #expect(!retired.allows(["xy": "0,55"], current: nil))
    }

    @Test func displayRecognizesOnlyVisibleWindowPortionAtNativeScale() throws {
        let display = CGRect(x: -800, y: -100, width: 800, height: 500)
        let source = Evidence.Source(window: window, display: display)
        let bitmap = try #require(
            CGContext(
                data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(bitmap.makeImage())
        let result = try #require(source.crop(image))
        #expect(result.region == CGRect(x: -240, y: 11, width: 240, height: 300))
        #expect(result.image.width == 480 && result.image.height == 600)
        #expect(Evidence.Source(window: window, display: nil).crop(image) == nil)
        #expect(Evidence.Source(window: window, display: display.offsetBy(dx: 1500, dy: 0)).crop(image) == nil)
        #expect(Evidence.Source(window: window, display: display.insetBy(dx: 1, dy: 0)).crop(image) == nil)
    }

    @Test func coordinatesExpireOnMovementReplacementTimeoutAndMutation() throws {
        let now = ContinuousClock.now
        let text = SkydiveWindowText(
            size: window.bounds.size, labels: [.init(text: "Item", rect: .init(x: 40, y: 20, width: 40, height: 20))])
        var evidence = try #require(Evidence(window: window, text: text, region: window.bounds, capturedAt: now))
        #expect(evidence.targets.references(["xy": "-180, 41"]))
        #expect(evidence.targets.references(["window_id": "w-42", "window_xy": "60,30"]))
        #expect(!evidence.targets.references(["xy": "50,50"]))
        #expect(evidence.targets.fresh(in: window, now: now))
        #expect(!evidence.targets.fresh(in: nil, now: now))
        #expect(!evidence.targets.fresh(in: window, now: now + .seconds(12)))
        let changed: [SkydiveLiveFrames.Window] = [
            .init(pid: 18, id: 42, bounds: window.bounds),
            .init(pid: 17, id: 44, bounds: window.bounds),
            .init(pid: 17, id: 42, bounds: window.bounds.offsetBy(dx: 3, dy: 0)),
        ]
        for front in changed {
            #expect(!evidence.targets.fresh(in: front, now: now))
        }
        evidence.targets.invalidate()
        #expect(!evidence.targets.fresh(in: window, now: now))
    }

    @Test func labelsRespectRegionAndBudgetWithoutTruncatingJSON() throws {
        let rect = CGRect(x: 40, y: 20, width: 40, height: 20)
        var labels = [SkydiveWindowText.Label(text: "outside", rect: .init(x: -1, y: 0, width: 20, height: 20))]
        labels.append(.init(text: "bad\nlabel", rect: rect))
        labels += (0..<150).map { .init(text: "A\"标记\($0)", rect: rect) }
        let text = SkydiveWindowText(size: window.bounds.size, labels: labels)
        let evidence = try #require(Evidence(window: window, text: text, region: window.bounds, capturedAt: .now))
        #expect(evidence.text.count <= 1800)
        let data = try #require(JSONSerialization.jsonObject(with: Data(evidence.text.utf8)) as? [String: Any])
        let rows = try #require(data["xy"] as? [[String]])
        #expect(rows.first == ["-180,41", "A\"标记0"])
        #expect(rows.count < 150)
        #expect(
            Evidence(window: window, text: text, region: window.bounds.offsetBy(dx: 1, dy: 0), capturedAt: .now) == nil)
    }
}
