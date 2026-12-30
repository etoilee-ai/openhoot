import Testing

@testable import OpenHootDesktop

struct TemporaryTermsTests {
    @Test func findsOneLearnedNameAcrossWordBreaksAndSpellingErrors() {
        let terms = TemporaryTerms(learned: ["Mashreq", "ADCB", "Dhiraj"])
        for word in ["Mass Rec", "Mashrek", "Mass Red"] {
            let text = "\(word) 这家机构有手机应用吗？"
            #expect(terms.hints(raw: text, draft: text) == ["Mashreq"])
        }
        #expect(terms.hints(raw: "这家机构", draft: "这家机构。").isEmpty)
        #expect(terms.hints(raw: "Mass 在这里 Rec", draft: "Mass。在这里 Rec。").isEmpty)
        #expect(terms.hints(raw: "Mass Rec", draft: "Mashreq").isEmpty)
        #expect(TemporaryTerms.empty.hints(raw: "Mass Rec", draft: "Mass Rec").isEmpty)
    }

    @Test func retrievesChineseNamesByPronunciationAndRespectsWordBoundaries() {
        let terms = TemporaryTerms(learned: ["青岚", "云舟", "栖点"])
        #expect(terms.hints(raw: "发给青兰", draft: "发给青兰。") == ["青岚"])
        #expect(terms.hints(raw: "云州和起点", draft: "云州和起点。") == ["云舟", "栖点"])
        #expect(terms.hints(raw: "青兰", draft: "青岚").isEmpty)
        #expect(terms.hints(raw: "青兰", draft: "查看文件。") == ["青岚"])
        #expect(terms.hints(raw: "舟和", draft: "州河").isEmpty)
    }

    @Test func onlySuggestsMatchingNamesAndDoesNotResolveTies() {
        let terms = TemporaryTerms(learned: ["KiteDeck", "KiteDesk"])
        #expect(terms.hints(raw: "kite deck", draft: "kite deck") == ["KiteDeck"])
        #expect(terms.hints(raw: "kite dek", draft: "kite dek").isEmpty)
        #expect(terms.hints(raw: "MyKiteDeckHelper", draft: "MyKiteDeckHelper").isEmpty)
        #expect(terms.hints(raw: "KiteDeck", draft: "KiteDeck").isEmpty)
    }

    @Test func limitsTheNumberOfHintsEvenAcrossTwoDrafts() {
        let terms = TemporaryTerms(learned: ["OpenHoot", "KiteDeck", "OrbitKit", "LumaSwift"])
        #expect(
            terms.hints(raw: "orbit kit, luma swift", draft: "open hood, kite deck")
                == ["OpenHoot", "KiteDeck", "OrbitKit"])
        #expect(terms.hints(raw: "OpenHoot", draft: "OpenHoot").isEmpty)
    }
}
