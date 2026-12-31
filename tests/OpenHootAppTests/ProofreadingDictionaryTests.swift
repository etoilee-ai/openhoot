import Foundation
import Testing

@testable import OpenHootDesktop

@MainActor
@Suite
struct ProofreadingDictionaryTests {
    private typealias Entry = ProofreadingDictionary.Entry
    private typealias Failure = ProofreadingDictionary.Failure

    private let home = FileManager.default.temporaryDirectory.appendingPathComponent("dictionary-\(UUID().uuidString)")
    private var file: URL { home.appendingPathComponent("openhoot-input/dictionary.json") }
    private let phrase = "Open Kite Desk."

    private func hints(_ dictionary: ProofreadingDictionary) -> [String] {
        dictionary.hints(raw: phrase, draft: phrase)
    }

    @Test func undoRemovesOnlyNewUntouchedEntriesAndDoesNotBlockFutureLearning() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let dictionary = ProofreadingDictionary(home: home)
        try dictionary.save(Entry(term: "KiteDeck", enabled: true))
        try dictionary.learn(["Vale"])
        let before = dictionary.entries
        let terms = ["KiteDeck", "Vale", "MiraForge", "CloudPier", "BluePeak", "Narro"]
        let text = terms.joined(separator: "、")
        let learning = DictionaryLearning(classify: { _, _, _ in terms })
        learning.stage(original: text, context: terms, privateNames: terms, edits: [])
        learning.keep(text, in: dictionary)
        #expect(dictionary.entries == before)
        await learning.work?.value
        #expect(
            ProofreadingDictionary(home: home).entries.map(\.term) == Array(terms.dropFirst(2)) + ["Vale", "KiteDeck"])

        var edited = try #require(dictionary.entries.first { $0.term == "CloudPier" })
        edited.enabled = false
        try dictionary.save(edited)
        let removed = try #require(dictionary.entries.first { $0.term == "BluePeak" })
        try dictionary.remove(removed.id)
        try dictionary.save(removed)
        let laterTerms = ["Mira Forge", "Mera"]
        let later = DictionaryLearning(classify: { _, _, _ in laterTerms })
        later.stage(original: "Mira Forge 和 Mera。", context: laterTerms, privateNames: laterTerms, edits: [])
        later.keep("Mira Forge 和 Mera。", in: dictionary)
        await later.work?.value
        dictionary.reload()
        learning.undo(in: dictionary)
        let restored = ProofreadingDictionary(home: home)
        #expect(restored.entries.map(\.term) == ["Mera", "BluePeak", "MiraForge", "CloudPier", "Vale", "KiteDeck"])
        #expect(Array(restored.entries.suffix(2)) == before)
        #expect(restored.entries.contains(edited))
        #expect(restored.entries.contains(removed))
        try restored.learn(["Narro"])
        #expect(restored.entries.first?.term == "Narro")
    }

    @Test func learningAndUndoLeaveExternalEditsAlone() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let dictionary = ProofreadingDictionary(home: home)
        let learning = DictionaryLearning(classify: { _, _, _ in ["Mera"] })
        learning.stage(original: "Mera", context: ["Mera"], privateNames: ["Mera"], edits: [])
        learning.keep("Mera", in: dictionary)
        await learning.work?.value
        let second = ProofreadingDictionary(home: home)
        try second.save(Entry(term: "Later", enabled: true))
        learning.undo(in: dictionary)
        #expect(dictionary.loadError == .changed)
        #expect(dictionary.entries.map(\.term) == ["Mera"])
        #expect(ProofreadingDictionary(home: home).entries == second.entries)
        dictionary.reload()
        learning.undo(in: dictionary)
        #expect(dictionary.entries == second.entries)
    }

    @Test func originalDictionaryLoadsAsManualWithoutRewritingIt() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let id = UUID()
        let old = """
            {"version":1,"entries":[{"id":"\(id)","term":"KiteDeck","alias":"Kite Desk","enabled":true}]}
            """
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(old.utf8).write(to: file)
        let dictionary = ProofreadingDictionary(home: home)
        let entry = Entry(id: id, term: "KiteDeck", alias: "Kite Desk", enabled: true, addedAt: nil)
        #expect(dictionary.entries == [entry])
        #expect(entry.source == .manual)
        #expect(dictionary.matches(raw: phrase, draft: phrase).hasManual)
        #expect(try Data(contentsOf: file) == Data(old.utf8))
        try dictionary.learn(["MiraForge"])
        let restored = ProofreadingDictionary(home: home)
        #expect(restored.entries.map(\.source) == [.automatic, .manual])
        #expect(restored.entries.last == entry)
    }

    @Test func newDatesSurviveManualEditsAndLearningWithoutBackdatingOlderEntries() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let dictionary = ProofreadingDictionary(home: home)
        try dictionary.save(.init(term: "Existing", enabled: true, addedAt: nil))
        try dictionary.save(.init(term: "Willow Arc", enabled: true))
        var entry = try #require(dictionary.entries.first)
        let addedAt = try #require(entry.addedAt)
        entry.term = "Willow Arch"
        try dictionary.save(entry)
        try dictionary.learn(["Blue Harbor"])
        let restored = ProofreadingDictionary(home: home)
        #expect(restored.entries.map(\.term) == ["Blue Harbor", "Willow Arch", "Existing"])
        #expect(restored.entries.first?.addedAt != nil)
        #expect(restored.entries[1].addedAt == addedAt)
        #expect(restored.entries.last?.addedAt == nil)
    }

    @Test func disabledSpellingsExcludeWholeNamesWithoutSuppressingOtherPeople() throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Ann", alias: "Kite Desk", enabled: false))
        let allowed = ["Joanne", "Hannah", "Année", "Kite Desktop", "Arrière"]
        let excluded = ["ANN", "Ann Lee", "你好Ａｎｎ呀", "Kíte-Desk Studio", "KiteDesk"]
        #expect(dictionary.allowedTemporaryHints(allowed + excluded) == allowed)
        try dictionary.learn(allowed + excluded)
        #expect(Set(dictionary.entries.filter(\.enabled).map(\.term)) == Set(allowed))
    }

    @Test func separatedNumbersStayPartOfTheIdentifier() throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "GPT-4", enabled: false))
        #expect(dictionary.allowedTemporaryHints(["GPT-4o", "GPT 4o", "GPT-4", "GPT 4"]) == ["GPT-4o", "GPT 4o"])
        #expect(!AstraDictationReview.matchesWholeSpan("GPT-4", in: "GPT-4o"))
        #expect(!AstraDictationReview.matchesWholeSpan("4-X", in: "B4-X"))
        #expect(AstraDictationReview.matchesWholeSpan("GPT-4", in: "GPT-4を使う"))
    }

    @Test func dictionaryNamesCanTouchJapaneseAndKoreanParticles() {
        for text in ["OpenHootを使う", "これはOpenHootの設定", "OpenHootは", "OpenHoot을"] {
            #expect(AstraDictationReview.matchesWholeSpan("OpenHoot", in: text))
        }
        #expect(AstraDictationReview.matchesWholeSpan("カフェ", in: "カフェを"))
        #expect(!AstraDictationReview.matchesWholeSpan("カフェ", in: "カフェ_東京"))
        #expect(!AstraDictationReview.matchesWholeSpan("카페", in: "카페24"))
        #expect(!AstraDictationReview.matchesWholeSpan("카페", in: "24카페"))
        #expect(!AstraDictationReview.matchesWholeSpan("카페2", in: "카페2호"))
        #expect(AstraDictationReview.matchesWholeSpan("Studio3", in: "Studio3を使う"))
        #expect(!AstraDictationReview.matchesWholeSpan("カフェ", in: "カフェテリア"))
        #expect(!AstraDictationReview.matchesWholeSpan("카페", in: "카페테리아"))
    }

    @Test func dictionaryNamesRespectUnicodeWordBoundariesBesideHanText() {
        for (name, longer) in [
            ("Café", "Caféteria"), ("lan", "élan"), ("пе", "успех"), ("Cafe\u{301}", "Cafe\u{301}teria"),
        ] {
            #expect(!AstraDictationReview.matchesWholeSpan(name, in: longer))
            #expect(AstraDictationReview.matchesWholeSpan(name, in: "在\(name)里"))
        }
    }

    @Test func learningAddsOnlyNewAllowedSpellingsAndDoesNotOverrideOptOuts() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let dictionary = ProofreadingDictionary(home: home)
        let manual = Entry(term: "Vale Café", enabled: true)
        let localOnly = Entry(term: "KiteDeck", alias: "Kite Desk", enabled: false)
        try dictionary.save(manual)
        try dictionary.save(localOnly)
        try dictionary.learn([
            " Ｖale  cafe\u{301} ", "KiteDeck", "Kite Desk Studio", "  MiraForge  ", "Mira Forge", "青岚",
            " ", "Mira\nStudio", String(repeating: "字", count: 65),
        ])
        #expect(dictionary.entries.map(\.term) == ["MiraForge", "青岚", "KiteDeck", "Vale Café"])
        #expect(dictionary.entries.prefix(2).allSatisfy { $0.enabled && $0.source == .automatic && $0.alias.isEmpty })
        #expect(Array(dictionary.entries.suffix(2)) == [localOnly, manual])
        #expect(!dictionary.matches(raw: "Kite Deck Mira Forge", draft: "Kite Deck Mira Forge").hasManual)
        let before = try Data(contentsOf: file)
        try dictionary.learn(["miraforge", "青岚"])
        #expect(try Data(contentsOf: file) == before)
        #expect(ProofreadingDictionary(home: home).entries == dictionary.entries)
    }

    @Test func learnedNamesCanResolveLaterSplitWordMishearingsWithoutScreenContext() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let first = ProofreadingDictionary(home: home)
        try first.learn(["Mashreq"])
        let restored = ProofreadingDictionary(home: home)
        let utterance = "Mass Rec 是个什么机构？"
        let recalled = restored.hints(raw: utterance, draft: utterance)
        #expect(recalled == ["Mashreq"])
        #expect(!restored.matches(raw: utterance, draft: utterance).hasManual)
        #expect(restored.hints(raw: utterance, draft: "Mashreq 是个什么机构？").isEmpty)
    }

    @Test func capitalizationVariantsReachBothReviewersAsSuggestionsWithoutScreenText() throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.learn(["Velorr", "Nirre"])
        let draft = "给 VeloRR 增加了新功能。"
        #expect(dictionary.enabledSpellings == ["Velorr", "Nirre"])
        let audio = ProofreadingDictionary.concurrentMatches(
            draft: draft, saved: dictionary.enabledSpellings, nearby: [])
        #expect(audio.spellings == ["Velorr", "Nirre"])
        #expect(audio.dictionaryMatches.isEmpty && audio.nearby.isEmpty)

        let corrected = "给 Velorr 增加了新功能。"
        let exact = ProofreadingDictionary.concurrentMatches(
            draft: corrected, saved: dictionary.enabledSpellings, nearby: [])
        #expect(exact.spellings == ["Velorr", "Nirre"] && exact.dictionaryMatches == ["Velorr"])

        var entry = try #require(dictionary.entries.first { $0.term == "Velorr" })
        entry.enabled = false
        try dictionary.save(entry)
        #expect(dictionary.enabledSpellings == ["Nirre"])
        let remaining = ProofreadingDictionary.concurrentMatches(
            draft: draft, saved: dictionary.enabledSpellings, nearby: [])
        #expect(remaining.spellings == ["Nirre"])
    }

    @Test func automaticHintsDoNotOverrideManualHomophonesOrHoldUpLuna() throws {
        let dictionary = ProofreadingDictionary()
        let request = "把设计稿发给青兰。"
        try dictionary.learn(["青岚"])
        let automatic = dictionary.hints(raw: request, draft: request)
        #expect(automatic == ["青岚"])
        #expect(!dictionary.matches(raw: request, draft: request).hasManual)
        try dictionary.save(.init(term: "星湾", alias: "青兰", enabled: true))
        let preferred = dictionary.hints(raw: request, draft: request)
        #expect(preferred == ["星湾"])
        #expect(dictionary.matches(raw: request, draft: request).hasManual)
    }

    @Test func oneUtteranceCanUseAllThreeSourcesAndLearnRetainedScreenNames() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "星湾", alias: "青兰", enabled: true))
        try dictionary.learn(["Mashreq"])
        let text = "青兰用 Mass Rec 和云州。"
        let hits = dictionary.matches(raw: text, draft: text, nearby: ["青岚", "Mashreq", "云舟", "Android"])
        #expect(hits.hasManual)
        #expect(hits.spellings == ["星湾", "Mashreq", "云舟", "Android"])
        #expect(hits.nearby == ["云舟", "Android"])
        let learning = DictionaryLearning(classify: { _, _, _ in
            Issue.record("The project name is already classified. The platform is only a spelling hint.")
            return nil
        })
        learning.stage(original: text, context: hits.nearby, privateNames: ["云舟"], edits: [])
        try dictionary.remove(try #require(dictionary.entries.first(where: { $0.term == "Mashreq" })).id)
        learning.keep((hits.spellings + ["OtherName"]).joined(separator: "、"), in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.map(\.term) == ["云舟", "星湾"])
        #expect(dictionary.entries.map(\.source) == [.automatic, .manual])
        learning.undo(in: dictionary)
        #expect(dictionary.entries.map(\.term) == ["星湾"])
    }

    @Test func savedNamesNeverDisplaceNearbyNamesAndOnlyWholeTermsCountAsExactMatches() throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(Entry(term: "Kite", alias: "Paper", enabled: true))
        try dictionary.learn(["Luna", "蓝山", "Mira"])
        let text = "用 Luna 看蓝山和 KiteDesk 里的 Paper。"
        let nearby = ["Luna", "蓝山"] + (1...20).map { "Project\($0)" }
        let hits = ProofreadingDictionary.concurrentMatches(
            draft: text, saved: dictionary.enabledSpellings, nearby: nearby)
        #expect(Set(hits.dictionaryMatches) == ["Luna", "蓝山"])
        #expect(hits.spellings == dictionary.enabledSpellings + hits.nearby)
        #expect(hits.nearby == (1...20).map { "Project\($0)" })
    }

    @Test func localHintBudgetDoesNotCapLearningFromRetainedScreenNames() async throws {
        let dictionary = ProofreadingDictionary()
        for index in 1...7 {
            try dictionary.save(.init(term: "Spelling\(index)", alias: "item\(index)", enabled: true))
        }
        let text = (1...7).map { "item\($0)" }.joined(separator: ", ")
        let names = (1...20).map { "Project\($0)" }
        let hits = dictionary.matches(raw: text, draft: text, nearby: names)
        #expect(hits.spellings.count == 20)
        #expect(hits.nearby == Array(names.prefix(13)))
        #expect(hits.spellings == (1...7).map { "Spelling\($0)" } + hits.nearby)
        let draft = names.joined(separator: "、")
        let learning = DictionaryLearning { _, _, _ in
            Issue.record("Retained names need no additional request.")
            return nil
        }
        learning.stage(original: draft, context: names, privateNames: names, edits: [])
        learning.keep(draft, in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.filter { $0.source == .automatic }.map(\.term) == names)
    }

    @Test func lunaNamesDoNotRequireATranscriptMatchOrDelayQuickRelease() throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.learn(["Mashreq"])
        let text = "Mass Rec 的公开说明在哪？"
        let names = ["Emirates NBD", "ADCB", "Liv", "Wio", "Rowan"]
        let hits = dictionary.matches(raw: text, draft: text, nearby: names)
        #expect(!hits.hasManual)
        #expect(hits.spellings == names + ["Mashreq"])
        #expect(hits.nearby == names)
        let full = (1...20).map { "Project\($0)" }
        let crowded = dictionary.matches(raw: text, draft: text, nearby: full)
        #expect(crowded.spellings == full)
        #expect(crowded.nearby == full)
    }

    @Test func nearbyCanSupplyTheExactSavedNameWhenTheTranscriptMissedIt() throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Mashreq", alias: "Mash Rack", enabled: true))
        let text = "这是什么机构？"
        let hits = dictionary.matches(raw: text, draft: text, nearby: ["Mash Rack", "Mashreq"])
        #expect(hits.spellings == ["Mashreq"])
        #expect(hits.nearby.isEmpty)
        #expect(!hits.hasManual)
    }

    @Test func nearbyDeduplicationRespectsDisabledDeletedAndAlreadyLearnedNames() throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", alias: "Kite Desk", enabled: false))
        try dictionary.learn(["MiraForge", "Vale Café"])
        try dictionary.remove(try #require(dictionary.entries.first(where: { $0.term == "MiraForge" })).id)
        let hits = dictionary.matches(
            raw: phrase, draft: phrase,
            nearby: ["KiteDeck", "Kite Desk Studio", "Mira Forge", "Vale Café", "Vale Cafe", "云舟", "云舟"])
        #expect(hits.spellings == ["Vale Café", "云舟"])
        #expect(hits.nearby == ["云舟"])
        #expect(!hits.hasManual)
    }

    @Test func manualAndLearnedMatchesAloneKeepTheirExistingLimit() throws {
        let dictionary = ProofreadingDictionary()
        for index in 1...9 {
            try dictionary.save(.init(term: "Spelling\(index)", alias: "item\(index)", enabled: true))
        }
        try dictionary.learn(["Mashreq"])
        let text = (1...9).map { "item\($0)" }.joined(separator: ", ") + " Mass Rec"
        let manual = (1...8).map { "Spelling\($0)" }
        #expect(dictionary.hints(raw: text, draft: text) == manual)
        let hits = dictionary.matches(raw: text, draft: text, nearby: ["云舟"])
        #expect(hits.spellings == manual + ["云舟", "Mashreq"])
        #expect(hits.hasManual)
    }

    @Test func removedSpellingsStayForgottenUntilExplicitlyRestored() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let dictionary = ProofreadingDictionary(home: home)
        try dictionary.learn(["MiraForge"])
        let learned = try #require(dictionary.entries.first)
        try dictionary.remove(learned.id)
        let restored = ProofreadingDictionary(home: home)
        #expect(restored.entries.isEmpty)
        #expect(restored.allowedTemporaryHints(["MiraForge", "Mira Forge", "KiteDeck"]) == ["KiteDeck"])
        try restored.learn(["MiraForge", "Ｍira Forge"])
        #expect(restored.entries.isEmpty)
        #expect(try !String(contentsOf: file, encoding: .utf8).contains(learned.term))
        try restored.save(learned)
        #expect(ProofreadingDictionary(home: home).entries == [learned])
        #expect(restored.hints(raw: "Mira Forge", draft: "Mira Forge") == ["MiraForge"])
        try restored.remove(learned.id)
        let explicit = Entry(term: learned.term, enabled: true)
        try restored.save(explicit)
        try restored.learn([learned.term])
        #expect(ProofreadingDictionary(home: home).entries == [explicit])
    }

    @Test func aPendingBatchOfCorrectNamesRespectsLaterOptOuts() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let dictionary = ProofreadingDictionary(home: home)
        let draft = "Review MiraForge, Kite Desk and CloudPier."
        let names = ["MiraForge", "Kite Desk", "CloudPier"]
        let pending = ProofreadingDictionary.concurrentMatches(draft: draft, saved: [], nearby: names).nearby
        #expect(pending == names)

        let removed = Entry(term: "Mira Forge", enabled: true)
        let disabled = Entry(term: "KiteDeck", alias: "Kite Desk", enabled: false)
        try dictionary.save(removed)
        try dictionary.remove(removed.id)
        try dictionary.save(disabled)
        try dictionary.learn(pending)

        let restored = ProofreadingDictionary(home: home)
        #expect(restored.entries.map(\.term) == ["CloudPier", "KiteDeck"])
        #expect(restored.entries.first?.source == .automatic)
        #expect(restored.entries.last == disabled)
        #expect(restored.allowedTemporaryHints(names) == ["CloudPier"])
    }

    @Test func automaticLearningRespectsRenamesAndStaleFiles() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let first = ProofreadingDictionary(home: home)
        try first.learn(["MiraForge"])
        var renamed = try #require(first.entries.first)
        renamed.term = "MiraForest"
        try first.save(renamed)
        let second = ProofreadingDictionary(home: home)
        try second.learn(["MiraForge"])
        #expect(second.entries == [renamed])
        try second.remove(renamed.id)
        #expect(throws: Failure.changed) { try first.learn(["青岚", "星湾"]) }
        #expect(first.entries == [renamed])
        #expect(first.allowedTemporaryHints(["星湾"]).isEmpty)
        #expect(ProofreadingDictionary(home: home).entries.isEmpty)
    }

    @Test func savesEditsAndRemovalsOnlyInTheSelectedHome() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let dictionary = ProofreadingDictionary(home: home)
        #expect(dictionary.loadError == nil)
        #expect(!FileManager.default.fileExists(atPath: home.path))

        var first = Entry(term: "  青岚  ", alias: " 青兰 ", enabled: true)
        let second = Entry(term: "KiteDeck", alias: "Kite Desk", enabled: false)
        try dictionary.save(first)
        try dictionary.save(second)
        first.term = "青岚"
        first.alias = "青兰"
        let restored = ProofreadingDictionary(home: home)
        #expect(restored.entries == [second, first])
        let request = "把设计稿发给青兰。"
        #expect(restored.hints(raw: request, draft: request) == ["青岚"])
        #expect(hints(restored).isEmpty)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        first.term = "青岚 Studio"
        first.alias = "青兰工作室"
        first.enabled = false
        try restored.save(first)
        #expect(ProofreadingDictionary(home: home).hints(raw: request, draft: request).isEmpty)
        #expect(ProofreadingDictionary(home: home).entries == [second, first])
        try restored.remove(second.id)
        #expect(ProofreadingDictionary(home: home).entries == [first])
    }

    @Test func rejectsInvalidInputAndDuplicateSpellingsWithoutChangingTheOriginal() throws {
        let dictionary = ProofreadingDictionary()
        let original = Entry(term: "Vale Café", enabled: true)
        try dictionary.save(original)
        #expect(throws: Failure.duplicate) {
            try dictionary.save(Entry(term: "Ｖale  cafe\u{301}", enabled: false))
        }
        #expect(throws: Failure.empty) {
            try dictionary.save(Entry(term: "  \n ", alias: "别名", enabled: true))
        }
        #expect(throws: Failure.tooLong) {
            try dictionary.save(Entry(term: String(repeating: "中", count: 65), enabled: true))
        }
        for invalid in ["a\nb", "a\u{202E}b", "a\u{0}b"] {
            #expect(throws: Failure.invalid) {
                try dictionary.save(Entry(term: "星湾", alias: invalid, enabled: true))
            }
        }
        #expect(dictionary.entries == [original])
        #expect(dictionary.loadError == nil)
    }

    @Test func hintsTrackEditsAndPermissionWithoutRelaunching() throws {
        let dictionary = ProofreadingDictionary()
        var entry = Entry(term: "KiteDeck", alias: "Kite Desk", enabled: true)
        try dictionary.save(entry)
        #expect(hints(dictionary) == ["KiteDeck"])
        entry.term = "KiteDek"
        try dictionary.save(entry)
        #expect(hints(dictionary) == ["KiteDek"])
        entry.enabled = false
        try dictionary.save(entry)
        #expect(hints(dictionary).isEmpty)
        entry.enabled = true
        try dictionary.save(entry)
        #expect(hints(dictionary) == ["KiteDek"])
        try dictionary.remove(entry.id)
        #expect(hints(dictionary).isEmpty)
    }

    @Test func keepsTheLastGoodListButSuspendsUseAndEditingOfUnreadableFiles() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let dictionary = ProofreadingDictionary(home: home)
        let entry = Entry(term: "KiteDeck", alias: "Kite Desk", enabled: true)
        try dictionary.save(entry)
        let good = try Data(contentsOf: file)
        let row = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        for invalid in [
            "{", #"{"version":2,"entries":[]}"#,
            #"{"version":1,"entries":[\#(row),\#(row)]}"#,
            #"{"version":1,"entries":[{"id":"\#(entry.id)","term":"A","alias":"","enabled":true,"source":"other"}]}"#,
            #"{"version":1,"entries":[{"id":"\#(entry.id)","term":"Veyxa","alias":""}]}"#,
        ] {
            let damaged = Data(invalid.utf8)
            try damaged.write(to: file)
            dictionary.reload()
            #expect(dictionary.entries == [entry])
            #expect(dictionary.loadError == .unreadable)
            #expect(hints(dictionary).isEmpty)
            #expect(ProofreadingDictionary(home: home).loadError == .unreadable)
            #expect(throws: Failure.unreadable) { try dictionary.remove(entry.id) }
            #expect(throws: Failure.unreadable) { try dictionary.learn(["青岚"]) }
            #expect(try Data(contentsOf: file) == damaged)
        }
        try good.write(to: file)
        dictionary.reload()
        #expect(dictionary.loadError == nil)
        #expect(hints(dictionary) == ["KiteDeck"])
    }

    @Test func neverOverwritesANewerEditWithStaleState() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let first = ProofreadingDictionary(home: home)
        let entry = Entry(term: "KiteDeck", alias: "Kite Desk", enabled: true)
        try first.save(entry)
        let second = ProofreadingDictionary(home: home)
        try second.remove(entry.id)
        #expect(throws: Failure.changed) { try first.save(Entry(term: "星湾", enabled: true)) }
        #expect(first.entries == [entry])
        #expect(hints(first).isEmpty)
        first.reload()
        #expect(first.entries.isEmpty)
        #expect(first.loadError == nil)
    }

    @Test func writeFailureDoesNotPublishAnUnsavedEntry() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let dictionary = ProofreadingDictionary(home: home)
        try Data("blocked".utf8).write(to: home)
        #expect(throws: Failure.unwritable) {
            try dictionary.save(Entry(term: "KiteDeck", alias: "Kite Desk", enabled: true))
        }
        #expect(dictionary.entries.isEmpty)
        #expect(hints(dictionary).isEmpty)
        #expect(try Data(contentsOf: home) == Data("blocked".utf8))
    }
}
