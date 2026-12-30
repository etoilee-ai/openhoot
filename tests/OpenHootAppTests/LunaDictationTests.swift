import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation

@MainActor
struct LunaDictationTests {
    @MainActor private final class Harness {
        var audioCalls = 0
        var polishCalls = 0
        var active = true
        var current = true
        var response: LunaPolishResult? = .init(text: "请找青蓝。", review: true)
        var callback: @MainActor () -> Void = {}
        var expectedHints = ["松弦"]
        func capture(hasAudio: Bool = true, route: SubscriptionPolishRoute? = nil, windowDraft: Bool = false)
            -> LunaDictation
        {
            let trial = LunaDictation(
                enabled: { self.active },
                services: .init(
                    seal: {}, payload: { _ in (["青岚昨天来过。"], ["松弦"]) }, current: { self.current },
                    polish: { raw, lines, hints in
                        self.polishCalls += 1
                        #expect(raw == "嗯，请找青蓝。")
                        #expect(lines == ["青岚昨天来过。"])
                        #expect(hints == ["松弦"])
                        self.callback()
                        return self.response
                    },
                    review: { audio, text, hints in
                        self.audioCalls += 1
                        #expect(audio == Data([1, 2, 3, 4]))
                        #expect(text == "请找青蓝。")
                        #expect(hints == self.expectedHints)
                        return .init(edits: [
                            .init(original: "青蓝", replacement: "青岚"),
                            .init(original: "不是原文", replacement: "错误锚点"),
                        ])
                    }, cancel: {}), route: route, windowDraft: windowDraft)
            if hasAudio {
                trial.append(Data([1, 2]))
                trial.append(Data([3, 4]))
            }
            trial.seal()
            trial.append(Data([5, 6]))
            return trial
        }
    }

    private var final: DictationTranscript {
        var v = DictationTranscript(text: "嗯，请找青蓝。", ended: true, id: "capture")
        v.rawOnly = true
        return v
    }

    @Test func releaseBudgetDependsOnTheUnfinishedPart() {
        #expect(LunaDictation.budget(total: 20, remaining: 20) == .milliseconds(1_800))
        #expect(LunaDictation.budget(total: 230, remaining: 230) == .milliseconds(5_500))
        #expect(LunaDictation.budget(total: 230, remaining: 12) == .milliseconds(3_500))
        #expect(LunaDictation.budget(total: 60, remaining: 60) > LunaDictation.waitLimit)
    }

    private var windowFinal: DictationTranscript {
        var value = final
        value.rawOnly = false
        value.reviewRisk = .init(score: 0.01, suspects: [])
        return value
    }

    @Test func polishWithSavedAndWindowTermsCanResolveANameBeforeInsertion() async {
        let h = Harness()
        h.response = .init(text: "请找青岚。", review: false)
        let trial = h.capture(windowDraft: true)
        let draft = await trial.polish(windowFinal)
        #expect(!draft.failed && !draft.review && draft.text == "请找青岚。")
        #expect(await trial.review(text: draft.text, permitted: { true }).failure == .unavailable)
        #expect(h.polishCalls == 1 && h.audioCalls == 0)
    }

    @Test(arguments: [true, false])
    func onlyAReferralInTheSameWindowSendsTheRecording(_ current: Bool) async {
        let h = Harness()
        h.response = .init(text: "请找青蓝。", review: true, candidates: ["青岚", "松弦"])
        h.expectedHints = ["青岚", "松弦"]
        let trial = h.capture(windowDraft: true)
        let draft = await trial.polish(windowFinal)
        #expect(!draft.failed && draft.review && h.polishCalls == 1 && h.audioCalls == 0)
        h.current = current
        let result = await trial.review(text: draft.text, permitted: { true })
        #expect(result.edits.count == (current ? 1 : 0))
        #expect(h.audioCalls == (current ? 1 : 0))
    }

    @Test func windowPolishRequiresTheExpectedFinalFrame() async {
        let h = Harness()
        var missing = windowFinal
        missing.reviewRisk = nil
        var partial = windowFinal
        partial.ended = false
        for value in [missing, final, partial] {
            let trial = h.capture(windowDraft: true)
            #expect(await trial.polish(value).failed)
        }
        #expect(h.polishCalls == 0 && h.audioCalls == 0)
    }

    @Test func recognitionCanConsumeTheEntireSubscriptionBudget() async {
        let trial = LunaDictation(
            enabled: { true },
            services: .init(
                seal: {},
                payload: { _ in
                    Issue.record("Late first pass")
                    return nil
                }, current: { true },
                polish: { _, _, _ in
                    Issue.record("Late polish")
                    return nil
                },
                review: { _, _, _ in
                    Issue.record("Late audio")
                    return .init(edits: [])
                }, cancel: {}))
        trial.seal(releasedAt: .now.advanced(by: .seconds(-3)))
        let result = await trial.polish(final)
        #expect(result.failed && !result.review && result.text == final.text)
    }

