import CoreGraphics
import Foundation
import Testing

@testable import OpenHootDesktop

/// Synthetic window pixels only. No accessibility permissions or display capture.
struct SkydiveInputFeedbackTests {
    private let window = SkydiveLiveFrames.Window(
        pid: 44, id: 7, bounds: CGRect(x: -500, y: 40, width: 400, height: 240))

    private func sample(_ edit: CGRect? = nil) throws -> SkydiveFrameChange {
        let bitmap = try #require(
            CGContext(
                data: nil, width: 400, height: 240, bitsPerComponent: 8, bytesPerRow: 1600,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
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
        #expect(old.changedArea(from: old, inside: visible, masks: []) == nil)
        let changed = try #require(next.changedArea(from: old, inside: visible, masks: []))
        #expect(visible.contains(changed))
        #expect(next.changedArea(from: old, inside: visible, masks: [changed]) == nil)
        let other = CGRect(x: -260, y: 50, width: 120, height: 210)
        #expect(next.changedArea(from: old, inside: other, masks: []) == nil)
    }
}
