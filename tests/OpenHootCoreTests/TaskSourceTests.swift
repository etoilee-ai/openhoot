import Foundation
import XCTest

import struct OpenHootContracts.TranscriptSentence

@testable import OpenHootApplication
@testable import OpenHootDomain
@testable import OpenHootSupport

/// #187: the words that dispatched or changed a task, and the live sentences they were said in.
final class TaskSourceTests: XCTestCase {
    private let heard = [
        Speech(text: "先说背景。"), Speech(text: "请记录决定，再查一下留存。"),
        Speech(text: "留存按渠道拆一下。"),
    ]

    private func context(_ quote: String, through: Int, tail: [Speech] = [], at: Double)
        -> TaskTranscriptContext
    {
        TaskTranscriptContext(
            meetingID: "m1", sentences: Array(heard.prefix(through)), provisional: tail,
            quote: quote, at: at)
    }

    private func task(quotes: [String], contexts: [TaskTranscriptContext]?) -> TaskRecord {
        TaskRecord(
            id: "t1", seq: 1, key: "retention", origin: "user", kind: "research", title: "查留存",
            dispatchText: "查留存", instruction: "查留存", quote: quotes.last ?? "", repo: nil,
            quotes: quotes, contexts: contexts)
    }

    func testDispatchAndEachChangeKeepTheirWordsAndSentencesInOrder() {
        let record = task(
            quotes: ["一下留存", "再查一下留存", "按渠道拆一下"],
            contexts: [
                context("一下留存", through: 2, at: 1),
                // The same words read again with more of them replace the shorter copy.
                context("再查一下留存", through: 2, at: 2),
                context("按渠道拆一下", through: 3, at: 3),
            ])
        XCTAssertEqual(
            record.sources,
            [
                TaskSource(meetingID: "m1", quote: "再查一下留存", sentences: [2], at: 1),
                TaskSource(meetingID: "m1", quote: "按渠道拆一下", sentences: [3], at: 3),
            ])
    }

    @MainActor
    func testEachAcceptedChangeNamesTheRevisionItCreated() throws {
        func update(_ action: String, _ quote: String, key: String = "retention") -> TaskUpdate {
            TaskUpdate(
                action: action, id: nil, key: key, origin: "user", kind: "research",
                title: "查留存", dispatchText: "查留存", instruction: quote, quote: quote, repo: nil)
        }
        let ledger = TaskLedger()
        let created = try ledger.apply(
            update("create", "一下留存"), at: 0, context: context("一下留存", through: 2, at: 0))
        guard case .start(let id) = created.first else { return XCTFail("\(created)") }
        // Read again with more words, under another key: one entry, the later revision.
        _ = try ledger.apply(
            update("create", "再查一下留存", key: "retention-again"), at: 1,
            context: context("再查一下留存", through: 2, at: 1))
        _ = try ledger.apply(
            update("amend", "按渠道拆一下"), at: 2, context: context("按渠道拆一下", through: 3, at: 2))
        let task = try XCTUnwrap(ledger.task(id))
        XCTAssertEqual(task.revision, 3)
        XCTAssertEqual(task.contexts?.map(\.revision), [1, 2, 3])
        XCTAssertEqual(task.sources.map(\.quote), ["再查一下留存", "按渠道拆一下"])
        XCTAssertEqual(task.sources.map(\.revision), [2, 3])
        XCTAssertEqual(task.sources.map(\.at), [0, 2])
    }

    /// A revision still saved as running was replaced by the next one: by a change, or by a
    /// cancellation, which adds a revision but no change.
    @MainActor
    func testAnUnfinishedRevisionSaysWhetherItWasChangedOrCancelled() throws {
        func update(_ action: String, _ quote: String) -> TaskUpdate {
            TaskUpdate(
                action: action, id: nil, key: "retention", origin: "user", kind: "research",
                title: "查留存", dispatchText: "查留存", instruction: quote, quote: quote, repo: nil)
        }
        let ledger = TaskLedger()
        var saved: [Int: TaskRecord] = [:]
        ledger.onTask = { saved[$0.revision] = $0 }
        let created = try ledger.apply(
            update("create", "一下留存"), at: 0, context: context("一下留存", through: 2, at: 0))
        guard case .start(let id) = created.first else { return XCTFail("\(created)") }
        _ = try ledger.apply(
            update("amend", "按渠道拆一下"), at: 1, context: context("按渠道拆一下", through: 3, at: 1))
        _ = ledger.cancel(id, at: 2)
        XCTAssertEqual(saved.keys.sorted(), [1, 2, 3])
        func ending(_ revision: Int) -> String? {
            let task = try! XCTUnwrap(saved[revision])
            return WireMapping.revision(
                task, endedBy: WireMapping.ending(of: task, next: saved[revision + 1])
            ).endedBy?.rawValue
        }
        XCTAssertEqual(saved[1]?.status, "running")
        XCTAssertEqual(ending(1), "change", "replaced by the amend")
        XCTAssertEqual(ending(2), "cancel", "its run was cancelled")
        XCTAssertNil(ending(3), "a finished revision says nothing about an ending")
        // A remote run nobody waits for any longer ends failed at a new revision: neither.
        var dismissed = try XCTUnwrap(saved[2])
        dismissed.revision = 3
        dismissed.status = "failed"
        XCTAssertNil(WireMapping.ending(of: try XCTUnwrap(saved[2]), next: dismissed))
        // Without a readable next revision the ending stays unknown.
        XCTAssertNil(WireMapping.revision(try XCTUnwrap(saved[1])).endedBy)
        XCTAssertEqual(WireMapping.revision(try XCTUnwrap(saved[1])).status.rawValue, "running")
    }

