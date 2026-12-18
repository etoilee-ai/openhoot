import ApplicationServices
import CoreGraphics
import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

/// Synthetic window pixels only. No accessibility permissions or display capture.
struct SkydiveInputFeedbackTests {
    private let window = SkydiveLiveFrames.Window(
        pid: 44, id: 7, bounds: CGRect(x: -500, y: 40, width: 400, height: 240))

    private func sample(_ edit: CGRect? = nil, scale: Int = 1) throws -> SkydiveFrameChange {
        let bitmap = try #require(
            CGContext(
                data: nil, width: 400 * scale, height: 240 * scale, bitsPerComponent: 8, bytesPerRow: 1600 * scale,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(origin: .zero, size: window.bounds.size))
        if let edit {
            bitmap.setFillColor(gray: 0, alpha: 1)
            bitmap.fill(CGRect(x: edit.minX, y: 240 - edit.maxY, width: edit.width, height: edit.height))
        }
        let image = try #require(bitmap.makeImage())
        return try #require(SkydiveFrameChange(window: window, region: window.bounds, image: image))
    }

    @Test @MainActor func multilineInsertionNeedsNewTextAcrossTheLine() throws {
        let rect = CGRect(x: 40, y: 80, width: 120, height: 18)
        let label = SkydiveWindowText.Label(text: "New content", rect: rect)
        let visible = SkydiveWindowText(size: window.bounds.size, labels: [label])
        let old = try sample()
        let line = try sample(rect)
        let caret = try sample(CGRect(x: 159, y: 80, width: 2, height: 18))
        var target = SkydiveWindowTyping(
            window: window, clicked: .now, position: CGPoint(x: 182, y: 140), beforeInsertion: old)
        #expect(target.contains(label.text, in: visible, after: line))
        #expect(!target.contains(label.text, in: visible, after: old))
        #expect(!target.contains(label.text, in: visible, after: caret))
        #expect(!target.contains("New", in: visible, after: line))
        target.position.x = 300
        #expect(!target.contains(label.text, in: visible, after: line))
    }

    @Test func preflightIgnoresRemoteMotionButRejectsDisplacedTargetsAndMixedContexts() throws {
        typealias Baseline = SkydiveLiveObserver.InputBaseline
        let id = UUID()
        let now = ContinuousClock.now
        let point = CGPoint(x: -430, y: 90)
        let before = try sample()
        let local = try sample(CGRect(x: 40, y: 25, width: 60, height: 40))
        let far = try sample(CGRect(x: 300, y: 25, width: 60, height: 40))
        let old = Baseline(context: id, before: before, boundary: now, capturedAt: now)
        let fresh = now + .milliseconds(80)
        let shifted = Baseline(context: id, before: local, boundary: fresh, capturedAt: fresh)
        let unrelated = Baseline(context: id, before: far, boundary: fresh, capturedAt: fresh)
        let other = Baseline(context: UUID(), before: before, boundary: fresh, capturedAt: fresh)
        #expect(shifted.displaced(from: old, at: point))
        #expect(other.displaced(from: old, at: point))
        #expect(!unrelated.displaced(from: old, at: point))
        #expect(local.difference(from: before, at: point)?.contains("Change near input target") == true)
        #expect(far.difference(from: before, at: point)?.contains("only away from input target") == true)
    }