    @Test(arguments: PolishProvider.allCases)
    func deadlineDoesNotWaitForAnUncooperativeProvider(_ provider: PolishProvider) async {
        var suspended: CheckedContinuation<LunaPolishResult?, Never>?
        var cancelled = false
        let trial = LunaDictation(
            enabled: { true },
            services: .init(
                seal: {}, payload: { _ in ([], []) }, current: { true },
                polish: { _, _, _ in await withCheckedContinuation { suspended = $0 } },
                review: { _, _, _ in
                    Issue.record("Late referral")
                    return .init(edits: [])
                },
                cancel: { cancelled = true }),
            route: .init(provider: provider, proofreading: true, parallel: false))
        trial.append(Data([1, 2]))
        trial.seal(releasedAt: .now.advanced(by: .milliseconds(100) - LunaDictation.waitLimit))
        let result = await trial.polish(final)
        #expect(cancelled && result.failed && !result.review && result.text == final.text)
        #expect(suspended != nil)
        suspended?.resume(returning: .init(text: "Do not insert.", review: true))
        await Task.yield()
        let audio = await trial.review(text: "Do not insert.", permitted: { true })
        #expect(audio.edits.isEmpty)
    }

    @Test func polishWithoutProofreadingIgnoresReferralsAndDoesNotKeepAudio() async {
        for provider in PolishProvider.allCases {
            let h = Harness()
            let trial = h.capture(route: .init(provider: provider, proofreading: false, parallel: true))
            let draft = await trial.polish(final)
            #expect(draft.text == h.response?.text && !draft.review && !draft.failed)
            #expect(await trial.review(text: draft.text, permitted: { true }).failure == .unavailable)
            #expect(h.polishCalls == 1 && h.audioCalls == 0)
        }
    }

    @Test func firstPassNeedsNoScoreButMustBeCompleteAndExplicitlyConfirmed() async {
        for reason in ["legacy", "partial", "failed", "nonfinal"] {
            let h = Harness()
            let trial = h.capture()
            var value = final
            switch reason {
            case "partial": value.unconfirmed = "unstable"
            case "failed": value.failed = true
            case "legacy": value.rawOnly = false
            default: value.ended = false
            }
            let result = await trial.polish(value)
            #expect(result.failed && !result.review)
            #expect(h.polishCalls == 0 && h.audioCalls == 0)
        }
    }

    @Test func oneTextTurnWithoutRiskCanRequestOneAnchoredAudioCheckAfterInsertion() async {
        let h = Harness()
        let trial = h.capture()
        let v = final
        #expect(v.reviewRisk == nil)
        let result = await trial.polish(v)
        #expect(!result.failed && result.review && result.text == "请找青蓝。")
        #expect(h.polishCalls == 1 && h.audioCalls == 0)
        #expect(await trial.review(text: v.text, permitted: { true }).failure == .unavailable)
        #expect(await trial.review(text: result.text, permitted: { false }).failure == .unavailable)
        #expect(h.audioCalls == 0)
        let checked = await trial.review(text: result.text, permitted: { true })
        #expect(checked.edits == [.init(original: "青蓝", replacement: "青岚")])
        #expect(await trial.review(text: result.text, permitted: { true }).failure == .unavailable)
        #expect(h.audioCalls == 1)
    }

    @Test func referralWithoutAudioStillInsertsThePolishButCannotStartAstra() async {
        let h = Harness()
        let trial = h.capture(hasAudio: false)
        let result = await trial.polish(final)
        #expect(h.response?.review == true)
        #expect(result.text == h.response?.text && !result.review && !result.failed)
        #expect(await trial.review(text: result.text, permitted: { true }).failure == .unavailable)
        #expect(h.audioCalls == 0)
    }

    @Test func releaseAndFailureNeverSubmitAudio() async {
        for fail in [true, false] {
            let h = Harness()
            h.response = fail ? nil : .init(text: "请找青岚。", review: false)
            let trial = h.capture()
            let result = await trial.polish(final)
            #expect(result.failed == fail)
            #expect(!result.review)
            #expect(result.text == (fail ? final.text : "请找青岚。"))
            #expect(await trial.review(text: result.text, permitted: { true }).failure == .unavailable)
            #expect(h.audioCalls == 0)
            h.current = false
            #expect(await !trial.current())
        }
    }

    @Test func revokedOrCancelledCaptureCannotRouteOrUseLateDraft() async {
        for revoke in [true, false] {
            let h = Harness()
            let trial = h.capture()
            h.callback = { [weak trial, weak h] in
                if revoke { h?.active = false } else { trial?.cancel() }
            }
            let result = await trial.polish(final)
            #expect(result.text == final.text && result.failed && !result.review)
            #expect(h.audioCalls == 0)
        }
    }

