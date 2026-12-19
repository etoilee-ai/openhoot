import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication

@MainActor
struct SkydivePerceptionTests {
    private let id = UUID()
    private func view(
        _ controls: [String], _ roles: [String]? = nil, knowledge: SkydiveSurfaceInfo? = nil
    ) -> SkydiveScreenContext {
        .init(
            id: id, app: "Example", title: "Private title", focus: "group Private value",
            controls: controls, controlRoles: roles, knowledge: knowledge)
    }

    @Test func livePageDraftSurvivesUnrelatedChangesButCannotUseAReplacement() throws {
        let state = SkydivePerception()
        let ref = "@web0123456789abcdef:e2"
        let row = ref + " button Expand [xy 50,80]"
        func view(_ text: String) -> SkydiveScreenContext {
            .init(id: id, app: "Browser", focus: "group", isBrowser: true, webControls: text)
        }
        state.update(view(row))
        state.prepare("Click Expand")
        let draft = try #require(state.draftSnapshot)
        #expect(draft.web && draft.text == row)
        #expect(state.reserveSnapshot() == nil)
        #expect(state.webUpdate(starting: true) != nil)
        state.update(view(row + "\n@web0123456789abcdef:e3 link More [xy 76,45]"))
        #expect(state.webReferences == [ref])
        #expect(state.takeSnapshot(for: "Click Expand")?.command == draft.command)
        state.prepare("Click Expand")
        state.update(view(row.replacingOccurrences(of: ":e2", with: ":e4")))
        #expect(!draft.usable(on: state.current))
        #expect(state.webReferences.isEmpty)
        #expect(state.takeSnapshot(for: "Click Expand") == nil)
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

    @Test func projectedTargetsRespectIdentifierBoundariesAndDoNotOutliveSpeech() {
        let hearing = SkydiveHearing()
        let state = SkydivePerception()
        state.update(view(["Export"], ["button"]))
        hearing.project(from: "", to: "请打开 Export", through: 400)
        hearing.project(from: "请打开 Export", to: "请打开Exporter", through: 800)
        #expect(!state.namesControl(hearing.stablePrefix))
        hearing.project(from: "请打开Exporter", to: "请打开Export 设置", through: 1200)
        #expect(!state.namesControl(hearing.stablePrefix))
        hearing.project(from: "请打开Export 设置", to: "请打开 Export设置面板", through: 1600)
        #expect(state.namesControl(hearing.stablePrefix))
        hearing.end()
        #expect(hearing.stablePrefix.isEmpty)
        hearing.project(from: "请打开Export 设置", to: "请打开Export 设置", through: 2000)
        #expect(hearing.stablePrefix.isEmpty)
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

    @Test func pixelChangesPreserveSpeechAndAXTargetsButMovingControlsRetireThem() throws {
        func surface(_ center: String) -> SkydiveScreenContext {
            .init(
                id: id, app: "Example", focus: "group", controls: ["Next"], controlRoles: ["button"],
                controlCenters: [center], change: .init(bounds: CGRect(x: 40, y: 10, width: 30, height: 20)))
        }
        let state = SkydivePerception()
        let original = surface("90,30")
        state.update(original)
        _ = state.prompt("Press Next")
        state.prepare("Press Next")
        let read = try #require(state.reserveSnapshot())
        let next = surface("90,30")
        state.update(next)
        #expect(next != original && state.current == next)
        #expect(state.change() == nil)
        state.receiveSnapshot("@a:e1 button Next", for: read.command)
        #expect(state.draftSnapshot?.expires == read.expires)
        state.update(surface("98,35"))
        #expect(state.draftSnapshot == nil)
        #expect(state.change() != nil)
    }

    @Test func passiveDiscoveryPreservesTheOriginalReadAndPredictionWithoutNewAuthority() throws {
        let target = try #require(SkydiveAffordance(role: "button", label: "Next"))
        let menu = try #require(SkydiveAffordance(role: "menuitem", label: "Copy", shortcut: "⌘C", region: "menu"))
        let cue = SkydiveVisualCue(column: 1, row: 2, fingerprint: "abcdef0123456789")
        let visual = try #require(SkydiveAffordance(role: "button", label: "Zoom", region: "visual", visual: cue))
        let window = UUID()
        func screen(_ items: [SkydiveAffordance]) -> SkydiveScreenContext {
            view(
                ["Next"], ["button"],
                knowledge: .init(
                    scope: SkydiveSurfaceInfo.digest("Example"), name: "Example", page: "document", revision: "1",
                    kind: .desktop, controls: items, windowID: window))
        }
        let state = SkydivePerception()
        let start = screen([target])
        state.update(start)
        _ = state.prompt("Press Next")
        state.prepare("Press Next")
        let read = try #require(state.reserveSnapshot())
        state.update(screen([target, menu]))
        state.receiveSnapshot("@a:e1 button Next", for: read.command)
        let pending = try #require(state.draftSnapshot)
        let draft = SkydiveDraft(words: "Press Next", surface: pending.surface, snapshot: pending, input: "") { _ in nil
        }
        defer { draft.discard() }
        let enriched = screen([target, visual, menu])
        state.update(enriched)
        #expect(state.current == enriched)
        #expect(state.change() == nil)
        #expect(state.draftSnapshot?.expires == read.expires)
        #expect(!draft.matches("Press Zoom", surface: state.current, snapshot: state.draftSnapshot))
        let claimed = try #require(state.takeSnapshot(for: "Press Next"))
        #expect(claimed.command == read.command && claimed.text == "@a:e1 button Next")
        #expect(draft.matches("Press Next", surface: state.current, snapshot: claimed))
        #expect(state.takeSnapshot(for: "Press Next") == nil)
        #expect(!start.preservesPreparedTargets(from: enriched))
    }

    @Test func passiveDiscoveryCannotMaskRealTargetChangesOrRenewAnExpiredView() throws {
        let target = try #require(SkydiveAffordance(role: "button", label: "Next"))
        let menu = try #require(SkydiveAffordance(role: "menuitem", label: "Copy", shortcut: "⌘C", region: "menu"))
        let other = try #require(SkydiveAffordance(role: "button", label: "Other"))
        let window = UUID()
        func knowledge(
            _ items: [SkydiveAffordance], page: String = "document", revision: String = "1", moved: Bool = false,
            demonstration: SkydiveAffordance? = nil
        ) -> SkydiveSurfaceInfo {
            .init(
                scope: SkydiveSurfaceInfo.digest("Example"), name: "Example", page: page, revision: revision,
                kind: .desktop, controls: items, demonstration: demonstration, windowID: moved ? UUID() : window)
        }
        let start = view(["Next"], ["button"], knowledge: knowledge([target]))
        let items = [target, menu]
        let extra = knowledge(items)
        for changed in [
            view(["Other"], ["button"], knowledge: extra), view(["Next"], ["tab"], knowledge: extra),
            view(["Next"], ["button"], knowledge: knowledge(items, moved: true)),
            view(["Next"], ["button"], knowledge: knowledge(items, page: "other")),
            view(["Next"], ["button"], knowledge: knowledge(items, revision: "2")),
            view(["Next"], ["button"], knowledge: knowledge(items, demonstration: target)),
            view(["Next"], ["button"], knowledge: knowledge([other, menu])),
            view(["Next"], ["button"], knowledge: knowledge([target, other, menu])),
            view(["Next"], ["button"], knowledge: knowledge([target, menu, menu])),
        ] {
            #expect(!changed.preservesPreparedTargets(from: start))
        }
        let state = SkydivePerception()
        state.update(start)
        state.prepare("Press Next")
        let read = try #require(state.reserveSnapshot())
        state.update(view(["Next"], ["button"], knowledge: extra), at: read.expires)
        state.receiveSnapshot("@a:e1 button Next", for: read.command)
        #expect(state.takeSnapshot(for: "Press Next") == nil)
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
