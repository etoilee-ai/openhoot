import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootApplication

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

    private func tools(withRead: Bool = true, withScroll: Bool = false) throws -> SkydiveTools {
        let scroll = """
            {"name":"desktop_scroll","description":"Scroll","inputSchema":{"type":"object","required":["ref_id"],
             "properties":{"ref_id":{"type":"string"},"direction":{"type":"string"},"amount":{"type":"integer"}}}},
            """
        let catalog = """
            [
             \(withScroll ? scroll : "")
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

    @MainActor @Test func validatesTheWholePlanBeforeDispatchAndRequiresTheNativePrimitives() throws {
        let unsupported = try tools(withRead: false)
        #expect(unsupported.planCatalog == nil)
        #expect(unsupported.plannerDefinitions == unsupported.catalog?.nativeDefinitions)
        let supported = try tools()
        let catalog = try #require(supported.planCatalog)
        #expect(!catalog.canWait)
        #expect(catalog.operations == ["click", "type", "expect", "until"])
        #expect(String(decoding: supported.plannerDefinitions, as: UTF8.self).contains("desktop_plan"))
        #expect(supported.catalog?.contains("desktop_plan") == false)
        let native = try SkydiveResponsePolicy(definitions: supported.plannerDefinitions)
        #expect(native.mainFunctions.contains { $0["name"] as? String == "desktop_plan" })
        #expect(!native.predictionFunctions.contains { $0["name"] as? String == "desktop_plan" })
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

    @MainActor @Test func codexReceivesTypedPlanRequirementsOnlyForAvailableOperations() throws {
        typealias Object = SkydivePlan.Object
        let unavailable = try tools(withRead: false)
        let instructions = try SkydiveResponsePolicy(definitions: unavailable.plannerDefinitions).instructions
        #expect(!instructions.contains("desktop_plan"))
        for scroll in [false, true] {
            let definitions = try tools(withScroll: scroll).plannerDefinitions
            let native = try SkydiveResponsePolicy(definitions: definitions)
            #expect(native.instructions.contains("desktop_plan"))
            let plan = try #require(native.mainFunctions.first { $0["name"] as? String == "desktop_plan" })
            let schema = try #require(plan["parameters"] as? Object)
            #expect(schema["minProperties"] as? Int == 2)
            #expect(schema["maxProperties"] as? Int == 2)
            #expect(schema["required"] as? [String] == ["progress"])
            let root = try #require(schema["properties"] as? [String: Object])
            let steps = try #require(root["steps"]?["items"] as? Object)
            let choices = try #require(steps["anyOf"] as? [Object])
            let action = try #require(choices.first)
            #expect(choices.last?["required"] as? [String] == ["op", "when", "then"])
            let properties = try #require(action["properties"] as? [String: Object])
            #expect(properties["text"]?["type"] as? String == "string")
            #expect(properties["amount"]?["type"] as? String == (scroll ? "integer" : nil))
            let requirements = try #require(action["anyOf"] as? [Object])
            var required = [String: [String]]()
            for rule in requirements {
                let fields = try #require(rule["properties"] as? [String: Object])
                for op in try #require(fields["op"]?["enum"] as? [String]) {
                    required[op] = rule["required"] as? [String]
                }
            }
            #expect(required["click"] == ["label"])
            #expect(required["until"] == ["role", "label"])
            #expect(required["type"] == ["text"])
            #expect(required["scroll"] == (scroll ? ["direction"] : nil))
            #expect(required["check"] == nil)
        }
    }

    @Test func rejectionIdentifiesTheInvalidStepWithoutEchoingUntrustedInput() throws {
        let catalog = try #require(try tools(withScroll: true).planCatalog)
        let invalid: [(String, String)] = [
            (#"{"op":"private"}"#, "op string"),
            (#"{"op":"click","label":"private","private":true}"#, "Unexpected field"),
            (#"{"op":"type","text":["private"]}"#, "text string"),
            (#"{"op":"until","label":"private"}"#, "role string"),
            (#"{"op":"scroll","direction":"private"}"#, "direction string"),
            (#"{"op":"scroll","direction":"up","amount":true}"#, "integer"),
            (#"{"op":"expect","label":"private","state":"private"}"#, "state string"),
        ]
        for (item, expected) in invalid {
            let json = """
                {"steps":[{"op":"branch","when":{"role":"button","label":"private"},
                "then":[{"op":"yield"}],"otherwise":[\(item)]}]}
                """
            do {
                _ = try SkydivePlan(validating: Data(json.utf8), catalog: catalog)
                Issue.record("An invalid step in the other arm must stop the entire plan.")
            } catch {
                #expect(error.reason.contains("steps[0].otherwise[0]"))
                #expect(error.reason.contains(expected))
                #expect(!error.reason.contains("private"))
            }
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
        let tagged = SkydivePlanPage(
            text: "Tagged",
            controls: [
                .init(ref: "@two:e9", role: "button", label: "Continue", states: ["uniqueLabel"], center: [1, 1])
            ], complete: true)
        #expect(!step.change(from: initial, to: tagged).targetChanged)
        #expect(step.change(from: initial, to: page("@two:e4", position: 2)).targetChanged)
    }

    @Test func existingControlNeedsAFreshSnapshotButNoArrivalWait() throws {
        let plan = try SkydivePlan(
            Data(
                #"""
                {"steps":[
                    {"op":"click","role":"tab","label":"Options"},
                    {"op":"click","role":"button","label":"Next"},
                    {"op":"until","role":"button","label":"Next"}
                ]}
                """#.utf8),
            catalog: #require(try tools().planCatalog))
        let first = try #require(plan.steps.first?.required)
        let next = SkydivePlanPage.Control(ref: "@a:e1", role: "button", label: "Next")
        let before = SkydivePlanPage(text: "controls", controls: [next], complete: true)
        #expect(SkydivePlan.wake(after: first, next: plan.steps[1], milliseconds: 750, before: before) == nil)
        let explicit = SkydivePlan.wake(after: first, next: plan.steps[2], milliseconds: 750, before: before)
        #expect(explicit?.timeoutMilliseconds == SkydivePlan.untilMilliseconds)
        let after = SkydivePlanPage(text: "changed", controls: [], complete: true)
        let second = try #require(plan.steps[1].required)
        guard case .missing = try second.decide(on: after) else {
            Issue.record("An earlier binding cannot be reused")
            return
        }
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
            case .input(let data, _) = try step.decide(on: page([field]))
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

    @Test func uniqueLabelCanBindAcrossRolesWithoutGuessingOrUsingTruncatedEvidence() throws {
        let catalog = try #require(try tools().planCatalog)
        let click = try SkydivePlan.Step(["op": "click", "label": "Edit"], catalog: catalog)
        let editor = SkydivePlanPage.Control(ref: "@one:e1", role: "textfield", label: "Edit")
        let button = SkydivePlanPage.Control(ref: "@one:e2", role: "button", label: "Edit")
        for page in [
            SkydivePlanPage(text: "partial", controls: [editor], complete: false),
            SkydivePlanPage(text: "duplicates", controls: [editor, button], complete: true),
        ] {
            #expect(throws: SkydivePlan.Stop.self) { _ = try click.decide(on: page) }
        }
        let unique = SkydivePlanPage.Control(ref: "@two:e7", role: "textfield", label: "Edit", states: ["uniqueLabel"])
        for page in [
            SkydivePlanPage(text: "all", controls: [editor], complete: true),
            SkydivePlanPage(text: "partial", controls: [unique], complete: false),
        ] {
            guard case .input(_, let control) = try click.decide(on: page) else {
                Issue.record("Expected a fresh binding")
                return
            }
            #expect(control.ref == page.controls.first?.ref)
        }
        for invalid in [
            #"{"op":"click"}"#, #"{"op":"click","role":"button"}"#, #"{"op":"click","label":""}"#,
            #"{"op":"click","role":false,"label":"Edit"}"#, #"{"op":"until","label":"Edit"}"#,
            #"{"op":"type","label":null,"text":"Title"}"#, #"{"op":"click","label":"Edit","amount":3}"#,
            #"{"op":"type","role":"button","text":"Title"}"#,
        ] {
            #expect(throws: SkydiveTools.Invalid.self) {
                _ = try SkydivePlan(Data("{\"steps\":[\(invalid)]}".utf8), catalog: catalog)
            }
        }
    }

    @Test func focusedInsertionRequiresNativeStateAndCannotFollowAnUnrelatedClick() throws {
        let catalog = try #require(try tools().planCatalog)
        let plan = try SkydivePlan(
            Data(#"{"steps":[{"op":"click","label":"Subject"},{"op":"type","text":"Heading"}]}"#.utf8),
            catalog: catalog)
        let click = try #require(plan.steps.first?.required)
        let type = try #require(plan.steps.last?.required)
        let editor = SkydivePlanPage.Control(ref: "@one:e3", role: "textfield", label: "Subject")
        let wake = try #require(SkydivePlan.wake(after: click, next: plan.steps.last, milliseconds: 250, bound: editor))
        #expect(wake.isValid && wake.state == "focused" && wake.role == "textfield")
        let field = SkydivePlanPage.Control(
            ref: "@two:e1", role: "textarea", label: "", states: ["focused", "empty"])
        let page = SkydivePlanPage(text: "field", controls: [field], complete: true)
        guard case .input(let data, let bound) = try type.decide(on: page) else {
            Issue.record("Expected the current editor")
            return
        }
        let arguments = try JSONDecoder().decode([String: String].self, from: data)
        #expect(arguments == ["ref_id": field.ref, "text": "Heading"])
        let other = SkydivePlanPage.Control(ref: "@one:e1", role: "button", label: "Expand")
        #expect(throws: SkydivePlan.Stop.self) { try type.checkFocus(bound, afterClick: other, before: page) }
        #expect(throws: SkydivePlan.Stop.self) { try type.checkFocus(bound, afterClick: editor, before: page) }
        try type.checkFocus(bound, afterClick: other, before: .init(text: "before", controls: [other], complete: true))
        let written = SkydivePlanPage.Control(
            ref: "@three:e2", role: "textarea", label: "", states: ["focused", "valueMatched"])
        let after = SkydivePlanPage(text: "after", controls: [written], complete: true)
        try type.verify(on: after, bound: bound)
        #expect(throws: SkydivePlan.Stop.self) { try type.verify(on: after, bound: editor) }
        #expect(throws: SkydivePlan.Stop.self) { _ = try type.decide(on: after) }
        #expect(throws: SkydivePlan.Stop.self) {
            _ = try type.decide(on: .init(text: "multiple", controls: [field, field], complete: true))
        }
    }

    @Test func editorWakeExcludesThePreviousFieldAndRequiresFreshEmptyEvidence() throws {
        typealias Control = SkydivePlanPage.Control
        let button = Control(ref: "@one:e1", role: "button", label: "Add")
        let old = Control(ref: "@one:e2", role: "textfield", label: "Notes", states: ["focused", "empty"])
        let before = SkydivePlanPage(text: "before", controls: [button, old], complete: true)
        let wait = try #require(SkydivePlanWait(editorRole: "textfield", after: before, timeoutMilliseconds: 750))
        var read = SkydiveAction(target: "desktop_snapshot")
        read.planID = UUID()
        read.planWait = wait.withTimeout(150)
        let decoded = try JSONDecoder().decode(SkydiveAction.self, from: JSONEncoder().encode(read))
        let hint = try #require(decoded.planWait)
        #expect(hint.waitsForEditor && hint.timeoutMilliseconds == 150)
        #expect(!before.satisfies(hint))
        #expect(!hint.matchesEditor(role: "textarea", label: "Title"))
        let empty = Control(ref: "@two:e3", role: "textfield", label: "Title", states: ["focused", "empty"])
        let filled = Control(ref: "@two:e3", role: "textfield", label: "Title", states: ["focused"])
        #expect(SkydivePlanPage(text: "after", controls: [empty], complete: true).satisfies(hint))
        for fields in [[empty, old], [filled], [old], [button]] {
            #expect(!SkydivePlanPage(text: "after", controls: fields, complete: true).satisfies(hint))
        }
        let partial = SkydivePlanPage(text: "partial", controls: [button], complete: false)
        #expect(SkydivePlanWait(editorRole: "", after: partial, timeoutMilliseconds: 750) == nil)
        #expect(SkydivePlanWait(editorRole: "button", after: before, timeoutMilliseconds: 750) == nil)
        #expect(!SkydivePlanWait(role: "", label: "", state: "focused", timeoutMilliseconds: 750).isValid)
    }

    @Test func scrollingRebindsEachDirectionAndRejectsAmbiguousOrInvalidGestures() throws {
        let catalog = try #require(try tools(withScroll: true).planCatalog)
        let data = Data(
            #"{"steps":[{"op":"scroll","direction":"down"},{"op":"scroll","direction":"up","amount":6}]}"#.utf8)
        let unsupported = try #require(try tools().planCatalog)
        #expect(throws: SkydiveTools.Invalid.self) { _ = try SkydivePlan(data, catalog: unsupported) }
        let plan = try SkydivePlan(data, catalog: catalog)
        for (index, instruction) in plan.steps.enumerated() {
            let step = try #require(instruction.required)
            let region = SkydivePlanPage.Control(ref: "@page\(index):e2", role: "scrollarea", label: "")
            guard case .input(let raw, _) = try step.decide(on: .init(text: "page", controls: [region], complete: true))
            else {
                Issue.record("Expected a scroll binding")
                return
            }
            let fields = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
            #expect(fields["ref_id"] as? String == region.ref)
            #expect(fields["direction"] as? String == (index == 0 ? "down" : "up"))
            #expect(fields["amount"] as? Int == (index == 0 ? 3 : 6))
            #expect(throws: SkydivePlan.Stop.self) {
                _ = try step.decide(on: .init(text: "partial", controls: [region], complete: false))
            }
            let certified = SkydivePlanPage.Control(
                ref: "@summary:e1", role: "outline", label: "", states: ["uniqueScroll"])
            guard
                case .input(_, let bound) = try step.decide(
                    on: .init(text: "partial", controls: [certified], complete: false))
            else {
                Issue.record("A unique host-certified region can survive display truncation")
                return
            }
            #expect(bound.ref == certified.ref)
            #expect(throws: SkydivePlan.Stop.self) {
                _ = try step.decide(on: .init(text: "two regions", controls: [region, region], complete: true))
            }
        }
        for invalid in ["true", "0", "-2", "1.5", "31", "\"1\""] {
            let input = Data("{\"steps\":[{\"op\":\"scroll\",\"direction\":\"up\",\"amount\":\(invalid)}]}".utf8)
            #expect(throws: SkydiveTools.Invalid.self) { _ = try SkydivePlan(input, catalog: catalog) }
        }
    }
}
