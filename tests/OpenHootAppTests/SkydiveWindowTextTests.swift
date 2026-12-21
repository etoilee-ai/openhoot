import AppKit
import Testing

@testable import OpenHootDesktop

/// Window-local coordinates only. No personal data, keyboard events or screen capture.
struct SkydiveWindowTextTests {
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

    @MainActor @Test func asymmetricWindowShadowIsExcludedFromTheDocumentCrop() async throws {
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
        NSGraphicsContext.restoreGraphicsState()
        let image = try #require(bitmap.cgImage)
        let bounds = CGRect(x: -240, y: 50, width: 400, height: 250)
        let preview = await SkydiveWorkspaceImage.encode(image, window: window, bounds: bounds)
        #expect(preview?.bounds == bounds)
    }

    @Test func coordinatesExpireOnMovementReplacementTimeoutAndMutation() throws {
        let now = ContinuousClock.now
        var evidence = SkydiveObservedPoints(window: window, points: [CGPoint(x: -180, y: 41)], capturedAt: now)
        #expect(evidence.references(["xy": "-180, 41"]))
        #expect(evidence.references(["window_id": "w-42", "window_xy": "60,30"]))
        #expect(!evidence.references(["xy": "50,50"]))
        #expect(evidence.fresh(in: window, now: now))
        #expect(!evidence.fresh(in: nil, now: now))
        #expect(!evidence.fresh(in: window, now: now + .seconds(12)))
        let changed: [SkydiveLiveFrames.Window] = [
            .init(pid: 18, id: 42, bounds: window.bounds),
            .init(pid: 17, id: 44, bounds: window.bounds),
            .init(pid: 17, id: 42, bounds: window.bounds.offsetBy(dx: 3, dy: 0)),
        ]
        for front in changed {
            #expect(!evidence.fresh(in: front, now: now))
        }
        evidence.invalidate()
        #expect(!evidence.fresh(in: window, now: now))
    }
}