    @Test(arguments: ["refer", "release", "timeout", "cancel", "empty", "lostFocus"])
    func onePolishTurnOwnsEarlyAndTailCorrections(_ scenario: String) async {
        let early = Data(repeating: 1, count: 20 * 32_000)
        let last = Data(repeating: 2, count: 4 * 32_000)
        let prefix = "嗯，试试 Dyna 三六零 Go。"
        let original = prefix + "找青蓝。"
        let draft = "试试 Dyna 360 Go。找青蓝。"
        var calls = [Data]()
        var texts = 0
        let (arrived, signal) = AsyncStream<Void>.makeStream()
        let (waiting, resume) = AsyncStream<Void>.makeStream()
        defer { resume.finish() }
        var front = true
        let context = TemporaryDictionary(
            enabled: { true }, verifyEditor: { true },
            read: { .init(lines: ["team"], frontmost: { front }, isCurrent: { true }) })
        await context.work?.value
        let audio = LunaParallelReview(
            dictionary: ProofreadingDictionary(), context: context, verify: { true },
            prepare: {
                .init(
                    request: { pcm, text, _ in
                        calls.append(pcm)
                        if text == prefix {
                            return .init(edits: [.init(original: "Dyna 三六零 Go", replacement: "Dyna360 GO")])
                        }
                        #expect(text == "找青蓝。")
                        signal.finish()
                        if scenario == "release" {
                            await Task.detached { for await _ in waiting {} }.value
                        }
                        return .init(edits: [.init(original: "青蓝", replacement: "青岚")])
                    }, cancel: {})
            })
        let trial = LunaDictation(
            enabled: { true },
            services: .init(
                seal: {}, payload: { _ in ([], []) }, current: { true },
                polish: { raw, _, _ in
                    texts += 1
                    #expect(raw == original)
                    for await _ in arrived {}
                    if scenario == "timeout" { return nil }
                    if scenario == "empty" { return .init(text: "", review: false) }
                    return .init(text: draft, review: scenario != "release")
                },
                review: { _, _, _ in
                    Issue.record("Unexpected serial audio check")
                    return .init(failure: .invalid)
                }, cancel: {}), parallel: audio)
        trial.append(early)
        trial.stagePrefix(.init(text: prefix, endSample: early.count / 2))
        await audio.prefixes.preparing?.value
        _ = await audio.prefixes.latest?.value
        #expect(calls == [early])
        trial.append(last)
        front = scenario != "lostFocus"
        trial.seal()
        front = true
        if scenario == "cancel" { trial.cancel() }
        var raw = DictationTranscript(text: original, ended: true, id: "capture")
        raw.rawOnly = true
        let result = await trial.polish(raw)
        let stopped = scenario == "cancel" || scenario == "lostFocus"
        #expect(texts == (stopped ? 0 : 1))
        #expect(calls == (stopped ? [early] : [early, last]))
        #expect(result.review == (scenario == "refer"))
        #expect(result.failed == (stopped || scenario == "timeout"))
        let expected = result.failed ? original : (scenario == "empty" ? "" : draft)
        #expect(result.text == expected)
        let corrections = await trial.review(text: result.text, permitted: { true })
        if scenario == "refer" {
            #expect(corrections.edits.map(\.original) == ["Dyna 360 Go", "青蓝"])
            #expect(corrections.edits.map(\.replacement) == ["Dyna360 GO", "青岚"])
        } else {
            #expect(corrections.edits.isEmpty)
        }
        #expect(audio.prefixes.cancelled)
    }

