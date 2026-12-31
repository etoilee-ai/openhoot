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

    @Test(arguments: [0.01, 0.9])
    func sendsAllEnabledSpellingsWithTheInsertedDraftAtEitherRiskLevel(_ score: Double) async throws {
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
            request: { audio, text, hints in
                #expect(audio == Data([1, 2, 3, 4]) && text == draft)
                #expect(hints.dictionaryMatches.isEmpty)
                submissions.append(hints.spellings)
                return .init(edits: [.init(original: "Brightno", replacement: "Briteno")])
            })
        let risk = DictationRisk(score: score, suspects: [])
        review.begin(id: "sample")
        review.append(Data([1, 2]), id: "sample")
        review.append(Data([3, 4]), id: "sample")
        review.seal(id: "sample")
        #expect(!review.hasReviewDraft(id: "sample"))
        review.stageDraft(first, id: "sample")
        #expect(!review.hasReviewDraft(id: "other"))
        #expect(review.hasReviewDraft(id: "sample"))
        let result = await review.finish(
            id: "sample", text: draft, risk: risk, transcript: risk.shouldReview ? first : nil,
            dictionary: dictionary)
        #expect(submissions.map { $0.sorted() } == [(["KiteDeck", "Unrelated"] + learned).sorted()])
        #expect(!review.hasReviewDraft(id: "sample"))
        #expect(result.edits.map(\.replacement) == ["Briteno"])
    }

    @Test func onlyExactWholeSavedNamesInTheDraftAreMarkedAsMatches() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.learn(["Luna", "Orbit", "LeafPad"])
        try dictionary.save(.init(term: "KiteDeck", enabled: true))
        let draft = "把Luna的更新发到KiteDeck，再核对Luna和OrbitKit。"
        var requests = 0
        let session = AstraDictationReview.Session(
            request: { _, text, hints in
                requests += 1
                #expect(text == draft)
                #expect(hints.spellings == dictionary.enabledSpellings)
                #expect(hints.dictionaryMatches.sorted() == ["KiteDeck", "Luna"])
                #expect(hints.nearby.isEmpty)
                return .init(edits: [])
            }, cancel: {})
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: draft, raw: "LeafPad", dictionary: dictionary,
            session: session, enabled: { true })
        #expect(requests == 1 && result.failure == nil && result.changeCount == 0)
    }

    @Test func aSingleRevisionCanReflowTheDraftAndCorrectProductNames() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Playyy", enabled: true))
        let draft = "嗯，第一周三不对周四上线，第二看下 Play 安卓版的谷歌商店订阅。"
        let polished = "1. 周四上线。\n2. 看下 Playyy 安卓版的 Google Play 订阅。"
        var submissions = [String]()
        let session = AstraDictationReview.Session(
            request: { _, text, hints in
                submissions.append(text)
                #expect(hints.spellings == ["Playyy"] && hints.dictionaryMatches.isEmpty)
                return .init(polishedText: polished)
            }, cancel: {})
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: draft, raw: draft, dictionary: dictionary,
            session: session, enabled: { true })
        #expect(submissions == [draft])
        #expect(result.polishedText == polished && result.changeCount == 1)
        #expect(result.edits.isEmpty)
    }

    @Test(arguments: [0.01, 0.9])
    func revokingPermissionDuringDeferredPreparationStopsSubmission(_ score: Double) async {
        var permitted = true
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                permitted = false
                return .init(
                    request: { _, _, _ in
                        Issue.record("Unexpected audio request")
                        return .init(edits: [])
                    }, cancel: {})
            })
        review.begin(id: "one", deferPreparation: true)
        review.append(Data([0, 0]), id: "one")
        review.seal(id: "one")
        let result = await review.finish(
            id: "one", text: "draft", risk: .init(score: score, suspects: []), transcript: "draft",
            permitted: { permitted })
        #expect(result.failure == .unavailable)
    }

    @Test(arguments: [0.01, 0.9])
    func deferredDraftChecksOnlyTheDeliveredTextAndRecording(_ score: Double) async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", enabled: true))
        try dictionary.learn(["Mashreq"])
        let learning = DictionaryLearning { _, _, _ in
            Issue.record("Private delivery cannot teach the dictionary")
            return []
        }
        let draft = "请查看 KiteDeck 和 Mashreq。"
        let pcm = Data([1, 2])
        var events = [String]()
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                events.append("prepare")
                return .init(
                    request: { audio, text, hints in
                        #expect(audio == pcm && text == draft)
                        #expect(hints.spellings.isEmpty && hints.dictionaryMatches.isEmpty)
                        events.append("submit")
                        return .init(edits: [.init(original: "KiteDeck", replacement: "Brightmo")])
                    }, cancel: { events.append("close") })
            })
        review.begin(id: "sample", deferPreparation: true) {
            Issue.record("A deferred draft must not read the screen")
            return nil
        }
        review.append(pcm, id: "sample")
        review.seal(id: "sample")
        #expect(!review.usesFullReview && events.isEmpty)
        let result = await review.finish(
            id: "sample", text: draft, risk: .init(score: score, suspects: []), transcript: draft,
            dictionary: dictionary, learning: learning)
        #expect(events == ["prepare", "submit", "close"])
        #expect(result.edits.map(\.replacement) == ["Brightmo"])
        learning.keep("请查看 Brightmo 和 Mashreq。", in: dictionary)
        await learning.work?.value
        #expect(dictionary.enabledSpellings.sorted() == ["KiteDeck", "Mashreq"])
    }

    @Test(arguments: [
        "matched", "unavailable", "empty", "switched", "switchedDuringCheck", "revoked", "mismatch", "cancel",
    ])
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
            extractDuringRecording: false,
            extract: { lines in
                state.calls.append("extract")
                #expect(lines == window)
                if scenario == "switchedDuringCheck" { state.current = false }
                if scenario == "revoked" { state.enabled = false }
                if scenario == "unavailable" { return nil }
                return ["SavedName", "Other ", tooLong, "云澜"] + candidates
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
                        #expect(hints.spellings == (scenario == "matched" ? Array(candidates.prefix(20)) : []))
                        #expect(snapshot.lines().isEmpty)
                        return .init(edits: [.init(original: "云蓝", replacement: "云澜")])
                    }, cancel: {})
            })
        review.begin(id: "sample", deferPreparation: true, windowOnly: true) { snapshot }
        review.append(Data([1, 2]), id: "sample")
        await snapshot.work?.value
        #expect(!review.usesFullReview && review.contextTrace == nil && snapshot.extraction == nil)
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
        } else {
            let canExtract = !["empty", "switched"].contains(scenario)
            #expect(state.calls == (canExtract ? ["prepare", "extract", "audio"] : ["prepare", "audio"]))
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

    @Test func bothPacketShapesSubmitTheEntireLongRecordingOnce() async {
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
        for (index, flagged) in [false, true].enumerated() {
            review.begin(id: "recording")
            review.append(prefix, id: "recording")
            review.append(suffix, id: "recording")
            review.seal(id: "recording")
            review.stageDraft(draft, id: "recording")
            let result = await review.finish(
                id: "recording", text: draft, risk: flagged ? high : .init(score: 0.1, suspects: []),
                transcript: flagged ? raw : nil)
            #expect(result.failure == nil)
            #expect(result.edits.count == 1)
            #expect(calls == index + 1)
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

    @Test func englishEvidenceChangesThePacketShapeButDoesNotGateReview() async {
        var calls = 0
        let review = AstraDictationReview(
            enabled: { true },
            request: { _, _, _ in
                calls += 1
                return .init(edits: [])
            })
        for (index, evidence) in [false, true].enumerated() {
            review.begin(id: "id")
            review.append(Data([0, 1]), id: "id")
            review.seal(id: "id")
            let risk = DictationRisk(
                score: 0.45, suspects: evidence ? [.init(startUTF8: 4, endUTF8: 10, risk: 0.34)] : [],
                englishTermReview: true)
            review.stageDraft("用Studio", id: "id")
            #expect(risk.shouldReview == evidence)
            let result = await review.finish(
                id: "id", text: "用 Studio", risk: risk, transcript: evidence ? "用Studio" : nil)
            #expect(result.failure == nil && calls == index + 1)
        }
    }

    @Test func invalidCapturesAndLowRiskPacketsWithoutAStagedDraftNeverCallCodex() async {
        final class Authorization { var allowed = true }
        let choice = Authorization()
        let review = AstraDictationReview(
            enabled: { choice.allowed },
            request: { _, _, _ in
                Issue.record("Unexpected review")
                return .init(edits: [])
            })
        for kind in [
            "missing", "low", "unexpectedTranscript", "badScore", "badThreshold", "shortFrame",
            "empty", "late", "mismatch", "unsealed", "off", "cancel",
        ] {
            choice.allowed = true
            review.begin(id: kind)
            if kind != "empty" { review.append(Data([0, 1]), id: kind) }
            if kind == "shortFrame" { review.append(Data([2]), id: kind) }
            if kind != "unsealed" { review.seal(id: kind) }
            if kind == "unexpectedTranscript" { review.stageDraft("是", id: kind) }
            if kind == "late" { review.append(Data([2, 3]), id: kind) }
            if kind == "off" { choice.allowed = false }
            if kind == "cancel" { review.cancel(id: kind) }
            let risk: DictationRisk? =
                switch kind {
                case "missing": nil
                case "low", "unexpectedTranscript": .init(score: 0.1, suspects: [])
                case "badThreshold": .init(score: 0.9, suspects: [], threshold: 0)
                case "badScore": .init(score: .infinity, suspects: [])
                default: high
                }
            let outcome = await review.finish(
                id: kind, text: "是", risk: risk, transcript: kind == "low" ? nil : kind == "mismatch" ? "否" : "是")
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
