import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication
@testable import OpenHootExecution

struct SkydivePlanTests {
    @Test func planLeaseIsOptionalOnTheWireAndDoesNotAuthorizePreviews() throws {
        let decoder = JSONDecoder()
        var action = try decoder.decode(SkydiveAction.self, from: Data(#"{"target":"desktop_snapshot"}"#.utf8))
        #expect(action.planID == nil)
        #expect(action.supportsPreview)
        action.planID = UUID()
        let copy = try decoder.decode(SkydiveAction.self, from: JSONEncoder().encode(action))
        #expect(copy == action)
        #expect(!copy.supportsPreview)
    }

    private func tools(withRead: Bool = true) throws -> SkydiveTools {
        let catalog = """
            [
             {"name":"desktop_snapshot","description":"Read","inputSchema":{"type":"object","properties":{
               "window_id":{"type":"string"},"include_bounds":{"type":"boolean"},"timeout_ms":{"type":"integer"}}}},
             {"name":"desktop_type","description":"Insert","inputSchema":{"type":"object","properties":{
               "ref_id":{"type":"string"},"text":{"type":"string"}}}},
             {"name":"desktop_click","description":"Click","inputSchema":{"type":"object","properties":{"ref_id":{"type":"string"}}}}
            ]
            """
        let data = withRead ? catalog : catalog.replacingOccurrences(of: "window_id", with: "app")
        return try SkydiveTools(catalog: Data(data.utf8))
    }

    @Test func validatesTheWholePlanBeforeDispatchAndRequiresTheNativePrimitives() throws {
        let unsupported = try tools(withRead: false)
        #expect(unsupported.planCatalog == nil)
        #expect(unsupported.plannerDefinitions == unsupported.catalog?.nativeDefinitions)
        let supported = try tools()
        let catalog = try #require(supported.planCatalog)
        #expect(!catalog.canWait)
        #expect(catalog.operations == ["click", "type", "expect"])
        #expect(String(decoding: supported.plannerDefinitions, as: UTF8.self).contains("desktop_plan"))
        #expect(supported.catalog?.contains("desktop_plan") == false)
        let native = try SkydiveNativeTools(supported.plannerDefinitions)
        #expect(native.definitions.contains { $0["name"] as? String == "desktop_plan" })
        #expect(!native.proposalDefinitions.contains { $0["name"] as? String == "desktop_plan" })
        for invalid in [
            #""op":"check""#, #""op":"click","ref_id":"@old:e1""#, #""op":"type","text":"\n""#,
            #""op":"click","unless":{"label":"x"}"#, #""op":"click","state":"unknown""#,
        ] {
            let data = Data(
                """
                {"steps":[{"op":"click","role":"button","label":"OK"},{"role":"button","label":"Next",\(invalid)}]}
                """.utf8)
            #expect(throws: SkydiveTools.Invalid.self) { _ = try SkydivePlan(data, catalog: catalog) }
        }
    }

    @Test func newReferencesAloneCannotJustifyRepeatingADispatchedClick() {
        func page(_ ref: String, position: Int32) -> SkydivePlanPage {
            let target = SkydivePlanPage.Control(
                ref: ref, role: "button", label: "Continue", center: [position, 1])
            return .init(text: ref + " button Continue", controls: [target], complete: true)
        }
        let initial = page("@one:e1", position: 1)
        #expect(initial.sameBindings(as: page("@two:e4", position: 1)))
        #expect(!initial.sameBindings(as: page("@two:e4", position: 2)))
    }

    @Test func branchesOnlyOnUniqueEvidenceAndChecksNativeEditorReadback() throws {
        let catalog = try #require(try tools().planCatalog)
        let plan = try SkydivePlan(
            Data(
                #"""
                {"steps":[{"op":"type","role":"textfield","label":"Title","text":"Draft",
                           "unless":{"role":"button","label":"Review","state":"selected"}}]}
                """#.utf8),
            catalog: catalog)
        let step = try #require(plan.steps.first)
        let field = SkydivePlanPage.Control(
            ref: "@a:e2", role: "textfield", label: "Title", states: ["empty", "focused"])
        let review = SkydivePlanPage.Control(ref: "@a:e1", role: "button", label: "Review", states: ["selected"])
        let filled = SkydivePlanPage.Control(
            ref: "@b:e3", role: "textfield", label: "Title", states: ["focused", "valueMatched"])
        func page(_ items: [SkydivePlanPage.Control], complete: Bool = true) -> SkydivePlanPage {
            .init(text: "controls", controls: items, complete: complete)
        }
        guard case .skipped = try step.decide(on: page([review])),
            case .input(let data) = try step.decide(on: page([field]))
        else {
            Issue.record("Expected distinct branches")
            return
        }
        let fields = try JSONDecoder().decode([String: String].self, from: data)
        #expect(fields == ["ref_id": field.ref, "text": "Draft"])
        for invalid in [page([field, field]), page([review, review]), page([field], complete: false), page([filled])] {
            #expect(throws: SkydivePlan.Stop.self) { _ = try step.decide(on: invalid) }
        }
        #expect(throws: SkydivePlan.Stop.self) { try step.verify(on: page([field])) }
        try step.verify(on: page([filled]))
    }
}