    @Test(arguments: ["prefix", "tail", "both", "neither", "stale", "failure", "onlyPrefix", "newTopic", "newItem"])
    func segmentedPolishUsesStableTextAndKeepsAudioEditsInsideReferredSpans(_ scenario: String) async {
        let prefix = "Um, Acna runs this project."
        let head = "Acna runs this project."
        let suffix = "Talk to Welda."
        let early = Data(repeating: 1, count: 20 * 32_000)
        let last = Data(repeating: 2, count: 2 * 32_000)
        let stale = scenario == "stale"
        let noTail = scenario == "onlyPrefix"
        let segmented = scenario == "newTopic" || scenario == "newItem"
        let separator = scenario == "newTopic" ? "\n\n" : "\n"
        let original = (stale ? head : prefix) + (noTail ? "" : (segmented ? " " : "\n") + suffix)
        let draft = head + (noTail ? "" : separator + suffix)
        let first = ["prefix", "both", "onlyPrefix"].contains(scenario)
        let second = segmented || ["tail", "both", "stale"].contains(scenario)
        var textInputs = [String]()
        let audio = LunaParallelReview(
            dictionary: ProofreadingDictionary(), verify: { true },
            polishPrefix: { text, _ in
                textInputs.append(text)
                return scenario == "failure" ? nil : .init(text: head, review: first)
            },
            prepare: {
                .init(
                    request: { _, text, _ in
                        if text == prefix {
                            return .init(edits: [.init(original: "Acna", replacement: "Acme")])
                        }
                        return .init(edits: [.init(original: "Welda", replacement: "Vexa")])
                    }, cancel: {})
            })
        let trial = LunaDictation(
            enabled: { true },
            services: .init(
                seal: {}, payload: { _ in ([], []) }, current: { true },
                polish: { text, _, _ in
                    textInputs.append(text)
                    #expect(LunaParallelReview.continuation == !stale)
                    return .init(text: text, review: second, separator: segmented ? separator : "")
                },
                review: { _, _, _ in
                    Issue.record("Unexpected serial audio check")
                    return .init(failure: .invalid)
                }, cancel: {}), parallel: audio)
        trial.append(early)
        trial.stagePrefix(.init(text: prefix, endSample: early.count / 2))
        await audio.prefixes.preparing?.value
        _ = await audio.prefixes.latest?.value
        if !noTail { trial.append(last) }
        trial.seal()
        var raw = DictationTranscript(text: original, ended: true, id: "capture")
        raw.rawOnly = true
        let result = await trial.polish(raw)
        #expect(!LunaParallelReview.continuation)
        #expect(textInputs == (noTail ? [prefix] : [prefix, stale ? original : suffix]))
        #expect(result.text == (scenario == "failure" ? original : draft))
        #expect(result.failed == (scenario == "failure"))
        #expect(result.review == (first || second))
        let corrections = await trial.review(text: result.text, permitted: { true })
        let expected = (first ? ["Acme"] : []) + (second ? ["Vexa"] : [])
        #expect(corrections.edits.map(\.replacement) == expected)
    }

    @Test func firstSectionKeepsItsRangeAcrossBridgedAndNativeStrings() async throws {
        // JSONSerialization can back the first reply with NSString. Appending
        // a second reply can switch the joined draft to native UTF-8 storage.
        let sentence = String(repeating: "测试语句。", count: 12) + "🎙️ 联系青蓝。"
        let line = try JSONSerialization.data(withJSONObject: [sentence])
        let reply = try #require((try JSONSerialization.jsonObject(with: line) as? [String])?.first)
        let raw = "嗯，" + sentence
        let tail = "接着讨论下一件事。"
        let early = Data(count: 20 * 32_000)
        let review = LunaParallelReview(
            dictionary: ProofreadingDictionary(), verify: { true },
            polishPrefix: { _, _ in .init(text: reply, review: true) },
            prepare: {
                .init(
                    request: { _, text, _ in
                        .init(edits: text == raw ? [.init(original: "青蓝", replacement: "青岚")] : [])
                    }, cancel: {})
            })
        defer { review.cancel() }
        review.stage(.init(text: raw, endSample: early.count / 2), audio: early, enabled: { true })
        await review.prefixes.preparing?.value
        _ = await review.prefixes.latest?.value
        review.seal(includeSaved: false, deliver: nil)
        review.start(raw + tail, audio: early + Data(count: 32_000), enabled: { true })
        let draft = await review.polish(raw + tail) { .init(text: $0, review: false) }
        let joined = try #require(draft?.text)
        let native = String(decoding: joined.utf8, as: UTF8.self)
        let result = await review.result(for: native, learning: nil)
        #expect(result.edits == [.init(original: "青蓝", replacement: "青岚")])
    }

    @Test func subscriptionReleaseAndPolishShareOneLabelUntilInsertion() throws {
        let model = DictationModel()
        model.begin()
        model.finishing(subscriptionPolish: true)
        let release = try #require(model.caption)
        #expect(release.text(in: .chinese) == "润色中")
        #expect(release.text(in: .english) == "Polishing")
        model.waitForPolish(id: "other")
        #expect(!model.waitingForPolish && model.caption?.text == release.text)
        model.waitForPolish(id: model.id)
        #expect(model.waitingForPolish && model.caption?.text == release.text)
        let draft = DictationTranscript(text: "Sample", ended: true, id: model.id)
        _ = try #require(model.takeTextForInsertion(draft))
        #expect(model.caption?.text == release.text)
        model.waitForReview(id: model.id)
        #expect(model.caption?.text(in: .chinese) == "校对中")
        model.reviewStatus(.checking, id: model.id)
        model.reviewStatus(.lunaReleased, id: model.id)
        #expect(!model.visible)
        model.begin()
        model.finishing(subscriptionPolish: true)
        #expect(!model.waitingForPolish && model.caption?.text == release.text)
    }
}
