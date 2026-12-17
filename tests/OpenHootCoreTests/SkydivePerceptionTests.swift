import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication

@MainActor
struct SkydivePerceptionTests {
    private let id = UUID()
    private func view(_ controls: [String], _ roles: [String]? = nil) -> SkydiveScreenContext {
        .init(
            id: id, app: "Example", title: "Private title", focus: "group Private value",
            controls: controls, controlRoles: roles)
    }

    @Test func draftCanPrepareHintsButOnlyTheFinalWordsChooseThem() throws {
        let state = SkydivePerception()
        state.update(view(["Private Label", "Next", "Previous"], ["button", "tab", "button"]))
        state.prepare("Open private label")
        let prompt = state.prompt("Select next")
        #expect(prompt.contains(#""possibleLabelMatches":["tab"]"#))
        #expect(prompt.contains(#""button":2"#))
        #expect(!prompt.localizedCaseInsensitiveContains("private"))
        #expect(!prompt.contains("Previous"))
        #expect(state.change() == nil)
        state.update(view(["Private Label", "Next", "Previous"], ["button", "tab", "button"]))
        #expect(state.change() == nil)
        state.update(view(["Other"], ["slider"]))
        let change = try #require(state.change())
        #expect(change.contains("slider") && !change.contains("Other"))
        #expect(state.change() == nil)
        state.update(.init(id: UUID(), app: "Example", focus: "group"))
        #expect(state.change()?.contains("focus changed") == true)
    }

    @Test func missingRolesProtectedFocusAndExpiredViewsCannotSupplyMatches() {
        let state = SkydivePerception()
        for surface in [
            view(["Secret"]), view(["Secret"], ["SecretRole"]),
            .init(id: id, app: "Sample", controls: ["Secret"], controlRoles: ["button"]),
        ] {
            state.update(surface)
            state.prepare("Secret")
            #expect(!state.prompt("Secret").contains("possibleLabelMatches"))
        }
        state.update(view(["Next"], ["button"]), at: .now - .seconds(3))
        #expect(state.prompt("Next") == "Next")
        state.update(view(["Next"], ["button"]))
        state.prepare("Next")
        state.update(nil)
        #expect(state.prompt("Next") == "Next")
    }

    @Test func predictionReservesInferenceTimeWithoutExtendingOldControlLifetime() throws {
        let state = SkydivePerception()
        let surface = view(["Next"], ["button"])
        state.update(surface)
        state.prepare("Press Next")
        let first = try #require(state.reserveSnapshot())
        state.receiveSnapshot("@a:e1 button Next", for: first.command)
        let draft = SkydiveDraft(words: "Press Next", surface: surface, snapshot: first, input: "") { _ in nil }
        defer { draft.discard() }
        #expect(draft.expires == first.expires)
        state.prepare("Press Next", at: first.expires - .milliseconds(500), refreshLead: .seconds(1))
        #expect(state.reserveSnapshot() == nil)
        state.prepare("Press Next once", at: first.expires - .milliseconds(500), refreshLead: .seconds(1))
        let fresh = try #require(state.reserveSnapshot())
        #expect(fresh.command != first.command)
        #expect(!draft.matches("Press Next", surface: surface, snapshot: fresh))
    }

    @Test func longSpeechOnlyRefreshesExpiredControlsWhenNewWordsMatch() throws {
        let state = SkydivePerception()
        state.update(view(["Next"], ["button"]))
        state.prepare("Please")
        let first = try #require(state.reserveSnapshot())
        state.receiveSnapshot("@a:e1 button Next", for: first.command)
        state.prepare("Please press", at: first.expires)
        #expect(state.reserveSnapshot() == nil)
        state.prepare("Please press Next", at: first.expires)
        let fresh = try #require(state.reserveSnapshot())
        #expect(fresh.command != first.command)
        state.receiveSnapshot("@a:e1 button Next", for: first.command)
        state.receiveSnapshot("@b:e2 button Next", for: fresh.command)
        state.prepare("Please press Next", at: fresh.expires)
        #expect(state.reserveSnapshot() == nil)
        #expect(state.takeSnapshot(for: "Press Next")?.text == "@b:e2 button Next")
    }
}
