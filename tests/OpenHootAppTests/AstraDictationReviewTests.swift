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
        review.begin(id: "long")
        review.append(Data([0, 1]), id: "long")
        review.append(Data(count: 60 * 32_000), id: "long")
        #expect(review.tooLong(id: "long"))
        #expect(events == ["prepared", "closed", "prepared", "closed"])
        review.begin(id: "interrupted")
        review.append(Data([2, 3]), id: "interrupted")
        review.begin(id: "new")
        #expect(events == ["prepared", "closed", "prepared", "closed", "prepared", "closed"])
    }

    @Test func sendsOnlyCompleteSealedPCMandUnformattedFirstPassOnce() async {
        var calls = 0
        let review = AstraDictationReview(
            enabled: { true },
            request: { bytes, transcript in
                calls += 1
                #expect(bytes == Data([0, 1, 2, 3, 4, 5]))
                #expect(transcript == "用AI助理。")
                return .init(edits: [.init(original: "AI助理", replacement: "AI 助手")])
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

    @Test func mapsIndependentEditsAcrossSpacingAndCountsAmbiguousDiscardedPairs() async {
        var submitted = false
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                .init(
                    request: { _, _ in
                        submitted = true
                        return .init(
                            edits: [
                                .init(original: "对A", replacement: "对 B"),
                                .init(original: "试AI", replacement: "试 ML"),
                                .init(original: "读API", replacement: "读 SDK"),
                            ], returnedCount: 4)
                    }, cancel: {}, submitted: { submitted })
            })
        review.begin(id: "draft")
        review.append(Data([1, 2]), id: "draft")
        let check = review.submissionCheck(id: "draft")
        let other = review.submissionCheck(id: "other")
        #expect(!check())
        review.seal(id: "draft")
        let result = await review.finish(
            id: "draft", text: "对 A，对 A，试 AI，读 API。", risk: high, transcript: "对A，对 A，试AI，读API。")
        #expect(check())
        #expect(!other())
        #expect(result.returnedCount == 4)
        #expect(result.edits.map(\.original) == ["试 AI", "读 API"])
        #expect(result.edits.map(\.replacement) == ["试 ML", "读 SDK"])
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
            request: { _, _ in
                Issue.record("Unexpected review")
                return .init(edits: [])
            })
        for kind in [
            "missing", "low", "badScore", "shortFrame", "empty", "long", "late", "mismatch", "unsealed", "off",
            "cancel",
        ] {
            choice.allowed = true
            review.begin(id: kind)
            if kind != "empty" { review.append(Data([0, 1]), id: kind) }
            if kind == "shortFrame" { review.append(Data([2]), id: kind) }
            if kind == "long" {
                review.append(Data(count: 60 * 32_000), id: kind)
                #expect(review.tooLong(id: kind))
            }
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
            if kind == "long" { #expect(outcome.failure == .tooLong) }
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
