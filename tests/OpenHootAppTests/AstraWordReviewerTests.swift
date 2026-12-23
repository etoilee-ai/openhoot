import Foundation
import OpenHootContracts
import Synchronization
import Testing

@testable import OpenHootDesktop

struct AstraWordReviewerTests {
    typealias Review = DictationTranscript.AstraReview
    typealias Frame = AstraWordReviewExchange.Frame
    private let raw = "先看这个功能的回报。"
    private let pcm = Data([0, 0, 1, 0, 255, 127, 0, 128])

    @Test func preparationCreatesOnlyOneEmptyThreadAndNeverStartsASecondTurn() throws {
        let cli = Replies()
        let marks = Mutex<[String]>([])
        var exchange = AstraWordReviewExchange(
            send: { cli.sent.append($0) },
            read: {
                guard !cli.messages.isEmpty else { throw Review.Failure.invalid }
                return cli.messages.removeFirst()
            }, mark: { label in marks.withLock { $0.append(label) } })
        try exchange.prepare()
        try exchange.prepare()
        #expect(
            cli.sent.compactMap { $0["method"] as? String } == [
                "initialize", "initialized", "getAuthStatus", "model/list", "thread/start",
            ])
        let before = String(decoding: try JSONSerialization.data(withJSONObject: cli.sent), as: UTF8.self)
        #expect(!before.contains(raw))
        #expect(!before.contains("base64"))
        #expect(!before.contains(#""input":"#))
        #expect(marks.withLock { $0 } == ["initialized", "auth", "catalog", "thread"])
        cli.messages += [
            cli.notification("item/agentMessage/delta", ["delta": "["]),
            cli.notification("item/agentMessage/delta", ["delta": "]"]),
            cli.notification("item/completed", ["item": ["type": "agentMessage", "text": "[]"]]),
            cli.notification("turn/completed", ["turn": ["id": "one", "status": "completed"]]),
        ]
        #expect(try exchange.review(pcm: pcm, transcript: raw) == Review(edits: []))
        #expect(throws: Review.Failure.unavailable) { try exchange.review(pcm: pcm, transcript: raw) }
        #expect(cli.sent.filter { $0["method"] as? String == "turn/start" }.count == 1)
        #expect(
            marks.withLock { $0 } == ["initialized", "auth", "catalog", "thread", "turn", "firstDelta", "completed"])
    }

    @Test @MainActor func cancellationAndInvalidInputsPermanentlyCloseTheSessionBeforeLaunch() async {
        let marks = Mutex<[String]>([])
        for invalid in [nil, Data(), Data(count: 60 * 32_000 + 2)] as [Data?] {
            let reviewer = AstraWordReviewer(mark: { label in marks.withLock { $0.append(label) } })
            if let invalid {
                let result = await reviewer.review(pcm: invalid, transcript: raw)
                #expect(result.failure == (invalid.isEmpty ? .invalid : .tooLong))
            } else {
                reviewer.cancel()
                reviewer.cancel()
            }
            reviewer.prepare()
            #expect(await reviewer.review(pcm: pcm, transcript: raw).failure == .unavailable)
        }
        #expect(marks.withLock { $0 }.isEmpty)
    }

    @Test func theOnlyTurnContainsAllOriginalSamplesAndTheExactTranscript() throws {
        let cli = Replies()
        cli.messages += [
            ["id": 5, "result": ["turn": ["id": "one"]]],
            cli.notification("item/completed", ["item": ["type": "userMessage"]]),
            cli.notification("item/agentMessage/delta", ["delta": "[]"]),
            cli.notification("item/completed", ["item": ["type": "agentMessage", "text": #"["回报","reward"]"#]]),
            cli.notification("turn/completed", ["turn": ["id": "one", "status": "completed"]]),
        ]
        var exchange = cli.exchange
        let result = try exchange.review(pcm: pcm, transcript: raw)
        #expect(result == Review(edits: [.init(original: "回报", replacement: "reward")]))
        #expect(
            cli.sent.compactMap { $0["method"] as? String } == [
                "initialize", "initialized", "getAuthStatus", "model/list", "thread/start", "turn/start",
            ])
        let auth = try #require(cli.sent[2]["params"] as? Frame)
        #expect(auth["includeToken"] as? Bool == false)
        let thread = try #require(cli.sent[4]["params"] as? Frame)
        #expect(thread["ephemeral"] as? Bool == true)
        #expect(thread["isolatedDynamicTools"] as? Bool == true)
        #expect(thread["allowProviderModelFallback"] as? Bool == false)
        #expect(thread["model"] as? String == "gpt-6.3-astra")
        let instructions = try #require(thread["baseInstructions"] as? String)
        #expect(instructions.contains("up to \(Review.maximumEdits)"))
        #expect(instructions.contains("proper names"))
        #expect(instructions.contains("No polishing"))
        for key in ["dynamicTools", "selectedCapabilityRoots", "environments"] {
            #expect((thread[key] as? [Any])?.isEmpty == true)
        }
        let params = try #require(cli.sent[5]["params"] as? Frame)
        #expect(params["model"] as? String == "gpt-6.3-astra")
        #expect(params["effort"] as? String == "low")
        let input = try #require(params["input"] as? [[String: String]])
        #expect(input.count == 2)
        #expect(input[0] == ["type": "text", "text": raw])
        #expect(input[1]["type"] == "audio")
        let url = try #require(input[1]["url"])
        let prefix = "data:audio/wav;base64,"
        #expect(url.hasPrefix(prefix))
        let wav = try #require(Data(base64Encoded: String(url.dropFirst(prefix.count))))
        let header: [UInt8] = [
            82, 73, 70, 70, 44, 0, 0, 0, 87, 65, 86, 69, 102, 109, 116, 32, 16, 0, 0, 0, 1, 0, 1, 0,
            128, 62, 0, 0, 0, 125, 0, 0, 2, 0, 16, 0, 100, 97, 116, 97, 8, 0, 0, 0,
        ]
        #expect(wav == Data(header) + pcm)
    }

    @Test func unsupportedAccountsModelsAndNonIsolatedThreadsReceiveNoInput() throws {
        let failures: [(Int, Frame, Review.Failure)] = [
            (1, ["authMethod": "apikey"], .notSignedIn),
            (2, ["data": [["model": "gpt-6.3-astra", "inputModalities": ["text"]]]], .unsupported),
            (3, ["model": "different"], .rerouted), (3, ["isolatedDynamicTools": false], .client),
            (3, ["thread": ["id": "session", "ephemeral": false]], .client),
            (3, ["modelProvider": "different"], .rerouted),
        ]
        for (index, invalid, failure) in failures {
            let cli = Replies()
            let result = try #require(cli.messages[index]["result"] as? Frame)
            cli.messages[index]["result"] = result.merging(invalid) { _, new in new }
            var exchange = cli.exchange
            #expect(throws: failure) { try exchange.review(pcm: pcm, transcript: raw) }
            #expect(!cli.sent.contains { $0["method"] as? String == "turn/start" })
            let data = try JSONSerialization.data(withJSONObject: cli.sent)
            #expect(!String(decoding: data, as: UTF8.self).contains(raw))
            #expect(!String(decoding: data, as: UTF8.self).contains("base64"))
        }
    }

    @Test func partialFailedOrReroutedOutputsNeverBecomeSuggestions() {
        for frame in ["model/rerouted", "error", "turn/completed"] {
            let cli = Replies()
            cli.messages += [
                cli.notification("item/agentMessage/delta", ["delta": #"["回报","reward"]"#]),
                cli.notification(frame, ["turn": ["id": "one", "status": "failed"]]),
            ]
            var exchange = cli.exchange
            let failure: Review.Failure = frame == "model/rerouted" ? .rerouted : .model
            #expect(throws: failure) { try exchange.review(pcm: pcm, transcript: raw) }
            #expect(cli.sent.filter { $0["method"] as? String == "turn/start" }.count == 1)
        }
    }

    @Test func streamRecoveryWaitsForFinalSuggestionsWithoutResending() throws {
        let cli = Replies()
        let error: Frame = ["codexErrorInfo": ["responseStreamDisconnected": ["httpStatusCode": NSNull()]]]
        let reply = #"[["回报","reward"],["功能","function"]]"#
        cli.messages += [
            cli.notification("error", ["error": error, "willRetry": true]),
            cli.notification("item/completed", ["item": ["type": "agentMessage", "text": reply]]),
            cli.notification("turn/completed", ["turn": ["id": "one", "status": "completed"]]),
        ]
        var exchange = cli.exchange
        let result = try exchange.review(pcm: pcm, transcript: raw)
        #expect(
            result.edits == [
                .init(original: "功能", replacement: "function"), .init(original: "回报", replacement: "reward"),
            ])
        #expect(cli.sent.filter { $0["method"] as? String == "turn/start" }.count == 1)
    }

    @Test func terminalErrorsAreClassifiedWithoutUsingPrivateMessagesOrResending() {
        let failures: [(Any, Review.Failure)] = [
            (["responseStreamDisconnected": ["httpStatusCode": NSNull()]], .disconnected),
            (["responseStreamDisconnected": ["httpStatusCode": 429]], .rateLimited),
            ("usageLimitExceeded", .rateLimited), ("rateLimitExceeded", .rateLimited),
            ("unauthorized", .notSignedIn), ("modelNotFound", .unsupported), ("other", .model),
        ]
        for (info, failure) in failures {
            let error: Frame = ["codexErrorInfo": info, "message": "rateLimitExceeded"]
            let cli = Replies()
            let failed: Frame = ["status": "failed", "error": error]
            for frame in [
                cli.notification("error", ["error": error, "willRetry": false]),
                cli.notification("turn/completed", ["turn": failed]),
                ["id": 5, "error": ["data": error]],
            ] {
                let session = Replies()
                session.messages.append(frame)
                var exchange = session.exchange
                #expect(throws: failure) { try exchange.review(pcm: pcm, transcript: raw) }
                #expect(session.sent.filter { $0["method"] as? String == "turn/start" }.count == 1)
            }
        }
    }

    @Test func turnMarkerRequiresASuccessfulWrite() {
        let cli = Replies()
        let marks = Mutex<[String]>([])
        var exchange = AstraWordReviewExchange(
            send: { if $0["method"] as? String == "turn/start" { throw Review.Failure.client } },
            read: { cli.messages.removeFirst() },
            mark: { label in marks.withLock { $0.append(label) } })
        #expect(throws: Review.Failure.client) { try exchange.review(pcm: pcm, transcript: raw) }
        #expect(marks.withLock { $0.last } == "thread")
        #expect(throws: Review.Failure.unavailable) { try exchange.review(pcm: pcm, transcript: raw) }
    }

    @Test func retainsOnlyIndependentUniqueAndVisibleReplacements() throws {
        let transcript = "甲乙丙丁戊己庚辛壬癸甲"
        let reply = #"""
            [["辛","x"],["乙","b"],["乙","b"],["甲","a"],["丙丁","c"],["丁","d"],
             ["戊","e"],["戊","E"],["己","f\u200b"],["庚",3],["壬"],["癸","癸"],["未","z"]]
            """#
        let review = try AstraWordReviewExchange.parse(reply, transcript: transcript)
        #expect(review.edits == [.init(original: "乙", replacement: "b"), .init(original: "辛", replacement: "x")])
        #expect(review.returnedCount == 12)
    }

    @Test func boundsTheNumberOfSuggestionsInSourceOrder() throws {
        let transcript = "abcdefghij"
        let pairs = transcript.reversed().map { [String($0), $0.uppercased()] }
        let reply = String(decoding: try JSONEncoder().encode(pairs), as: UTF8.self)
        let review = try AstraWordReviewExchange.parse(reply, transcript: transcript)
        #expect(review.edits.map(\.original).joined() == String(transcript.prefix(Review.maximumEdits)))
        #expect(review.returnedCount == pairs.count)
    }

    @Test func requiresUniqueLiteralEditsOrExplicitAbstention() throws {
        #expect(try AstraWordReviewExchange.parse("[]", transcript: raw) == Review(edits: []))
        #expect(throws: Review.Failure.invalid) { try AstraWordReviewExchange.parse("not JSON", transcript: raw) }
        #expect(
            try AstraWordReviewExchange.parse(#"[["aaaa","new"],["aaaa","other"]]"#, transcript: "aaaa")
                == Review(failure: .invalid, returnedCount: 2))
        for reply in [
            #"["a", "b", "c"]"#, #"["a", 3]"#, #"["a", "a"]"#,
            #"["", "b"]"#, #"["missing","new"]"#, #"["aaa","new"]"#,
            #"["aaaa",""]"#, #"["aaaa","   "]"#, #"["aaaa","new\nline"]"#,
            #"[["aaaa","text\u202e"]]"#, #"[["aaaa",null]]"#,
        ] {
            #expect(try AstraWordReviewExchange.parse(reply, transcript: "aaaa").failure == .invalid)
        }
    }

    @Test @MainActor func rejectsEmptyMalformedAndOverlongInputsBeforeLaunchingTheCLI() async {
        let reviewer = AstraWordReviewer()
        for invalid in [Data(), Data([1])] {
            #expect(await reviewer.review(pcm: invalid, transcript: raw).failure == .invalid)
        }
        #expect(await reviewer.review(pcm: pcm, transcript: " ").failure == .invalid)
        #expect(await reviewer.review(pcm: Data(count: 60 * 32_000 + 2), transcript: raw).failure == .tooLong)
    }

    private final class Replies {
        var sent: [Frame] = []
        var messages: [Frame] = [
            ["id": 1, "result": Frame()],
            ["id": 2, "result": ["authMethod": "chatgpt"]],
            ["id": 3, "result": ["data": [["model": "gpt-6.3-astra", "inputModalities": ["audio", "text"]]]]],
            [
                "id": 4,
                "result": [
                    "isolatedDynamicTools": true, "model": "gpt-6.3-astra", "modelProvider": "openai",
                    "thread": ["id": "session", "ephemeral": true],
                ] as Frame,
            ],
        ]
        func notification(_ method: String, _ params: Frame) -> Frame {
            ["method": method, "params": params.merging(["threadId": "session", "turnId": "one"]) { a, _ in a }]
        }
        var exchange: AstraWordReviewExchange {
            AstraWordReviewExchange(
                send: { self.sent.append($0) },
                read: {
                    guard !self.messages.isEmpty else { throw Review.Failure.invalid }
                    return self.messages.removeFirst()
                })
        }
    }
}
