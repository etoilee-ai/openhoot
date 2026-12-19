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

    private func sample(_ edit: CGRect? = nil, scale: Int = 1, fixture: [CGRect] = []) throws -> SkydiveFrameChange {
        let bitmap = try #require(
            CGContext(
                data: nil, width: 400 * scale, height: 240 * scale, bitsPerComponent: 8, bytesPerRow: 1600 * scale,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(origin: .zero, size: window.bounds.size))
        for edit in fixture + [edit].compactMap({ $0 }) {
            bitmap.setFillColor(gray: 0, alpha: 1)
            bitmap.fill(CGRect(x: edit.minX, y: 240 - edit.maxY, width: edit.width, height: edit.height))
        }
        let image = try #require(bitmap.makeImage())
        return try #require(SkydiveFrameChange(window: window, region: window.bounds, image: image))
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

    @Test func stationaryDetailSurvivesPeripheralAnimationButNotLocalEdits() throws {
        let point = CGPoint(x: -437, y: 104)
        let label = [CGRect(x: 46, y: 47, width: 25, height: 19)]
        let before = try sample(fixture: label)
        let animation = CGRect(x: 85, y: 45, width: 10, height: 44)
        let edge = try sample(animation, fixture: label)
        #expect((edge.nearbyChanges(from: before, at: point) ?? 0) >= 2)
        #expect(edge.preservedTarget(from: before, at: point))
        let removed = try sample(animation)
        #expect(!removed.preservedTarget(from: before, at: point))
        #expect(!removed.preservedTarget(from: try sample(), at: point))
        #expect(!edge.preservedTarget(from: try sample(scale: 2, fixture: label), at: point))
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
        #expect(local.visibleDifference(from: before, inside: visible, masks: [])?.stable == true)
        #expect(repaint.visibleDifference(from: before, inside: visible, masks: [])?.stable != true)
        #expect(resized.visibleDifference(from: before, inside: visible, masks: [])?.stable != true)
        #expect(before.visibleDifference(from: before, inside: visible, masks: [visible])?.stable != true)
        let hidden = CGRect(x: visible.minX, y: visible.minY, width: 180, height: visible.height)
        #expect(repaint.visibleDifference(from: before, inside: visible, masks: [hidden])?.stable == true)
        let right = CGRect(x: hidden.maxX, y: visible.minY, width: 220, height: visible.height)
        #expect(repaint.visibleDifference(from: before, inside: right, masks: [])?.stable == true)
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
        #expect(current.comparison(with: prior)?.id == prior.id)
        #expect(current.comparison(with: prior)?.difference.changed == 0)
        #expect(current.comparison(with: nil) == nil)
        #expect(current.comparison(with: current) == nil)
        #expect(current.comparison(with: preview(prior.id, context: UUID())) == nil)
        #expect(current.comparison(with: preview(prior.id, time: now + .milliseconds(1))) == nil)
        #expect(current.comparison(with: preview(prior.id, pixels: [0, 0, 200, 120])) == nil)
        #expect(current.comparison(with: preview(prior.id, crop: window.bounds.insetBy(dx: 1, dy: 1))) == nil)
        let replaced = SkydiveWorkspaceImage.Area(
            window: window, node: AXUIElementCreateApplication(45), bounds: window.bounds)
        #expect(current.comparison(with: preview(prior.id, document: replaced)) == nil)
    }

    @Test @MainActor func motionContinuityRequiresAPostReleaseViewOfTheSameScene() throws {
        typealias Preview = SkydiveLiveObserver.PublishedPreview
        let id = UUID()
        let release = ContinuousClock.now
        let area = SkydiveWorkspaceImage.Area(
            window: window, node: AXUIElementCreateApplication(44), bounds: window.bounds)
        func preview(
            _ frame: String, _ pixels: SkydiveFrameChange, _ offset: Int, context: UUID? = nil
        ) -> Preview {
            let sample = SkydiveLiveObserver.InputBaseline(
                context: context ?? id, before: pixels, boundary: release, capturedAt: release + .milliseconds(offset))
            return Preview(
                id: frame, sample: sample, scope: .document(area), bounds: window.bounds, pixels: [0, 0, 400, 240])
        }
        let small = try sample(CGRect(x: 40, y: 40, width: 100, height: 100))
        let large = try sample(CGRect(x: 0, y: 0, width: 390, height: 200))
        let interim = preview("aaaaaaaaaaaa", try sample(), -100)
        let after = preview("bbbbbbbbbbbb", small, 10)
        let local = try #require(after.motionDifference(from: interim, releasedAt: release))
        #expect(!local.requiresAlignment)
        let modal = preview(after.id, try sample(CGRect(x: 104, y: 64, width: 192, height: 112)), 20)
        let panel = try #require(modal.motionDifference(from: interim, releasedAt: release))
        #expect(panel.percent < 35 && panel.requiresAlignment)
        #expect(after.motionDifference(from: interim, releasedAt: release + .milliseconds(11)) == nil)
        #expect(after.motionDifference(from: interim, releasedAt: release - .milliseconds(100)) == nil)
        let switched = preview(after.id, small, 10, context: UUID())
        #expect(switched.motionDifference(from: interim, releasedAt: release) == nil)
        let changed = preview(after.id, large, 10)
        let broad = try #require(changed.motionDifference(from: interim, releasedAt: release))
        #expect(broad.percent >= 35)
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
