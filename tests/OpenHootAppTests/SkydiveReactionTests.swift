import AppKit
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

/// In-process component timings only. AppKit controls never enter a window. We synthesize
/// the MCP snapshot from their accessibility labels and deliver actions by hit testing.
/// No screen capture, cross-process AX calls, physical input, model inference or network.
@MainActor
struct SkydiveReactionTests {
    @Test func openingReadExpiresWithItsSceneWindowOrControlGeometry() throws {
        let window = SkydiveLiveFrames.Window(pid: 1, id: 1, bounds: CGRect(x: 0, y: 0, width: 300, height: 200))
        let surface = SkydiveScreenContext(
            id: UUID(), app: "Editor", focus: "toolbar", controls: ["Save"], controlCenters: ["60,40"])
        let data = Data(
            """
            {"command":"snapshot","ok":true,"data":{"snapshot_id":"off","window":{"id":"w-1"},"complete":true,
              "tree":{"role":"window","children":[{"name":"Save","role":"button","ref_id":"@off:e1",
              "bounds":{"x":10,"y":20,"width":100,"height":40}}]}}}
            """.utf8)
        let controls = try SkydiveMCPControls(data, command: "snapshot", pid: 1, frontWindow: window, forPlan: true)
        let page = SkydiveOpeningView(surface: surface, window: window, revision: 2, started: .now, controls: controls)
        #expect(page.matches(window: window, surface: surface, revision: 2))
        #expect(page.serves(["window_id": "w-\(window.id)"], window: window, surface: surface, revision: 2))
        #expect(!page.serves(["window_id": "w-901"], window: window, surface: surface, revision: 2))
        #expect(!page.serves(["depth": 1], window: window, surface: surface, revision: 2))
        #expect(!page.serves([:], window: window, surface: surface, revision: 3))
        #expect(
            !page.serves([:], window: window, surface: surface, revision: 2, now: page.started + .milliseconds(550)))
        #expect(!page.reserved(for: UUID(), surface: surface, revision: 2))
        #expect(!page.matches(window: window, surface: surface, revision: 3))
        #expect(!page.matches(window: window, surface: surface, revision: 2, now: page.started + .seconds(4)))
        let other = SkydiveLiveFrames.Window(pid: 1, id: 7, bounds: window.bounds)
        #expect(!page.matches(window: other, surface: surface, revision: 2))
        let moved = SkydiveScreenContext(
            id: surface.id, app: surface.app, focus: surface.focus, controls: surface.controls,
            controlCenters: ["160,40"])
        #expect(!page.matches(window: window, surface: moved, revision: 2))

