import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication

@MainActor
struct SkydiveGuidebookTests {
    typealias Control = SkydiveAffordance
    typealias Surface = SkydiveSurfaceInfo
    typealias Record = SkydiveGuideRecord

    private let field = Control(role: "searchfield", label: "Catalog")!
    private let alternate = Control(role: "button", label: "Find")!
    private let request = "Focus Catalog"

    private func screen(
        _ scope: String = "app", page: String = "home", revision: String = "1",
        focus: String = "group", click: Control? = nil, controls: [Control]? = nil, transient: Bool = false
    ) -> SkydiveScreenContext {
        let info = Surface(
            scope: Surface.digest(scope), name: "Sample", page: page, revision: revision,
            kind: scope == "app" ? .desktop : .web, controls: controls ?? [field, alternate],
            demonstration: click, transient: transient)
        return .init(
            id: UUID(), app: "Sample", bundle: "sample.app", title: "Main", focus: focus,
            controls: [field.label], controlRoles: ["search_field"], appVersion: revision, knowledge: info)
    }

    @MainActor private final class Storage {
        var ticket: UUID?
        var writes = 0
        var items = [UUID: Record]()
        private(set) lazy var book = SkydiveGuidebook(
            report: { _ in }, load: { [unowned self] id, _ in self.ticket = id },
            save: { [unowned self] batch in
                self.writes += 1
                for row in batch { self.items[row.id] = row }
            })

        func open(_ context: SkydiveScreenContext, data: [Record] = []) throws {
            ticket = nil
            book.activate(context)
            book.receive(data, ticket: try #require(ticket))
        }
    }

    private func practiced(_ context: SkydiveScreenContext) throws -> Record {
        let action = try #require(SkydiveSkill(focused: field, effect: "searchfield"))
        let source = try #require(context.knowledge)
        var item = try #require(action.record(for: request, on: source, id: UUID()))
        item.status = .practiced
        item.uses = 4
        item.successes = 4
        return item
    }

    @Test func nativeMenusSurviveMissingFocusWithoutAuthorizingInputOrDuplicatingShortcuts() throws {
        let db = Storage()
        let shortcut = try #require(Control(role: "menuitem", label: "Catalog", shortcut: "⌘K", region: "menu"))
        let focused = screen(controls: [field, shortcut])
        let skill = try practiced(focused)
        let menu = Surface(
            scope: skill.scope, name: "Sample", page: Surface.menuPage, revision: "1", kind: .desktop,
            controls: [shortcut])
        let window = SkydiveScreenContext(id: UUID(), app: "Sample", knowledge: menu)
        try db.open(window, data: [skill])
        let book = db.book
        #expect(db.items.values.map(\.control) == [shortcut])
        #expect(book.hints(request, context: window)?.contains("⌘K") == true)
        #expect(book.hints(request, context: window)?.contains(skill.id.uuidString) == false)
        book.begin(context: window)
        #expect(book.bind(request, context: window) == nil)
        book.activate(focused)
        book.begin(context: focused)
        #expect(book.bind(request, context: focused) != nil)
        book.activate(window)
        #expect(db.items.values.filter { $0.control == shortcut }.count == 1)
        #expect(book.bind(request, context: window) == nil)
        book.activate(.init(id: UUID(), app: "Sample", knowledge: focused.knowledge))
        #expect(book.current == nil)
        for forged in [
            screen(page: Surface.menuPage, controls: [field]),
            screen(page: Surface.menuPage, click: shortcut, controls: [shortcut]),
            screen("site", page: Surface.menuPage, controls: [shortcut]),
        ] {
            book.activate(forged)
            #expect(book.current == nil)
        }
    }

    @Test func lateReadProtectedFocusAndUnknownProfilesDoNotTransferRoutes() throws {
        let db = Storage()
        let app = screen()
        let book = db.book
        book.activate(app)
        let old = try #require(db.ticket)
        let site = screen("site", page: "public.home")
        try db.open(site, data: [practiced(site)])
        book.receive([try practiced(app)], ticket: old)
        #expect(book.records.count == 2)
        #expect(book.records.allSatisfy { $0.kind == .capability && $0.scope == site.knowledge?.scope })
        let writes = db.writes
        book.activate(site)
        #expect(db.writes == writes)
        book.begin(context: site)
        #expect(book.bind(request, context: site) == nil)
        book.activate(screen("unknown", click: alternate, transient: true))
        book.activate(screen("unknown", focus: "search_field Catalog", transient: true))
        #expect(db.writes == writes)
        book.activate(nil)
        #expect(book.records.isEmpty)
        #expect(book.hints(request, context: app) == nil)
    }

    @Test func practicedActionNeedsFreshUniqueControlAndMatchingVersion() throws {
        let db = Storage()
        let context = screen()
        let item = try practiced(context)
        try db.open(context, data: [item])
        let book = db.book
        book.begin(context: context)
        #expect(book.bind(request, context: context)?.1 != nil)
        #expect(book.bind("Focus the other control", context: context, id: item.id) == nil)
        let duplicate = screen(controls: [field, field])
        book.activate(duplicate)
        book.begin(context: duplicate)
        #expect(book.bind(request, context: duplicate) == nil)
        let upgraded = screen(revision: "2", controls: [])
        book.activate(upgraded)
        book.begin(context: upgraded)
        #expect(db.items[item.id]?.issue == .changed)
        #expect(book.bind(request, context: upgraded, id: item.id) == nil)
        #expect(book.hints(request, context: upgraded)?.contains(item.id.uuidString) == false)
    }

