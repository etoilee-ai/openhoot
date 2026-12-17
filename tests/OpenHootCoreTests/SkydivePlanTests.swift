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
        action.planWait = .init(role: "button", label: "Next", state: "selected", timeoutMilliseconds: 700)
        #expect(try decoder.decode(SkydiveAction.self, from: JSONEncoder().encode(action)) == action)
        let invalid = [
            SkydiveAction(target: "desktop_click"),
            SkydiveAction(target: "desktop_snapshot", focusID: UUID()),
            SkydiveAction(target: "desktop_snapshot", continuousID: UUID()),
        ]
        for var item in invalid {
            item.planID = UUID()
            item.planWait = action.planWait
            #expect(throws: DecodingError.self) {
                _ = try decoder.decode(SkydiveAction.self, from: JSONEncoder().encode(item))
            }
        }
        action.planID = nil
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(SkydiveAction.self, from: JSONEncoder().encode(action))
        }
        for timeout in [-1, 0, 2001] {
            #expect(!SkydivePlanWait(role: "button", label: "Next", state: nil, timeoutMilliseconds: timeout).isValid)
        }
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
        #expect(catalog.operations == ["click", "type", "expect", "until"])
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

    @Test func newReferencesAndUnrelatedChangesCannotJustifyRepeatingADispatchedClick() throws {
        func page(_ ref: String, position: Int32) -> SkydivePlanPage {
            let target = SkydivePlanPage.Control(
                ref: ref, role: "button", label: "Continue", center: [position, 1])
            return .init(text: ref + " button Continue", controls: [target], complete: true)
        }
        let initial = page("@one:e1", position: 1)
        #expect(initial.sameBindings(as: page("@two:e4", position: 1)))
        #expect(!initial.sameBindings(as: page("@two:e4", position: 2)))
        let step = try SkydivePlan.Step(
            ["op": "click", "role": "button", "label": "Continue"], catalog: #require(try tools().planCatalog))
        let refresh = SkydivePlanPage(
            text: "Refresh",
            controls: page("@two:e4", position: 1).controls + [
                .init(ref: "@two:e5", role: "button", label: "Unrelated")
            ], complete: true)
        #expect(!step.change(from: initial, to: refresh).targetChanged)
        #expect(step.change(from: initial, to: page("@two:e4", position: 2)).targetChanged)
    }

    @Test func rejectsUnsafeOrOversizedArmsBeforeEvaluatingConditions() throws {
        let catalog = try #require(try tools().planCatalog)
        let prefix =
            #"{"steps":[{"op":"branch","when":{"role":"button","label":"Next"},"then":[{"op":"yield"}],"otherwise":["#
        for alternative in [
            #"{"op":"yield","text":"hidden"}"#, #"{"op":"click","role":"button","label":"Go","ref_id":"old"}"#,
            #"{"op":"branch","when":{"role":"button","label":"Another"},"then":[{"op":"yield"}]}"#,
            Array(repeating: #"{"op":"yield"}"#, count: 15).joined(separator: ","),
        ] {
            let data = Data((prefix + alternative + "]}]}").utf8)
            #expect(throws: SkydiveTools.Invalid.self) { _ = try SkydivePlan(data, catalog: catalog) }
        }
    }

    @Test func optionalActionsNeverForceAWaitOrInferAbsenceFromTruncation() throws {
        let catalog = try #require(try tools().planCatalog)
        let data = Data(
            #"""
            {"steps":[
                {"op":"click","role":"button","label":"Show"},
                {"op":"type","role":"textfield","label":"Draft","text":"Text","state":"empty"},
                {"op":"click","role":"button","label":"Apply","when":{"role":"tab","label":"Preview"}},
                {"op":"until","role":"button","label":"Done","state":"selected"}
            ]}
            """#.utf8)
        let plan = try SkydivePlan(data, catalog: catalog)
        let first = try #require(plan.steps[0].required)
        #expect(SkydivePlan.wake(after: first, next: plan.steps[1], milliseconds: 200)?.state == "focused")
        #expect(SkydivePlan.wake(after: first, next: plan.steps[2], milliseconds: 200) == nil)
        #expect(SkydivePlan.wake(after: first, next: plan.steps[3], milliseconds: 200)?.timeoutMilliseconds == 2000)
        guard case .step(let guarded) = plan.steps[2] else {
            Issue.record("Missing guard")
            return
        }
        #expect(throws: SkydivePlan.Stop.self) {
            _ = try guarded.decide(on: .init(text: "", controls: [], complete: false))
        }
        guard case .skipped = try guarded.decide(on: .init(text: "", controls: [], complete: true)) else {
            Issue.record("A false guard cannot authorize input")
            return
        }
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
        guard case .step(let step) = plan.steps.first else {
            Issue.record("Missing step")
            return
        }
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
