import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct AudioDraftTests {
    @MainActor private final class Harness {
        var enabled = true
        var current = true
        var answer: String? = "请联系青岚。\n再问一下 KiteDeck。"
        var uploads = [Data]()
        var process: AudioDraftSegments.Generate?
        var onPayload: @MainActor () -> Void = {}
        var onRequest: @MainActor () -> Void = {}
        var input: DictationTranscript {
            var raw = DictationTranscript(text: "嗯，请联系青蓝。再问一下 Kite Desk。", ended: true, id: "audio")
            raw.rawOnly = true
            return raw
        }

        func capture(context: TemporaryDictionary? = nil, dictionary: ProofreadingDictionary? = nil) -> LunaDictation {
            LunaDictation(
                enabled: { self.enabled },
                services: .init(
                    seal: {},
                    payload: { _ in
                        self.onPayload()
                        return self.current ? (["青岚发来了消息。"], ["KiteDeck"]) : nil
                    },
                    current: { self.current },
                    polish: { _, _, _ in
                        Issue.record("Audio polish must skip the text gate")
                        return nil
                    },
                    review: { _, _, _ in
                        Issue.record("A complete audio draft must not start a second review")
                        return .init(failure: .unavailable)
                    },
                    cancel: {},
                    audioPolish: { request in
                        if let process = self.process { return await process(request) }
                        let (pcm, raw, lines, terms) = (request.pcm, request.raw, request.context, request.terms)
                        self.uploads.append(pcm)
                        #expect(raw == self.input.text)
                        #expect(lines == (context == nil ? ["青岚发来了消息。"] : ["青岚", "青岚发布了新版本。"]))
                        #expect(terms == ["KiteDeck"])
                        self.onRequest()
                        return self.answer
                    }, spellings: { _ in ["KiteDeck"] }),
                route: .init(provider: .codex, proofreading: true, parallel: true, audioPolish: true),
                audioContext: context, savedDictionary: dictionary)
        }
    }

    @Test func onlyAnAuthorizedCodexRouteCanPolishAudio() {
        for provider in PolishProvider.allCases {
            for review in [false, true] {
                for parallel in [false, true] {
                    let route = SubscriptionPolishRoute(
                        provider: provider, proofreading: review, parallel: parallel, audioPolish: true)
                    #expect(route.audioPolish == (provider == .codex && review && parallel))
                }
            }
        }
    }

    @Test func oneCompleteDraftCanArriveAfterTheTextDeadline() async {
        let h = Harness()
        let trial = h.capture()
        let prefix = Data(repeating: 1, count: 20 * 32_000)
        let tail = Data(repeating: 2, count: 2 * 32_000)
        trial.append(prefix)
        trial.stagePrefix(.init(text: "嗯，请联系青蓝。", endSample: prefix.count / 2))
        trial.append(tail)
        #expect(trial.parallel == nil)
        #expect(h.uploads.isEmpty)
        trial.seal(releasedAt: .now.advanced(by: .seconds(-2)))
        trial.append(Data([3, 4]))
        let result = await trial.polish(h.input)
        #expect(!result.failed && !result.review && result.text == h.answer)
        #expect(!trial.prepareReview(of: result, inserting: result.text))
        #expect(await trial.review(text: result.text, permitted: { true }).failure == .unavailable)
        #expect(await trial.polish(h.input).failed)
        #expect(h.uploads == [prefix + tail])
    }

    @Test func reusesOnlyTheMatchingPrefixAndPreservesParagraphs() async {
        let h = Harness()
        let context = TemporaryDictionary(
            enabled: { true }, extract: { _ in ["青岚"] }, verifyEditor: { true },
            read: { .init(lines: ["青岚发布了新版本。"], frontmost: { true }, isCurrent: { true }) })
        let trial = h.capture(context: context)
        #expect(trial.acceptsStablePrefixes)
        var calls = [AudioDraftSegments.Request]()
        h.process = { request in
            calls.append(request)
            if request.final { return "\n2. 问 KiteDeck。" }
            return request.raw == "嗯，请联系青蓝。" ? "1. 请联系青岚。" : "obsolete"
        }
        trial.append(Data([1, 2, 3, 4]))
        await context.work?.value
        await context.extraction?.value
        trial.stagePrefix(.init(text: "嗯，请联系青蓝。", endSample: 1))
        await trial.segments.preparing?.value
        trial.stagePrefix(.init(text: "嗯，请联系青蓝。再约。", endSample: 2))
        await trial.segments.preparing?.value
        await Task.yield()
        trial.append(Data([5, 6]))
        trial.seal()
        let result = await trial.polish(h.input)
        #expect(!result.failed && !result.review && result.text == "1. 请联系青岚。\n2. 问 KiteDeck。")
        #expect(calls.first?.context == ["青岚", "青岚发布了新版本。"])
        #expect(calls.first?.terms == ["KiteDeck"])
        #expect(calls.first?.pcm == Data([1, 2]))
        #expect(calls.last?.pcm == Data([3, 4, 5, 6]))
        #expect(calls.last?.previous == "嗯，请联系青蓝。")
        #expect(calls.last?.raw == "再问一下 Kite Desk。")
    }

    @Test(arguments: [true, false])
    func deadlineUsesUnfinishedRangesExactlyOnce(_ stalledTail: Bool) async {
        let h = Harness()
        let context = TemporaryDictionary(enabled: { true }, verifyEditor: { true }, read: { nil })
        let trial = h.capture(context: context)
        var calls = [Data]()
        h.process = { request in
            calls.append(request.pcm)
            if request.final == stalledTail {
                try? await Task.sleep(for: .seconds(10))
                return "late"
            }
            return request.final ? "再问一下 KiteDeck。" : "请联系青岚。"
        }
        trial.append(Data([1, 2, 3, 4]))
        trial.stagePrefix(.init(text: "嗯，请联系青蓝。", endSample: 1))
        await trial.segments.preparing?.value
        await Task.yield()
        trial.seal(releasedAt: .now.advanced(by: .milliseconds(100) - LunaDictation.audioWaitLimit))
        let result = await trial.polish(h.input)
        #expect(calls == [Data([1, 2]), Data([3, 4])])
        #expect(!result.failed && !result.review)
        #expect(result.text == (stalledTail ? "请联系青岚。再问一下 Kite Desk。" : "嗯，请联系青蓝。再问一下 KiteDeck。"))
        #expect(trial.audioDeadlineReached && trial.draftLearning == nil)
        #expect(!trial.prepareReview(of: result, inserting: result.text))
        #expect(await trial.polish(h.input).failed)
    }

    @Test func unverifiedOrInvalidBoundariesNeverSendAudioWhileRecording() async {
        let h = Harness()
        let context = TemporaryDictionary(enabled: { true }, verifyEditor: { false }, read: { nil })
        let trial = h.capture(context: context)
        trial.append(Data([1, 2, 3, 4]))
        for sample in [0, Int.max, -1, 1] {
            trial.stagePrefix(.init(text: "嗯，请联系青蓝。", endSample: sample))
            await trial.segments.preparing?.value
        }
        #expect(h.uploads.isEmpty)
        trial.cancel()
        trial.seal()
        #expect(await trial.polish(h.input).failed && h.uploads.isEmpty)
    }

    @Test func timingOutOneShortTurnDoesNotAddALocalWait() async {
        let h = Harness()
        let trial = h.capture()
        h.process = { _ in
            try? await Task.sleep(for: .seconds(10))
            return "late"
        }
        trial.append(Data([1, 2, 3, 4]))
        trial.seal(releasedAt: .now.advanced(by: .milliseconds(60) - LunaDictation.audioWaitLimit))
        let result = await trial.polish(h.input)
        #expect(result.failed && !result.review && result.text == h.input.text)
        #expect(trial.audioDeadlineReached)
    }

    @Test func onePassRetainsRecognitionHintsAndStagesLearningOnly() async throws {
        let h = Harness()
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", enabled: true))
        let context = TemporaryDictionary(
            enabled: { true }, extract: { _ in ["青岚"] },
            read: { .init(lines: ["青岚发布了新版本。"], frontmost: { true }, isCurrent: { true }) })
        let trial = h.capture(context: context, dictionary: dictionary)
        #expect(trial.deliversVocabulary && !trial.usingParallelReview)
        trial.append(Data([1, 2]))
        await context.work?.value
        await context.extraction?.value
        var vocabulary = [String]()
        trial.seal(includeSaved: true) { nearby, saved in vocabulary = nearby + saved }
        await context.verification?.value
        #expect(vocabulary == ["青岚", "KiteDeck"])
        let result = await trial.polish(h.input)
        #expect(!result.failed && !result.review && result.text == h.answer)
        let learning = try #require(trial.draftLearning)
        #expect(learning.work == nil)
        #expect(dictionary.entries.map(\.term) == ["KiteDeck"])
        learning.cancel()
    }

    @Test func silenceCanProduceAnEmptyFinalDraft() async {
        let h = Harness()
        h.answer = ""
        let trial = h.capture()
        trial.append(Data([0, 0]))
        trial.seal()
        let result = await trial.polish(h.input)
        #expect(!result.failed && !result.review && result.text.isEmpty)
        #expect(h.uploads.count == 1)
    }

    @Test(arguments: ["missing", "revoked", "revokedDuringRead", "moved", "cancelled", "expired", "partial"])
    func unavailableInputsNeverSubmitAudio(_ cause: String) async {
        let h = Harness()
        let trial = h.capture()
        if cause != "missing" { trial.append(Data([1, 2])) }
        trial.seal(releasedAt: .now.advanced(by: cause == "expired" ? .seconds(-3600) : .zero))
        var input = h.input
        switch cause {
        case "revoked": h.enabled = false
        case "revokedDuringRead": h.onPayload = { [weak h] in h?.enabled = false }
        case "moved": h.current = false
        case "cancelled": trial.cancel()
        case "partial": input.unconfirmed = "partial"
        default: break
        }
        let result = await trial.polish(input)
        #expect(result.failed && !result.review && result.text == input.text)
        #expect(h.uploads.isEmpty)
        #expect(!trial.prepareReview(of: result, inserting: "Local fallback"))
    }

    @Test(arguments: ["failure", "revocation", "cancellation"])
    func interruptedRequestsLeaveOnlyTheLocalFallback(_ cause: String) async {
        let h = Harness()
        let trial = h.capture()
        h.onRequest = { [weak h, weak trial] in
            switch cause {
            case "failure": h?.answer = nil
            case "revocation": h?.enabled = false
            default: trial?.cancel()
            }
        }
        trial.append(Data([1, 2]))
        trial.seal()
        let result = await trial.polish(h.input)
        #expect(result.failed && !result.review && result.text == h.input.text)
        #expect(!trial.prepareReview(of: result, inserting: "Local fallback"))
        #expect(await trial.review(text: "Local fallback", permitted: { true }).failure == .unavailable)
        #expect(h.uploads.count == 1)
    }
}
