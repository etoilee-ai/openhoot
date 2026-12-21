import AppKit
import CoreVideo
import ImageIO
import OpenHootContracts
import ScreenCaptureKit
import Testing

@testable import OpenHootDesktop

/// In-memory bitmaps only. No AX queries, permission checks, or desktop captures.
struct SkydiveWorkspaceImageTests {
    private let window = SkydiveLiveFrames.Window(
        pid: 77, id: 10, bounds: CGRect(x: -320, y: 12, width: 200, height: 120))
    private let body = CGRect(x: -310, y: 42, width: 180, height: 90)

    private func bitmap(width: Int, height: Int, inset: Int = 0) throws -> CGImage {
        let bitmap = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.clear(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        bitmap.fill(CGRect(x: inset, y: inset, width: width - inset * 2, height: height - inset * 2))
        bitmap.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        bitmap.fill(CGRect(x: inset + 20, y: inset, width: 360, height: 180))
        return try #require(bitmap.makeImage())
    }

    private func image(width: Int, height: Int, inset: Int = 0) throws -> Data {
        let bytes = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        let pixels = try bitmap(width: width, height: height, inset: inset)
        CGImageDestinationAddImage(writer, pixels, nil)
        try #require(CGImageDestinationFinalize(writer))
        return bytes as Data
    }

    private func translatedImage(shift: Int, panel: Bool = false) throws -> CGImage {
        let bitmap = try #require(
            CGContext(
                data: nil, width: 256, height: 192, bitsPerComponent: 8, bytesPerRow: 1024,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 256, height: 192))
        bitmap.setFillColor(gray: 0, alpha: 1)
        for i in 0..<60 {
            let x = i * 73 % 252
            let y = (i * i * 3 + 9 * i) % 184
            bitmap.fill(CGRect(x: x + shift, y: y, width: 16, height: 24))
        }
        if panel {
            bitmap.setFillColor(red: 0, green: 0.5, blue: 1, alpha: 1)
            bitmap.fill(CGRect(x: 78, y: 52, width: 100, height: 88))
        }
        return try #require(bitmap.makeImage())
    }

