import Foundation
import OpenHootContracts
import Synchronization
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration

@MainActor
final class DictationVocabularyDeliveryTests: XCTestCase {
    func testEarlyReviewKeepsPrefixesAndScoredVocabularyResultsWithTheOwner() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let stream = TestStream()
        stream.finalTokens = [["text": "请打开Luna的设置。", "is_final": true]]
        stream.reviewRisk = .init(score: 0.9, suspects: [])
        let core = try CoreEngine(config: config, dictationFactory: { _, _, _ in (stream, nil) })
        let owner = UUID()
        let other = UUID()
        let received = Mutex([DictationTranscript]())
        core.subscribe(id: owner) { message in
            if case .dictation(let value) = message { received.withLock { $0.append(value) } }
        }
        core.subscribe(id: other) { message in
            if case .dictation = message { XCTFail("A prefix or vocabulary result escaped its owner") }
        }
        for id in ["first", "disconnect"] {
            stream.started = false
            stream.onReviewPrefix = nil
            core.send(id: owner, command: .dictationStart(id: id, astraReview: true, earlyReview: true))
            try await until { stream.started }
            let sendPrefix = try XCTUnwrap(stream.onReviewPrefix)
            sendPrefix("请打开Luna", 320_000)
            let stop = AppMessage.dictationStop(id: id, vocabulary: ["Luna"], savedVocabulary: ["BlueDock"])
            core.send(id: other, command: stop)
            core.send(id: owner, command: .dictationStop(id: "stale", vocabulary: ["Stale"]))
            XCTAssertEqual(core.active?.capturing, true)
            core.send(id: owner, command: stop)
            if id == "disconnect" { core.disconnect(id: owner) }
            sendPrefix("Late", 400_000)
            try await until { core.finishing.isEmpty }
            let events = received.withLock { $0.filter { $0.id == id } }
            XCTAssertEqual(events.compactMap(\.reviewPrefix), [.init(text: "请打开 Luna", endSample: 320_000)])
            XCTAssertFalse(events.contains { !$0.ended && ($0.reviewRisk != nil || $0.reviewTranscript != nil) })
            let finals = events.filter(\.ended)
            if id == "first" {
                XCTAssertEqual(stream.vocabularyAtStop.last, ["Luna"])
                XCTAssertEqual(stream.savedVocabularyAtStop.last, ["BlueDock"])
                XCTAssertEqual(events.filter(\.polishing).map(\.text), ["请打开 Luna 的设置。"])
                XCTAssertEqual(finals.map(\.text), ["请打开 Luna 的设置。"])
                XCTAssertEqual(finals.first?.reviewRisk, stream.reviewRisk)
                XCTAssertEqual(finals.first?.reviewTranscript, "请打开Luna的设置。")
            } else {
                XCTAssertTrue(events.allSatisfy { $0.reviewPrefix != nil })
            }
        }
        XCTAssertEqual(stream.wordReviewPreparations, 2)
        XCTAssertEqual(stream.scoredDrafts, ["请打开 Luna 的设置。", "请打开 Luna 的设置。"])
        await core.shutdown()
    }

    func testRawPrefixesAndFinalVocabularyStayWithOneOwnerWithoutScoringOrPolish() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let stream = TestStream()
        stream.finalTokens = [["text": "请打开Luna的设置。", "is_final": true]]
        let core = try CoreEngine(
            config: config,
            dictationFactory: { _, _, rawOnly in
                XCTAssertTrue(rawOnly)
                return (
                    stream,
                    { _ in
                        XCTFail("Unexpected local polish")
                        return nil
                    }
                )
            })
        let owner = UUID()
        let other = UUID()
        let received = Mutex([DictationTranscript]())
        core.subscribe(id: owner) { message in
            if case .dictation(let value) = message { received.withLock { $0.append(value) } }
        }
        core.subscribe(id: other) { message in
            if case .dictation = message { XCTFail("Raw dictation escaped its owner") }
        }
        for id in ["first", "disconnect"] {
            stream.started = false
            stream.onReviewPrefix = nil
            core.send(id: owner, command: .dictationStart(id: id, rawOnly: true, earlyReview: true))
            try await until { stream.started }
            let sendPrefix = try XCTUnwrap(stream.onReviewPrefix)
            sendPrefix("请打开Luna", 320_000)
            let stop = AppMessage.dictationStop(id: id, vocabulary: ["Luna"], savedVocabulary: ["BlueDock"])
            core.send(id: other, command: stop)
            core.send(id: owner, command: .dictationStop(id: "stale", vocabulary: ["Stale"]))
            XCTAssertEqual(core.active?.capturing, true)
            if id == "first" {
                core.send(id: owner, command: stop)
            } else {
                core.disconnect(id: owner)
            }
            sendPrefix("Late", 400_000)
            try await until { core.finishing.isEmpty }
            let events = received.withLock { $0.filter { $0.id == id } }
            XCTAssertEqual(events.compactMap(\.reviewPrefix), [.init(text: "请打开 Luna", endSample: 320_000)])
            XCTAssertFalse(events.contains { $0.polishing || $0.reviewRisk != nil || $0.reviewTranscript != nil })
            let finals = events.filter(\.ended)
            if id == "first" {
                XCTAssertEqual(stream.vocabularyAtStop.last, ["Luna"])
                XCTAssertEqual(stream.savedVocabularyAtStop.last, ["BlueDock"])
                XCTAssertEqual(finals.map(\.text), ["请打开 Luna 的设置。"])
                XCTAssertEqual(finals.first?.rawOnly, true)
            } else {
                XCTAssertTrue(finals.isEmpty)
            }
        }
        XCTAssertEqual(stream.wordReviewPreparations, 0)
        XCTAssertTrue(stream.scoredDrafts.isEmpty)
        await core.shutdown()
    }

    func testOnlyTheOwnerReceivesDraftsAndFinalTextAfterSupplyingVocabulary() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let stream = TestStream()
        stream.acceptsLocalSavedVocabulary = true
        // Vocabulary arrives with stop. Produce the words only when the stream drains.
        stream.finalTokens = [["text": "Open BlueDock.", "is_final": true]]
        let core = try CoreEngine(
            config: config, dictationFactory: { _, _, _ in (stream, { _ in "Please open BlueDock." }) })
        let owner = UUID()
        let received = Mutex([DictationTranscript]())
        let observed = Mutex([DictationTranscript]())
        core.subscribe(id: owner) { message in
            if case .dictation(let value) = message { received.withLock { $0.append(value) } }
        }
        core.subscribe(id: UUID()) { message in
            if case .dictation(let value) = message { observed.withLock { $0.append(value) } }
        }

        for id in ["offline", "context", "both", "empty", "ignored", "legacy"] {
            let review = id == "context" || id == "both"
            let context = review || id == "ignored" ? ["BlueDock"] : []
            let saved = id == "offline" || id == "both" ? ["KiteDeck"] : []
            stream.started = false
            core.send(id: owner, command: .dictationStart(id: id, astraReview: review))
            try await until { stream.started }
            if id == "legacy" {
                core.send(id: owner, command: .captureStop)
            } else {
                core.send(id: owner, command: .dictationStop(id: id, vocabulary: context, savedVocabulary: saved))
            }
            try await until { core.finishing.isEmpty }
            let events = received.withLock { $0.filter { $0.id == id } }
            XCTAssertEqual(events.filter(\.polishing).map(\.text), ["Open BlueDock."], id)
            XCTAssertEqual(events.filter(\.ended).map(\.text), ["Please open BlueDock."], id)
            let others = observed.withLock { $0.filter { $0.id == id } }
            if review || !saved.isEmpty {
                XCTAssertTrue(others.isEmpty, id)
            } else {
                XCTAssertEqual(others, events, id)
            }
        }
        await core.shutdown()
    }
}
