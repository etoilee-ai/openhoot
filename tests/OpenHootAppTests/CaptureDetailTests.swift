import Foundation
import Observation
import Synchronization
import Testing

@testable import OpenHootClient
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPageRendering
@testable import OpenHootPresentation
@testable import OpenHootViews

private final class DetailProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var body = ""
        var delay = 0.0
        var requests: [URLRequest] = []
    }
    static let reply = Mutex(Reply())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = Self.reply.withLock { reply in
            reply.requests.append(request)
            return reply
        }
        let complete: @Sendable () -> Void = { [self] in
            client?.urlProtocol(
                self,
                didReceive: HTTPURLResponse(
                    url: request.url!, statusCode: response.status, httpVersion: nil,
                    headerFields: nil)!,
                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(response.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        if response.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + response.delay, execute: complete)
        } else {
            complete()
        }
    }
    override func stopLoading() {}
}

@Suite(.serialized) @MainActor
struct CaptureDetailTests {
    private let extendedTrace =
        #"{"captureID":"m1","sentences":[{"index":0,"speaker":"S1","text":"请查公开文档。","n":1}],"tail":[{"speaker":null,"text":"还有"}],"tasks":[{"id":"a"}],"events":[{"at":20,"taskId":"a","kind":"end","text":"完成"},{"at":10,"taskId":"a","kind":"start","text":"开始"},{"at":5,"taskId":"b","kind":"start","text":"其他任务"}]}"#

    private func store(body: String, status: Int = 200, delay: Double = 0) -> CaptureDetailStore {
        DetailProtocol.reply.withLock { $0 = .init(status: status, body: body, delay: delay) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DetailProtocol.self]
        return CaptureDetailStore(port: 47999, session: URLSession(configuration: configuration))
    }

    @Test func traceDetailCarriesCaptureAndSentenceNumbersAndOrdersTaskEvents() throws {
        let detail = try JSONDecoder().decode(CaptureDetail.self, from: Data(extendedTrace.utf8))
        #expect(detail.captureID == "m1")
        #expect(detail.sentences.map(\.n) == [1])
        #expect(detail.tail.map(\.n) == [nil])
        #expect(detail.events(for: "a").map(\.at) == [10, 20])
        #expect(detail.text(in: .chinese) == "说话人1：请查公开文档。\n\n还有")
        #expect(detail.text(in: .english) == "Speaker 1: 请查公开文档。\n\n还有")
    }

    @Test func speakerLabelsAreLocalizedWithoutChangingTranscriptOrNamedSpeakers() {
        let sentence = CaptureDetail.Sentence(speaker: "S2", text: "请保留正文中的 S1。")
        #expect(sentence.speakerLabel(in: .chinese) == "说话人2")
        #expect(sentence.labeledText(in: .chinese) == "说话人2：请保留正文中的 S1。")
        #expect(sentence.labeledText(in: .english) == "Speaker 2: 请保留正文中的 S1。")
        #expect(CaptureDetail.Sentence(speaker: "小王", text: "").speakerLabel(in: .chinese) == "小王")
    }

    @Test func transcriptRowsAndCopiedTextGainSourceLabelsWhenSystemSpeechAppears() {
        let you = CaptureDetail.Sentence(speaker: "You", text: "我来写。")
        let them = CaptureDetail.Sentence(speaker: "Them", text: "我来校对。")
        let empty = CaptureDetail.Sentence(speaker: "Them", text: "  ")
        let micOnly = CaptureDetail(sentences: [you], tail: [you, empty], events: nil)
        let detail = CaptureDetail(sentences: [you], tail: [them], events: nil)
        for language in AppLanguage.allCases {
            #expect(you.speakerLabel(in: language, includesSystemSpeech: micOnly.includesSystemSpeech) == nil)
            #expect(empty.speakerLabel(in: language, includesSystemSpeech: micOnly.includesSystemSpeech) == nil)
            #expect(micOnly.text(in: language) == "我来写。\n\n我来写。")
            #expect(you.speakerLabel(in: language, includesSystemSpeech: detail.includesSystemSpeech) == "You")
            #expect(them.speakerLabel(in: language) == "Them")
            #expect(detail.text(in: language) == "You: 我来写。\n\nThem: 我来校对。")
        }
    }

    @Test func missingSourceShowsOnlyTheParagraphInEitherLanguage() {
        for speaker: String? in [nil, "", "  ", "Unknown speaker", "说话人未识别"] {
            let sentence = CaptureDetail.Sentence(speaker: speaker, text: "Unknown speaker 是屏幕上的文字。")
            for language in AppLanguage.allCases {
                #expect(sentence.speakerLabel(in: language) == nil)
                #expect(sentence.labeledText(in: language) == sentence.text)
            }
        }
    }

