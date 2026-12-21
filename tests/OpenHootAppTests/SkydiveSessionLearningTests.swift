import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootPresentation

@MainActor
struct SkydiveSessionLearningTests {
    private let desktop = SkydiveSurfaceInfo.digest("desktop")
    private let site = SkydiveSurfaceInfo.digest("site")

    private func guide(scope: String, label: String) throws -> SkydiveGuideRecord {
        let control = try #require(SkydiveAffordance(role: "button", label: label, shortcut: "⌘F"))
        return SkydiveGuideRecord(
            scope: scope, name: "Editor", page: "document", revision: "1", kind: .capability, control: control)
    }

    @Test func onlyTheCurrentListeningSessionCanReuseAControl() throws {
        let session = SkydivePresentation()
        session.beginSession(UUID())
        let row = try guide(scope: desktop, label: "Find")
        #expect(session.learning.guides(for: desktop).isEmpty)
        let notes = session.learning.receive([row])
        let note = try #require(notes.first)
        #expect(notes.count == 1 && note.contains("Find") && note.contains("⌘F"))
        #expect(!note.contains(desktop))
        #expect(session.learning.guides(for: site).isEmpty)
        #expect(session.learning.receive([row]).isEmpty)
        #expect(session.learning.guides(for: desktop) == [row])

        session.phase = .off
        #expect(session.learning.guides(for: desktop).isEmpty)
        let next = UUID()
        session.beginSession(next)
        #expect(session.learning.guides(for: desktop).isEmpty)
        guard case .start(_, _, _, _, _, _, _, _, let memory, _) = session.startRequest(next, catalog: Data()) else {
            Issue.record("Expected a start request")
            return
        }
        #expect(memory == Data())
        session.phase = .off
    }

    @Test func invalidAndMixedDeltasCannotDisplaceVerifiedSteps() throws {
        var session = SkydiveSessionLearning()
        let find = try guide(scope: desktop, label: "Find")
        let siteRow = try guide(scope: site, label: "Browse")
        _ = session.guides(for: desktop)
        #expect(session.receive([find, siteRow]).isEmpty)
        #expect(session.receive([find, find]).isEmpty)
        #expect(session.guides(for: desktop).isEmpty)
        let field = try #require(SkydiveAffordance(role: "searchfield", label: "Query"))
        var route = SkydiveGuideRecord(
            scope: desktop, name: "Editor", page: "document", revision: "1", kind: .skill,
            control: find.control,
            steps: [.init(operation: "click", control: find.control), .init(operation: "type", control: field)],
            successes: 1, status: .verified, effect: "list", intent: SkydiveSurfaceInfo.digest("intent"))
        let notes = session.receive([route])
        let note = try #require(notes.first)
        #expect(note.contains("Find") && note.contains("Query") && note.contains("→"))
        #expect(!note.contains(SkydiveSurfaceInfo.digest("intent")))
        route.status = .review
        route.issue = .changed
        #expect(session.receive([route]).isEmpty)
        #expect(session.guides(for: desktop) == [route])
        for unsafe in [
            "abc@host", "File:notes", "Folder/Item", #"Folder\Item"#, "?auth=value", "Bearer login", "123456",
        ] {
            #expect(SkydiveAffordance(role: "button", label: unsafe) == nil)
        }
    }

    @Test func largerControlTreesRetainVerifiedStepsAndFitAHelperReply() throws {
        var session = SkydiveSessionLearning()
        _ = session.guides(for: desktop)
        let control = try #require(SkydiveAffordance(role: "button", label: String(repeating: "选", count: 48)))
        let steps = Array(repeating: SkydiveGuideRecord.Step(operation: "click", control: control), count: 16)
        let skill = SkydiveGuideRecord(
            scope: desktop, name: "Editor", page: "document", revision: "1", kind: .skill, control: control,
            steps: steps, status: .verified)
        _ = session.receive([skill])
        for batch in 0..<5 {
            let rows = try (0..<32).map { try guide(scope: desktop, label: "Action \(batch)-\($0)") }
            _ = session.receive(rows)
        }
        let result = session.guides(for: desktop)
        #expect(result.count == 128 && result.first == skill)
        #expect(try JSONEncoder().encode(result).count <= 480 * 1024)
    }

    @Test func timingNotesRequireMultipleObservationsAndExcludeFingerprints() throws {
        var memory = SkydiveMemory()
        let surface = SkydiveMemory.Surface(app: 777777, build: 2, focus: .window, nearby: [.button])
        let transition = SkydiveMemory.Transition(surface: surface, tool: .click, target: .button, next: .dialog)
        memory.timings = [.init(transition: transition, ticks: 5, repeated: false, day: 1234)]
        #expect(try SkydiveSessionLearning.timings(memory.encoded()).isEmpty)
        memory.timings = [.init(transition: transition, ticks: 5, repeated: true, day: 1234)]
        let notes = try SkydiveSessionLearning.timings(memory.encoded())
        #expect(notes.count == 1 && notes[0].contains("100") && !notes[0].contains("777777"))
        #expect(SkydiveSessionLearning.timings(Data([0])).isEmpty)
    }
}
