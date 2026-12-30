import Testing

@testable import OpenHootDesktop

struct ProofreadingTermIndexTests {
    @Test func matchesHomophonesWithoutFlatteningSyllableBoundaries() {
        let index = ProofreadingTermIndex([("青岚", ""), ("西安", "")])
        #expect(index.hints(raw: "请青兰看看风险", draft: "请青兰看看风险。") == ["青岚"])
        #expect(index.hints(raw: "请青兰看看", draft: "请青岚看看。").isEmpty)
        #expect(index.hints(raw: "有风险", draft: "有风险。").isEmpty)
    }

    @Test func aliasAndSpellingAreLocalLookupKeysNotRewriteRules() {
        let index = ProofreadingTermIndex([("OrbitKit", "orbit cat"), ("Kit", ""), ("Aster", "")])
        #expect(index.hints(raw: "Try orbit cat", draft: "Try a different build.") == ["OrbitKit"])
        #expect(index.hints(raw: "Orbit Kit", draft: "Orbit Kit") == ["OrbitKit"])
        #expect(index.hints(raw: "faster kitten", draft: "faster kitten").isEmpty)
        #expect(index.hints(raw: "orbit cat", draft: "OrbitKit").isEmpty)
    }

    @Test func neverGuessesBetweenAmbiguousAliasesOrSendsTheEntireList() {
        let index = ProofreadingTermIndex([("One", "other"), ("Two", "other"), ("Else", "elsewhere")])
        #expect(index.hints(raw: "other", draft: "Other").isEmpty)
        let many = ProofreadingTermIndex((1...20).map { ("Term\($0)", "alias\($0)") })
        let text = (1...10).map { "alias\($0)" }.joined(separator: " ")
        #expect(many.hints(raw: text, draft: text) == (1...8).map { "Term\($0)" })
    }
}