        let command = UUID()
        let reservation = SkydiveMCPControls.Reservation(command: command, focus: surface.id)
        let prepared = try SkydiveMCPControls(
            data, command: "snapshot", pid: 1, frontWindow: window, reservation: reservation, forPlan: true)
        let draft = SkydiveOpeningView(
            surface: surface, window: window, revision: 2, started: reservation.created, controls: prepared)
        #expect(draft.reserved(for: command, surface: surface, revision: 2))
        #expect(!draft.reserved(for: UUID(), surface: surface, revision: 2))
        #expect(!draft.reserved(for: command, surface: surface, revision: 3))
        #expect(!draft.reserved(for: command, surface: moved, revision: 2))
        #expect(!draft.reserved(for: command, surface: nil, revision: 2))
        #expect(draft.matches(window: window, surface: surface, revision: 2))
        #expect(!draft.matches(window: other, surface: surface, revision: 2))
        #expect(!draft.matches(window: window, surface: surface, revision: 2, now: reservation.expires))
        let plan = try #require(prepared.planPage)
        #expect(plan.controls.first?.ref == "@off:e1")
        #expect(plan.controls.first?.center == nil)
        #expect(!plan.text.contains("[xy "))
    }

    @Test func anEditorBehindASuggestionsWindowServesOnlyTheExplicitKeyboardOwner() throws {
        typealias Window = SkydiveLiveFrames.Window
        let host = Window(pid: 4, id: 2, bounds: CGRect(x: 0, y: 0, width: 400, height: 300))
        let panel = Window(pid: 4, id: 3, bounds: CGRect(x: 0, y: 50, width: 250, height: 150))
        let surface = SkydiveScreenContext(id: UUID(), app: "Editor", focus: "text_field", controls: [])
        let data = Data(
            """
            {"command":"snapshot","ok":true,"data":{"snapshot_id":"host","window":{"id":"w-2"},"complete":true,
              "tree":{"role":"window","children":[{"role":"textfield","name":"Title","ref_id":"@host:e1",
                "states":["focused"],"bounds":{"x":10,"y":10,"width":80,"height":30}}]}}}
            """.utf8)
        let controls = try SkydiveMCPControls(data, command: "snapshot", pid: 4, frontWindow: panel, forPlan: true)
        let view = SkydiveOpeningView(surface: surface, window: panel, revision: 3, started: .now, controls: controls)
        let fields = ["window_id": "w-2"]
        #expect(view.serves(fields, window: panel, surface: surface, revision: 3, keyboard: { host }))
        #expect(!view.serves([:], window: panel, surface: surface, revision: 3, keyboard: { host }))
        #expect(!view.serves(fields, window: panel, surface: surface, revision: 3, keyboard: { panel }))
        #expect(!view.serves(fields, window: panel, surface: surface, revision: 4, keyboard: { host }))
        #expect(!view.matches(window: panel, surface: surface, revision: 3))
        #expect(controls.pointerTargets.isEmpty)
    }

    private enum Path: String, CaseIterable {
        case knownPosition, localTree, simulatedPlanner
    }

    @MainActor
    final class Board: NSObject {
        private let view = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 200))
        private var hits = [Int]()
        private static let positions: [Int] = {
            var seed: UInt64 = 0x5EED
            return (0..<30).map { _ in
                seed = seed &* 6_364_136_223_846_793_005 &+ 1
                return Int((seed >> 32) % 20)
            }
        }()

        override init() {
            super.init()
            _ = NSApplication.shared
            for index in 0..<20 {
                let button = NSButton(title: "Other", target: self, action: #selector(activated))
                button.tag = index
                button.setAccessibilityRole(.button)
                button.frame = CGRect(x: (index % 5) * 120, y: (index / 5) * 50, width: 100, height: 40)
                view.addSubview(button)
            }
            view.setAccessibilityChildren(view.subviews)
        }

        @objc private func activated(_ button: NSButton) { hits.append(button.tag) }

        private func show(_ index: Int) {
            hits.removeAll()
            for case let button as NSButton in view.subviews {
                button.title = button.tag == index ? "Target" : "Other"
                button.setAccessibilityLabel(button.title)
            }
        }

        private func activate(_ point: CGPoint) {
            guard let button = view.hitTest(point) as? NSButton else { return }
            button.sendAction(button.action, to: button.target)
        }

        private func snapshot() throws -> SkydiveMCPControls {
            let children = (view.accessibilityChildren() ?? []).compactMap { item -> [String: Any]? in
                guard let button = item as? NSButton, button.accessibilityRole() == .button,
                    let name = button.accessibilityLabel()
                else { return nil }
                let box = button.frame
                return [
                    "name": name, "role": "button", "ref_id": "@off:e\(button.tag + 1)",
                    "bounds": ["x": box.minX, "y": box.minY, "width": box.width, "height": box.height],
                ]
            }
            let body: [String: Any] = [
                "snapshot_id": "off", "window": ["id": "w-1"], "complete": true,
                "tree": ["role": "window", "children": children] as [String: Any],
            ]
            let bytes = try JSONSerialization.data(withJSONObject: ["command": "snapshot", "ok": true, "data": body])
            return try SkydiveMCPControls(
                bytes, command: "snapshot", pid: 1, frontWindow: .init(pid: 1, id: 1, bounds: view.bounds))
        }

        /// The same seeded target, receipt, coordinate guard and activation sink serve all planners.
        /// A nil decision function models a target whose center is already known to the caller.
        func episode(_ trial: Int, decide: (@MainActor (String) async throws -> String?)? = nil)
            async throws -> (elapsedMS: Double, missed: Bool, wrong: Bool)
        {
            let index = Self.positions[trial]
            let box = view.subviews[index].frame
            let known = CGPoint(x: box.midX, y: box.midY)
            show(index)
            let start = ContinuousClock.now
            if let decide {
                let controls = try snapshot()
                if case .verified(let body) = controls.outcome, let xy = try await decide(body),
                    let points = controls.targets, points.references(["xy": xy]),
                    points.allowsControlInput(["xy": xy], front: { points.window })
                {
                    let coords = xy.split(separator: ",", omittingEmptySubsequences: false)
                    if coords.count == 2, let x = Double(coords[0]), let y = Double(coords[1]) {
                        activate(CGPoint(x: x, y: y))
                    }
                }
            } else {
                activate(known)
            }
            return ((ContinuousClock.now - start) / .milliseconds(1), hits.isEmpty, !hits.isEmpty && hits != [index])
        }
    }

    /// Include the real wire codecs and schema checks. The fixed planner can see only
    /// the model-facing snapshot receipt. It has no access to the expected answer.
    private func plan(_ outcome: SkydiveOutcome, catalog: SkydiveMCPCatalog) throws -> String? {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let session = UUID()
        let command = UUID()
        let reply = SkydiveRequest.reply(session, command: command, call: UUID(), result: outcome)
        guard
            case .reply(_, _, _, .verified(let summary), _, _, _) = try decoder.decode(
                SkydiveRequest.self, from: encoder.encode(reply)),
            let point = Self.target(in: summary),
            let wire = catalog.wireArguments("desktop_mouse_click", arguments: try encoder.encode(["xy": point]))
        else { return nil }
        let action = SkydiveAction(target: "desktop_mouse_click", arguments: wire)
        let call = SkydiveEvent.perform(session, command: command, call: UUID(), action: action)
        guard
            case .perform(_, _, _, let received) = try decoder.decode(
                SkydiveEvent.self, from: encoder.encode(call)), let bytes = received.arguments,
            catalog.accepts(received.target, arguments: bytes),
            let fields = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        else { return nil }
        return SkydiveDesktopServer.checked(received.target, fields: fields)?["xy"] as? String
    }

    private static func target(in summary: String) -> String? {
        let matches = summary.matches(of: #/ button Target \[xy (\d+,\d+)\]/#)
        return matches.count == 1 ? String(matches[0].1) : nil
    }

    @Test func offscreenBoardDistinguishesWrongActivationFromNoActivation() async throws {
        let board = Board()
        let wrong = try await board.episode(0) { summary in
            summary.firstMatch(of: #/ button Other \[xy (\d+,\d+)\]/#).map { String($0.1) }
        }
        #expect(wrong.wrong && !wrong.missed)
        let invalid = try await board.episode(0) { _ in "4000,4000" }
        #expect(!invalid.wrong && invalid.missed)
        let none = try await board.episode(0) { _ in nil }
        #expect(!none.wrong && none.missed)
    }

    @Test func offscreenReaction() async throws {
        let board = Board()
        let catalog = try SkydiveMCPCatalog(
            Data(
                """
                [{"name":"desktop_mouse_click","description":"Click","inputSchema":{
                    "type":"object","properties":{"xy":{"type":"string"}},"required":["xy"]}}]
                """.utf8))
        var timings = [Path: [Double]]()
        var misses = [Path: Int]()
        var wrong = [Path: Int]()
        for trial in 0..<30 {
            for offset in Path.allCases.indices {
                let path = Path.allCases[(trial + offset) % Path.allCases.count]
                let result =
                    switch path {
                    case .knownPosition: try await board.episode(trial)
                    case .localTree: try await board.episode(trial) { Self.target(in: $0) }
                    case .simulatedPlanner: try await board.episode(trial) { try plan(.verified($0), catalog: catalog) }
                    }
                timings[path, default: []].append(result.elapsedMS * 1000)
                if result.missed { misses[path, default: 0] += 1 }
                if result.wrong { wrong[path, default: 0] += 1 }
            }
        }
        for path in Path.allCases {
            let values = try #require(timings[path]?.sorted())
            let missed = misses[path, default: 0]
            let incorrect = wrong[path, default: 0]
            print(
                "Skydive offscreen \(path) n=\(values.count) misses=\(missed) wrong=\(incorrect) "
                    + "p50_us=\((values[14] + values[15]) / 2) p95_us=\(values[28])")
            #expect(missed == 0 && incorrect == 0)
        }
    }
}
