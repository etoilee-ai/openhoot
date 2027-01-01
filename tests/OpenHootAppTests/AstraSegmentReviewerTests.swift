import Foundation
import OpenHootContracts
import Synchronization
import Testing

@testable import OpenHootDesktop

struct AstraSegmentReviewerTests {
    typealias Exchange = AstraWordReviewExchange
    typealias Frame = Exchange.Frame
    typealias Failure = DictationTranscript.AstraReview.Failure
    private let pcm = Data([1, 0, 2, 0])

    @Test(arguments: [false, true])
    func onlyTheCurrentAudioAndSelectedSpellingsGoToTheSegmentThread(continuation: Bool) throws {
        let reply =
            continuation
            ? #"{"text":"\n2. 发给 Mira。","revisions":[{"before":"周二","after":"周四"}]}"#
            : #"{"text":"1. 周二上线。"}"#
        let cli = Replies(reply)
        var exchange = cli.exchange()
        try exchange.prepare()
        try exchange.prepare()
        #expect(
            cli.sent.compactMap { $0["method"] as? String } == [
                "initialize", "initialized", "getAuthStatus", "model/list", "thread/start",
            ])
        let thread = try #require(cli.sent.last?["params"] as? Frame)
        #expect(thread["model"] as? String == "gpt-6.3-astra")
        #expect(thread["ephemeral"] as? Bool == true)
        #expect(thread["input"] == nil)
        let instructions = try #require(thread["baseInstructions"] as? String)
        #expect(instructions.contains("保留各个想法出现的顺序"))
        #expect(instructions.contains("逐句润色") && instructions.contains("必要的语法成分"))
        #expect(instructions.contains("不影响意思和语气的口头禅"))
        #expect(instructions.contains("改口或指代不清就保留两种说法"))
        #expect(instructions.contains("后续补充、犹豫和不同意见写入 text，不回改前文"))
        #expect(instructions.contains("同一话题下") && instructions.contains("段间空一行"))
        #expect(instructions.contains(#"下一项以 \n 开头，新段落以 \n\n 开头"#))
        let raw = continuation ? "不对，周四。第二，发给米拉。" : "第一，周二上线。"
        let previous = continuation ? "1. 周二上线。" : ""
        let output = try exchange.reviewSegment(
            pcm: pcm, raw: raw, terms: ["Mira"], previous: previous, rawEnd: "周二上线。", final: continuation)
        let turn = try #require(cli.sent.last?["params"] as? Frame)
        #expect(turn["effort"] as? String == "low")
        #expect(turn["serviceTier"] as? String == "priority")
        let input = try #require(turn["input"] as? [[String: String]])
        let message = try #require(input.first?["text"])
        let body = try #require(JSONSerialization.jsonObject(with: Data(message.utf8)) as? Frame)
        #expect(body["raw"] as? String == raw)
        #expect(body["terms"] as? [String] == ["Mira"])
        #expect(body["final"] as? Bool == continuation)
        #expect(body["context"] == nil && body["CONTEXT"] == nil)
        #expect(input.count == 2)
        #expect(input.last?["url"] == "data:audio/wav;base64," + Exchange.wav(pcm).base64EncodedString())
        let schema = try #require(turn["outputSchema"] as? Frame)
        #expect(schema["additionalProperties"] as? Bool == false)
        if continuation {
            #expect(body["previous"] as? String == previous)
            #expect(body["rawEnd"] as? String == "周二上线。")
            #expect(schema["required"] as? [String] == ["revisions", "text"])
            #expect(output.text == "\n2. 发给 Mira。")
            #expect(output.revisions == [.init(before: "周二", after: "周四")])
        } else {
            #expect(body["previous"] == nil && body["rawEnd"] == nil)
            #expect(schema["required"] as? [String] == ["text"])
            #expect(output == AudioDraftOutput(text: "1. 周二上线。"))
        }
        #expect(throws: Failure.unavailable) {
            try exchange.reviewSegment(pcm: pcm, raw: raw, terms: [], previous: "", rawEnd: "", final: true)
        }
        #expect(cli.sent.filter { $0["method"] as? String == "turn/start" }.count == 1)
    }

    @Test func correctionsCanReplacePriorWordsWithoutRepeatingThemInTheTail() throws {
        let json = #"{"text":"","revisions":[{"before":"tomorrow","after":"today"}]}"#
        let draft = try AudioDraftOutput.parse(json, previous: "Ship tomorrow.")
        #expect(draft == AudioDraftOutput(text: "", revisions: [.init(before: "tomorrow", after: "today")]))
        #expect(throws: Failure.invalid) { try AudioDraftOutput.parse(json, previous: "") }
        #expect(throws: Failure.invalid) { try AudioDraftOutput.parse(json, previous: "Ship next week.") }
        let continuation = #"{"text":"颜优化。","revisions":[{"before":"不同维度的美。","after":"不同维度的美"}]}"#
        let changed = #"{"text":"","revisions":[{"before":"5.","after":"6."}]}"#
        #expect(throws: Failure.invalid) { try AudioDraftOutput.parse(changed, previous: "Ship 16.") }
        let appended = try AudioDraftOutput.parse(continuation, previous: "做不同维度的美")
        #expect(appended == AudioDraftOutput(text: "颜优化。"))
        #expect(throws: Failure.invalid) {
            try AudioDraftOutput.parse(continuation, previous: "不同维度的美可能不同。")
        }
        for invalid in [
            #"{"text":"text"}"#, #"{"text":"text","revisions":[],"extra":false}"#,
            #"{"text":"\u0000","revisions":[]}"#, #"{"text":"","revisions":[{"before":"Ship","after":"\t"}]}"#,
        ] {
            #expect(throws: Failure.invalid) { try AudioDraftOutput.parse(invalid, previous: "Ship tomorrow.") }
        }
    }

    @Test func wrongRoleOrBadInputDoesNotEvenPrepareTheConnection() {
        let cli = Replies("")
        var ordinary = cli.exchange(role: .astra)
        var segment = cli.exchange()
        #expect(throws: Failure.invalid) {
            try ordinary.reviewSegment(pcm: pcm, raw: "Hi", terms: [], previous: "", rawEnd: "", final: true)
        }
        #expect(throws: Failure.invalid) { try segment.review(pcm: pcm, transcript: "Hi") }
        let invalid: [(Data, String, [String])] = [(Data([0]), "Hi", []), (pcm, " ", []), (pcm, "Hi", ["one\ntwo"])]
        for (audio, raw, terms) in invalid {
            #expect(throws: Failure.invalid) {
                try segment.reviewSegment(pcm: audio, raw: raw, terms: terms, previous: "", rawEnd: "", final: false)
            }
        }
        #expect(cli.sent.isEmpty)
    }

    @Test @MainActor func cancelledCaptureCannotStartOrReuseATurn() async {
        let marks = Mutex<[String]>([])
        let reviewer = AstraSegmentReviewer { event in marks.withLock { $0.append(event) } }
        reviewer.cancel()
        reviewer.prepare()
        for final in [false, true] {
            let result = await reviewer.review(pcm: pcm, raw: "Hi", terms: [], previous: "", rawEnd: "", final: final)
            #expect(result == nil)
        }
        #expect(marks.withLock { $0.isEmpty })
    }

    @Test func twoPrefixesCannotTakeTheReservedTailAndShutdownReleasesAllResidents() {
        let pool = WordReviewPool()
        // Claim workers without launching the CLI.
        let standby = pool.update(enabled: true)
        #expect(standby.count == 2)
        let aborts = Mutex(0)
        let ids = (0..<4).map { _ in UUID() }
        let workers = ids.map { id in pool.acquire(.segment, id: id) { aborts.withLock { $0 += 1 } } }
        #expect(Set(workers.map(ObjectIdentifier.init)).count == 4)
        #expect(pool.update(enabled: true).isEmpty)
        workers[3].cancel(ids[3])
        #expect(workers[3].stopped)
        #expect(workers.prefix(3).allSatisfy { !$0.stopped })
        workers[1].stop()
        let replacement = pool.acquire(.segment, id: UUID()) { aborts.withLock { $0 += 1 } }
        #expect(!replacement.stopped && !workers[0].stopped && !workers[2].stopped)
        #expect(pool.update(enabled: false).isEmpty)
        #expect(pool.update(enabled: false).isEmpty)
        #expect((standby + workers + [replacement]).allSatisfy { $0.stopped })
        #expect(aborts.withLock { $0 } == 5)
    }

    private final class Replies {
        var sent: [Frame] = []
        var messages: [Frame]

        init(_ reply: String) {
            let model = "gpt-6.3-astra"
            let opened: Frame = [
                "isolatedDynamicTools": true, "model": model, "modelProvider": "openai",
                "thread": ["id": "segment", "ephemeral": true] as Frame,
            ]
            messages = [
                ["id": 1, "result": Frame()],
                ["id": 2, "result": ["authMethod": "chatgpt"]],
                ["id": 3, "result": ["data": [["model": model, "inputModalities": ["audio"]] as Frame]]],
                ["id": 4, "result": opened],
                ["id": 5, "result": ["turn": ["id": "one"]]],
                [
                    "method": "item/completed",
                    "params": [
                        "threadId": "segment", "turnId": "one", "item": ["type": "agentMessage", "text": reply],
                    ] as Frame,
                ],
                [
                    "method": "turn/completed",
                    "params": ["threadId": "segment", "turn": ["id": "one", "status": "completed"]] as Frame,
                ],
            ]
        }

        func exchange(role: Exchange.Role = .segment) -> Exchange {
            Exchange(
                role: role, send: { self.sent.append($0) },
                read: {
                    guard !self.messages.isEmpty else { throw Failure.invalid }
                    return self.messages.removeFirst()
                })
        }
    }
}
