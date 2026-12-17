import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

struct SkydiveGuideStoreTests {
    private let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var file: URL { home.appending(path: "skydive/guides.sqlite") }
    private let desktop = SkydiveSurfaceInfo.digest("desktop")
    private let site = SkydiveSurfaceInfo.digest("web")

    private func guide(_ scope: String, _ label: String, id: UUID = UUID()) throws -> SkydiveGuideRecord {
        let control = try #require(SkydiveAffordance(role: "button", label: label))
        return .init(
            id: id, scope: scope, name: "Test App", page: "home", revision: "1", kind: .capability, control: control)
    }

    @Test func readsAndDeletionDoNotCreateStoreOrAffectLegacyMemory() throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let store = SkydiveGuideStore(home: home)
        #expect(try store.records(scope: desktop).isEmpty)
        #expect(try store.search("").isEmpty)
        try store.remove([UUID()])
        try store.clear()
        #expect(!files.fileExists(atPath: home.path))

        let old = SkydiveMemoryStore(home: home)
        let memory = try SkydiveMemory().encoded()
        try old.save(memory)
        let first = try guide(desktop, "Connect")
        let second = try guide(site, "Open")
        try store.save([first, second])
        let attrs = try files.attributesOfItem(atPath: file.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try SkydiveGuideStore(home: home).records(scope: desktop) == [first])
        #expect(try store.records(scope: site) == [second])
        let before = try Data(contentsOf: file)
        try store.save([first, second])
        #expect(try Data(contentsOf: file) == before)
        try store.remove([first.id])
        #expect(try store.search("Connect").isEmpty)
        #expect(try store.search("") == [second])
        try store.clear()
        #expect(try store.search("Open").isEmpty)
        #expect(try store.search("").isEmpty)
        #expect(try old.load() == memory)
    }

    @Test func reindexesReplacementsAndTreatsQueryOperatorsLiterally() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SkydiveGuideStore(home: home)
        var first = try guide(site, "打开控制台")
        try store.save([first])
        #expect(try store.search("控制") == [first])
        first.control = try #require(SkydiveAffordance(role: "button", label: "Developer Tools", shortcut: "⌘K"))
        try store.save([first])
        #expect(try store.search("控制").isEmpty)
        #expect(try store.search("dev test") == [first])
        #expect(try store.search("⌘K") == [first])
        #expect(try store.search(#"" OR *"#).isEmpty)
        #expect(try store.search("") == [first])
    }

    @Test func localizedNameIncludesExactlyOneAppScopeAndKeepsLiteralMatches() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SkydiveGuideStore(home: home)
        let app = try guide(desktop, "Preferences")
        let literal = try guide(site, "工具箱")
        try store.save([app, literal, guide(site, "Settings")])
        let results = try store.search("工具箱", appScope: desktop)
        #expect(Set(results.map(\.id)) == [app.id, literal.id])
        #expect(try store.search("工具箱", appScope: nil) == [literal])
    }

    @Test func invalidRowsOrConflictingScopesRollBackSearchAndPayload() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SkydiveGuideStore(home: home)
        let existing = try guide(desktop, "Settings")
        let extra = try guide(site, "Preferences")
        try store.save([existing])
        let conflict = try guide(site, "Other", id: existing.id)
        #expect(throws: (any Error).self) { try store.save([extra, conflict]) }
        #expect(try store.search("Preferences").isEmpty)
        #expect(try store.records(scope: site).isEmpty)
        #expect(try store.search("Settings") == [existing])
        var invalid = existing
        invalid.uses = -1
        #expect(throws: (any Error).self) { try store.save([extra, invalid]) }
        #expect(try store.search("") == [existing])
    }

    @Test func scopeLoadPrioritizesPracticedSkillsAndLimitsContextOnly() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SkydiveGuideStore(home: home)
        var first = try guide(site, "Open")
        first.status = .practiced
        first.updated = 1
        try store.save([first] + (0..<130).map { try guide(site, "Button \($0)") })
        let page = try store.records(scope: site)
        #expect(page.count == 128 && page.first == first)
        #expect(try store.search("").count == 131)
    }

    @Test func largePlansRespectTheMessageBudgetWithoutDiscardingStoredSteps() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SkydiveGuideStore(home: home)
        let control = try #require(
            SkydiveAffordance(
                role: "button", label: String(repeating: "选", count: 48), region: String(repeating: "栏", count: 32)))
        let steps = Array(repeating: SkydiveGuideRecord.Step(operation: "click", control: control), count: 16)
        let rows = (0..<100).map { index in
            SkydiveGuideRecord(
                scope: desktop, name: "App", page: "page-\(index)", revision: "1", kind: .skill, control: control,
                steps: steps, updated: index, status: .verified)
        }
        try store.save(rows)
        let page = try store.records(scope: desktop)
        #expect(!page.isEmpty && page.count < rows.count)
        #expect(try JSONEncoder().encode(page).count <= 480 * 1024)
        #expect(try store.search("") == Array(rows.reversed()))
    }

    @Test func scopeDigestsStayCompatibleAndFiltersRejectPrivateLabels() throws {
        #expect(SkydiveSurfaceInfo.digest("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        for unsafe in [
            "abc@host", "File:notes", "Folder/Item", #"Folder\Item"#, "?auth=value", "Bearer login", "123456",
        ] {
            #expect(SkydiveAffordance(role: "button", label: unsafe) == nil)
        }
        #expect(try guide(desktop.uppercased(), "Menu").validated() == false)
        #expect(try guide(desktop, "⌘⌥K").validated())
    }

    @Test func rejectsLinkedDatabaseAndJournalAndPreservesCorruptData() throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let store = SkydiveGuideStore(home: home)
        let row = try guide(site, "Message")
        try store.save([row])
        let target = home.appending(path: "untouched")
        try files.moveItem(at: file, to: target)
        let before = try Data(contentsOf: target)
        try files.createSymbolicLink(at: file, withDestinationURL: target)
        #expect(throws: (any Error).self) { _ = try store.search("") }
        #expect(throws: (any Error).self) { try store.save([row]) }
        #expect(throws: (any Error).self) { try store.clear() }
        #expect(try Data(contentsOf: target) == before)
        try files.removeItem(at: file)
        try files.moveItem(at: target, to: file)
        let journal = URL(fileURLWithPath: file.path + "-journal")
        try files.createSymbolicLink(at: journal, withDestinationURL: file)
        #expect(throws: (any Error).self) { try store.remove([row.id]) }
        try files.removeItem(at: journal)
        let corrupt = Data("bad database".utf8)
        try corrupt.write(to: file)
        #expect(throws: (any Error).self) { try store.save([row]) }
        #expect(try Data(contentsOf: file) == corrupt)
    }
}
