import Foundation
import Testing

@testable import OpenHootDesktop

struct SkydiveLayoutTests {
    private let front = SkydiveLiveFrames.Window(
        pid: 9, id: 42, bounds: CGRect(x: -200, y: 20, width: 600, height: 400))

    private func node(
        _ role: String, _ x: Int, _ y: Int, width: Int = 20, height: Int = 18,
        fields: [String: Any] = [:]
    ) throws -> SkydiveObservation.Node {
        var entry: [String: Any] = [
            "role": role, "bounds": ["x": x, "y": y, "width": width, "height": height],
        ]
        entry.merge(fields) { _, value in value }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(SkydiveObservation.Node.self, from: JSONSerialization.data(withJSONObject: entry))
    }

    @Test func appearanceSamplesRequireCurrentUnnamedPeers() throws {
        var layout = SkydiveLayout(window: front)
        layout.observe(try node("cell", -150, 100))
        layout.observe(try node("button", -90, 100, fields: ["name": "Name"]))
        #expect(layout.samples == nil)
        layout.observe(try node("cell", -110, 100))
        let samples = try #require(layout.samples)
        #expect(samples.points(in: front, at: .now) == [CGPoint(x: -140, y: 109), CGPoint(x: -100, y: 109)])
        #expect(samples.points(in: front, at: samples.expires).isEmpty)
        let other = SkydiveLiveFrames.Window(pid: front.pid, id: 44, bounds: front.bounds)
        #expect(samples.points(in: other, at: .now).isEmpty)
    }

    @Test func passiveContentHasOneVisibleBoxAndNoText() throws {
        let nodes = try [
            node("group", -250, 50, width: 400, height: 100),
            node(
                "document", -250, 50, width: 400, height: 100,
                fields: [
                    "interactive": false, "name": "private title", "value": "private value", "ref_id": "@abc:e1",
                ]),
            node("private role", 10, 230, width: 300, height: 100),
        ]
        for order in [nodes, Array(nodes.reversed())] {
            var layout = SkydiveLayout(window: front)
            for item in order { layout.observe(item) }
            #expect(layout.summary == "Screen layout (x,y,w,h)\ndocument -200,50,350,100\nunknown 10,230,300,100")
        }
    }

    @Test func repeatedControlsAreGroupedWithoutInferredPositions() throws {
        var layout = SkydiveLayout(window: front)
        for x in [-100, -70, -40] {
            for y in [48, 70, 92] where x != -70 || y != 70 {
                let item = try node("button", x, y)
                layout.observe(item)
                layout.observe(item)
            }
        }
        let text = layout.summary
        #expect(text.contains("button 20x18 centers x=[-90,-60,-30] y=[57,101]"))
        #expect(text.contains("button 20x18 centers x=[-90,-30] y=[79]"))
        #expect(!text.contains("y=[57,79,101]"))
    }

    @Test func rejectsUnprovenFramesAndSensitiveOrHiddenControls() throws {
        var layout = SkydiveLayout(window: front)
        for state in ["disabled", "hidden", "offscreen", "protected", "secure", "busy", "invalid"] {
            layout.observe(try node("button", 0, 40, width: 180, height: 180, fields: ["states": [state]]))
        }
        for fields in [["bounds_space": "window"], ["source_window_id": "w-12"]] {
            layout.observe(try node("group", 0, 40, width: 180, height: 180, fields: fields))
        }
        layout.observe(try node("securetextfield", 0, 40, width: 180, height: 180))
        layout.observe(try node("group", 500, 40, width: 180, height: 180))
        #expect(layout.summary.isEmpty)
    }

    @Test func longRegularAxesRemainCompactAndBounded() throws {
        var layout = SkydiveLayout(window: front)
        for i in 0..<80 {
            layout.observe(try node("region", i, 40 + i, width: 160, height: 150))
        }
        for column in 0..<16 { layout.observe(try node("cell", 22 * column, 310)) }
        #expect(layout.summary.contains("cell 20x18 centers x=[10...340 step 22] y=[319]"))
        #expect(layout.summary.count <= 550)
    }
}