    @Test func animatedFillNeedsDistinctStationaryDetailAtThePublishedScale() async throws {
        let rect = CGRect(x: -280, y: 40, width: 640, height: 480)
        let point = CGPoint(x: rect.minX + 220, y: rect.minY + 310)
        func view(_ brightness: CGFloat, offset: Int? = 0, covered: Bool = false) throws -> CGImage {
            let context = try #require(
                CGContext(
                    data: nil, width: 1280, height: 960, bitsPerComponent: 8, bytesPerRow: 5120,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: brightness, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 1280, height: 960))
            if let offset {
                context.setFillColor(gray: 0.08, alpha: 1)
                for x in stride(from: 407, to: 470, by: 16) {
                    context.fill(CGRect(x: x + offset, y: 326, width: 8, height: 28))
                }
            }
            if covered {
                context.setFillColor(gray: 0.4, alpha: 1)
                context.fill(CGRect(x: 428, y: 324, width: 24, height: 32))
            }
            return try #require(context.makeImage())
        }
        let window = SkydiveLiveFrames.Frame(
            image: try view(0.87), pid: 42, windowID: 7, bounds: rect, capturedAt: .now)
        let document = rect.insetBy(dx: 0, dy: 42)
        let preview = try #require(await SkydiveWorkspaceImage.encode(window, bounds: document))
        func matches(_ image: CGImage, at target: CGPoint) async -> Bool {
            guard let crop = image.cropping(to: CGRect(x: 0, y: 84, width: 1280, height: 792)) else { return false }
            return await SkydiveFrameAlignment.stationaryLabel(
                preview.png, pixels: preview.pixels, bounds: document, current: crop, at: target)
        }
        #expect(await matches(try view(0.94), at: point))
        let latest = try #require(view(0.94).cropping(to: CGRect(x: 0, y: 84, width: 1280, height: 792)))
        func both(_ destination: CGPoint) async -> Bool {
            await SkydiveFrameAlignment.stationaryTargets(
                preview.png, pixels: preview.pixels, bounds: document, current: latest,
                points: [point, destination], masks: [], sharedPixels: preview.pixels)
        }
        #expect(await both(CGPoint(x: point.x + 4, y: point.y)))
        #expect(await !both(CGPoint(x: point.x, y: point.y + 60)))
        #expect(await !matches(try view(0.94), at: .init(x: point.x, y: point.y + 60)))
        #expect(await !matches(try view(0.94, offset: 4), at: point))
        #expect(await !matches(try view(0.94, offset: nil), at: point))
        #expect(await !matches(try view(0.94, covered: true), at: point))
        #expect(await !matches(try view(0.4), at: point))
    }

    @Test func onlyTheMotionEndpointCanMoveInsideAnOtherwiseStableDetailedPatch() async throws {
        let bounds = window.bounds
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        func view(shift: Int) throws -> CGImage {
            let context = try #require(
                CGContext(
                    data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 800,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 0.15, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
            context.setFillColor(gray: 0.95, alpha: 1)
            for x in [72, 90, 106, 124] {
                for y in [32, 50, 65, 80] {
                    context.fill(CGRect(x: x, y: y + shift, width: 7, height: 7))
                }
            }
            return try #require(context.makeImage())
        }
        let frame = SkydiveLiveFrames.Frame(
            image: try view(shift: 0), pid: window.pid, windowID: window.id, bounds: bounds, capturedAt: .now)
        let encoded = await SkydiveWorkspaceImage.nativePreview(frame, window: window, masks: [])
        let preview = try #require(encoded)
        func matches(_ shift: Int, motion: CGPoint?) async throws -> Bool {
            await SkydiveFrameAlignment.stationaryTargets(
                preview.png, pixels: preview.pixels, bounds: bounds, current: try view(shift: shift),
                points: [point], masks: [], sharedPixels: preview.pixels, motionTarget: motion)
        }
        #expect(try await matches(2, motion: point))
        #expect(try await matches(4, motion: point))
        #expect(try await !matches(4, motion: nil))
        #expect(try await !matches(4, motion: .zero))
        #expect(try await !matches(45, motion: point))
    }

    @Test func movingHighlightsRequireAnUncoveredIconWithMatchingContours() async throws {
        let bounds = window.bounds
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        func view(_ sparkle: Int, shift: Int = 0) throws -> CGImage {
            let context = try #require(
                CGContext(
                    data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 800,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            for (x, y, w, h, shade) in [
                (0, 0, 200, 120, 0.1), (62 + shift, 32, 76, 56, 0.45),
                (78 + shift, 56, 44, 8, 0.8), (sparkle, 56, 4, 8, 1.0),
            ] {
                context.setFillColor(gray: shade, alpha: 1)
                context.fill(CGRect(x: x, y: y, width: w, height: h))
            }
            return try #require(context.makeImage())
        }
        let frame = SkydiveLiveFrames.Frame(
            image: try view(80), pid: window.pid, windowID: window.id, bounds: bounds, capturedAt: .now)
        let encoded = await SkydiveWorkspaceImage.nativePreview(frame, window: window, masks: [])
        let preview = try #require(encoded)
        func matches(_ image: CGImage, masks: [CGRect] = []) async -> Bool {
            await SkydiveFrameAlignment.stationaryLabel(
                preview.png, pixels: preview.pixels, bounds: bounds, current: image, at: point, masks: masks)
        }
        #expect(await matches(try view(36)))
        #expect(await !matches(try view(98)))
        #expect(await !matches(try view(36, shift: 2)))
        #expect(await !matches(try view(36), masks: [CGRect(x: point.x + 32, y: point.y, width: 6, height: 8)]))
    }

    @Test func aMovingBackgroundCanLeaveFineLetteringInPlace() async throws {
        let bounds = window.bounds
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        func view(_ stripe: Int, shift: Int = 0, changed: Bool = false) throws -> CGImage {
            let context = try #require(
                CGContext(
                    data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 800,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 0.14, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
            context.setFillColor(gray: 0.30, alpha: 1)
            context.fill(CGRect(x: stripe, y: 0, width: 6, height: 120))
            context.setFillColor(gray: 0.98, alpha: 1)
            for x in [80, 90, 103, 115] {
                context.fill(CGRect(x: x + shift, y: 50, width: 3, height: 20))
                context.fill(CGRect(x: x + shift, y: changed && x == 103 ? 50 : 67, width: 8, height: 3))
            }
            return try #require(context.makeImage())
        }
        let frame = SkydiveLiveFrames.Frame(
            image: try view(76), pid: window.pid, windowID: window.id, bounds: bounds, capturedAt: .now)
        let cover = CGRect(x: bounds.minX + 60, y: bounds.minY, width: 80, height: 15)
        let original = await SkydiveWorkspaceImage.nativePreview(frame, window: window, masks: [cover])
        let preview = try #require(original)
        func matches(_ image: CGImage, masks: [CGRect] = [], shared: [Int] = [0, 0, 80, 48]) async -> Bool {
            await SkydiveFrameAlignment.stationaryLabel(
                preview.png, pixels: preview.pixels, bounds: bounds, current: image, at: point,
                masks: [cover] + masks, sharedPixels: shared)
        }
        #expect(await matches(try view(100)))
        #expect(await !matches(try view(100, shift: 1)))
        #expect(await !matches(try view(100, changed: true)))
        #expect(await !matches(try view(100), masks: [CGRect(origin: point, size: CGSize(width: 2, height: 2))]))
        // Just beyond the local two-pixel padding, but inside the compact
        // receipt's expanded side and top margins, respectively.
        for edge in [
            CGRect(x: point.x + 27, y: point.y, width: 1, height: 1),
            CGRect(x: point.x, y: point.y - 20, width: 1, height: 1),
        ] {
            #expect(await matches(try view(100), masks: [edge], shared: preview.pixels))
            #expect(await !matches(try view(100), masks: [edge]))
        }
    }

    @Test func tintedFillKeepsTheSameLetteringButCannotHideDisplacement() async throws {
        let bounds = window.bounds
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        func view(_ green: CGFloat, shift: Int = 0, covered: Bool = false) throws -> CGImage {
            let context = try #require(
                CGContext(
                    data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 800,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(red: 0.1, green: green, blue: 0.25, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
            context.setFillColor(red: 0.95, green: 0.4, blue: 0.22, alpha: 1)
            for x in [86, 95, 104, 113] {
                context.fill(CGRect(x: x + shift, y: 52, width: 4, height: 16))
            }
            if covered {
                context.setFillColor(gray: 0.2, alpha: 1)
                context.fill(CGRect(x: 94, y: 50, width: 12, height: 20))
            }
            return try #require(context.makeImage())
        }
        let frame = SkydiveLiveFrames.Frame(
            image: try view(0.4), pid: window.pid, windowID: window.id, bounds: bounds, capturedAt: .now)
        let original = await SkydiveWorkspaceImage.nativePreview(frame, window: window, masks: [])
        let preview = try #require(original)
        func matches(_ image: CGImage) async -> Bool {
            await SkydiveFrameAlignment.stationaryLabel(
                preview.png, pixels: preview.pixels, bounds: bounds, current: image, at: point)
        }
        #expect(await matches(try view(0.53)))
        #expect(await !matches(try view(0.53, shift: 1)))
        #expect(await !matches(try view(0.53, covered: true)))
        #expect(await !matches(try view(0.7)))
    }

    @Test func aPlainCenterRequiresTheSameEnclosingRowAndDistinctLabel() async throws {
        let bounds = window.bounds
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        func view(_ shade: CGFloat, row: Int = 0, label: Int? = 0, cover: Bool = false) throws -> CGImage {
            let context = try #require(
                CGContext(
                    data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 800,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 0.12, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
            context.setFillColor(gray: shade, alpha: 1)
            context.fill(CGRect(x: 12, y: 36 + row, width: 176, height: 48))
            context.setFillColor(gray: 0.95, alpha: 1)
            if let label {
                for x in [24, 37, 50] {
                    context.fill(CGRect(x: x + label, y: 50, width: 4, height: 20))
                }
            }
            if cover { context.fill(CGRect(x: 95, y: 56, width: 10, height: 8)) }
            return try #require(context.makeImage())
        }
        let frame = SkydiveLiveFrames.Frame(
            image: try view(0.35), pid: window.pid, windowID: window.id, bounds: bounds, capturedAt: .now)
        let original = await SkydiveWorkspaceImage.nativePreview(frame, window: window, masks: [])
        let preview = try #require(original)
        func matches(_ image: CGImage, masks: [CGRect] = []) async -> Bool {
            await SkydiveFrameAlignment.stationaryLabel(
                preview.png, pixels: preview.pixels, bounds: bounds, current: image, at: point, masks: masks)
        }
        #expect(await matches(try view(0.4)))
        #expect(await !matches(try view(0.4, label: 1)))
        #expect(await !matches(try view(0.4, row: 1)))
        #expect(await !matches(try view(0.4, label: nil)))
        #expect(await !matches(try view(0.4, cover: true)))
        #expect(await !matches(try view(0.4), masks: [CGRect(x: bounds.minX + 20, y: point.y, width: 10, height: 10)]))
    }

    @Test func aTexturedRowNeedsTheSameInteriorAndLabelAtCompactScale() async throws {
        let bounds = CGRect(x: -720, y: 42, width: 1000, height: 600)
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        func view(phase: Int, offset: Int = 0, shift: Int = 0, filled: Bool = false) throws -> CGImage {
            let context = try #require(
                CGContext(
                    data: nil, width: 320, height: 192, bitsPerComponent: 8, bytesPerRow: 1280,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 0.1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 192))
            context.setFillColor(gray: 0.38, alpha: 1)
            context.fill(CGRect(x: 114, y: 84 + shift, width: 92, height: 24))
            context.setFillColor(gray: 0.41, alpha: 1)
            context.fill(CGRect(x: 152 + phase, y: 84 + shift, width: 6, height: 24))
            context.setFillColor(gray: 0.91, alpha: 1)
            for x in [121, 127, 133] {
                context.fill(CGRect(x: x + offset, y: 90 + shift, width: 3, height: 12))
            }
            if filled { context.fill(CGRect(x: 157, y: 93, width: 6, height: 6)) }
            return try #require(context.makeImage())
        }
        let bytes = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try view(phase: 0), nil)
        try #require(CGImageDestinationFinalize(writer))
        func matches(_ image: CGImage) async -> Bool {
            await SkydiveFrameAlignment.stationaryLabel(
                bytes as Data, pixels: [0, 0, 320, 192], bounds: bounds, current: image, at: point)
        }
        #expect(await matches(try view(phase: 9)))
        #expect(await !matches(try view(phase: 9, offset: 1)))
        #expect(await !matches(try view(phase: 9, shift: 1)))
        #expect(await !matches(try view(phase: 9, filled: true)))
    }

    @Test func centeredAnimationNeedsConsistentDetailAndAVisibleClickPatch() async throws {
        let bounds = window.bounds
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        let distant = CGRect(x: bounds.minX, y: bounds.minY, width: 32, height: 16)
        func view(_ scale: CGFloat, shifted: CGFloat = 0, replaced: Bool = false) throws -> CGImage {
            let context = try #require(
                CGContext(
                    data: nil, width: 400, height: 240, bitsPerComponent: 8, bytesPerRow: 1600,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 0.65, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 240))
            context.translateBy(x: 200 + shifted * 2, y: 120)
            context.scaleBy(x: scale * 2, y: scale * 2)
            context.setFillColor(gray: 0.18, alpha: 1)
            context.fillEllipse(in: CGRect(x: -12, y: -12, width: 24, height: 24))
            context.setFillColor(gray: 0.65, alpha: 1)
            context.fill(CGRect(x: -8, y: -2, width: 16, height: 4))
            if !replaced { context.fill(CGRect(x: -2, y: -8, width: 4, height: 16)) }
            return try #require(context.makeImage())
        }
        let frame = SkydiveLiveFrames.Frame(
            image: try view(1), pid: window.pid, windowID: window.id, bounds: bounds, capturedAt: .now)
        let original = await SkydiveWorkspaceImage.nativePreview(frame, window: window, masks: [distant])
        let preview = try #require(original)
        func matches(_ image: CGImage, extra: [CGRect] = []) async -> Bool {
            await SkydiveFrameAlignment.stationaryLabel(
                preview.png, pixels: preview.pixels, bounds: bounds, current: image, at: point, masks: [distant] + extra
            )
        }
        #expect(await matches(try view(1.15)))
        #expect(await matches(try view(1.35)))
        #expect(await matches(try view(0.9)))
        #expect(await !matches(try view(1.15, shifted: 3)))
        #expect(await !matches(try view(1.35, shifted: 1)))
        #expect(await !matches(try view(1.35, replaced: true)))
        #expect(await !matches(try view(1.15, replaced: true)))
        let cover = CGRect(x: point.x + 4, y: point.y + 2, width: 5, height: 6)
        #expect(await !matches(try view(1.15), extra: [cover]))
        let edge = CGRect(x: point.x + 25, y: point.y, width: 6, height: 6)
        #expect(await !matches(try view(1), extra: [edge]))
    }

    @Test func translatedContentMustAgreeInTheCenterAndAcrossTheViewport() async throws {
        func frame(shift: Int, panel: Bool = false) throws -> SkydiveActionPreview {
            let data = NSMutableData()
            let writer = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(writer, try translatedImage(shift: shift, panel: panel), nil)
            try #require(CGImageDestinationFinalize(writer))
            return .init(
                png: data as Data, context: UUID(), window: 7, bounds: [0, 0, 256, 192],
                frameID: "bbbbbbbbbbbb", pixelBounds: [0, 0, 256, 192])
        }
        let a = try frame(shift: 0)
        let b = try frame(shift: 24)
        let c = try frame(shift: 24, panel: true)
        #expect(await SkydiveFrameAlignment.supportsForecast(a, b))
        #expect(await !SkydiveFrameAlignment.supportsForecast(a, c))
        #expect(await SkydiveFrameAlignment.supportsForecast(a, a))
    }

    @Test func consecutivePansCarryMotionBeyondOneShiftButNeverThroughAPanel() async throws {
        let start = ContinuousClock.now
        let rect = CGRect(x: 0, y: 0, width: 256, height: 192)
        func grid(_ shift: Int) throws -> SkydiveFrameAlignment.Grid {
            try #require(SkydiveFrameAlignment.Grid(try translatedImage(shift: shift), content: rect))
        }
        let first = try grid(0)
        let last = try grid(96)
        #expect(await !first.translates(to: last))
        for panel in [false, true] {
            var monitor = SkydiveFrameAlignment.Monitor()
            monitor.track = .init(id: "start", baseline: first)
            for index in 0..<4 {
                let frame = SkydiveLiveFrames.Frame(
                    image: try translatedImage(shift: index * 24, panel: panel && index == 2),
                    pid: window.pid, windowID: window.id, bounds: rect, capturedAt: start + .milliseconds(100 * index))
                monitor = await monitor.reading(frame, document: nil)
            }
            let track = try #require(monitor.track)
            let connected = await track.connects(from: "start", to: last, at: start + .milliseconds(400))
            #expect(connected == !panel)
        }
    }

    @Test func steeringToleratesAccumulatedPeripheralAnimationButNeverBridgesACentralPanel() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 256, height: 192)
        func grid(_ strip: Int, panel: Bool = false) throws -> SkydiveFrameAlignment.Grid {
            let bitmap = try #require(
                CGContext(
                    data: nil, width: 256, height: 192, bitsPerComponent: 8, bytesPerRow: 1024,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            bitmap.draw(try translatedImage(shift: 0, panel: panel), in: bounds)
            bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: strip, height: 192))
            let image = try #require(bitmap.makeImage())
            return try #require(SkydiveFrameAlignment.Grid(image, content: bounds))
        }
        let first = try grid(0)
        let prior = try grid(24)
        let next = try grid(28)
        let covered = try grid(28, panel: true)
        #expect(await !first.supportsSteering(via: nil, to: next))
        #expect(await first.supportsSteering(via: prior, to: next))
        #expect(await !first.supportsSteering(via: prior, to: covered))
        #expect(await !first.supportsSteering(via: covered, to: covered))
    }

    @Test @MainActor func holdMonitorConfirmsSceneBreaksAndIgnoresPansAndFlashes() async throws {
        func sample(
            shift: Int = 0, panel: Bool = false, chrome: Bool = false, shade: CGFloat = 1,
            capturedAt: ContinuousClock.Instant = .now
        ) throws
            -> SkydiveLiveFrames.Frame
        {
            let image = try #require(
                CGContext(
                    data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 800,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            image.setFillColor(gray: shade, alpha: 1)
            image.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
            if chrome {
                image.setFillColor(gray: 0, alpha: 1)
                image.fill(CGRect(x: 0, y: 90, width: 200, height: 30))
            }
            if panel {
                image.setFillColor(gray: 0, alpha: 1)
                image.fill(CGRect(x: 51, y: 19, width: 98, height: 52))
            }
            if shift >= 0 {
                image.setFillColor(gray: 0.6, alpha: 1)
                for x in stride(from: shift - 24, to: 200, by: 24) {
                    image.fill(CGRect(x: x, y: 0, width: 12, height: 90))
                }
            }
            return .init(
                image: try #require(image.makeImage()), pid: window.pid, windowID: window.id,
                bounds: window.bounds, capturedAt: capturedAt)
        }
        let base = try sample(shift: -1)
        let overlay = try sample(shift: -1, panel: true)
        var monitor = await SkydiveFrameAlignment.Monitor().reading(base, document: body)
        monitor = await monitor.reading(try sample(shift: -1, chrome: true), document: body)
        #expect(!monitor.verifying)
        let firstChange = await monitor.reading(overlay, document: body)
        #expect(firstChange.verifying && !firstChange.interrupted)
        let flash = await firstChange.reading(base, document: body)
        #expect(!flash.verifying && !flash.interrupted)
        let settled = await firstChange.reading(overlay, document: body)
        #expect(settled.interrupted)
        let next = try sample(shift: -1, shade: 0)
        let cut = await monitor.reading(next, document: body).reading(next, document: body)
        #expect(cut.interrupted)
        let between = try sample(shift: -1, shade: 0.5)
        let transition = await monitor.reading(between, document: body).reading(next, document: body)
        #expect(transition.verifying && !transition.interrupted)
        #expect(await transition.reading(next, document: body).interrupted)
        let area = SkydiveWorkspaceImage.Area(window: window, node: AXUIElementCreateApplication(77), bounds: body)
        let watch = SkydiveLiveObserver.MotionWatch(context: UUID(), scope: .document(area)) { frame, deadline in
            frame.capturedAt == overlay.capturedAt && deadline > frame.capturedAt
        }
        watch.offer(try sample(shift: -1, capturedAt: overlay.capturedAt - .seconds(1)))
        watch.offer(overlay)
        watch.offer(try sample(shift: -1, capturedAt: overlay.capturedAt - .milliseconds(1)))
        let deadline = ContinuousClock.now + .milliseconds(400)
        while !watch.shouldRelease && .now < deadline { await Task.yield() }
        #expect(watch.shouldRelease)
        let pan = await SkydiveFrameAlignment.Monitor().reading(try sample(), document: body)
            .reading(try sample(shift: 11), document: body)
        #expect(!pan.verifying && !pan.interrupted)
    }

    @Test func motionTrackRequiresAnUnbrokenSequenceFromTheActualSample() async throws {
        let start = ContinuousClock.now
        let original = try bitmap(width: 200, height: 120)
        let rect = CGRect(x: 0, y: 0, width: 200, height: 120)
        let grid = try #require(SkydiveFrameAlignment.Grid(original, content: rect))
        func sample(_ offset: Int, _ image: CGImage) -> SkydiveLiveFrames.Frame {
            .init(
                image: image, pid: window.pid, windowID: window.id, bounds: window.bounds,
                capturedAt: start + .milliseconds(offset))
        }
        var monitor = SkydiveFrameAlignment.Monitor()
        monitor.track = .init(id: "start", baseline: grid)
        monitor = await monitor.reading(sample(0, original), document: nil)
            .reading(sample(100, original), document: nil)
        let track = try #require(monitor.track)
        let end = start + .milliseconds(200)
        #expect(await track.connects(from: "start", to: grid, at: end))
        #expect(await !track.connects(from: "other", to: grid, at: end))
        #expect(await track.connects(from: "sample", sample: start, to: grid, at: end))
        #expect(await !track.connects(from: "sample", sample: start + .milliseconds(5), to: grid, at: end))
        #expect(await !track.connects(from: "start", to: grid, at: start + .seconds(1)))
        let cut = try bitmap(width: 200, height: 120, inset: 75)
        let replaced = await monitor.reading(sample(200, cut), document: nil)
            .reading(sample(300, original), document: nil).reading(sample(400, original), document: nil)
        let after = try #require(replaced.track)
        #expect(await !after.connects(from: "start", to: grid, at: start + .milliseconds(500)))
        #expect(await !after.connects(from: "sample", sample: start, to: grid, at: start + .milliseconds(500)))
        let gap = await monitor.reading(sample(500, original), document: nil)
            .reading(sample(600, original), document: nil)
        let expired = try #require(gap.track)
        #expect(await !expired.connects(from: "start", to: grid, at: start + .milliseconds(700)))
    }

    private func checkContent(_ png: Data) throws {
        let decoded = try #require(NSBitmapImageRep(data: png))
        #expect(decoded.pixelsWide == 360 && decoded.pixelsHigh == 180)
        for x in [0, 359] {
            for y in [0, 179] {
                let color = try #require(decoded.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                #expect(color.blueComponent > 0.95 && color.redComponent < 0.05)
            }
        }
    }

    @Test func nativePreviewExcludesObscuredPixelsAndRejectsAnotherWindow() async throws {
        let frame = SkydiveLiveFrames.Frame(
            image: try bitmap(width: 400, height: 240), pid: window.pid, windowID: window.id,
            bounds: window.bounds, capturedAt: .now)
        let mask = CGRect(x: -285, y: 26, width: 60, height: 34)
        let prepared = await SkydiveWorkspaceImage.nativePreview(frame, window: window, masks: [mask])
        let image = try #require(prepared)
        let bitmap = try #require(NSBitmapImageRep(data: image.png))
        let x = image.pixels[0] + image.pixels[2] / 3
        let top = image.pixels[1] + image.pixels[3] / 4
        let hidden = try #require(bitmap.colorAt(x: x, y: top)?.usingColorSpace(.deviceRGB))
        let visible = try #require(bitmap.colorAt(x: x, y: top + image.pixels[3] / 2)?.usingColorSpace(.deviceRGB))
        #expect(hidden.redComponent < 0.02 && hidden.blueComponent < 0.02 && hidden.greenComponent < 0.02)
        #expect(visible.blueComponent > 0.95)
        let replaced = SkydiveLiveFrames.Window(pid: window.pid, id: window.id + 1, bounds: window.bounds)
        let stale = await SkydiveWorkspaceImage.nativePreview(frame, window: replaced, masks: [])
        #expect(stale == nil)
    }

    @Test func retinaContentExcludesChromeAndShadowsOnNegativeOriginDisplay() async throws {
        for inset in [0, 8] {
            let png = try image(width: 400 + inset * 2, height: 240 + inset * 2, inset: inset)
            let encoded = await SkydiveWorkspaceImage.encode(png, window: window, bounds: body)
            try checkContent(#require(encoded?.png))
        }
    }

    @Test func decodedMCPImageKeepsTheSamePrivateCropAndGetsANewFrameID() async throws {
        for inset in [0, 8] {
            let width = 400 + inset * 2
            let height = 240 + inset * 2
            let pixels = try bitmap(width: width, height: height, inset: inset)
            let png = try image(width: width, height: height, inset: inset)
            let original = await SkydiveWorkspaceImage.encode(png, window: window, bounds: body)
            let direct = await SkydiveWorkspaceImage.encode(pixels, window: window, bounds: body)
            let expected = try #require(original)
            let actual = try #require(direct)
            #expect(actual.bounds == expected.bounds && actual.pixels == expected.pixels)
            #expect(actual.id != expected.id)
            try checkContent(actual.png)
        }
    }

    @Test func mismatchedGeometryAndUnknownCaptureScaleReturnNothing() async throws {
        let png = try image(width: 400, height: 240)
        let pixels = try bitmap(width: 400, height: 240)
        for bounds in [
            window.bounds, body.offsetBy(dx: 11, dy: 0), body.offsetBy(dx: 0.25, dy: 0),
            CGRect(x: -280, y: 100, width: 20, height: 20),
        ] {
            #expect(await SkydiveWorkspaceImage.encode(png, window: window, bounds: bounds) == nil)
            #expect(await SkydiveWorkspaceImage.encode(pixels, window: window, bounds: bounds) == nil)
        }
        let other = try image(width: 404, height: 240)
        #expect(await SkydiveWorkspaceImage.encode(other, window: window, bounds: body) == nil)
        let otherPixels = try bitmap(width: 404, height: 240)
        #expect(await SkydiveWorkspaceImage.encode(otherPixels, window: window, bounds: body) == nil)
        #expect(await SkydiveWorkspaceImage.encode(Data([0]), window: window, bounds: body) == nil)
    }

    @Test func downsizesTheContentAndBoundsTheEncodedPayload() async throws {
        let large = SkydiveLiveFrames.Window(pid: 77, id: 10, bounds: CGRect(x: 0, y: 0, width: 1600, height: 940))
        let png = try image(width: 1600, height: 940)
        let bounds = CGRect(x: 0, y: 40, width: 1600, height: 900)
        let encoded = await SkydiveWorkspaceImage.encode(png, window: large, bounds: bounds)
        let bytes = try #require(encoded?.png)
        #expect(bytes.count <= 1024 * 1024)
        let decoded = try #require(NSBitmapImageRep(data: bytes))
        let scale = SkydiveWorkspaceScale(pixels: bounds.size, edge: 1280)
        #expect(decoded.pixelsWide == 1280 && decoded.pixelsHigh == Int(scale.size.height))
        #expect(abs(scale.content.width * 9 / 16 - scale.content.height) <= 0.5)
        #expect(encoded?.pixels == [30, 22, 1250, 703])
        let margin = try #require(decoded.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        #expect(margin.greenComponent > 0.8)
        let content = try #require(
            decoded.colorAt(x: Int(scale.content.minX) + 1, y: Int(scale.size.height - scale.content.height) + 1)?
                .usingColorSpace(.sRGB))
        let original = try #require(NSBitmapImageRep(data: png)?.colorAt(x: 1, y: 41)?.usingColorSpace(.sRGB))
        #expect(abs(content.redComponent - original.redComponent) < 0.03)
        #expect(abs(content.greenComponent - original.greenComponent) < 0.03)
        #expect(abs(content.blueComponent - original.blueComponent) < 0.03)
    }

    @Test func rulersMarkImagePixelsIncludingBothMarginsAtEveryResolution() throws {
        let bounds = CGRect(x: -199.5, y: -110.5, width: 400, height: 260)
        for edge in [1280, 640] {
            let scale = SkydiveWorkspaceScale(pixels: CGSize(width: 800, height: 520), edge: edge)
            #expect(scale.content.minX > 0 && scale.content.maxY < scale.size.height)
            #expect(scale.size.width <= CGFloat(edge) && scale.size.height <= CGFloat(edge))
            let top = scale.size.height - scale.content.height
            #expect(!scale.horizontal.isEmpty && !scale.vertical.isEmpty)
            for tick in scale.horizontal {
                #expect(CGFloat(tick.value) == scale.content.minX + tick.offset)
            }
            for tick in scale.vertical {
                #expect(CGFloat(tick.value) == top + tick.offset)
            }
        }
        let small = SkydiveWorkspaceScale(pixels: bounds.size, edge: 1024)
        #expect(small.content.origin == .zero && small.size == bounds.size)
        #expect(small.horizontal.isEmpty && small.vertical.isEmpty)
    }

    @Test func windowOffsetAndRetinaScalingDoNotChangeWhichPointTheLabelSelects() throws {
        for origin in [CGPoint(x: -1600, y: -350), CGPoint(x: 267, y: 112)] {
            let bounds = CGRect(origin: origin, size: CGSize(width: 1160, height: 760))
            let front = SkydiveLiveFrames.Window(pid: 77, id: 10, bounds: bounds)
            let document = bounds.insetBy(dx: 8, dy: 65)
            for edge in [1280, 1024, 768, 512, 256] {
                let scale = SkydiveWorkspaceScale(
                    pixels: CGSize(width: 2 * document.width, height: 2 * document.height), edge: edge)
                let left = scale.content.minX
                let top = scale.size.height - scale.content.height
                let frame = try #require(
                    SkydiveFrameTarget(
                        id: "abcdef012345", window: front, context: nil, screen: document,
                        pixels: [Int(left), Int(top), Int(scale.content.width), Int(scale.content.height)]))
                for fraction in [0.01, 0.35, 0.5, 0.99] {
                    let x = (left + fraction * scale.content.width).rounded()
                    let y = (top + (1 - fraction) * scale.content.height).rounded()
                    let fields = try #require(frame.translate("desktop_mouse_click", fields: ["xy": "\(x),\(y)"]))
                    let point = try #require(PointerGeometry.xy(fields["xy"]))
                    #expect(
                        abs(point.x - document.minX - fraction * document.width) <= document.width / scale.content.width
                            / 2 + 0.001)
                    #expect(
                        abs(point.y - document.minY - (1 - fraction) * document.height) <= document.height
                            / scale.content.height / 2 + 0.001)
                }
            }
        }
    }

    @Test func unframedPreviewClicksRequireFreshControlPointsInTheRequestedSpace() {
        let front = SkydiveLiveFrames.Window(pid: 77, id: 10, bounds: CGRect(x: 60, y: 70, width: 900, height: 600))
        let controls = SkydiveObservedPoints(window: front, points: [CGPoint(x: 240, y: 220)])
        func ambiguous(_ fields: [String: Any], source: SkydiveObservedPoints? = nil) -> Bool {
            SkydiveObservedPoints.hasUnboundPointer(
                fields["commands_json"] == nil ? "desktop_mouse_click" : "desktop_batch", fields: fields,
                window: front, sources: [source])
        }
        #expect(ambiguous(["xy": "300,250"], source: controls))
        let local = ["window_xy": "180,150", "window_id": "w-10"]
        #expect(ambiguous(local))
        #expect(!ambiguous(local, source: controls))
        #expect(ambiguous(["window_xy": "240,220", "window_id": "w-10"], source: controls))
        #expect(ambiguous(["window_xy": "180,150", "window_id": "w-11"], source: controls))
        #expect(!ambiguous(["xy": "240,220"], source: controls))
        var stale = controls
        stale.invalidate()
        #expect(ambiguous(["xy": "240,220"], source: stale))
        #expect(ambiguous(local, source: stale))
        let mixed =
            #"[{"command":"mouse-click","args":{"xy":"240,220"}},{"command":"mouse-click","args":{"xy":"300,250"}}]"#
        #expect(ambiguous(["commands_json": mixed], source: controls))
        func batch(_ local: String) -> String {
            #"[{"command":"mouse-click","args":{"xy":"240,220"}},{"command":"mouse-click","args":{"window_id":"w-10","window_xy":"\#(local)"}}]"#
        }
        #expect(!ambiguous(["commands_json": batch("180,150")], source: controls))
        #expect(ambiguous(["commands_json": batch("300,250")], source: controls))
        #expect(!ambiguous(["commands_json": #"[{"command":"click","args":{"ref_id":"@1:e2"}}]"#]))
    }

    @Test func framePointsUseContentPixelsAndExpireWithTheObservation() throws {
        let now = ContinuousClock.now
        let context = UUID()
        let id = "ab00112233ff"
        let target = try #require(
            SkydiveFrameTarget(
                id: id, window: window, context: context, screen: body,
                pixels: [37, 22, 360, 180], now: now))
        #expect(target.current(id, front: window, context: context, now: now))
        #expect(!target.current("bb00112233ff", front: window, context: context, now: now))
        #expect(!target.current(id, front: window, context: nil, now: now))
        #expect(!target.current(id, front: nil, context: context, now: now))
        #expect(!target.current(id, front: window, context: context, now: now + .seconds(12)))
        let click = try #require(target.translate("desktop_mouse_click", fields: ["xy": "217,112", "count": 2]))
        #expect(PointerGeometry.xy(click["xy"]) == CGPoint(x: -220, y: 87))
        #expect(click["count"] as? Int == 2)
        for invalid in ["36,22", "37,21", "397,100", "39,202", "NaN,40", "90,10,90"] {
            #expect(target.translate("desktop_mouse_move", fields: ["xy": invalid]) == nil)
        }
        #expect(target.translate("desktop_mouse_click", fields: ["window_xy": "83,50", "xy": "83,50"]) == nil)
    }

    @Test func everyVertexUsesOnePixelSpaceAndMustFit() throws {
        let target = try #require(
            SkydiveFrameTarget(
                id: "111122223333", window: window, context: nil, screen: body,
                pixels: [30, 22, 90, 45]))
        let result = try #require(
            target.translate("desktop_drag", fields: ["paths": [[[30, 22], [45, 27], [119, 66]]]]))
        let paths = try #require(SkydiveDragPaths(result))
        #expect(paths.points == [[[-310, 42], [-280, 52], [-132, 130]]])
        #expect(target.translate("desktop_drag", fields: ["paths": [[[30, 22], [29, 27], [119, 66]]]]) == nil)
        #expect(SkydiveObservedPoints.insideWindow(window, fields: result, front: { window }))
        #expect(!SkydiveObservedPoints.insideWindow(window, fields: result, front: { nil }))
        #expect(target.covers("desktop_drag", fields: result, document: body))
        let outside = ["paths": [[[-310, 42], [-280, 27], [-132, 130]]]]
        #expect(!target.covers("desktop_drag", fields: outside, document: body))
    }

    @MainActor @Test func freshImageAuthorizesItsOwnCoordinatesWithoutRenewingExpiredControls() throws {
        let context = UUID()
        let frame = try #require(
            SkydiveFrameTarget(
                id: "abc001122333", window: window, context: context, screen: body, pixels: [30, 22, 360, 180]))
        var previous = SkydiveObservedPoints(window: window, points: [CGPoint(x: -220, y: 87)])
        previous.invalidate()
        func screenshot(_ front: SkydiveLiveFrames.Window, recording: Bool = true, accessible: Bool = true)
            -> SkydiveScreenshot
        {
            SkydiveScreenshot(
                front: { front.pid }, allowed: { recording }, accessible: { accessible },
                binding: { _ in nil }, frontWindow: { front })
        }
        let capture = screenshot(window)
        let click = "desktop_mouse_click"
        let translated = try #require(frame.translate(click, fields: ["xy": "210,112"]))
        func permits(_ fields: [String: Any], id: String? = nil, using source: SkydiveScreenshot? = nil) -> Bool {
            (source ?? capture).canUsePreview(
                frame, requestedID: id, context: context, tool: click, fields: fields, document: body)
        }
        #expect(!previous.allowsControlInput(translated, front: { window }))
        #expect(permits(translated, id: frame.id))
        #expect(permits(["xy": "-220,87"]))
        #expect(permits(["window_id": "w-10", "window_xy": "100,75"]))
        #expect(!permits(translated, id: "aaa001122333"))
        #expect(!permits(["window_id": "w-11", "window_xy": "100,75"]))
        #expect(!permits(["xy": "210,112"]))
        #expect(!permits(["xy": "-220,40"]))
        for invalid in [
            ["window_xy": "100,75"], ["xy": "NaN,80"], ["xy": "bad"],
            ["window_xy": "100,75", "window_id": "w-10", "xy": "-220,87"],
        ] {
            #expect(!permits(invalid))
            #expect(!SkydiveObservedPoints.insideWindow(window, fields: invalid, front: { window }))
        }
        #expect(!previous.allowsControlInput(translated, front: { window }))
        #expect(
            !capture.canUsePreview(
                frame, requestedID: frame.id, context: UUID(), tool: click, fields: translated, document: body))
        #expect(!frame.covers(click, fields: translated, document: body.offsetBy(dx: 1, dy: 0)))
        #expect(!frame.covers(click, fields: translated, document: window.bounds))
        #expect(!permits(translated, using: screenshot(window, recording: false)))
        #expect(!permits(translated, using: screenshot(window, accessible: false)))
        #expect(
            !permits(translated, using: screenshot(.init(pid: window.pid, id: window.id + 1, bounds: window.bounds))))
    }

    @Test func everyPointInAPreviewBatchMustMatchOneImage() throws {
        let target = try #require(
            SkydiveFrameTarget(
                id: "111122223333", window: window, context: nil, screen: body,
                pixels: [0, 0, 90, 45]))
        let batch =
            #"[{"command":"mouse-click","args":{"xy":"0,0"}},{"command":"drag","args":{"from_xy":"5,5","to_xy":"89,44","duration":125}}]"#
        let value = try #require(target.translate("desktop_batch", fields: ["commands_json": batch]))
        let wire = try #require(value["commands_json"] as? String)
        let steps = try #require(try JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [[String: Any]])
        let drag = try #require(steps.last?["args"] as? [String: Any])
        #expect(PointerGeometry.xy(drag["from_xy"]) == CGPoint(x: -300, y: 52))
        #expect(PointerGeometry.xy(drag["to_xy"]) == CGPoint(x: -132, y: 130))
        #expect(drag["duration"] as? Int == 125)
        #expect(target.covers("desktop_batch", fields: value, document: body))
        for read in ["snapshot", "find"] {
            let ending = String(batch.dropLast()) + ",{\"command\":\"\(read)\"}]"
            let proposal = try #require(target.translate("desktop_batch", fields: ["commands_json": ending]))
            #expect(target.covers("desktop_batch", fields: proposal, document: body))
        }
        let terminal =
            String(batch.dropLast())
            + #",{"command":"wait","args":{"text":"Updated","timeout":800}},{"command":"snapshot"}]"#
        let checked = try #require(target.translate("desktop_batch", fields: ["commands_json": terminal]))
        #expect(target.covers("desktop_batch", fields: checked, document: body))
        let reuse = terminal.replacingOccurrences(
            of: #"{"command":"snapshot"}"#, with: #"{"command":"mouse-click","args":{"xy":"0,0"}}"#)
        #expect(target.translate("desktop_batch", fields: ["commands_json": reuse]) == nil)
        for invalid in [
            wire.replacingOccurrences(of: "mouse-click", with: "snapshot"),
            wire.replacingOccurrences(of: "mouse-click", with: "type"),
            wire.replacingOccurrences(of: "-132", with: "-129"),
        ] {
            #expect(!target.covers("desktop_batch", fields: ["commands_json": invalid], document: body))
        }
        for wrong in [
            batch.replacingOccurrences(of: "89,44", with: "90,44"),
            batch.replacingOccurrences(of: "mouse-click", with: "type"),
        ] {
            #expect(target.translate("desktop_batch", fields: ["commands_json": wrong]) == nil)
        }
    }

    @Test @MainActor func inactiveObserverHasNoPreview() async {
        let observer = SkydiveLiveObserver()
        #expect(await observer.readyPreview() == nil)
        observer.commandActive = true
        #expect(await observer.readyPreview() == nil)
        let revision = observer.sceneRevision
        observer.stop()
        #expect(observer.sceneRevision != revision)
        #expect(await observer.workspacePreview(since: nil) == nil)
        #expect(await observer.workspacePreview(since: .now) == nil)
        #expect(await observer.screenshot(in: window) == nil)
    }

    @Test func explicitReadNeedsAStreamUpdateAfterTheObservationBoundary() throws {
        let output = SkydiveLiveFrames.Output(window: window)
        var pixels: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 200, 120, kCVPixelFormatType_32BGRA, nil, &pixels)
        try #require(status == kCVReturnSuccess)
        let start = ContinuousClock.now - .milliseconds(120)
        let request = start + .milliseconds(20)
        let deadline = request + .milliseconds(100)
        output.receive(status: .complete, pixels: pixels, now: start)
        let first = try #require(output.latest(now: deadline))
        let uptime = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
        #expect(first.capturedUptimeMS <= uptime - 120)
        #expect(output.latest(now: deadline, updatedAfter: request) == nil)
        #expect(output.latest(now: deadline)?.capturedAt == start)
        output.receive(status: .idle, pixels: nil, now: request)
        #expect(output.latest(now: deadline, updatedAfter: request) == nil)
        output.receive(status: .idle, pixels: nil, now: request + .milliseconds(2))
        let repeated = try #require(output.latest(now: deadline, updatedAfter: request))
        #expect(repeated.capturedAt == start && repeated.capturedUptimeMS == first.capturedUptimeMS)
        output.receive(status: .complete, pixels: pixels, now: request + .milliseconds(40))
        let next = try #require(output.latest(now: deadline, updatedAfter: request))
        #expect(next.capturedAt == request + .milliseconds(40))
        #expect(next.capturedUptimeMS > first.capturedUptimeMS)
        output.close()
        #expect(output.latest(now: deadline, updatedAfter: request) == nil)
    }

    @Test func liveCropShrinksFractionalEdgesWithoutAdmittingNeighborPixels() async throws {
        let frame = SkydiveLiveFrames.Frame(
            image: try bitmap(width: 400, height: 240), pid: window.pid, windowID: window.id,
            bounds: window.bounds, capturedAt: .now)
        let requested = body.insetBy(dx: 0.1, dy: 0.1)
        let encoded = await SkydiveWorkspaceImage.encode(frame, bounds: requested)
        let result = try #require(encoded)
        #expect(result.bounds == body.insetBy(dx: 0.5, dy: 0.5))
        let decoded = try #require(NSBitmapImageRep(data: result.png))
        #expect(decoded.pixelsWide == 358 && decoded.pixelsHigh == 178)
        let corner = try #require(decoded.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        #expect(corner.blueComponent > 0.95 && corner.redComponent < 0.05)
        let whole = await SkydiveWorkspaceImage.encode(frame, bounds: window.bounds)
        #expect(whole == nil)
    }

    @Test @MainActor func motionUsesTheLastSizeOnlyWithinTheSameDocumentAndRecoversDetail() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 1400, height: 1024)
        let content = CGRect(x: 0, y: 80, width: 1400, height: 944)
        let host = SkydiveLiveFrames.Window(pid: window.pid, id: window.id, bounds: bounds)
        let frame = SkydiveLiveFrames.Frame(
            image: try bitmap(width: 1400, height: 1024), pid: host.pid, windowID: host.id,
            bounds: bounds, capturedAt: .now)
        let full = SkydiveWorkspaceImage.ReceiptSize(edge: 512, bytes: SkydiveRequest.screenshotChunkBytes)
        let encoded = await SkydiveWorkspaceImage.encode(frame, bounds: content, previous: full)
        let image = try #require(encoded)
        #expect(image.pixels[0] > 0 && image.pixels[0] + image.pixels[2] == 512)
        #expect(image.motionGrid != nil)
        let context = UUID()
        let area = SkydiveWorkspaceImage.Area(window: host, node: AXUIElementCreateApplication(77), bounds: content)
        let other = SkydiveWorkspaceImage.Area(window: host, node: AXUIElementCreateApplication(78), bounds: content)
        let measured = await SkydiveLiveObserver.InputBaseline.measure(frame)
        let sample = SkydiveLiveObserver.InputBaseline(context: context, before: try #require(measured), boundary: .now)
        let prior = SkydiveLiveObserver.PublishedPreview(
            id: image.id, sample: sample, scope: .document(area), bounds: image.bounds, pixels: image.pixels,
            encodedBytes: image.png.count)
        #expect(prior.matches(scope: .document(area), bounds: image.bounds, measured: sample.before))
        #expect(!prior.matches(scope: .document(other), bounds: image.bounds, measured: sample.before))
        #expect(
            !prior.matches(scope: .document(area), bounds: image.bounds.offsetBy(dx: 2, dy: 0), measured: sample.before)
        )
        #expect(prior.receiptSize(context: context, scope: .document(other)) == nil)
        #expect(prior.receiptSize(context: UUID(), scope: .document(area)) == nil)
        let size = try #require(prior.receiptSize(context: context, scope: .document(area)))
        #expect(size.edge == 512)
        let next = await SkydiveWorkspaceImage.encode(frame, bounds: content, previous: size)
        let larger = try #require(next)
        #expect(larger.pixels[0] + larger.pixels[2] == 768)
        let read = await SkydiveWorkspaceImage.encode(frame, bounds: content, explicit: true, previous: full)
        let detail = try #require(read)
        #expect(detail.pixels[0] + detail.pixels[2] == 1280)
        #expect(detail.png.count <= SkydiveRequest.screenshotChunkBytes)
        #expect(detail.motionGrid != nil)
    }

    @Test func noisyGradientsKeepFineDetailAndOcclusionsWithinTheReceiptBudget() async throws {
        let width = 900
        let height = 460
        let canvas = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try #require(canvas.data).assumingMemoryBound(to: UInt32.self)
        var state: UInt32 = 1
        for index in 0..<(width * height) {
            state = state &* 1_664_525 &+ 1_013_904_223
            pixels[index] = 0x00FC_FCFC | (state & 0x0003_0303)
        }
        canvas.setFillColor(gray: 0, alpha: 1)
        canvas.fill(CGRect(x: 450, y: 100, width: 1, height: 200))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let host = SkydiveLiveFrames.Window(pid: window.pid, id: window.id, bounds: bounds)
        let frame = SkydiveLiveFrames.Frame(
            image: try #require(canvas.makeImage()), pid: host.pid, windowID: host.id, bounds: bounds, capturedAt: .now)
        let hidden = CGRect(x: 20, y: 30, width: 40, height: 20)
        let encoded = await SkydiveWorkspaceImage.nativePreview(frame, window: host, masks: [hidden], explicit: false)
        let receipt = try #require(encoded)
        #expect(receipt.png.count <= SkydiveRequest.screenshotChunkBytes)
        #expect(receipt.pixels == [0, 0, width, height])
        let decoded = try #require(NSBitmapImageRep(data: receipt.png))
        func red(_ x: Int, _ y: Int) throws -> CGFloat {
            try #require(decoded.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)).redComponent
        }
        #expect(try red(40, 40) < 0.02)
        #expect(try red(450, 230) < 0.02)
        #expect(try red(451, 230) > 0.95)
    }

    @Test func motionRechecksTheByteLimitForNewContent() async throws {
        let bitmap = try #require(
            CGContext(
                data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 2048,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try #require(bitmap.data).assumingMemoryBound(to: UInt32.self)
        var state: UInt32 = 1
        for index in 0..<(512 * 512) {
            state = state &* 1_664_525 &+ 1_013_904_223
            pixels[index] = state
        }
        let bounds = CGRect(x: 0, y: 0, width: 512, height: 512)
        let host = SkydiveLiveFrames.Window(pid: window.pid, id: window.id, bounds: bounds)
        let frame = SkydiveLiveFrames.Frame(
            image: try #require(bitmap.makeImage()), pid: host.pid, windowID: host.id, bounds: bounds, capturedAt: .now)
        let limit = SkydiveRequest.screenshotChunkBytes
        let result = await SkydiveWorkspaceImage.nativePreview(
            frame, window: host, masks: [], explicit: false, previous: .init(edge: 512, bytes: limit))
        let image = try #require(result)
        #expect(image.pixels[2] < 512 && image.png.count <= limit)
    }

    @Test func liveCropRejectsDistortionAndFitsTheReplyBudget() async throws {
        let outer = CGRect(x: -225, y: 10, width: 2300, height: 1200)
        let content = CGRect(x: -225, y: 140, width: 2300, height: 1070)
        for height in [1002, 1024] {
            let frame = SkydiveLiveFrames.Frame(
                image: try bitmap(width: 1920, height: height), pid: window.pid, windowID: window.id,
                bounds: outer, capturedAt: .now)
            let encoded = await SkydiveWorkspaceImage.encode(frame, bounds: content)
            let explicit = await SkydiveWorkspaceImage.encode(frame, bounds: content, explicit: true)
            if height == 1024 {
                #expect(encoded == nil && explicit == nil)
                continue
            }
            let result = try #require(encoded)
            #expect(content.contains(result.bounds))
            #expect(result.png.count <= SkydiveRequest.screenshotChunkBytes)
            let image = try #require(NSBitmapImageRep(data: result.png))
            #expect(image.pixelsWide == 1024 && image.pixelsHigh <= 1024)
            let read = try #require(explicit)
            #expect(read.bounds == result.bounds && read.png.count <= SkydiveRequest.maximumWorkspaceBytes)
            let detail = try #require(NSBitmapImageRep(data: read.png))
            #expect(detail.pixelsWide == 1280 && detail.pixelsHigh <= 1280)
            let margin = try #require(image.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
            #expect(margin.greenComponent > 0.8)
        }
    }
}

extension SkydiveWorkspaceImageTests {
    @MainActor @Test func sceneUpdatesUseOnlyChangedPixelsFromTheSameSharedDocument() throws {
        let now = ContinuousClock.now
        let id = UUID()
        let area = SkydiveWorkspaceImage.Area(window: window, node: AXUIElementCreateApplication(77), bounds: body)
        let original = try bitmap(width: 200, height: 120)
        let next = try bitmap(width: 200, height: 120, inset: 54)
        let before = try #require(SkydiveFrameChange(window: window, region: window.bounds, image: original))
        let after = try #require(SkydiveFrameChange(window: window, region: window.bounds, image: next))
        let sample = SkydiveLiveObserver.InputBaseline(
            context: id, before: before, boundary: now, capturedAt: now - .milliseconds(300))
        let originalView = SkydiveLiveObserver.PublishedPreview(
            id: "a01234567890", sample: sample, scope: .document(area), bounds: body, pixels: [0, 0, 180, 90])
        let full = Data(repeating: 1, count: SkydiveRequest.screenshotChunkBytes + 1)
        let compact = Data([1, 2])
        var cache = SkydiveLiveObserver.PreparedFrame(
            context: id, scope: .document(area), capturedAt: now, imageID: ObjectIdentifier(next),
            expires: now + .seconds(3), preview: .init(png: full, bounds: body, pixels: originalView.pixels),
            baseline: after)
        #expect(cache.scenePNG(after: originalView, motionSince: nil) == nil)
        cache.compact = .init(png: compact, bounds: body, pixels: [0, 0, 90, 45])
        #expect(cache.scenePNG(after: originalView, motionSince: nil) == compact)
        #expect(cache.scenePNG(after: originalView, motionSince: originalView.id) == nil)
        let other = SkydiveWorkspaceImage.Area(window: window, node: AXUIElementCreateApplication(78), bounds: body)
        let otherTab = SkydiveLiveObserver.PublishedPreview(
            id: originalView.id, sample: sample, scope: .document(other), bounds: body, pixels: originalView.pixels)
        #expect(cache.scenePNG(after: otherTab, motionSince: nil) == nil)
        cache.baseline = before
        #expect(cache.scenePNG(after: originalView, motionSince: nil) == nil)
    }

    @MainActor @Test func preparedNativeImageRequiresIdenticalMasksAndFitsTheSelectedTransport() throws {
        let now = ContinuousClock.now
        let id = UUID()
        func row(_ number: CGWindowID, _ rect: CGRect, _ level: Int) -> [String: Any] {
            [
                kCGWindowNumber as String: number, kCGWindowOwnerPID as String: window.pid,
                kCGWindowBounds as String: rect.dictionaryRepresentation,
                kCGWindowIsOnscreen as String: true, kCGWindowLayer as String: level, kCGWindowAlpha as String: 1.0,
            ]
        }
        let host = row(window.id, window.bounds, 0)
        let cover = row(12, body, 26)
        let masked = try #require(SkydiveWindowOverlay(host: window, windows: [cover, host], focused: window.bounds))
        let bare = try #require(SkydiveWindowOverlay(host: window, windows: [host], focused: window.bounds))
        let image = try bitmap(width: 200, height: 120)
        let frame = SkydiveLiveFrames.Frame(
            image: image, pid: window.pid, windowID: window.id, bounds: window.bounds, capturedAt: now)
        let full = Data(repeating: 1, count: SkydiveRequest.screenshotChunkBytes + 1)
        var cache = SkydiveLiveObserver.PreparedFrame(
            context: id, scope: .native(masked), capturedAt: now, imageID: ObjectIdentifier(image),
            expires: now + .seconds(3), preview: .init(png: full, bounds: window.bounds, pixels: [0, 0, 200, 120]))
        #expect(cache.matches(frame, context: id, scope: .native(masked), now: now))
        #expect(!cache.matches(frame, context: id, scope: .native(bare), now: now))
        #expect(!cache.matches(frame, context: UUID(), scope: .native(masked), now: now))
        #expect(cache.publish(explicit: true)?.png == full)
        #expect(cache.publish(explicit: false) == nil)
        cache.compact = .init(png: Data([2]), bounds: window.bounds, pixels: [0, 0, 100, 60])
        let receipt = try #require(cache.publish(explicit: false))
        #expect(receipt.png == Data([2]) && receipt.pixels == [0, 0, 100, 60])
        #expect(receipt.id != cache.publish(explicit: false)?.id)
        #expect(
            cache.pointReference(for: receipt, frame: frame, context: id, scope: .native(masked)).id == cache.preview.id
        )
        #expect(cache.pointReference(for: receipt, frame: frame, context: id, scope: .native(bare)).id == receipt.id)
        #expect(
            cache.pointReference(for: receipt, frame: frame, context: UUID(), scope: .native(masked)).id == receipt.id)
    }

    @MainActor @Test func compactTargetUsesLocalDetailOnlyForTheExactUnmaskedSample() throws {
        let now = ContinuousClock.now
        let id = UUID()
        let area = SkydiveWorkspaceImage.Area(window: window, node: AXUIElementCreateApplication(77), bounds: body)
        let image = try bitmap(width: 200, height: 120)
        func sample(_ time: ContinuousClock.Instant) -> SkydiveLiveFrames.Frame {
            .init(image: image, pid: window.pid, windowID: window.id, bounds: window.bounds, capturedAt: time)
        }
        let cache = SkydiveLiveObserver.PreparedFrame(
            context: id, scope: .document(area), capturedAt: now, imageID: ObjectIdentifier(image),
            expires: now + .seconds(3),
            preview: .init(png: Data([1]), bounds: body, pixels: [0, 0, 180, 90]))
        let small = SkydiveWorkspaceImage.Preview(png: Data([2]), bounds: body, pixels: [0, 0, 36, 18])
        func reference(_ frame: SkydiveLiveFrames.Frame, context: UUID) -> String {
            cache.pointReference(for: small, frame: frame, context: context, scope: .document(area)).id
        }
        #expect(reference(sample(now), context: id) == cache.preview.id)
        #expect(reference(sample(now), context: UUID()) == small.id)
        #expect(reference(sample(now + .milliseconds(1)), context: id) == small.id)
    }

    @MainActor @Test func preparedCropIsBoundToTheOriginalFrameFocusDocumentAndDeadline() throws {
        let now = ContinuousClock.now
        let id = UUID()
        let area = SkydiveWorkspaceImage.Area(window: window, node: AXUIElementCreateApplication(77), bounds: body)
        let image = try bitmap(width: 200, height: 120)
        let prepared = SkydiveLiveObserver.PreparedFrame(
            context: id, scope: .document(area), capturedAt: now, imageID: ObjectIdentifier(image),
            expires: now + .seconds(3),
            preview: .init(png: Data([1]), bounds: body, pixels: [0, 0, 20, 20]))
        let published = try #require(prepared.publish(explicit: true))
        #expect(published.png == prepared.preview.png && published.pixels == prepared.preview.pixels)
        #expect(published.id != prepared.publish(explicit: false)?.id)
        let replaced = SkydiveLiveFrames.Frame(
            image: try bitmap(width: 200, height: 120), pid: window.pid, windowID: window.id, bounds: window.bounds,
            capturedAt: now)
        #expect(!prepared.matches(replaced, context: id, scope: .document(area), now: now))
        func frame(_ offset: Duration) -> SkydiveLiveFrames.Frame {
            .init(image: image, pid: window.pid, windowID: window.id, bounds: window.bounds, capturedAt: now + offset)
        }
        #expect(prepared.matches(frame(.zero), context: id, scope: .document(area), now: now))
        #expect(!prepared.matches(frame(.milliseconds(1)), context: id, scope: .document(area), now: now))
        #expect(!prepared.matches(frame(.zero), context: UUID(), scope: .document(area), now: now))
        #expect(!prepared.matches(frame(.zero), context: id, scope: .document(area), now: now + .seconds(3)))
        let other = SkydiveWorkspaceImage.Area(window: window, node: AXUIElementCreateApplication(78), bounds: body)
        #expect(!prepared.matches(frame(.zero), context: id, scope: .document(other), now: now))
    }
}
