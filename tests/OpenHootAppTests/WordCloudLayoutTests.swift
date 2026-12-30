import CoreGraphics
import Foundation
import Testing

@testable import OpenHootPresentation

struct WordCloudLayoutTests {
    @Test func pillsStaySeparateAndTheHighestRankedTermIsCenteredAfterAnAddition() throws {
        var items = [
            WordCloudLayout.Item(id: "青岚", heat: 0.6, size: CGSize(width: 60, height: 32)),
            WordCloudLayout.Item(id: "KiteDeck", heat: 0.8, size: CGSize(width: 106, height: 36)),
            WordCloudLayout.Item(id: "知序", heat: 0.4, size: CGSize(width: 56, height: 30)),
        ]
        let first = WordCloudLayout.place(items, from: [:])
        #expect(first["KiteDeck"] == .zero)
        items.append(.init(id: "Zephyrine Sync", heat: 1, size: CGSize(width: 164, height: 42)))
        let points = WordCloudLayout.place(items, from: first)
        #expect(points["Zephyrine Sync"] == .zero)

        var frames = [CGRect]()
        for item in items {
            let center = try #require(points[item.id])
            let frame = CGRect(
                x: center.x - item.size.width / 2, y: center.y - item.size.height / 2,
                width: item.size.width, height: item.size.height)
            #expect(!frames.contains { $0.intersects(frame) })
            frames.append(frame)
        }
    }

    @Test func zoomStaysBetweenItsLimitsFromTheWheelThePinchAndTheButtons() {
        let viewport = CGSize(width: 800, height: 600)
        var camera = WordCloudCamera()
        camera.wheel(deltaY: -100_000, pinch: false, at: CGPoint(x: 10, y: 10), in: viewport)
        #expect(camera.zoom == WordCloudCamera.zoomRange.upperBound)
        camera.wheel(deltaY: 100_000, pinch: true, at: CGPoint(x: 700, y: 500), in: viewport)
        #expect(camera.zoom == WordCloudCamera.zoomRange.lowerBound)
        #expect(camera.scaled(by: 1 / 1.3).zoom == WordCloudCamera.zoomRange.lowerBound)
        #expect(WordCloudCamera(zoom: 2.3).scaled(by: 1.3).zoom == WordCloudCamera.zoomRange.upperBound)
        #expect(WordCloudCamera(zoom: 40).zoom == WordCloudCamera.zoomRange.upperBound)
    }

    @Test func wheelZoomKeepsThePointUnderThePointerStill() {
        let viewport = CGSize(width: 800, height: 600)
        var camera = WordCloudCamera(panX: 40, panY: -25, zoom: 0.6)
        let pointer = CGPoint(x: 610, y: 140)
        let world = CGPoint(
            x: (pointer.x - viewport.width / 2 - camera.panX) / camera.zoom,
            y: (pointer.y - viewport.height / 2 - camera.panY) / camera.zoom)
        camera.wheel(deltaY: -120, pinch: false, at: pointer, in: viewport)
        #expect(abs(camera.zoom - 0.6 * exp(120 * 0.0022)) < 1e-9)
        let after = camera.screen(world, in: viewport)
        #expect(abs(after.x - pointer.x) < 1e-6 && abs(after.y - pointer.y) < 1e-6)
        #expect(WordCloudCamera(zoom: 0.5).pillScale == 0.5)
        #expect(abs(WordCloudCamera(zoom: 2).pillScale - pow(2, 0.68)) < 1e-12)
    }
}
