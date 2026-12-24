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

    @Test func revokingIndependentDraftReviewDuringPreparationStopsBothRequests() async {
        var permitted = true
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                permitted = false
                return .init(
                    request: { _, _ in
                        Issue.record("Unexpected audio request")
                        return .init(edits: [])
                    },
                    cancel: {},
                    luna: .init(
                        request: { _, _ in
                            Issue.record("Unexpected quick check")
                            return false
                        },
                        cancel: {}, enabled: { true }))
            })
        review.begin(id: "one", deferPreparation: true)
        review.append(Data([0, 0]), id: "one")
        review.seal(id: "one")
        let result = await review.finish(
            id: "one", text: "draft", risk: high, transcript: "draft", permitted: { permitted })
        #expect(result.failure == .unavailable)
    }

    @Test func deferredSessionStartsOnlyForAVerifiedEligibleDraft() async {
        var prepares = 0
        var calls = 0
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                prepares += 1
                return .init(
                    request: { _, _ in
                        calls += 1
                        return .init(edits: [])
                    }, cancel: {})
            })
        for id in ["cancel", "low", "stale", "verified"] {
            review.begin(id: id, deferPreparation: true)
            review.append(Data([0, 0]), id: id)
            review.seal(id: id)
            #expect(prepares == 0)
            if id == "cancel" {
                review.cancel(id: id)
                continue
            }
            _ = await review.finish(
                id: id, text: "draft", risk: id == "low" ? .init(score: 0.05, suspects: []) : high,
                transcript: id == "stale" ? "changed" : "draft")
            #expect(calls == (id == "verified" ? 1 : 0))
        }
        #expect(prepares == 1)
    }

    @Test func completeRecordingAndLongTranscriptStayTogetherAndOnlyRiskTriggersARequest() async {
        let raw = String(repeating: "这是第一遍识别。", count: 220) + "用Runecast。"
        let draft = raw.replacingOccurrences(of: "用Runecast", with: "用 Runecast")
        let prefix = Data(repeating: 1, count: 60 * 32_000)
        let suffix = Data(repeating: 2, count: 125 * 32_000)
        var calls = 0
        let review = AstraDictationReview(
            enabled: { true },
            request: { bytes, transcript in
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
                    request: { _, _ in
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
            request: { bytes, transcript in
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
            request: { _, _ in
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
            request: { _, transcript in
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
            request: { _, _ in .init(edits: [.init(original: "Runecast", replacement: "Raycast")]) })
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
            request: { _, _ in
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
            request: { _, text in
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
            request: { _, _ in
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

    @Test func invalidAndLowRiskCapturesNeverCallCodex() async {
        final class Authorization { var allowed = true }
        let choice = Authorization()
        let review = AstraDictationReview(
            enabled: { choice.allowed },
            prepare: {
                .init(
                    request: { _, _ in
                        Issue.record("Unexpected review")
                        return .init(edits: [])
                    }, cancel: {},
                    luna: .init(
                        request: { _, _ in
                            Issue.record("A skipped recording must not send either draft")
                            return true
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

    @Test func aNewRecordingCancelsThePreviousReviewAndIgnoresLateResults() async throws {
        var started = false
        let review = AstraDictationReview(
            enabled: { true },
            request: { _, text in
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
