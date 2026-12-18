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
        let scale = SkydiveWorkspaceScale(bounds: bounds, pixels: bounds.size, edge: 1280)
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

    @Test func scaleUsesGlobalPointsFromTheTopLeftAtEveryResolution() throws {
        let bounds = CGRect(x: -199.5, y: -110.5, width: 400, height: 260)
        for edge in [1280, 640] {
            let scale = SkydiveWorkspaceScale(bounds: bounds, pixels: CGSize(width: 800, height: 520), edge: edge)
            #expect(scale.content.minX > 0 && scale.content.maxY < scale.size.height)
            #expect(scale.size.width <= CGFloat(edge) && scale.size.height <= CGFloat(edge))
            let negative = try #require(scale.horizontal.first(where: { $0.value == -100 }))
            let zero = try #require(scale.horizontal.first(where: { $0.value == 0 }))
            #expect(negative.offset < zero.offset)
            #expect(abs(negative.offset - 99.5 * scale.content.width / 400) < 0.001)
            let top = try #require(scale.vertical.first(where: { $0.value == -100 }))
            let bottom = try #require(scale.vertical.first(where: { $0.value == 100 }))
            #expect(top.offset < bottom.offset)
            #expect(abs(top.offset - 10.5 * scale.content.height / 260) < 0.001)
        }
        let small = SkydiveWorkspaceScale(bounds: bounds, pixels: bounds.size, edge: 1024)
        #expect(small.content.origin == .zero && small.size == bounds.size)
        #expect(small.horizontal.isEmpty && small.vertical.isEmpty)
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
        #expect(!capture.canUseCoordinates(translated, tool: click, controls: previous))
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
        #expect(!capture.canUseCoordinates(translated, tool: click, controls: previous))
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
        let start = ContinuousClock.now
        let request = start + .milliseconds(20)
        let deadline = request + .milliseconds(100)
        output.receive(status: .complete, pixels: pixels, now: start)
        #expect(output.latest(now: deadline, updatedAfter: request) == nil)
        #expect(output.latest(now: deadline)?.capturedAt == start)
        output.receive(status: .idle, pixels: nil, now: request)
        #expect(output.latest(now: deadline, updatedAfter: request) == nil)
        output.receive(status: .idle, pixels: nil, now: request + .milliseconds(2))
        #expect(output.latest(now: deadline, updatedAfter: request)?.capturedAt == start)
        output.receive(status: .complete, pixels: pixels, now: request + .milliseconds(40))
        #expect(output.latest(now: deadline, updatedAfter: request)?.capturedAt == request + .milliseconds(40))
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