    func testWordsOverSeveralSentencesOrStillProvisionalArePlaced() {
        let spanning = task(
            quotes: ["再查一下留存。留存按渠道拆一下"],
            contexts: [context("再查一下留存。留存按渠道拆一下", through: 3, at: 1)])
        XCTAssertEqual(spanning.sources.first?.sentences, [2, 3])
        // Still provisional at dispatch: it becomes the next confirmed sentence.
        let provisional = task(
            quotes: ["按渠道拆"],
            contexts: [context("按渠道拆", through: 2, tail: [Speech(text: "留存按渠道拆")], at: 1)])
        XCTAssertEqual(provisional.sources.first?.sentences, [3])
        let unplaced = task(
            quotes: ["没说过的话"], contexts: [context("没说过的话", through: 2, at: 1)])
        XCTAssertEqual(unplaced.sources.first?.sentences, [])
        XCTAssertEqual(unplaced.sources.first?.quote, "没说过的话")
    }

    func testOlderRecordsKeepTheirPlacesAndWhatWordsLineUp() throws {
        // Contexts saved before 2026-11-17 have no quote or time.
        func legacy(_ record: TaskRecord, recovered: Bool = false) throws -> TaskRecord {
            var object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
            object["contexts"] = (object["contexts"] as? [[String: Any]])?.map {
                var context = $0
                context.removeValue(forKey: "quote")
                context.removeValue(forKey: "at")
                if recovered { context["recoverySource"] = "batch" }
                return context
            }
            return try JSONDecoder().decode(
                TaskRecord.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let aligned = try legacy(
            task(
                quotes: ["请记录决定", "按渠道拆一下"],
                contexts: [
                    context("请记录决定", through: 2, at: 1), context("按渠道拆一下", through: 3, at: 2),
                ]))
        XCTAssertEqual(aligned.sources.map(\.quote), ["请记录决定", "按渠道拆一下"])
        XCTAssertEqual(aligned.sources.map(\.sentences), [[2], [3]])
        XCTAssertEqual(aligned.sources.map(\.at), [nil, nil])
        XCTAssertEqual(aligned.sources.map(\.revision), [nil, nil])
        // More quotes than contexts (or fewer) cannot be paired: places stay, words are unknown.
        let unaligned = try legacy(
            task(quotes: ["a", "请记录决定"], contexts: [context("请记录决定", through: 2, at: 1)]))
        XCTAssertEqual(
            unaligned.sources, [TaskSource(meetingID: "m1", quote: nil, sentences: [2], at: nil)])
        // Recovered-batch coordinates are not live sentence numbers.
        let recovered = try legacy(
            task(quotes: ["请记录决定"], contexts: [context("请记录决定", through: 2, at: 1)]),
            recovered: true)
        XCTAssertEqual(recovered.sources.first?.sentences, [])
        // Before meeting contexts: words only.
        XCTAssertEqual(
            task(quotes: ["请记录决定"], contexts: nil).sources,
            [TaskSource(meetingID: nil, quote: "请记录决定", sentences: [], at: nil)])
    }

    func testSentenceNumbersRoundTripAndOlderTracesHaveNone() throws {
        let sentences = [TranscriptSentence(text: "补的"), TranscriptSentence(text: "实时", n: 1)]
        let decoded = try JSONDecoder().decode([TranscriptSentence].self, from: JSONEncoder().encode(sentences))
        XCTAssertEqual(decoded, sentences)
        XCTAssertEqual(decoded[1].json["n"] as? Int, 1)
        XCTAssertNil(decoded[0].json["n"])
        let older = try JSONDecoder().decode(TranscriptSentence.self, from: Data(#"{"text":"旧"}"#.utf8))
        XCTAssertNil(older.n)
    }
}
