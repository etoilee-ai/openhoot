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

    @Test @MainActor func distantDraftRequiresOneEmptyFieldAndTheExactNewLine() throws {
        let edges = [
            CGRect(x: 0, y: 46, width: 400, height: 8),
            CGRect(x: 26, y: 46, width: 8, height: 180),
        ]
        let line = CGRect(x: 45, y: 63, width: 105, height: 14)
        let visible = SkydiveWindowText(
            size: window.bounds.size,
            labels: [.init(text: "Field.", rect: line)])
        let initial = try sample(fixture: edges)
        let changed = try sample(line, fixture: edges)
        var target = SkydiveWindowTyping(
            window: window, clicked: .now, position: CGPoint(x: 300, y: 160), beforeInsertion: initial)
        #expect(target.contains("Field.", in: visible, after: changed))
        #expect(!target.contains("Field", in: visible, after: changed))
        #expect(!target.contains("Field.", in: visible, after: initial))
        let resized = try sample(line, scale: 2, fixture: edges)
        #expect(!target.contains("Field.", in: visible, after: resized))
        let adjacent = edges + [CGRect(x: 206, y: 45, width: 5, height: 180)]
        let neighbour = try sample(line, fixture: adjacent)
        #expect(!target.contains("Field.", in: visible, after: neighbour))
        target.beforeInsertion = try sample(fixture: adjacent)
        #expect(!target.contains("Field.", in: visible, after: neighbour))
    }

    @Test @MainActor func distantDraftIsIndependentOfTileAlignmentAndCaretPosition() throws {
        for shift in stride(from: 0, to: 20, by: 2) {
            let offset = CGFloat(shift)
            let edges = [
                CGRect(x: 0, y: 0, width: 400, height: 40 + offset),
                CGRect(x: 0, y: 0, width: 40 + offset, height: 240),
            ]
            let caret = CGRect(x: 54 + offset, y: 54 + offset, width: 1, height: 20)
            let line = CGRect(x: caret.minX, y: caret.minY + 2, width: 120, height: 16)
            let text = SkydiveWindowText(
                size: window.bounds.size, labels: [.init(text: "Revision", rect: line.insetBy(dx: -2, dy: -2))])
            let divider = CGRect(x: 205, y: 0, width: 1, height: 240)
            for separated in [false, true] {
                let layout = separated ? edges + [divider] : edges
                let before = try sample(caret, scale: 2, fixture: layout)
                let after = try sample(line, scale: 2, fixture: layout)
                let target = SkydiveWindowTyping(
                    window: window, clicked: .now, position: CGPoint(x: 310, y: 165), beforeInsertion: before)
                #expect(target.contains("Revision", in: text, after: after) == !separated, "Offset \(shift)")
            }
        }
    }

    @Test @MainActor func segmentedDraftCannotLosePunctuationOrJoinDifferentControls() throws {
        let before = try sample()
        let after = try sample(CGRect(x: 40, y: 80, width: 120, height: 18))
        let target = SkydiveWindowTyping(
            window: window, clicked: .now, position: CGPoint(x: 115, y: 90), beforeInsertion: before)
        func labels(x: CGFloat = 100, y: CGFloat = 80, left: String = "第二", right: String = "行。") -> SkydiveWindowText {
            .init(
                size: window.bounds.size,
                labels: [
                    .init(text: left, rect: CGRect(x: 40, y: 80, width: 58, height: 18)),
                    .init(text: right, rect: CGRect(x: x, y: y, width: 60, height: 18)),
                ])
        }
        #expect(target.contains("第二行。", in: labels(), after: after))
        #expect(target.contains("第二行。", in: labels(left: "第二 ", right: " 行。"), after: after))
        #expect(!target.contains("第二行。", in: labels(left: "第 二"), after: after))
        #expect(!target.contains("第二行", in: labels(left: "第二行", right: "。"), after: after))
        #expect(!target.contains("第二行。", in: labels(), after: before))
        #expect(!target.contains("第二行", in: labels(), after: after))
        #expect(!target.contains("第二行。", in: labels(x: 130), after: after))
        #expect(!target.contains("第二行。", in: labels(y: 105), after: after))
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