    @Test func repeatedClickRequiresLaterEvidenceAndAllowsADifferentAction() throws {
        typealias Target = SkydiveInputFeedback.Target
        let first = try #require(Target("desktop_mouse_click", fields: ["xy": "-430,90"], window: window))
        let near = try #require(
            Target("desktop_mouse_click", fields: ["window_xy": "72,50", "window_id": "w-7"], window: window))
        let another = try #require(
            Target("desktop_mouse_click", fields: ["xy": "-430,90", "count": 2], window: window))
        let id = UUID()
        let now = ContinuousClock.now
        let image = try sample()
        var record = SkydiveInputFeedback()
        record.delivered(first, context: id, before: image, at: now)
        let early = record.repeats(near, context: id, current: image, capturedAt: now)
        #expect(!early)
        let later = now + .milliseconds(50)
        let double = record.repeats(another, context: id, current: image, capturedAt: later)
        #expect(!double)
        let same = record.repeats(near, context: id, current: image, capturedAt: later)
        #expect(same)
        let panel = try sample(CGRect(x: 220, y: 10, width: 100, height: 200))
        let changed = record.repeats(near, context: id, current: panel, capturedAt: later)
        #expect(!changed)
        let cleared = record.repeats(near, context: id, current: image, capturedAt: later)
        #expect(!cleared)
    }

    @Test func onlyVisibleChangesAreReported() throws {
        let old = try sample()
        let next = try sample(CGRect(x: 60, y: 60, width: 60, height: 40))
        let visible = window.bounds
        #expect(old.visibleDifference(from: old, inside: visible, masks: [])?.bounds == nil)
        let changed = try #require(next.visibleDifference(from: old, inside: visible, masks: [])?.bounds)
        #expect(visible.contains(changed))
        #expect(next.visibleDifference(from: old, inside: visible, masks: [changed])?.bounds == nil)
        let other = CGRect(x: -260, y: 50, width: 120, height: 210)
        #expect(next.visibleDifference(from: old, inside: other, masks: [])?.bounds == nil)
    }

    @Test func continuityComparesOnlyVisibleTilesAtTheSameScale() throws {
        let before = try sample()
        let local = try sample(CGRect(x: 100, y: 80, width: 36, height: 8))
        let repaint = try sample(CGRect(x: 10, y: 25, width: 125, height: 190))
        let resized = try sample(scale: 2)
        let visible = window.bounds
        #expect(local.isStable(from: before, inside: visible, masks: []))
        #expect(!repaint.isStable(from: before, inside: visible, masks: []))
        #expect(!resized.isStable(from: before, inside: visible, masks: []))
        #expect(!before.isStable(from: before, inside: visible, masks: [visible]))
        let hidden = CGRect(x: visible.minX, y: visible.minY, width: 180, height: visible.height)
        #expect(repaint.isStable(from: before, inside: visible, masks: [hidden]))
        let right = CGRect(x: hidden.maxX, y: visible.minY, width: 220, height: visible.height)
        #expect(repaint.isStable(from: before, inside: right, masks: []))
    }

    @Test @MainActor func previewContinuityRequiresMatchingFocusDocumentAndCrop() throws {
        typealias Preview = SkydiveLiveObserver.PublishedPreview
        let id = UUID()
        let now = ContinuousClock.now
        let image = try sample()
        let area = SkydiveWorkspaceImage.Area(
            window: window, node: AXUIElementCreateApplication(44), bounds: window.bounds)
        func preview(
            _ name: String, context: UUID? = nil, document: SkydiveWorkspaceImage.Area? = nil,
            crop: CGRect? = nil, pixels: [Int] = [0, 0, 400, 240], time: ContinuousClock.Instant? = nil
        ) -> Preview {
            Preview(
                id: name, sample: .init(context: context ?? id, before: image, boundary: now, capturedAt: time ?? now),
                scope: .document(document ?? area), bounds: crop ?? window.bounds, pixels: pixels)
        }
        let prior = preview("aaaaaaaaaaaa")
        let current = preview("bbbbbbbbbbbb")
        #expect(current.stableSince(prior) == prior.id)
        #expect(current.stableSince(nil) == nil)
        #expect(current.stableSince(current) == nil)
        #expect(current.stableSince(preview(prior.id, context: UUID())) == nil)
        #expect(current.stableSince(preview(prior.id, time: now + .milliseconds(1))) == nil)
        #expect(current.stableSince(preview(prior.id, pixels: [0, 0, 200, 120])) == nil)
        #expect(current.stableSince(preview(prior.id, crop: window.bounds.insetBy(dx: 1, dy: 1))) == nil)
        let replaced = SkydiveWorkspaceImage.Area(
            window: window, node: AXUIElementCreateApplication(45), bounds: window.bounds)
        #expect(current.stableSince(preview(prior.id, document: replaced)) == nil)
    }

    @Test func continuityOnlyLinksDistinctValidFrameIDsWithinOneContext() throws {
        func preview(_ previous: String?, moved: Bool = false) -> SkydiveActionPreview {
            SkydiveActionPreview(
                png: Data([137, 80, 78, 71, 13, 10, 26, 10]), context: UUID(), window: window.id,
                bounds: [0, 0, 400, 240], frameID: "bbbbbbbbbbbb", pixelBounds: [0, 0, 400, 240],
                inputContext: moved ? UUID() : nil, stableSinceFrameID: previous)
        }
        for previous in [nil, "aaaaaaaaaaaa"] {
            let frame = preview(previous)
            #expect(frame.valid)
            let data = try JSONEncoder().encode(frame)
            #expect(try JSONDecoder().decode(SkydiveActionPreview.self, from: data) == frame)
        }
        #expect(!preview("bad").valid)
        #expect(!preview("bbbbbbbbbbbb").valid)
        #expect(!preview("aaaaaaaaaaaa", moved: true).valid)
    }
}
