import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct PolishReferralTests {
    @MainActor private final class Permission { var allowed = true }

    private let early = Data(repeating: 1, count: 20 * 32_000)
    private let last = Data(repeating: 2, count: 2 * 32_000)
    private let prefix = "嗯，联系一下这个青蓝。"

    @Test(arguments: [false, true], [false, true])
    func onlyReferredIntervalsContributeEdits(first: Bool, second: Bool) async throws {
        let head = "🎙️ 联系青蓝。"
        let end = "再问 Welda。"
        let suffix = "呃，再问一下 Welda。"
        let raw = prefix + " " + suffix
        var uploads = [Data]()
        let (headStarted, firstSignal) = AsyncStream<Void>.makeStream()
        let (tailStarted, secondSignal) = AsyncStream<Void>.makeStream()
        let trial = LunaParallelReview(
            dictionary: ProofreadingDictionary(), verify: { true },
            polishPrefix: { text, _ in
                #expect(text == prefix)
                for await _ in headStarted {}
                return .init(text: head, review: first)
            },
            prepare: {
                .init(
                    request: { pcm, text, _ in
                        uploads.append(pcm)
                        if text == prefix {
                            firstSignal.finish()
                            if !first { return .init(failure: .model) }
                            return .init(edits: [.init(original: "青蓝", replacement: "青岚")])
                        }
                        secondSignal.finish()
                        #expect(text == suffix)
                        if !second { return .init(failure: .model) }
                        return .init(edits: [.init(original: "Welda", replacement: "Vexa")])
                    }, cancel: {})
            })
        defer { trial.cancel() }
        trial.stage(.init(text: prefix, endSample: early.count / 2), audio: early, enabled: { true })
        await trial.prefixes.preparing?.value
        _ = await trial.prefixes.latest?.value
        #expect(uploads == [early])
        #expect(trial.tailCharacters(in: raw) == suffix.count)
        #expect(trial.tailCharacters(in: prefix) == 0)
        trial.seal(includeSaved: false, deliver: nil)
        trial.start(raw, audio: early + last, enabled: { true })
        let answer = await trial.polish(raw) { text in
            #expect(text == suffix)
            for await _ in tailStarted {}
            return .init(text: end, review: second, separator: "\n\n")
        }
        let draft = try #require(answer)
        #expect(draft.text == head + "\n\n" + end)
        #expect(draft.review == (first || second))
        let result = await trial.result(for: draft.text, learning: nil)
        #expect(uploads == [early, last])
        #expect(result.failure == nil)
        let replacements = (first ? ["青岚"] : []) + (second ? ["Vexa"] : [])
        #expect(result.edits.map(\.replacement) == replacements)
    }

    @Test(arguments: ["release", "failed", "refer", "moved", "corrected"])
    func shortRecordingNeverUsesAnUnapprovedEdit(_ outcome: String) async {
        let raw = "嗯，Nuwa 为什么没交给 Astra？"
        let (audioStarted, signal) = AsyncStream<Void>.makeStream()
        var calls = 0
        let parallel = LunaParallelReview(
            dictionary: ProofreadingDictionary(), verify: { true },
            prepare: {
                .init(
                    request: { pcm, text, _ in
                        calls += 1
                        #expect(text == raw && pcm == last)
                        signal.finish()
                        return .init(edits: [.init(original: "Nuwa", replacement: "Luna")])
                    }, cancel: {})
            })
        let trial = LunaDictation(
            enabled: { true },
            services: .init(
                seal: {},
                payload: { _ in
                    outcome == "moved" ? nil : (["Luna 和 Astra"], ["Luna"])
                }, current: { true },
                polish: { _, _, _ in
                    for await _ in audioStarted {}
                    if outcome == "failed" { return nil }
                    let name = outcome == "corrected" ? "Luna" : "Nuwa"
                    return .init(text: "\(name) 为什么没交给 Astra？", review: outcome != "release")
                },
                review: { _, _, _ in
                    Issue.record("Unexpected second audio request")
                    return .init(failure: .invalid)
                }, cancel: {}), parallel: parallel)
        defer { trial.cancel() }
        trial.append(last)
        trial.seal()
        var input = DictationTranscript(text: raw, ended: true, id: "test")
        input.rawOnly = true
        let draft = await trial.polish(input)
        #expect(calls == (outcome == "moved" ? 0 : 1))
        #expect(draft.review == (outcome == "refer" || outcome == "corrected"))
        let result = await trial.review(text: draft.text, permitted: { true })
        #expect(result.edits.map(\.replacement) == (outcome == "refer" ? ["Luna"] : []))
    }

    @Test(arguments: ["refer", "release", "edited", "cancel", "revoked", "failed"])
    func lateDecisionCanAuthorizeOnlyAudioEditsAgainstTheFirstInsertion(_ scenario: String) async {
        let (pending, unblock) = AsyncStream<Void>.makeStream()
        defer { unblock.finish() }
        let permission = Permission()
        var uploads = 0
        var textCalls = 0
        let parallel = LunaParallelReview(
            dictionary: ProofreadingDictionary(), verify: { true },
            prepare: {
                .init(
                    request: { _, _, _ in
                        uploads += 1
                        return .init(edits: [.init(original: "青蓝", replacement: "青岚")])
                    }, cancel: {})
            })
        let trial = LunaDictation(
            enabled: { permission.allowed },
            services: .init(
                seal: {}, payload: { _ in ([], []) }, current: { true },
                polish: { _, _, _ in
                    textCalls += 1
                    for await _ in pending {}
                    if scenario == "failed" { return nil }
                    return .init(text: "Late draft. Never paste this.", review: scenario != "release")
                },
                review: { _, _, _ in
                    Issue.record("A timeout must not submit another request")
                    return .init(failure: .invalid)
                }, cancel: {}), parallel: parallel)
        defer { trial.cancel() }
        trial.append(last)
        trial.seal(releasedAt: .now.advanced(by: .milliseconds(100) - LunaDictation.waitLimit))
        var input = DictationTranscript(text: prefix, ended: true, id: "test")
        input.rawOnly = true
        let draft = await trial.polish(input)
        #expect(uploads == 1 && textCalls == 1)
        #expect(draft.failed && !draft.review && draft.text == prefix)
        let inserted = "联系青蓝。"
        #expect(trial.prepareReview(of: draft, inserting: inserted))
        if scenario == "cancel" { trial.cancel() }
        if scenario == "revoked" { permission.allowed = false }
        unblock.finish()
        let result = await trial.review(text: scenario == "edited" ? "联系青蓝！" : inserted, permitted: { true })
        #expect(uploads == 1 && textCalls == 1)
        #expect(result.edits.map(\.replacement) == (scenario == "refer" ? ["青岚"] : []))
        #expect(!result.edits.contains { $0.replacement.contains("Late draft") })
    }

    @Test func failedDestinationCheckPreventsEarlyAudio() async {
        let trial = LunaParallelReview(
            dictionary: ProofreadingDictionary(), verify: { false },
            polishPrefix: { text, _ in .init(text: text, review: true) },
            prepare: {
                .init(
                    request: { _, _, _ in
                        Issue.record("Lost focus must revoke the recording")
                        return .init(edits: [])
                    }, cancel: {})
            })
        defer { trial.cancel() }
        trial.stage(.init(text: prefix, endSample: early.count / 2), audio: early, enabled: { true })
        await trial.prefixes.preparing?.value
        trial.seal(includeSaved: false, deliver: nil)
        trial.start(prefix, audio: early, enabled: { true })
        let result = await trial.result(for: prefix, learning: nil)
        #expect(result.failure == .unavailable)
    }
}
