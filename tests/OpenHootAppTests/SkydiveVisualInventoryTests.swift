import CoreGraphics
import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

/// Synthetic OCR output. No screen captures, real applications, or recognition service.
struct SkydiveVisualInventoryTests {
    private typealias Visual = SkydiveVisualInventory
    private typealias Label = SkydiveWindowText.Label
    private let bounds = CGRect(x: -480, y: 120, width: 400, height: 320)
    private let region = CGRect(x: -480, y: 160, width: 400, height: 64)

    private func strip(height: Int = 128, change: CGRect = .zero) throws -> CGImage {
        let bitmap = try #require(
            CGContext(
                data: nil, width: 800, height: height, bitsPerComponent: 8, bytesPerRow: 800,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 800, height: height))
        bitmap.setFillColor(gray: 0, alpha: 1)
        for x in stride(from: 0, to: 800, by: 23) {
            bitmap.fill(CGRect(x: x, y: 0, width: 10, height: height))
        }
        bitmap.fill(change)
        return try #require(bitmap.makeImage())
    }

    private func label(_ text: String, x: CGFloat = 10, y: CGFloat = 18) -> Label {
        Label(text: text, rect: CGRect(x: x, y: y, width: 56, height: 16))
    }

    @Test func admitsOnlyExactStaticActionsAndNeverDuplicatesNativeTargets() throws {
        let menu = try #require(SkydiveAffordance(role: "menuitem", label: "Inspect", shortcut: "⌘I", region: "menu"))
        let editor = try #require(SkydiveAffordance(role: "textfield", label: "Search", region: "toolbar"))
        let labels = [
            label("Inspect"), label("Search", x: 100), label("打开", x: 220),
            label("Settings", y: 90), label("Personal chat"), label("Save new file"),
            label("314159"), label("person@example.invalid"), label("token"), label("Account"),
        ]
        let hits = Visual.identify(
            labels, image: try strip(), region: region, bounds: bounds, controls: [menu, editor])
        #expect(hits.map(\.command.label) == ["Inspect", "打开"])
        let item = try #require(hits.first)
        let cue = try #require(item.command.visual)
        #expect(cue.column == 0 && cue.row == 1 && cue.valid)
        #expect(item.bounds.midX == -442 && item.bounds.midY == 186)
        #expect(item.command.region == "visual" && item.command.role == "button")
        #expect(item.field == nil)
        let data = String(decoding: try JSONEncoder().encode(item.command), as: UTF8.self)
        #expect(!data.contains("bounds") && !data.contains("-442"))
    }

    @Test func repeatedButtonsAndUnboundedAreasAreDiscarded() throws {
        let image = try strip()
        let duplicate = Visual.identify(
            [label("Save"), label("SAVE", x: 200)], image: image, region: region, bounds: bounds, controls: [])
        #expect(duplicate.isEmpty)
        let page = Visual.identify([label("Filter")], image: image, region: bounds, bounds: bounds, controls: [])
        #expect(page.isEmpty)
    }

    @Test func clickAssociationRequiresAnUnchangedToolbarAndOneHit() throws {
        let image = try strip(height: 640)
        let toolbar = try #require(Visual.sample(image, bounds: bounds, region: region, excluding: []))
        let hits = Visual.identify(
            [label("Settings")], image: toolbar.image, region: region, bounds: bounds, controls: [])
        let item = try #require(hits.first)
        let sample = ContinuousClock.now
        let window = SkydiveLiveFrames.Window(pid: 53, id: 12, bounds: bounds)
        let inventory = Visual(
            window: window, capturedAt: sample, hits: hits, region: region,
            excluding: [], signature: toolbar.signature)
        let point = CGPoint(x: item.bounds.midX, y: item.bounds.midY)
        let current = Visual.Frame(image: image, pid: 53, windowID: 12, bounds: bounds, capturedAt: sample)
        #expect(inventory.hit(at: point, frame: current) == item.command)
        let body = try strip(height: 640, change: CGRect(x: 0, y: 0, width: 300, height: 100))
        let refreshed = Visual.Frame(
            image: body, pid: 53, windowID: 12, bounds: bounds, capturedAt: sample + .milliseconds(1))
        #expect(inventory.hit(at: point, frame: refreshed) == item.command)
        let header = try strip(height: 640, change: CGRect(x: 0, y: 460, width: 300, height: 80))
        let changed = Visual.Frame(
            image: header, pid: 53, windowID: 12, bounds: bounds, capturedAt: sample + .milliseconds(1))
        let other = Visual.Frame(image: image, pid: 53, windowID: 15, bounds: bounds, capturedAt: sample)
        #expect(inventory.hit(at: point, frame: changed) == nil)
        #expect(inventory.hit(at: point, frame: other) == nil)
        let duplicate = Visual(
            window: window, capturedAt: sample, hits: hits + hits, region: region,
            excluding: [], signature: toolbar.signature)
        #expect(duplicate.hit(at: point, frame: current) == nil)
    }

    @Test func masksKnownInputsBeforeRecognitionEvenIfTheyContainACommand() throws {
        let hidden = CGRect(x: bounds.minX, y: region.minY, width: 180, height: 56)
        let empty = try strip(height: 640)
        let filled = try strip(height: 640, change: CGRect(x: 4, y: 460, width: 300, height: 80))
        let first = try #require(Visual.sample(empty, bounds: bounds, region: region, excluding: [hidden]))
        let second = try #require(Visual.sample(filled, bounds: bounds, region: region, excluding: [hidden]))
        #expect(first.signature == second.signature)
        #expect(Visual.sample(filled, bounds: bounds, region: region, excluding: [.infinite]) == nil)
        let hits = Visual.identify(
            [label("Search"), label("Settings", x: 230)], image: second.image, region: region, bounds: bounds,
            controls: [], excluding: [hidden])
        #expect(hits.map(\.command.label) == ["Settings"])
    }

    @Test func observerCannotAssociateClicksWhenLearningIsOffOrNotListening() async {
        await MainActor.run {
            let observer = SkydiveLiveObserver()
            #expect(observer.observedClick(at: .zero) == nil)
            observer.learningEnabled = true
            #expect(observer.observedClick(at: .zero) == nil)
        }
    }

    @Test func onlyNewStaticEditorsInTheClickedWindowCanBecomeAnEditDemonstration() throws {
        let button = try #require(SkydiveAffordance(role: "button", label: "Filter", region: "toolbar"))
        let field = try #require(SkydiveAffordance(role: "textfield", label: "Filter", region: "toolbar"))
        let window = UUID()
        let start = ContinuousClock.now
        func page(_ items: [SkydiveAffordance], id: UUID? = nil, path: String = "main") -> SkydiveSurfaceInfo {
            .init(
                scope: SkydiveSurfaceInfo.digest("desktop"), name: "Editor", page: path, revision: "1",
                kind: .desktop, controls: items, windowID: id ?? window)
        }
        let opened = SkydiveSurfaceInventory.Activation(source: page([button]), time: start)
        #expect(opened.accepts(field, in: page([button, field])))
        #expect(!opened.accepts(field, in: page([field, field])))
        #expect(!opened.accepts(field, in: page([field], id: UUID())))
        #expect(!opened.accepts(field, in: page([field], path: "other")))
        #expect(!opened.accepts(field, in: page([field]), now: start + .seconds(2)))
        let existing = SkydiveSurfaceInventory.Activation(source: page([field, button]), time: start)
        #expect(!existing.accepts(field, in: page([field])))
        let visual = SkydiveSurfaceInventory.Activation(
            source: page([], path: SkydiveSurfaceInfo.visualPage), time: start)
        #expect(visual.accepts(field, in: page([field])))
    }
}