    @Test func failedStepKeepsEvidenceAndManualCorrectionOnlySuggestsAnAlternative() throws {
        let db = Storage()
        let context = screen()
        let item = try practiced(context)
        try db.open(context, data: [item])
        let book = db.book
        book.begin(context: context)
        _ = book.bind(request, context: context)
        book.reject(.missing, step: 2)
        #expect(db.items[item.id]?.failedStep == 2)
        #expect(db.items[item.id]?.steps == item.steps)
        #expect(db.items[item.id]?.status == .review)
        book.activate(screen(click: alternate))
        #expect(!book.records.contains { $0.kind == .demonstration })
        let after = screen(focus: "search_field Catalog")
        book.activate(after)
        let sample = try #require(book.records.first { $0.kind == .demonstration })
        #expect(sample.effect == "searchfield")
        #expect(db.items[item.id]?.alternativeID == sample.id)
        #expect(book.hints(request, context: after)?.contains("possibleAlternative") == true)
        book.begin(context: after)
        #expect(book.bind(request, context: after, id: item.id) == nil)
        #expect(book.bind(request, context: after, id: sample.id) == nil)
    }

    @Test func unverifiedClickAndChangedUserSpeechCannotPromoteASkill() throws {
        let db = Storage()
        let before = screen()
        let after = screen(focus: "search_field Catalog")
        try db.open(before)
        let book = db.book
        for approved in [false, true] {
            book.begin(context: before)
            book.activate(after)
            book.input(
                .init(target: "desktop_click"), reference: "searchfield Catalog [can click]",
                result: .delivered("ok"), before: before, after: after)
            book.finish(request, verified: approved)
            #expect(book.records.filter { $0.kind == .skill }.count == (approved ? 1 : 0))
        }
        book.correction()
        #expect(book.records.first { $0.kind == .skill }?.issue == .corrected)
    }

    @Test func observerCanOnlyLabelCurrentControlsAndPredictionsNeverBecomeSpeechMatches() throws {
        let db = Storage()
        let screen = screen()
        let item = try practiced(screen)
        try db.open(screen, data: [item])
        let book = db.book
        let roles = book.prepare(for: "Find", context: screen)
        #expect(roles == ["searchfield"])
        let perception = SkydivePerception()
        perception.update(screen)
        perception.prepare("Find")
        #expect(perception.observationRoles(roles) == ["search_field"])
        #expect(perception.consumeMatches(for: "Find").isEmpty)
        let tags = [SkydiveControlTag(index: 0, category: .search), .init(index: 80, category: .edit)]
        book.classify(tags, controls: [field], on: UUID(), context: screen)
        #expect(book.records.allSatisfy { $0.semantic == nil })
        book.classify(tags, controls: [field], on: screen.id, context: screen)
        #expect(book.records.filter { $0.semantic == "search" }.count == 1)
        let reload = Storage()
        try reload.open(screen, data: book.records)
        #expect(reload.book.prepare(for: "Find", context: screen) == roles)
        #expect(reload.writes == 0)
    }

    @Test func learnedTypingUsesOnlyTheNewLiteralWithNoArchivedArguments() throws {
        let catalog = try SkydiveMCPCatalog(
            Data(
                #"""
                [
                  {"name":"desktop_snapshot","description":"Read","inputSchema":{"type":"object","properties":{
                  "window_id":{"type":"string"},"timeout_ms":{"type":"integer"},"include_bounds":{"type":"boolean"}}}},
                  {"name":"desktop_type","description":"Type","inputSchema":{"type":"object","properties":{
                  "ref_id":{"type":"string"},"text":{"type":"string"}}}}
                ]
                """#.utf8))
        let tools = try #require(SkydivePlan.Catalog(catalog))
        let plan = try SkydivePlan(
            Data(#"{"steps":[{"op":"type","role":"searchfield","label":"Catalog","text":"opaque-LY!"}]}"#.utf8),
            catalog: tools)
        let page = SkydivePlanPage(
            text: "ok",
            controls: [
                .init(ref: "@temporary:e8", role: "searchfield", label: "Catalog", states: ["focused", "valueMatched"])
            ], complete: true)
        let context = screen()
        let source = try #require(context.knowledge)
        let route = try #require(SkydiveSkill(plan, page: page, source: source))
        var record = try #require(route.record(for: "Search opaque-LY!", on: source, id: UUID()))
        let raw = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        #expect(!raw.contains("opaque-LY"))
        #expect(!raw.contains("@temporary"))
        #expect(record.match("Search another!") == "another!")
        #expect(record.match("Post another!") == nil)
        #expect(record.match("Search ") == nil)
        #expect(record.match("Search line\nbreak") == nil)
        #expect(record.localResult("Search another!") == nil)
        let enter = try #require(SkydiveSkill(focused: field, effect: field.role))
        let combined = try #require(SkydiveSkill(joining: enter, to: route))
        #expect(combined.steps.map(\.operation) == ["click", "until", "type"])
        #expect(SkydiveSkill(joining: route, to: route) == nil)
        let db = Storage()
        record.status = .verified
        record.successes = 1
        try db.open(context, data: [record])
        db.book.begin(context: context)
        let command = "Search another!"
        #expect(db.book.bind(command, context: context, id: record.id) == nil)
        let hints = db.book.hints(command, context: context, publish: true)
        #expect(hints?.contains(record.id.uuidString) == true)
        #expect(db.book.bind(command, context: context) == nil)
        let (bound, local) = try #require(db.book.bind(command, context: context, id: record.id))
        #expect(local == nil)
        let rebound = try SkydivePlan(bound, catalog: tools)
        #expect(rebound.steps.first?.required?.text == "another!")
    }
}