    @Test func olderHelperDetailHasNoNumbersOrSteps() throws {
        let data = Data(
            #"{"backend":"swift","sentences":[{"text":"已确认","speaker":null}],"tail":[],"tasks":[{"id":"native"}]}"#
                .utf8)
        let detail = try JSONDecoder().decode(CaptureDetail.self, from: data)
        #expect(detail.captureID == nil)
        #expect(detail.sentences.first?.n == nil)
        #expect(detail.events(for: "native").isEmpty)
        #expect(detail.sentences.first?.text == "已确认")
        #expect(
            RecordTasks(meetingID: detail.captureID, tasks: [task("a", [source("m1", [1])])]).tasks
                .isEmpty)
    }

    private func source(
        _ meeting: String?, _ sentences: [Int], quote: String? = "原话", at: Double? = nil,
        revision: Int? = nil
    ) -> TaskSnapshot.Source {
        .init(meetingID: meeting, quote: quote, sentences: sentences, at: at, revision: revision)
    }

    private func task(_ id: String, seq: Int = 1, _ sources: [TaskSnapshot.Source]?) -> TaskSnapshot {
        TaskSnapshot(
            id: id, seq: seq, origin: .user, kind: .research, title: id, dispatchText: id,
            status: .running, startedAt: 1, sources: sources)
    }

    @Test func tasksSitUnderTheSentencesThatDispatchedOrChangedThem() {
        let tasks = [
            task("later", seq: 3, [source("m1", [4])]),
            task("first", seq: 1, [source("m1", [2])]),
            // One sentence, two tasks; the second is changed two sentences later.
            task("second", seq: 2, [source("m1", [2]), source("m1", [4])]),
            // Words over sentences 5 and 6 belong to the sentence that finished them.
            task("spanning", seq: 4, [source("m1", [5, 6])]),
            task("elsewhere", seq: 5, [source("m2", [2])]),
            task("unplaced", seq: 6, [source("m1", [])]),
            task("older", seq: 7, nil),
        ]
        let placed = RecordTasks(meetingID: "m1", tasks: tasks)
        #expect(placed.tasks.map(\.id) == ["first", "second", "later", "spanning", "unplaced"])
        // Words never found in the transcript: no sentence shows the task, so a list must.
        #expect(placed.unplaced.map(\.id) == ["unplaced"])
        #expect(placed.rows(at: 2).map(\.id) == ["first", "second"])
        #expect(placed.rows(at: 2).allSatisfy { !$0.amended })
        #expect(placed.rows(at: 4).map(\.id) == ["second", "later"])
        #expect(placed.rows(at: 4).map(\.amended) == [true, false])
        #expect(placed.rows(at: 5).isEmpty)
        #expect(placed.rows(at: 6).map(\.id) == ["spanning"])
        #expect(placed.rows(at: nil).isEmpty)
        // Not yet confirmed: shown after the newest confirmed sentence, each task once.
        #expect(placed.rows(after: 3).map(\.id) == ["second", "later", "spanning"])
        #expect(RecordTasks(meetingID: nil, tasks: tasks).tasks.isEmpty)
    }

    @Test func dispatchingWordsAreListedOldestFirstWithOlderRecordsReadFromTheirSentence() {
        let amended = task(
            "a",
            [
                source("m1", [2], quote: "帮我查一下上周的留存", at: 1_000),
                source("m1", [4], quote: nil),
                source("m1", [], quote: "  "),
                source(nil, [], quote: "更早的任务原话"),
            ])
        let text: (SentenceRef) -> String? = {
            $0 == SentenceRef(meetingID: "m1", n: 4) ? "再按渠道拆一下。" : nil
        }
        let quotes = amended.quotes(sentenceText: text)
        #expect(quotes.map(\.text) == ["帮我查一下上周的留存", "再按渠道拆一下。", "更早的任务原话"])
        #expect(quotes.map(\.amended) == [false, true, true])
        #expect(quotes.first?.at == 1_000)
        #expect(amended.dispatchSentence == SentenceRef(meetingID: "m1", n: 2))
        #expect(task("b", [source(nil, []), source("m1", [3, 5])]).dispatchSentence?.n == 5)
        #expect(task("c", nil).quotes(sentenceText: text).isEmpty)
        #expect(task("c", nil).dispatchSentence == nil)
    }

    @Test func changeHistoryCountsChangesAndKeepsEachRevision() {
        let changed = task(
            "a",
            [
                source("m1", [2], quote: "帮我查留存", at: 1, revision: 2),
                source("m1", [4], quote: "按渠道拆", at: 2, revision: 3),
                source("m1", [5], quote: "再加上上上周", at: 3, revision: 5),
            ])
        #expect(changed.changeCount == 2)
        #expect(changed.quotes(sentenceText: { _ in nil }).map(\.revision) == [2, 3, 5])
        #expect(task("b", [source("m1", [2])]).changeCount == 0)
        #expect(task("c", nil).changeCount == 0)
    }

    @Test func earlierRevisionsAreReadOnceAndAMissingOneCanBeRetried() async {
        let body =
            #"{"revision":2,"status":"done","summary":"留存 41%","detail":"留存 41%，按渠道见表","resultMode":"text","finishedAt":5}"#
        let store = store(body: body)
        await store.loadRevision(task: "t1", revision: 2)
        let key = CaptureDetailStore.revisionKey(task: "t1", revision: 2)
        guard case .loaded(let result) = store.revisions[key] else {
            Issue.record("\(String(describing: store.revisions[key]))")
            return
        }
        #expect(result.detail == "留存 41%，按渠道见表" && result.status == .done)
        #expect(result.endedBy == nil)
        let interrupted = try? JSONDecoder().decode(
            TaskRevisionResult.self,
            from: Data(#"{"revision":1,"status":"running","endedBy":"cancel"}"#.utf8))
        #expect(interrupted?.endedBy == .cancel && interrupted?.summary == nil)
        await store.loadRevision(task: "t1", revision: 2)
        #expect(
            DetailProtocol.reply.withLock { $0.requests.map { $0.url?.path } } == [
                "/api/tasks/t1/revisions/2"
            ])
        // An older core answers 404; the same revision is asked again when opened again.
        DetailProtocol.reply.withLock { $0.status = 404 }
        await store.loadRevision(task: "t1", revision: 3)
        let missing = CaptureDetailStore.revisionKey(task: "t1", revision: 3)
        #expect(store.revisions[missing] == .unavailable)
        DetailProtocol.reply.withLock {
            $0.status = 200
            $0.body = body
        }
        // A reply for another revision is not taken for this one.
        await store.loadRevision(task: "t1", revision: 3)
        #expect(store.revisions[missing] == .unavailable)
        #expect(DetailProtocol.reply.withLock { $0.requests.count } == 3)
        // Characters the route accepts reach it unescaped.
        await store.loadRevision(task: "t-a_b", revision: 2)
        #expect(
            DetailProtocol.reply.withLock { $0.requests.last?.url?.path }
                == "/api/tasks/t-a_b/revisions/2")
    }

    @Test func toolCallBodiesAreRequestedOnlyForTheSelectedTaskAndCall() async throws {
        let id = "11111111-1111-4111-8111-111111111111"
        let summary =
            #"{"id":"\#(id)","revision":2,"executionID":"run","executor":"codex","startedAt":12,"kind":"mcp","tool":"get_me","connectorID":"official-github","server":"openhoot_github","state":"done"}"#
        let store = store(body: "[" + summary + "]")
        let rows = try await store.callSummaries(taskID: "task-one")
        #expect(rows.first?.connectorID == "official-github")
        #expect(rows.first?.taskHistoryTitle == "official-github · get_me")
        #expect(DetailProtocol.reply.withLock { $0.requests.map { $0.url?.path } } == ["/api/tasks/task-one/calls"])
        DetailProtocol.reply.withLock { $0.body = #"{"summary":\#(summary),"input":"{}","output":"fixture"}"# }
        let call = try await store.callDetail(taskID: "task-one", callID: id)
        #expect(call.output == "fixture")
        #expect(DetailProtocol.reply.withLock { $0.requests.last?.url?.path } == "/api/tasks/task-one/calls/" + id)
    }

    @Test func emptyToolHistoryCannotHideAnUnavailableExecutionLog() async throws {
        let store = store(body: "", status: 503)
        #expect(!store.hasEmptyExecutionLog(for: "local-task"))
        await store.refresh()
        DetailProtocol.reply.withLock {
            $0.status = 200
            $0.body = "[]"
        }
        let calls = try await store.callSummaries(taskID: "local-task")
        #expect(calls.isEmpty)
        #expect(store.unavailable)
        #expect(!store.hasEmptyExecutionLog(for: "local-task"))

        DetailProtocol.reply.withLock { $0.body = extendedTrace }
        await store.refresh()
        #expect(!store.unavailable)
        #expect(store.hasEmptyExecutionLog(for: "local-task"))
        #expect(!store.hasEmptyExecutionLog(for: "a"))
    }

    @Test func taskSourcesDecodeFromTheCoreAndAreAbsentOnOlderHelpers() throws {
        let json =
            #"{"id":"t1","revision":2,"seq":1,"origin":"user","kind":"research","title":"查留存","dispatchText":"查留存","status":"running","progress":null,"summary":null,"detail":null,"startedAt":1,"finishedAt":null,"sources":[{"meetingID":"m1","quote":"查一下留存","sentences":[3],"at":5}]}"#
        let decoded = try JSONDecoder().decode(TaskSnapshot.self, from: Data(json.utf8))
        #expect(decoded.sources == [source("m1", [3], quote: "查一下留存", at: 5)])
        let older = json.replacingOccurrences(
            of: #","sources":[{"meetingID":"m1","quote":"查一下留存","sentences":[3],"at":5}]"#,
            with: "")
        #expect(try JSONDecoder().decode(TaskSnapshot.self, from: Data(older.utf8)).sources == nil)
        // Encoding an unplaced task leaves the field out, as older helpers do.
        let unplaced = try JSONEncoder().encode(task("u", []))
        #expect(!String(decoding: unplaced, as: UTF8.self).contains("sources"))
    }

    @Test func onlyTheCurrentLiveSentenceCanBeRevealed() throws {
        let detail = try JSONDecoder().decode(CaptureDetail.self, from: Data(extendedTrace.utf8))
        let source = SentenceRef(meetingID: "m1", n: 1)
        #expect(detail.liveSource(source, capturing: true) == source)
        #expect(detail.liveSource(source, capturing: false) == nil)
        #expect(detail.liveSource(SentenceRef(meetingID: "m2", n: 1), capturing: true) == nil)
        #expect(detail.liveSource(SentenceRef(meetingID: "m1", n: 2), capturing: true) == nil)
        #expect(detail.text.contains("请查公开文档。"))
    }

    @Test func revealOpensTheLiveTranscriptOnHome() {
        let sentence = SentenceRef(meetingID: "m1", n: 3)
        let state = MainWindowState()
        state.selection = .tasks
        state.reveal(sentence)
        #expect(state.selection == .home && state.liveTranscriptOpen && !state.liveTranscriptFollows)
        #expect(state.highlightedSource == sentence)
    }

    @Test func failureRetainsLastGoodDataThenRecovers() async {
        let store = store(body: extendedTrace)
        await store.refresh()
        #expect(store.detail?.sentences.count == 1)
        #expect(!store.stale)
        DetailProtocol.reply.withLock { $0.status = 503 }
        await store.refresh()
        #expect(store.unavailable && store.stale)
        #expect(store.detail?.sentences.count == 1)
        DetailProtocol.reply.withLock {
            $0.status = 200
            $0.body = #"{"sentences":[],"tail":[],"tasks":[]}"#
        }
        await store.refresh()
        #expect(!store.unavailable && !store.stale)
        #expect(store.detail?.sentences.isEmpty == true)
        let requests = DetailProtocol.reply.withLock { $0.requests }
        #expect(requests.count == 3)
        #expect(
            requests.allSatisfy {
                $0.httpMethod == "GET" && $0.url?.path == "/api/trace" && $0.httpBody == nil
            })
    }

    @Test func malformedResponseDoesNotEraseTranscript() async {
        let store = store(body: extendedTrace)
        await store.refresh()
        DetailProtocol.reply.withLock { $0.body = #"{"error":"unavailable"}"# }
        await store.refresh()
        #expect(store.unavailable)
        #expect(store.detail?.sentences.first?.text == "请查公开文档。")
    }

    @Test func identicalPollDoesNotInvalidateViews() async {
        let store = store(body: extendedTrace)
        await store.refresh()
        let changes = Mutex(0)
        withObservationTracking {
            _ = store.detail
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        await store.refresh()
        #expect(changes.withLock { $0 } == 0)
        DetailProtocol.reply.withLock { $0.body = #"{"sentences":[],"tail":[],"tasks":[]}"# }
        await store.refresh()
        #expect(changes.withLock { $0 } == 1)
    }

    @Test func oldRequestCannotRestorePreviousCapture() async throws {
        let store = store(body: extendedTrace, delay: 0.1)
        let pending = Task { await store.refresh() }
        while DetailProtocol.reply.withLock({ $0.requests.isEmpty }) { await Task.yield() }
        store.newCapture()
        await pending.value
        #expect(store.detail == nil)
        #expect(store.stale)
    }

    @Test func theRecordingLengthHoldsUntilTheNextRecording() throws {
        let store = store(body: extendedTrace)
        store.newCapture(observedStart: true)
        #expect(store.captureStartedAt != nil && store.captureEndedAt == nil)
        store.captureEnded()
        let end = try #require(store.captureEndedAt)
        store.captureEnded()
        #expect(store.captureEndedAt == end)
        store.newCapture(observedStart: true)
        #expect(store.captureEndedAt == nil)
    }

    @Test func stoppingDetailPollingPreservesDataAndSendsNoControls() async {
        let store = store(body: extendedTrace)
        let polling = Task { await store.poll() }
        while store.detail == nil { await Task.yield() }
        polling.cancel()
        await polling.value
        #expect(store.detail?.sentences.count == 1)
        let requests = DetailProtocol.reply.withLock { $0.requests }
        #expect(requests.count == 1)
        #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.path == "/api/trace" })
    }
}
