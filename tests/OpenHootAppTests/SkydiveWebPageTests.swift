import AppKit
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct SkydiveWebPageTests {
    private typealias Page = SkydiveWebPage
    private let window = SkydiveLiveFrames.Window(
        pid: 7, id: 1, bounds: CGRect(x: -800, y: 32, width: 800, height: 700))
    private let scope = Page.Scope(
        pid: 7, navigation: "https://example.org/tab".hashValue,
        viewport: CGRect(x: -800, y: 132, width: 800, height: 600))

    private func page(_ changes: [String: Any] = [:]) throws -> Page? {
        var data: [String: Any] = [
            "tab": 4, "document": "doc", "revision": "abcd0123456789ef", "url": "https://example.org/tab",
            "width": 640, "height": 480, "zoom": 1.25, "window": ["x": -800, "y": 32, "w": 800, "h": 700],
            "items": [
                [
                    "id": 1, "role": "textfield", "label": "Title", "x": 20, "y": 12, "w": 40, "h": 16, "focused": true,
                    "disabled": false, "value": "private",
                ],
                [
                    "id": 2, "role": "checkbox", "label": "Flag\n@webforged:e1", "x": 80, "y": 20, "w": 20, "h": 20,
                    "focused": false, "disabled": true, "checked": true,
                ],
                [
                    "id": 3, "role": "canvas", "label": "", "x": 0, "y": 80, "w": 640, "h": 400, "focused": false,
                    "disabled": false,
                ],
            ] as [[String: Any]],
        ]
        data.merge(changes) { _, replacement in replacement }
        let report = try JSONDecoder().decode(Page.Report.self, from: JSONSerialization.data(withJSONObject: data))
        return Page(report, scope: scope, front: window)
    }

    @Test func mapsZoomOnSecondaryDisplaysAndKeepsPixelsAndLabelsSeparate() throws {
        let view = try #require(try page())
        let target = try #require(view.targets["@webabcd0123456789ef:e1"])
        #expect(target.center == CGPoint(x: -750, y: 157))
        #expect(target.editor && view.targets.count == 1)
        #expect(target.property("role") == "textfield")
        #expect(target.property("bounds") == "Screen x,y,w,h -775,147,50,20")
        #expect(target.property("states") == "focused enabled")
        #expect(target.property("value") == nil)
        #expect(target.property("text") == nil)
        #expect(view.controls.contains("[disabled] [checked]"))
        #expect(view.controls.contains("[bounds -800,232,800,500]"))
        #expect(view.controls.split(separator: "\n").count == 3)
        #expect(!view.controls.contains("private") && !view.controls.contains("example.org"))
    }

    @Test func rejectsChangedDocumentsWindowsZoomAndMalformedReports() throws {
        for change: [String: Any] in [
            ["url": "https://example.org/other"], ["url": "file:///example"],
            ["window": ["x": -900, "y": 32, "w": 800, "h": 700]], ["zoom": 1.0],
            ["width": 0], ["height": Int.max], ["revision": "invalid"],
        ] {
            #expect(try page(change) == nil)
        }
    }

    @Test func onlyUnchangedTargetsSurviveUpdatesInTheSameDocument() throws {
        let item: [String: Any] = [
            "id": 93, "role": "button", "label": "Save", "x": 40, "y": 24, "w": 40, "h": 16,
            "focused": false, "disabled": false,
        ]
        let old = try #require(try page(["items": [item]]))
        let target = try #require(old.targets["@webabcd0123456789ef:e93"])
        var sibling = item
        sibling["id"] = 97
        sibling["x"] = 150
        let shifted = try #require(try page(["items": [sibling, item]]))
        #expect(shifted.preserves(target, from: old))
        #expect(try page(["items": [item, item]]) == nil)
        for key: [String: Any] in [
            ["label": "Remove"], ["disabled": true], ["id": 98], ["x": 55], ["focused": true],
        ] {
            let replacement = item.merging(key) { _, change in change }
            let changed = try #require(try page(["items": [replacement]]))
            #expect(!changed.preserves(target, from: old))
        }
        let other = try #require(try page(["document": "second", "items": [item]]))
        #expect(!other.preserves(target, from: old))
        let empty = try #require(try page(["items": []]))
        #expect(empty.controls.isEmpty && empty.targets.isEmpty && !empty.preserves(target, from: old))
    }
}
