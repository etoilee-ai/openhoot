import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

extension AstraDictationReview {
    fileprivate convenience init(enabled: @escaping @MainActor () -> Bool, request: @escaping Request) {
        self.init(enabled: enabled, prepare: { Session(request: request, cancel: {}) })
    }
}

@MainActor
struct AstraDictationReviewTests {
    private let high = DictationRisk(score: 0.8, suspects: [])

    @Test func anAnchorCannotBypassWordBoundariesOrIdentifyTwoOccurrences() {
        let result = DictationTranscript.AstraReview(edits: [
            .init(original: "Play", replacement: "Unwanted", anchor: "Playground"),
            .init(original: "Play", replacement: "Wrong", anchor: "Play and Play"),
            .init(original: "Play", replacement: "Playzz", anchor: "Play Android"),
        ])
        let verified = AstraDictationReview.validated(result, in: "Playground, Play and Play Android")
        #expect(verified.edits == [result.edits[2]])
    }

    @Test(arguments: ["release", "refer", "failed", "revoked", "changed", "disabled", "noRaw", "stale", "private"])
    func lowRiskDraftsCheckAudioAlongsideVerifiedText(_ scenario: String) async throws {
        final class State {
            var active = true
            var permitted = true
            var current = true
            var calls = [String]()
        }
        let state = State()
        let raw = "嗯，启动 OpenHud Preview，看这个 Nuna。"
        let draft = "启动 OpenHud Preview，看这个 Nuna。"
        let names = ["OpenHoot", "Luna"]
        let missingLines = scenario == "stale"
        let dictionary = ProofreadingDictionary()
        if scenario != "disabled" { try dictionary.learn(["OpenHoot", "OtherSavedTerm"]) }
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                .init(
                    request: { audio, final, hints in
                        #expect(audio == Data([1, 2, 3, 4]) && final == draft)
                        // Neither a late Luna selection nor an unextracted screen name reaches this request.
                        #expect(
                            hints.spellings.sorted() == (scenario == "disabled" ? [] : ["OpenHoot", "OtherSavedTerm"]))
                        #expect(hints.dictionaryMatches.isEmpty)
                        state.calls.append("audio")
                        if scenario == "disabled" { return .init(edits: []) }
                        return .init(edits: [.init(original: "OpenHud", replacement: "OpenHoot")])
                    }, cancel: {},
                    luna: .init(
                        request: { first, final, lines, spellings in
                            #expect(first == raw && final == draft)
                            #expect(lines == (missingLines ? [] : names))
                            #expect(
                                spellings.sorted() == (scenario == "disabled" ? [] : ["OpenHoot", "OtherSavedTerm"]))
                            state.calls.append("quick")
                            if scenario == "changed" { state.permitted = false }
                            if scenario == "revoked" { state.active = false }
                            if scenario == "failed" { return nil }
                            if missingLines { return .init(review: false, terms: []) }
                            return .init(review: scenario != "release", terms: names)
                        }, cancel: {}, enabled: { state.active }))
            })
        var captured: TemporaryDictionary?
        review.begin(id: "sample", deferPreparation: scenario == "private") {
            let context = TemporaryDictionary(
                enabled: { true },
                read: {
                    .init(lines: names, frontmost: { state.current }, isCurrent: { true })
                })
            captured = context
            return context
        }
        #expect((captured == nil) == (scenario == "private"))
        review.append(Data([1, 2, 3, 4]), id: "sample")
        await captured?.work?.value
        review.seal(id: "sample")
        await captured?.verification?.value
        #expect(!review.hasLunaDraft(id: "sample"))
        if scenario != "noRaw" { review.stageDraft(raw, id: "sample") }
        #expect(!review.hasLunaDraft(id: "other"))
        #expect(review.hasLunaDraft(id: "sample") == (scenario != "noRaw" && scenario != "private"))
        if scenario == "stale" { state.current = false }
        if scenario == "disabled" {
            for term in names { try dictionary.save(.init(term: term, enabled: false)) }
        }
        let result = await review.finish(
            id: "sample", text: draft, risk: .init(score: 0.01, suspects: []), transcript: nil,
            dictionary: dictionary, permitted: { state.permitted })
        #expect(!review.hasLunaDraft(id: "sample"))
        #expect(result.releasedByLuna == (scenario == "release" || missingLines))
        #expect(result.edits.count == (scenario == "refer" ? 1 : 0))
        if scenario == "noRaw" || scenario == "private" {
            #expect(state.calls.isEmpty)
        } else {
            #expect(state.calls.contains("quick"))
            #expect(state.calls.filter { $0 == "audio" }.count <= 1)
            if scenario == "refer" || scenario == "disabled" { #expect(state.calls.contains("audio")) }
        }
    }

    @Test(arguments: [0.01, 0.9])
    func bothReviewersGetAllSavedSpellingsWithoutScreenText(_ score: Double) async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", alias: "Kite Desk", enabled: true))
        try dictionary.save(.init(term: "Private", alias: "Kite Desk", enabled: false))
        try dictionary.save(.init(term: "Unrelated", enabled: true))
        let learned = (1...21).map { "Orbit\($0)" } + ["Brightna", "Briteno", "LeafPad"]
        try dictionary.learn(learned)
        let first = "Open Kite Desk with Brightno"
        let draft = "Open the desk with Brightno."
        var submissions = [[String]]()
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                .init(
                    request: { audio, text, hints in
                        #expect(audio == Data([1, 2, 3, 4]) && text == draft)
                        #expect(hints.dictionaryMatches.isEmpty)
                        submissions.append(hints.spellings)
                        return .init(edits: [])
                    }, cancel: {},
                    luna: .init(
                        request: { raw, text, lines, words in
                            #expect(raw == first && text == draft && lines.isEmpty)
                            #expect(words.sorted() == (["KiteDeck", "Unrelated"] + learned).sorted())
                            return .init(
                                review: true, terms: ["KiteDeck", "Briteno"],
                                edits: [.init(original: "Brightno", replacement: "Briteno")])
                        }, cancel: {}, enabled: { true }))
            })
        let risk = DictationRisk(score: score, suspects: [])
        review.begin(id: "sample")
        review.append(Data([1, 2]), id: "sample")
        review.append(Data([3, 4]), id: "sample")
        review.seal(id: "sample")
        review.stageDraft(first, id: "sample")
        #expect(review.hasLunaDraft(id: "sample"))
        let result = await review.finish(
            id: "sample", text: draft, risk: risk, transcript: risk.shouldReview ? first : nil,
            dictionary: dictionary)
        #expect(submissions.map { $0.sorted() } == [(["KiteDeck", "Unrelated"] + learned).sorted()])
        #expect(result.edits.map(\.replacement) == ["Briteno"])
    }

    @Test(arguments: [true, false], ["refer", "release", "unavailable"])
    func exactDraftNamesSurviveLunaOmissionsAndRespectRelease(_ hasContext: Bool, _ outcome: String) async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", enabled: true))
        try dictionary.learn(["Luna"])
        let draft = "把Luna的更新发到KiteDeck，再核对Luna和OrbitKit。"
        let context = hasContext ? ["OrbitKit"] : nil
        let names = ["KiteDeck", "Luna"]
        let release = outcome == "release"
        let selected = outcome == "refer" ? (context ?? []) : []
        var calls = [String]()
        let session = AstraDictationReview.Session(
            request: { _, text, hints in
                calls.append("audio")
                #expect(text == draft)
                #expect(hints.dictionaryMatches.sorted() == names)
                #expect(hints.spellings.sorted() == names)
                #expect(hints.nearby.isEmpty)
                return .init(edits: [])
            }, cancel: {},
            luna: .init(
                request: { _, text, lines, spellings in
                    calls.append("text")
                    #expect(text == draft && lines == (context ?? []))
                    #expect(spellings.sorted() == names)
                    if outcome == "unavailable" { return nil }
                    return .init(review: !release, terms: selected)
                }, cancel: {}, enabled: { true }))
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: draft, raw: draft, context: context, dictionary: dictionary,
            session: session, allowAudioFallback: true, enabled: { true })
        #expect(result.releasedByLuna == release)
        #expect(calls.sorted() == ["audio", "text"])
    }

    @Test func learnedNamesCanBeReusedWithoutSuppressingTheFastRelease() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.learn(["Mashreq"])
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                .init(
                    request: { _, _, _ in
                        return .init(edits: [.init(original: "Mass Rec", replacement: "Other")])
                    }, cancel: {},
                    luna: .init(
                        request: { _, _, lines, spellings in
                            #expect(lines.isEmpty && spellings == ["Mashreq"])
                            return .init(review: false, terms: [])
                        }, cancel: {}, enabled: { true }))
            })
        review.begin(id: "second")
        review.append(Data([0, 0]), id: "second")
        review.seal(id: "second")
        let result = await review.finish(
            id: "second", text: "Mass Rec", risk: high, transcript: "Mass Rec", dictionary: dictionary)
        #expect(result.releasedByLuna && result.edits.isEmpty)
    }

    @Test(arguments: [0.01, 0.9])
    func revokingIndependentDraftReviewDuringPreparationStopsBothRequests(_ score: Double) async {
        var permitted = true
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                permitted = false
                return .init(
                    request: { _, _, _ in
                        Issue.record("Unexpected audio request")
                        return .init(edits: [])
                    },
                    cancel: {},
                    luna: .init(
                        request: { _, _, _, _ in
                            Issue.record("Unexpected quick check")
                            return nil
                        },
                        cancel: {}, enabled: { true }))
            })
        review.begin(id: "one", deferPreparation: true)
        review.append(Data([0, 0]), id: "one")
        review.seal(id: "one")
        let result = await review.finish(
            id: "one", text: "draft", risk: .init(score: score, suspects: []), transcript: "draft",
            permitted: { permitted })
        #expect(result.failure == .unavailable)
    }

    @Test(arguments: [false, true], ["release", "refer", "failed", "unavailable", "changed"])
    func deferredDraftUsesLunaWithoutContextAndFallsBackOnlyAtHighRisk(_ flagged: Bool, _ outcome: String) async throws
    {
        final class State {
            var calls = [String]()
            var permitted = true
        }
        let state = State()
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", enabled: true))
        try dictionary.learn(["Mashreq"])
        let draft = "请查看 KiteDeck 和 Mashreq。"
        let pcm = Data([1, 2])
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                state.calls.append("prepare")
                return .init(
                    request: { audio, text, hints in
                        #expect(audio == pcm && text == draft && hints.spellings.isEmpty)
                        #expect(hints.dictionaryMatches.isEmpty)
                        state.calls.append("audio")
                        return .init(edits: [])
                    }, cancel: {},
                    luna: outcome == "unavailable"
                        ? nil
                        : .init(
                            request: { first, text, lines, spellings in
                                #expect(first == draft && text == draft && lines.isEmpty && spellings.isEmpty)
                                state.calls.append("luna")
                                if outcome == "changed" { state.permitted = false }
                                if outcome == "failed" { return nil }
                                return .init(review: outcome != "release", terms: [])
                            }, cancel: {}, enabled: { true }))
            })
        review.begin(id: "sample", deferPreparation: true) {
            Issue.record("A deferred draft must not read the screen")
            return nil
        }
        review.append(pcm, id: "sample")
        review.seal(id: "sample")
        #expect(state.calls.isEmpty)
        let result = await review.finish(
            id: "sample", text: draft, risk: .init(score: flagged ? 0.9 : 0.01, suspects: []),
            transcript: draft, dictionary: dictionary, learning: DictionaryLearning(), permitted: { state.permitted })
        let failed = outcome == "failed" || outcome == "unavailable"
        var expected = ["prepare"]
        if outcome != "unavailable" { expected.append("luna") }
        if outcome == "refer" || (flagged && failed) { expected.append("audio") }
        #expect(state.calls == expected)
        #expect(result.releasedByLuna == (outcome == "release"))
        #expect((result.failure == .unavailable) == (outcome == "changed" || (failed && !flagged)))
    }

    @Test(arguments: ["refer", "release", "empty", "switched", "switchedDuringCheck", "revoked", "mismatch", "cancel"])
    func deferredWindowIsLocalUntilVerifiedAndSuppliesOnlyOneUseSpellings(_ scenario: String) async throws {
        final class State {
            var current = true
            var enabled = true
            var calls = [String]()
        }
        let state = State()
        let draft = "云蓝，你好。"
        let candidates = ["云澜"] + (1...21).map { "Project\($0)" }
        let tooLong = String(repeating: "x", count: 65)
        let window = ["云澜🌱", "Other text", tooLong] + Array(candidates.dropFirst())
        let snapshot = TemporaryDictionary(
            enabled: { state.enabled },
            extract: { _ in
                Issue.record("Deferred OCR must not start a model during recording")
                return nil
            },
            read: {
                if scenario == "empty" { return nil }
                return .init(lines: window, frontmost: { true }, isCurrent: { state.current })
            })
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "SavedName", enabled: true))
        let learning = DictionaryLearning { _, _, _ in
            Issue.record("Deferred corrections must not start learning")
            return []
        }
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                state.calls.append("prepare")
                return .init(
                    request: { _, text, hints in
                        state.calls.append("audio")
                        #expect(text == draft)
                        #expect(hints.dictionaryMatches.isEmpty && hints.nearby.isEmpty)
                        #expect(hints.spellings == (scenario == "refer" ? Array(candidates.prefix(20)) : []))
                        #expect(snapshot.lines().isEmpty)
                        return .init(edits: [.init(original: "云蓝", replacement: "云澜")])
                    }, cancel: {},
                    luna: .init(
                        request: { raw, text, lines, words in
                            state.calls.append("luna")
                            #expect(raw == draft && text == draft && words.isEmpty)
                            #expect(lines == (["empty", "switched"].contains(scenario) ? [] : window))
                            if scenario == "switchedDuringCheck" { state.current = false }
                            if scenario == "revoked" { state.enabled = false }
                            let selected = ["SavedName", "Other ", tooLong, "云澜"] + candidates
                            return .init(review: scenario != "release", terms: selected)
                        }, cancel: {}, enabled: { true }))
            })
        review.begin(id: "sample", deferPreparation: true, windowOnly: true) { snapshot }
        review.append(Data([1, 2]), id: "sample")
        await snapshot.work?.value
        #expect(!review.usingParallelReview && review.contextTrace == nil && snapshot.extraction == nil)
        review.seal(id: "sample", dictionary: dictionary, includeSaved: true) { nearby, saved in
            #expect(nearby.isEmpty && saved.isEmpty)
        }
        await snapshot.verification?.value
        #expect(state.calls.isEmpty)
        if scenario == "switched" { state.current = false }
        if scenario == "cancel" { review.cancel(id: "sample") }
        let result = await review.finish(
            id: "sample", text: draft, risk: .init(score: 0.01, suspects: []),
            transcript: scenario == "mismatch" ? "another draft" : draft,
            dictionary: dictionary, learning: learning)
        if scenario == "mismatch" || scenario == "cancel" {
            #expect(state.calls.isEmpty && result.failure != nil)
        } else if scenario == "release" {
            #expect(state.calls == ["prepare", "luna"] && result.releasedByLuna)
        } else {
            #expect(state.calls == ["prepare", "luna", "audio"])
            #expect(result.edits.first?.replacement == "云澜")
        }
        #expect(snapshot.lines().isEmpty)
        learning.keep("云澜，你好。", in: dictionary)
        #expect(learning.work == nil)
    }

    @Test(arguments: [0.01, 0.9])
    func invalidOrCancelledDeferredDraftsNeverStartASession(_ score: Double) async {
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                Issue.record("Ineligible draft prepared a session")
                return .init(request: { _, _, _ in .init(edits: []) }, cancel: {})
            })
        for id in ["cancel", "focus", "stale", "unscored", "missing", "unexpectedRaw"] {
            review.begin(id: id, deferPreparation: true)
            review.append(Data([0, 0]), id: id)
            review.seal(id: id)
            if id == "cancel" { review.cancel(id: id) }
            if id == "unexpectedRaw" { review.stageDraft("draft", id: id) }
            let transcript = id == "stale" ? "d raft" : "draft"
            let result = await review.finish(
                id: id, text: "draft", risk: id == "unscored" ? nil : .init(score: score, suspects: []),
                transcript: id == "missing" ? nil : transcript, permitted: { id != "focus" })
            #expect(result.failure != nil)
        }
    }

    @Test func completeRecordingAndLongTranscriptStayTogetherAndOnlyRiskTriggersARequest() async {
        let raw = String(repeating: "这是第一遍识别。", count: 220) + "用Runecast。"
        let draft = raw.replacingOccurrences(of: "用Runecast", with: "用 Runecast")
        let prefix = Data(repeating: 1, count: 60 * 32_000)
        let suffix = Data(repeating: 2, count: 125 * 32_000)
        var calls = 0
        let review = AstraDictationReview(
            enabled: { true },
            request: { bytes, transcript, _ in
                calls += 1
                #expect(bytes.count == 185 * 32_000)
                #expect(bytes.prefix(prefix.count) == prefix && bytes.suffix(suffix.count) == suffix)
                #expect(transcript == draft)
                return .init(edits: [.init(original: "Runecast", replacement: "Raycast")])
            })
        for eligible in [false, true] {
            review.begin(id: "recording")
            review.append(prefix, id: "recording")
            review.append(suffix, id: "recording")
            review.seal(id: "recording")
            review.stageDraft(draft, id: "recording")
            let result = await review.finish(
                id: "recording", text: draft, risk: eligible ? high : .init(score: 0.1, suspects: []),
                transcript: eligible ? raw : nil)
            #expect(result.failure == nil)
            #expect(result.edits.count == (eligible ? 1 : 0))
            #expect(calls == (eligible ? 1 : 0))
        }
    }

    @Test func preparesOnlyAnEmptySessionAndReleasesItWithoutSubmittingForSkippedCaptures() async {
        var events = [String]()
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                events.append("prepared")
                return .init(
                    request: { _, _, _ in
                        Issue.record("A skipped capture must never start a turn")
                        return .init(edits: [])
                    },
                    cancel: { events.append("closed") })
            })
        review.begin(id: "low")
        review.append(Data(), id: "low")
        review.append(Data([0, 1]), id: "other")
        #expect(events.isEmpty)
        review.append(Data([0, 1]), id: "low")
        review.append(Data([2, 3]), id: "low")
        review.seal(id: "low")
        #expect(events == ["prepared"])
        _ = await review.finish(
            id: "low", text: "OK", risk: .init(score: 0.01, suspects: []), transcript: nil)
        #expect(events == ["prepared", "closed"])
        review.begin(id: "interrupted")
        review.append(Data([2, 3]), id: "interrupted")
        review.begin(id: "new")
        #expect(events == ["prepared", "closed", "prepared", "closed"])
    }

    @Test func sendsCompleteSealedPCMandExactInsertedTextOnceWithoutPolish() async {
        var calls = 0
        let review = AstraDictationReview(
            enabled: { true },
            request: { bytes, transcript, _ in
                calls += 1
                #expect(bytes == Data([0, 1, 2, 3, 4, 5]))
                #expect(transcript == "用 AI 助理。")
                return .init(edits: [.init(original: "AI 助理", replacement: "AI 助手")])
            })
        review.begin(id: "first")
        review.append(Data([0, 1]), id: "first")
        review.append(Data([9, 9]), id: "stale")
        review.append(Data([2, 3, 4, 5]), id: "first")
        review.seal(id: "first")
        let value = await review.finish(id: "first", text: "用 AI 助理。", risk: high, transcript: "用AI助理。")
        #expect(value.edits == [.init(original: "AI 助理", replacement: "AI 助手")])
        let repeated = await review.finish(id: "first", text: "用 AI 助理。", risk: high, transcript: "用AI助理。")
        #expect(repeated.failure == .unavailable)
        #expect(calls == 1)
    }

    @Test func acceptsOnlyExactUniqueQuotesAndCountsDiscardedPairs() async {
        let review = AstraDictationReview(
            enabled: { true },
            request: { _, _, _ in
                .init(
                    edits: [
                        .init(original: "对 A", replacement: "对 B"),
                        .init(original: "试AI", replacement: "SG"),
                        .init(original: "试 AI", replacement: "试 ML"),
                        .init(original: "读 API", replacement: "读 SDK"),
                    ], returnedCount: 4)
            })
        review.begin(id: "draft")
        review.append(Data([1, 2]), id: "draft")
        review.seal(id: "draft")
        let result = await review.finish(
            id: "draft", text: "对 A，对 A，试 AI，读 API。", risk: high, transcript: "对A，对 A，试AI，读API。")
        #expect(result.returnedCount == 4)
        #expect(result.edits.map(\.original) == ["试 AI", "读 API"])
        #expect(result.edits.map(\.replacement) == ["试 ML", "读 SDK"])
    }

    @Test func sendsOnlyPolishedDraftAndCanCorrectErrorsIntroducedDuringPolish() async {
        let review = AstraDictationReview(
            enabled: { true },
            request: { _, transcript, _ in
                #expect(transcript == "用 Runecast 和 ClickHouse 测试精英版。")
                return .init(edits: [
                    .init(original: "Runecast", replacement: "Raycast"),
                    .init(original: "Click House", replacement: "ClickHouse"),
                    .init(original: "精英版", replacement: "锐龙版"),
                ])
            })
        review.begin(id: "polish")
        review.append(Data([0, 1]), id: "polish")
        review.seal(id: "polish")
        review.stageDraft("嗯，呃，用 Runecast 和 Click House 测试锐龙版。", id: "polish")
        let result = await review.finish(
            id: "polish", text: "用 Runecast 和 ClickHouse 测试精英版。", risk: high,
            transcript: "嗯，呃，用Runecast和Click House测试锐龙版。")
        #expect(result.returnedCount == 3)
        #expect(
            result.edits == [
                .init(original: "Runecast", replacement: "Raycast"),
                .init(original: "精英版", replacement: "锐龙版"),
            ])
    }

    @Test(arguments: ["我用 Raycast。", "我用 Runecast 和 Runecast。", "我用 Runecaster。"])
    func skipsResolvedAmbiguousAndPartialWordsAfterPolish(_ text: String) async {
        let review = AstraDictationReview(
            enabled: { true },
            request: { _, _, _ in .init(edits: [.init(original: "Runecast", replacement: "Raycast")]) })
        review.begin(id: "polish")
        review.append(Data([0, 1]), id: "polish")
        review.seal(id: "polish")
        review.stageDraft("嗯，我用 Runecast。", id: "polish")
        let result = await review.finish(id: "polish", text: text, risk: high, transcript: "嗯，我用Runecast。")
        #expect(result.failure == nil && result.edits.isEmpty && result.returnedCount == 1)
    }

    @Test func mismatchedOrStaleRawDraftCannotAuthorizeSubmissionOfPolish() async {
        let review = AstraDictationReview(
            enabled: { true },
            request: { _, _, _ in
                Issue.record("A stale or mismatched first recognition must block the request")
                return .init(edits: [])
            })
        for id in ["first", "second"] {
            review.begin(id: id)
            review.append(Data([0, 1]), id: id)
            review.seal(id: id)
            review.stageDraft("嗯，原文。", id: "first")
            let result = await review.finish(
                id: id, text: "润色稿。", risk: high, transcript: id == "first" ? "润色稿。" : "嗯，原文。")
            #expect(result.failure == .invalid)
        }
    }

    @Test func aSingleReviewKeepsEveryIndependentEditInThePolishedDraft() async {
        let originals = (1...18).map { "name" + String($0 + 100) }
        let draft = originals.joined(separator: "，")
        let edits = originals.map { DictationTranscript.AstraReview.Edit(original: $0, replacement: $0.uppercased()) }
        var calls = 0
        let review = AstraDictationReview(
            enabled: { true },
            request: { _, text, _ in
                #expect(text == draft)
                calls += 1
                return .init(edits: edits)
            })
        review.begin(id: "many")
        review.append(Data([0, 1]), id: "many")
        review.seal(id: "many")
        review.stageDraft("嗯，" + draft, id: "many")
        let value = await review.finish(id: "many", text: draft, risk: high, transcript: "嗯，" + draft)
        #expect(calls == 1)
        #expect(value.failure == nil && value.edits == edits && value.returnedCount == edits.count)
    }

    @Test func lowClipScoreRequiresAlignedEnglishEvidenceToSubmit() async {
        var calls = 0
        let review = AstraDictationReview(
            enabled: { true },
            request: { _, _, _ in
                calls += 1
                return .init(edits: [])
            })
        for evidence in [false, true] {
            review.begin(id: "id")
            review.append(Data([0, 1]), id: "id")
            review.seal(id: "id")
            let risk = DictationRisk(
                score: 0.45, suspects: evidence ? [.init(startUTF8: 4, endUTF8: 10, risk: 0.34)] : [],
                englishTermReview: true)
            _ = await review.finish(id: "id", text: "用 Studio", risk: risk, transcript: "用Studio")
            #expect(calls == (evidence ? 1 : 0))
        }
    }

    @Test func invalidCapturesAndLowRiskPacketsWithoutAStagedDraftNeverCallCodex() async {
        final class Authorization { var allowed = true }
        let choice = Authorization()
        let review = AstraDictationReview(
            enabled: { choice.allowed },
            prepare: {
                .init(
                    request: { _, _, _ in
                        Issue.record("Unexpected review")
                        return .init(edits: [])
                    }, cancel: {},
                    luna: .init(
                        request: { _, _, _, _ in
                            Issue.record("A skipped recording must not send either draft")
                            return .init(review: false, terms: [])
                        }, cancel: {}, enabled: { choice.allowed }))
            })
        for kind in [
            "missing", "low", "badScore", "shortFrame", "empty", "late", "mismatch", "unsealed", "off",
            "cancel",
        ] {
            choice.allowed = true
            review.begin(id: kind)
            if kind != "empty" { review.append(Data([0, 1]), id: kind) }
            if kind == "shortFrame" { review.append(Data([2]), id: kind) }
            if kind != "unsealed" { review.seal(id: kind) }
            if kind == "late" { review.append(Data([2, 3]), id: kind) }
            if kind == "off" { choice.allowed = false }
            if kind == "cancel" { review.cancel(id: kind) }
            let risk: DictationRisk? =
                switch kind {
                case "missing": nil
                case "low": .init(score: 0.1, suspects: [])
                case "badScore": .init(score: .infinity, suspects: [])
                default: high
                }
            let outcome = await review.finish(
                id: kind, text: "是", risk: risk, transcript: kind == "mismatch" ? "否" : "是")
            #expect(outcome.edits.isEmpty)
        }
    }

    @Test func disablingProofreadingDropsInFlightDictionaryCorrections() async throws {
        final class Authorization { var allowed = true }
        let choice = Authorization()
        let dictionary = ProofreadingDictionary()
        try dictionary.learn(["Mashreq"])
        let review = AstraDictationReview(
            enabled: { choice.allowed },
            request: { _, text, hints in
                #expect(hints.spellings == ["Mashreq"])
                #expect(hints.dictionaryMatches.isEmpty)
                choice.allowed = false
                return .init(edits: [.init(original: text, replacement: "Mashreq")])
            })
        review.begin(id: "in-flight")
        review.append(Data([0, 1]), id: "in-flight")
        review.seal(id: "in-flight")
        let result = await review.finish(
            id: "in-flight", text: "Mass Rec", risk: high, transcript: "Mass Rec",
            dictionary: dictionary, learning: DictionaryLearning())
        #expect(!choice.allowed)
        #expect(result.edits.isEmpty && result.failure == .unavailable)
    }

    @Test func aNewRecordingCancelsThePreviousReviewAndIgnoresLateResults() async throws {
        var started = false
        let review = AstraDictationReview(
            enabled: { true },
            request: { _, text, _ in
                if text == "旧" {
                    started = true
                    try? await Task.sleep(for: .seconds(5))
                }
                return .init(edits: [.init(original: text, replacement: "修改")])
            })
        func capture(_ id: String) {
            review.begin(id: id)
            review.append(Data([0, 1]), id: id)
            review.seal(id: id)
        }
        capture("a")
        let old = Task { await review.finish(id: "a", text: "旧", risk: high, transcript: "旧") }
        for _ in 0..<200 where !started { try await Task.sleep(for: .milliseconds(2)) }
        try #require(started)
        capture("b")
        review.cancel(id: "a")
        let late = await old.value
        #expect(late.failure == .unavailable)
        let next = await review.finish(id: "b", text: "新", risk: high, transcript: "新")
        #expect(next.edits.first?.original == "新")
    }
}
