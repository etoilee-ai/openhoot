import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootModelLibrary
import OpenHootPorts
import OpenHootSupport
import Synchronization
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootIntelligence

/// Dictation's polish and layout (docs/design/core/behavior.md, 语音输入), all offline.
@MainActor
final class DictationPolishTests: XCTestCase {
    func testDictationVocabularyStopValidatesSpellingsWithoutDroppingTheStop() throws {
        let decoder = JSONDecoder()
        let longest = String(repeating: "青", count: 64)
        let accepted = [longest, "Sample Name"] + (1...18).map { "Term\($0)" }
        let invalid = [
            accepted + ["Extra"], ["One", "Two\n"], ["\u{202E}"], ["<|im_end|>"], [""], [longest + "a"],
        ]
        for list in [accepted] + invalid {
            let message = AppMessage.dictationStop(id: "abc", vocabulary: list)
            let wire = try JSONEncoder().encode(message)
            let object = try JSONSerialization.data(
                withJSONObject: ["type": "capture.stop", "id": "abc", "vocabulary": list] as [String: Any])
            for data in [wire, object] {
                guard
                    case .dictationStop("abc", let vocabulary, let saved) = try decoder.decode(
                        AppMessage.self, from: data)
                else { return XCTFail("Expected a scoped stop") }
                XCTAssertEqual(vocabulary, list == accepted ? accepted : [])
                XCTAssertTrue(saved.isEmpty)
            }
        }
        let malformed = Data(#"{"type":"capture.stop","id":"abc","vocabulary":[42]}"#.utf8)
        guard case .dictationStop("abc", let words, _) = try decoder.decode(AppMessage.self, from: malformed)
        else { return XCTFail("Invalid vocabulary lost the stop") }
        XCTAssertTrue(words.isEmpty)
        let cancelled = Data(#"{"type":"capture.stop","id":"abc","vocabulary":["Test"],"discard":true}"#.utf8)
        guard case .cancelFinishingDictation("abc") = try decoder.decode(AppMessage.self, from: cancelled)
        else { return XCTFail("Discard must take precedence") }
    }

    func testSavedTermsValidateIndependentlyAndNeverDisplaceContext() throws {
        let decoder = JSONDecoder()
        let saved = (1...19).map { "Project\($0)" }
        let cases: [([String], [String], [String], [String])] = [
            (["BlueDock"], saved, ["BlueDock"], saved),
            (["BlueDock", "Other"], saved, ["BlueDock", "Other"], []),
            (["BlueDock"], ["Legit", "Bad\n"], ["BlueDock"], []),
            (["BlueDock"], ["<|im_start|>"], ["BlueDock"], []),
            (["BlueDock"], [String(repeating: "📘", count: 33)], ["BlueDock"], []),
            ([""], saved, [], saved),
            ([], saved, [], saved),
        ]
        for (context, entries, expectedContext, expectedSaved) in cases {
            let message = AppMessage.dictationStop(id: "abc", vocabulary: context, savedVocabulary: entries)
            let encoded = try JSONEncoder().encode(message)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            XCTAssertEqual(object["vocabulary"] as? [String], expectedContext)
            XCTAssertEqual(object["savedVocabulary"] as? [String] ?? [], expectedSaved)
            let original = try JSONSerialization.data(
                withJSONObject: [
                    "type": "capture.stop", "id": "abc", "vocabulary": context, "savedVocabulary": entries,
                ] as [String: Any])
            for data in [encoded, original] {
                guard
                    case .dictationStop("abc", let terms, let stored) = try decoder.decode(AppMessage.self, from: data)
                else { return XCTFail("Both fields must preserve the scoped stop") }
                XCTAssertEqual(terms, expectedContext)
                XCTAssertEqual(stored, expectedSaved)
            }
        }
        let malformed = Data(#"{"type":"capture.stop","id":"abc","vocabulary":["Local"],"savedVocabulary":[42]}"#.utf8)
        guard
            case .dictationStop("abc", let context, let dropped) = try decoder.decode(AppMessage.self, from: malformed)
        else { return XCTFail("Malformed saved terms lost the scoped stop") }
        XCTAssertEqual(context, ["Local"])
        XCTAssertTrue(dropped.isEmpty)
        let onlySaved = Data(#"{"type":"capture.stop","id":"abc","savedVocabulary":["Saved"]}"#.utf8)
        guard case .dictationStop("abc", let empty, let stored) = try decoder.decode(AppMessage.self, from: onlySaved)
        else { return XCTFail("A saved-only request must be scoped to the correct owner") }
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(stored, ["Saved"])
    }

    func testVocabularyOnlyReachesOneMatchingOrdinaryAstraDictation() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path, "OPENHOOT_TRACE_REQUESTS": "1"])
        let stream = TestStream()
        let core = try CoreEngine(config: config, dictationFactory: { _, _, _ in (stream, nil) })
        let owner = UUID()
        let other = UUID()
        let terms = ["ExampleSpelling", "青岚"]
        let saved = ["PrivateSpelling", "墨屿"]
        core.subscribe(id: owner) { _ in }
        core.subscribe(id: other) { _ in }
        core.send(id: owner, command: .dictationStart(id: "queued", astraReview: true))
        core.send(id: other, command: .dictationStop(id: "queued", vocabulary: terms, savedVocabulary: saved))
        XCTAssertNotNil(core.pendingStart)
        core.send(id: owner, command: .dictationStop(id: "queued", vocabulary: terms, savedVocabulary: saved))
        XCTAssertNil(core.pendingStart)
        for mode in ["ordinary", "legacy", "sensitive", "system", "raw", "off", "invalid", "saved", "badSaved"] {
            stream.started = false
            core.send(
                id: owner,
                command: .dictationStart(
                    id: mode, sensitive: mode == "sensitive", systemAudio: mode == "system", astraReview: mode != "off",
                    rawOnly: mode == "raw"))
            try await until { stream.started }
            stream.emit("一条消息。")
            core.send(id: other, command: .dictationStop(id: mode, vocabulary: ["WrongOwner"], savedVocabulary: saved))
            core.send(id: owner, command: .dictationStop(id: "stale", vocabulary: ["Stale"], savedVocabulary: saved))
            XCTAssertEqual(core.active?.capturing, true)
            if mode == "legacy" {
                core.send(id: owner, command: .captureStop)
            } else {
                let context = mode == "saved" ? [] : (mode == "invalid" ? [""] : terms)
                core.send(
                    id: owner,
                    command: .dictationStop(
                        id: mode, vocabulary: context, savedVocabulary: mode == "badSaved" ? [""] : saved))
            }
            XCTAssertEqual(core.active?.capturing, false)
            try await until { core.finishing.isEmpty }
            XCTAssertEqual(stream.vocabularyAtStop.last, ["ordinary", "badSaved"].contains(mode) ? terms : [], mode)
            XCTAssertEqual(
                stream.savedVocabularyAtStop.last, ["ordinary", "saved", "invalid"].contains(mode) ? saved : [], mode)
        }
        await core.shutdown()
        try assertPrivateDictation(in: home, tracing: true, words: terms + saved)
    }

    func testLocalDictationUsesOnlySavedTermsOnSupportedOrdinaryMicrophoneCaptures() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path, "OPENHOOT_TRACE_REQUESTS": "1"])
        let stream = TestStream()
        let core = try CoreEngine(config: config, dictationFactory: { _, _, _ in (stream, nil) })
        let owner = UUID()
        let other = UUID()
        let screen = ["ScreenSpelling"]
        let saved = ["StoredSpelling"]
        core.subscribe(id: owner) { _ in }
        core.subscribe(id: other) { _ in }
        XCTAssertFalse(stream.acceptsLocalSavedVocabulary)
        for mode in ["unsupported", "ordinary", "screen", "sensitive", "unknown", "system", "raw", "risk"] {
            stream.started = false
            stream.acceptsLocalSavedVocabulary = mode != "unsupported"
            core.send(
                id: owner,
                command: .dictationStart(
                    id: mode, sensitive: mode == "sensitive" || mode == "unknown", systemAudio: mode == "system",
                    localRiskOnly: mode == "unknown" || mode == "risk", rawOnly: mode == "raw"))
            try await until { stream.started }
            XCTAssertEqual(core.active?.astraReview, false, mode)
            stream.emit("A short sentence.")
            core.send(id: other, command: .dictationStop(id: mode, vocabulary: screen, savedVocabulary: saved))
            core.send(id: owner, command: .dictationStop(id: "stale", vocabulary: screen, savedVocabulary: saved))
            XCTAssertEqual(core.active?.capturing, true, mode)
            core.send(
                id: owner,
                command: .dictationStop(id: mode, vocabulary: screen, savedVocabulary: mode == "screen" ? [] : saved))
            try await until { core.finishing.isEmpty }
            XCTAssertEqual(stream.vocabularyAtStop.last, [], mode)
            XCTAssertEqual(stream.savedVocabularyAtStop.last, ["ordinary", "raw"].contains(mode) ? saved : [], mode)
        }
        // Only the sensitive capture with an explicit local confidence request asks for a score.
        XCTAssertEqual(stream.wordReviewPreparations, 1)
        await core.shutdown()
        try assertPrivateDictation(in: home, tracing: true, words: screen + saved)
    }

    func testAstraScoresTheFirstPassAndPreservesLocalPolishForTheFinalText() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let stream = TestStream()
        var polished = [String]()
        var scenario = ""
        let core = try CoreEngine(
            config: config,
            dictationFactory: { _, _, _ in
                if scenario == "polishOff" { return (stream, nil) }
                return (
                    stream,
                    { text in
                        polished.append(text)
                        if scenario == "polishFailed" { throw CancellationError() }
                        return scenario == "empty" ? "" : "现在测试ASR。"
                    }
                )
            })
        let owner = UUID()
        let raw = RecordedTranscript()
        let ended = RecordedTranscript()
        let other = RecordedTranscript()
        let otherDraft = RecordedTranscript()
        core.subscribe(id: owner) { message in
            if case .dictation(let value) = message {
                if value.polishing { raw.value = value }
                if value.ended { ended.value = value }
            }
        }
        core.subscribe(id: UUID()) { message in
            if case .dictation(let value) = message {
                if value.polishing { otherDraft.value = value }
                if value.ended { other.value = value }
            }
        }
        for mode in [
            "high", "englishTerm", "low", "missing", "off", "private", "stereo", "partial", "polishOff",
            "polishFailed", "empty", "englishProfile",
        ] {
            scenario = mode
            raw.value = nil
            ended.value = nil
            other.value = nil
            otherDraft.value = nil
            polished.removeAll()
            stream.started = false
            stream.stopFailure = mode == "partial" ? CaptureProblem(active: .fixture("incomplete")) : nil
            let preparations = stream.wordReviewPreparations
            let scored = stream.scoredDrafts.count
            stream.reviewRisk =
                mode == "missing"
                ? nil
                : .init(
                    score: ["low", "englishTerm", "englishProfile"].contains(mode) ? 0.1 : 0.95,
                    suspects: [.init(startUTF8: 7, endUTF8: 10, risk: 0.9)],
                    englishTermReview: mode == "englishTerm" ? true : nil,
                    threshold: mode == "englishProfile" ? 0.095 : nil)
            core.send(
                id: owner,
                command: .dictationStart(
                    id: mode, sensitive: mode == "private", systemAudio: mode == "stereo", astraReview: mode != "off"))
            try await until { stream.started }
            let active = !["off", "private", "stereo"].contains(mode)
            XCTAssertEqual(stream.wordReviewPreparations - preparations, active ? 1 : 0)
            core.audio(id: owner, data: Data([0, 1, 2, 3]))
            stream.emit("测试ASR一下。")
            core.send(id: owner, command: .captureStop)
            try await until { ended.value?.id == mode }
            XCTAssertNil(raw.value?.reviewTranscript)
            XCTAssertNil(raw.value?.reviewRisk)
            XCTAssertEqual(
                Array(stream.scoredDrafts.dropFirst(scored)), active && mode != "partial" ? ["测试 ASR 一下。"] : [], mode)
            let eligible = active && !["partial", "empty"].contains(mode)
            XCTAssertEqual(ended.value?.reviewRisk, eligible ? stream.reviewRisk : nil, mode)
            let needsReview = ["high", "englishTerm", "englishProfile", "polishOff", "polishFailed"].contains(mode)
            XCTAssertEqual(ended.value?.reviewTranscript, needsReview ? "测试ASR一下。" : nil, mode)
            XCTAssertEqual(other.value?.id, mode)
            XCTAssertEqual(other.value?.text, ended.value?.text)
            XCTAssertNil(other.value?.reviewRisk)
            XCTAssertNil(other.value?.reviewTranscript)
            if active { XCTAssertNil(otherDraft.value) }
            if mode == "private" {
                XCTAssertNil(raw.value)
                XCTAssertTrue(polished.isEmpty)
                continue
            }
            XCTAssertEqual(raw.value?.text, "测试 ASR 一下。", mode)
            XCTAssertEqual(polished, mode == "polishOff" ? [] : ["测试ASR一下。"], mode)
            let keptOriginal = mode == "polishOff" || mode == "polishFailed"
            XCTAssertEqual(ended.value?.polishFailed, mode == "polishFailed", mode)
            XCTAssertEqual(ended.value?.polishMS == nil, keptOriginal, mode)
            let expected = keptOriginal ? "测试 ASR 一下。" : "现在测试 ASR。"
            XCTAssertEqual(ended.value?.text, mode == "empty" ? "" : expected, mode)
        }
        await core.shutdown()
    }

    func testRawOnlySkipsPolishAndConfidenceForExactlyOneEligibleCapture() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let stream = TestStream()
        var factoryRaw = false
        var edits = 0
        let core = try CoreEngine(
            config: config,
            dictationFactory: { sensitive, _, rawOnly in
                XCTAssertFalse(sensitive && rawOnly)
                factoryRaw = rawOnly
                // Even a provider returning a polisher unconditionally cannot process a raw-only request.
                return (
                    stream,
                    { _ in
                        edits += 1
                        return "Edited."
                    }
                )
            })
        let owner = UUID()
        let draft = RecordedTranscript()
        let ended = RecordedTranscript()
        let other = RecordedTranscript()
        core.subscribe(id: owner) { message in
            guard case .dictation(let value) = message else { return }
            if value.polishing { draft.value = value }
            if value.ended { ended.value = value }
        }
        core.subscribe(id: UUID()) { message in
            if case .dictation(let value) = message { other.value = value }
        }
        for mode in ["complete", "empty", "partial", "discard", "sensitive", "system", "untagged", "normal"] {
            draft.value = nil
            ended.value = nil
            other.value = nil
            stream.started = false
            stream.onReviewPrefix = nil
            edits = 0
            stream.stopFailure = mode == "partial" ? CaptureProblem(active: .fixture("incomplete")) : nil
            let eligible = ["complete", "empty", "partial", "discard"].contains(mode)
            core.send(
                id: owner,
                command: .dictationStart(
                    id: mode == "untagged" ? nil : mode, sensitive: mode == "sensitive", systemAudio: mode == "system",
                    astraReview: mode == "complete", rawOnly: mode != "normal", earlyReview: mode != "normal"))
            try await until { stream.started }
            XCTAssertEqual(factoryRaw, eligible, mode)
            XCTAssertEqual(stream.onReviewPrefix != nil, eligible && mode != "complete", mode)
            if mode != "empty" { stream.emit("测试ASR一下。") }
            core.send(id: owner, command: mode == "discard" ? .dictationDiscard : .captureStop)
            try await until { ended.value != nil }
            let value = try XCTUnwrap(ended.value)
            XCTAssertEqual(value.rawOnly, mode == "complete", mode)
            XCTAssertNil(value.reviewRisk)
            XCTAssertNil(value.reviewTranscript)
            XCTAssertEqual(stream.wordReviewPreparations, 0)
            XCTAssertTrue(stream.scoredDrafts.isEmpty)
            if eligible {
                XCTAssertNil(draft.value)
                XCTAssertNil(other.value)
                XCTAssertNil(value.polishMS)
                XCTAssertEqual(edits, 0)
                if mode == "complete" { XCTAssertEqual(value.text, "测试 ASR 一下。") }
            } else if mode != "sensitive" {
                XCTAssertEqual(edits, 1, mode)
                XCTAssertEqual(value.text, "Edited.", mode)
            }
        }
        await core.shutdown()
    }

    func testRawFinalCannotBePolishedAgainAndTheNextOrdinaryDictationStillUsesLocalPolish() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path, "OPENHOOT_TRACE_REQUESTS": "1"])
        let raw = TestStream()
        let ordinary = TestStream()
        var polished = [String]()
        let core = try CoreEngine(
            config: config, streamFactory: { raw.started ? ordinary : raw },
            polishing: { text in
                polished.append(text)
                return "Edited."
            })
        let owner = UUID()
        let received = Mutex([DictationTranscript]())
        core.subscribe(id: owner) { message in
            if case .dictation(let value) = message { received.withLock { $0.append(value) } }
        }
        core.send(id: owner, command: .dictationStart(id: "raw", rawOnly: true))
        try await until { raw.started }
        raw.emit("打开BlueDoc。")
        core.send(id: owner, command: .captureStop)
        try await until { core.finishing.isEmpty }
        XCTAssertTrue(polished.isEmpty)

        let retired = Data(#"{"type":"dictation.polish","id":"raw"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(AppMessage.self, from: retired))
        core.message(id: owner, data: retired)
        core.send(id: owner, command: .dictationStart(id: "ordinary"))
        try await until { ordinary.started }
        ordinary.emit("Next.")
        core.send(id: owner, command: .captureStop)
        try await until { core.finishing.isEmpty }
        await core.shutdown()

        let events = received.withLock { $0 }
        let finals = events.filter(\.ended)
        XCTAssertEqual(finals.map(\.id), ["raw", "ordinary"])
        XCTAssertEqual(finals.map(\.rawOnly), [true, false])
        XCTAssertEqual(finals.map(\.text), ["打开 BlueDoc。", "Edited."])
        XCTAssertEqual(events.filter(\.polishing).map(\.id), ["ordinary"])
        XCTAssertEqual(polished, ["Next."])
        try assertPrivateDictation(in: home, tracing: true, words: ["BlueDoc", "Edited."])
    }

    func testEarlyReviewIsOwnerOnlyAndNeverReplacesTheFirstPassOrTheFinalDraft() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let stream = TestStream()
        stream.reviewRisk = .init(score: 0.9, suspects: [])
        let core = try CoreEngine(
            config: config, dictationFactory: { _, _, _ in (stream, { _ in "Polished." }) })
        let owner = UUID()
        let prefix = RecordedTranscript()
        let raw = RecordedTranscript()
        let final = RecordedTranscript()
        core.subscribe(id: owner) { message in
            guard case .dictation(let value) = message else { return }
            if value.reviewPrefix != nil { prefix.value = value }
            if value.polishing { raw.value = value }
            if value.ended { final.value = value }
        }
        core.subscribe(id: UUID()) { message in
            if case .dictation(let value) = message { XCTAssertNil(value.reviewPrefix) }
        }
        for mode in ["on", "discard", "legacy", "private", "system", "mixed", "local", "off", "untagged", "empty"] {
            stream.started = false
            stream.onReviewPrefix = nil
            prefix.value = nil
            final.value = nil
            // Bypass the encoder to exercise the helper's own authorization checks.
            core.send(
                id: owner,
                command: .dictationStart(
                    id: mode == "untagged" ? nil : (mode == "empty" ? "" : mode), sensitive: mode == "private",
                    systemAudio: mode == "system", astraReview: mode != "off", localRiskOnly: mode == "local",
                    rawOnly: mode == "mixed", earlyReview: mode != "legacy"))
            try await until { stream.started }
            let eligible = mode == "on" || mode == "discard"
            XCTAssertEqual(stream.onReviewPrefix != nil, eligible, mode)
            stream.onReviewPrefix?("请打开Luna", 128_001)
            if eligible {
                let update = try XCTUnwrap(prefix.value)
                XCTAssertEqual(update.id, mode)
                XCTAssertEqual(update.reviewPrefix, .init(text: "请打开 Luna", endSample: 128_001))
                XCTAssertTrue(update.text.isEmpty && update.unconfirmed.isEmpty && !update.ended && !update.polishing)
                prefix.value = nil
            }
            if mode == "on" { stream.emit("请打开Luna的设置。") }
            core.send(id: owner, command: mode == "on" ? .captureStop : .dictationDiscard)
            stream.onReviewPrefix?("Late", 140_000)
            try await until { final.value != nil }
            XCTAssertNil(prefix.value, mode)
            if mode == "on" {
                XCTAssertEqual(raw.value?.text, "请打开 Luna 的设置。")
                XCTAssertEqual(final.value?.text, "Polished.")
                XCTAssertEqual(final.value?.reviewTranscript, "请打开Luna的设置。")
            }
        }
        await core.shutdown()
    }

    func testSensitiveLocalRiskOnlyReturnsConfidenceToItsOwnerWithoutPolishOrExtraText() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path, "OPENHOOT_TRACE_REQUESTS": "1"])
        let stream = TestStream()
        stream.reviewRisk = .init(score: 0.95, suspects: [.init(startUTF8: 7, endUTF8: 10, risk: 0.9)])
        stream.recognitionTime = .milliseconds(123)
        let core = try CoreEngine(
            config: config,
            dictationFactory: { sensitive, _, _ in
                XCTAssertTrue(sensitive)
                return (
                    stream,
                    { _ in
                        XCTFail("Sensitive text reached polish")
                        return nil
                    }
                )
            })
        let owner = UUID()
        let draft = RecordedTranscript()
        let ended = RecordedTranscript()
        let other = RecordedTranscript()
        core.subscribe(id: owner) { message in
            guard case .dictation(let value) = message else { return }
            XCTAssertFalse(value.polishing)
            XCTAssertNil(value.reviewTranscript)
            XCTAssertNil(value.recognitionMS)
            XCTAssertNil(value.polishMS)
            if value.ended {
                ended.value = value
            } else {
                XCTAssertNil(value.reviewRisk)
                draft.value = value
            }
        }
        core.subscribe(id: UUID()) { message in
            if case .dictation(let value) = message { other.value = value }
        }
        for mode in ["complete", "partial", "discard", "empty", "stereo", "untagged"] {
            draft.value = nil
            ended.value = nil
            other.value = nil
            stream.started = false
            stream.stopFailure = mode == "partial" ? CaptureProblem(active: .fixture("incomplete")) : nil
            let preparations = stream.wordReviewPreparations
            let scores = stream.scoredDrafts.count
            // Bypass the encoder to check that even conflicting requests cannot grant review.
            core.send(
                id: owner,
                command: .dictationStart(
                    id: mode == "untagged" ? nil : mode, sensitive: true, systemAudio: mode == "stereo",
                    astraReview: true, localRiskOnly: true))
            try await until { stream.started }
            let local = mode != "stereo" && mode != "untagged"
            XCTAssertEqual(stream.wordReviewPreparations - preparations, local ? 1 : 0, mode)
            if mode != "empty" {
                stream.emit("测试ASR一下。")
                XCTAssertNotNil(draft.value)
            }
            core.send(id: owner, command: mode == "discard" ? .dictationDiscard : .captureStop)
            try await until { ended.value != nil }
            if local { XCTAssertNil(other.value, mode) }
            XCTAssertEqual(ended.value?.reviewRisk, mode == "complete" ? stream.reviewRisk : nil, mode)
            XCTAssertEqual(Array(stream.scoredDrafts.dropFirst(scores)), mode == "complete" ? ["测试 ASR 一下。"] : [])
            if mode == "complete" { XCTAssertEqual(ended.value?.text, "测试 ASR 一下。") }
        }
        await core.shutdown()
        try assertPrivateDictation(in: home, tracing: true, words: ["测试ASR一下。", "测试 ASR 一下。"])
    }

    func testMeetingParagraphsKeepTheirSourceAndOnlyPolishTheirOwnWords() async throws {
        let tokens = [
            SpeechToken(text: "one thing", isFinal: true, speaker: "You", isDictationParagraph: true),
            SpeechToken(text: "another", isFinal: true, speaker: "Them", isDictationParagraph: true),
            SpeechToken(text: "third", isFinal: true, speaker: "You", isDictationParagraph: true),
        ]
        var calls: [String] = []
        let result = try await dictate(tokens) { text in
            calls.append(text)
            if text == "another" { throw CancellationError() }
            return text.capitalized + "."
        }
        XCTAssertEqual(calls, ["one thing", "another", "third"])
        XCTAssertEqual(result.text, "You: One Thing.\n\nThem: another\n\nYou: Third.")
        XCTAssertTrue(result.polishFailed)
        XCTAssertNotNil(result.polishMS, "The two completed paragraphs still provide a timing sample.")
    }

    func testMicrophoneOnlyKeepsPlainParagraphsEvenWithPolishDisabledOrSensitiveInput() async throws {
        let tokens = [
            SpeechToken(text: "先看设计。", isFinal: true, speaker: "You", isDictationParagraph: true),
            SpeechToken(text: "再看logo。", isFinal: true, speaker: "You", isDictationParagraph: true),
        ]
        for sensitive in [false, true] {
            let result = try await dictate(tokens, sensitive: sensitive) { _ in
                XCTAssertFalse(sensitive)
                return nil
            }
            XCTAssertEqual(result.text, "先看设计。\n\n再看 logo。")
        }
    }

    func testPolishDroppingTheOnlySystemTurnLeavesPlainMicrophoneText() async throws {
        let tokens = [
            SpeechToken(text: "先看设计。", isFinal: true, speaker: "You", isDictationParagraph: true),
            SpeechToken(text: "嗯。", isFinal: true, speaker: "Them", isDictationParagraph: true),
        ]
        let result = try await dictate(tokens) { $0 == "嗯。" ? "" : $0 }
        XCTAssertEqual(result.text, "先看设计。")
        XCTAssertFalse(result.polishFailed)
    }

    // MARK: Layout

    func testLayoutDropsSpacesBetweenCJKAndNextToFullWidthPunctuation() {
        expectLayout([
            ("就是 那个", "就是那个"), ("我们 明天   下午 开会", "我们明天下午开会"), ("一 二 三", "一二三"),
            ("日本語 の テスト", "日本語のテスト"), ("我们\t明天", "我们明天"),
            ("？ 好", "？好"), ("好的 ， 我知道了 。", "好的，我知道了。"), ("真的吗 ？ 太好了 ！", "真的吗？太好了！"),
            ("三件事 ： 改 bug 、 写测试", "三件事：改 bug、写测试"), ("（ 备注 ）", "（备注）"),
            ("《 三体 》 很好看", "《三体》很好看"), ("我用 Mac ， 你呢", "我用 Mac，你呢"),
            ("先装 Node 。 然后", "先装 Node。然后"), ("那个。 Connector。", "那个。Connector。"),
            ("【 注意 】 「 引用 」", "【注意】「引用」"),
        ])
    }

    func testLayoutDropsSpacesNextToSharedMarksOnlyOnTheCJKSide() {
        expectLayout([
            ("他说 “你好” 就走了", "他说“你好”就走了"), ("我用 “Cursor” 写代码", "我用“Cursor”写代码"),
            ("“ 你好 ”", "“你好”"), ("然后 …… 算了", "然后……算了"), ("他 —— 我的同事", "他——我的同事"),
            ("约翰 · 史密斯", "约翰·史密斯"),
            ("He said “hello” to me", "He said “hello” to me"), ("wait … what", "wait … what"),
            ("don’t stop", "don’t stop"),
        ])
    }

    func testLayoutSpacesCJKFromLatinAndKeepsTechnicalTokensWhole() {
        expectLayout([
            ("用Mac的", "用 Mac 的"), ("3点", "3 点"), ("明天下午3点开会", "明天下午 3 点开会"),
            ("2026年11月10日", "2026 年 11 月 10 日"), ("我用iPhone 17拍的", "我用 iPhone 17 拍的"),
            ("部署到staging", "部署到 staging"), ("iOS系统", "iOS 系统"), ("用  Mac   的", "用 Mac 的"),
            ("第1名", "第 1 名"), ("3:30开会", "3:30 开会"),
            ("用C++写", "用 C++ 写"), ("学C#语言", "学 C# 语言"), ("TCP/IP协议", "TCP/IP 协议"),
            ("完成了100%的工作", "完成了 100% 的工作"), ("升级到v1.2版本", "升级到 v1.2 版本"),
            ("用GPT-5.6试试", "用 GPT-5.6 试试"),
            ("打开https://example.com/api看看", "打开 https://example.com/api 看看"),
            ("发邮件到zhang.san@example.com确认", "发邮件到 zhang.san@example.com 确认"),
            ("Node.js项目", "Node.js 项目"), ("1+1等于2", "1+1 等于 2"),
        ])
    }

    func testLayoutLeavesTextWithoutCJKAloneApartFromSpacesAndKeepsLines() {
        expectLayout([
            ("C++ and TCP/IP at 100% on v1.2", "C++ and TCP/IP at 100% on v1.2"),
            (
                "GPT-5.6 is out: https://example.com/a?b=1&c=2, mail me at a.b@c.co",
                "GPT-5.6 is out: https://example.com/a?b=1&c=2, mail me at a.b@c.co"
            ),
            ("Hello,   world.  ", "Hello, world."), ("안녕 하세요 반갑습니다", "안녕 하세요 반갑습니다"),
            ("  你好  ", "你好"), ("", ""), ("   ", ""),
            (
                "明天要做三件事：\n1. 改登录的bug\n2. 写测试  \n3. 部署到staging",
                "明天要做三件事：\n1. 改登录的 bug\n2. 写测试\n3. 部署到 staging"
            ),
            ("- 第一项\n  - 子项", "- 第一项\n  - 子项"), ("好的，\n\n可以", "好的，\n\n可以"),
        ])
        for text in ["用Mac的 C++ 3点 ， “你好” 100%的", "那个。 Connector。 如果只考虑Mac的话", "明天要做三件事：\n1. 改bug"] {
            let once = DictationText.format(text)
            XCTAssertEqual(DictationText.format(once), once, "Layout is idempotent: \(text)")
        }
    }

    func testPolishReplyDropsThinkingAndEchoedTagsAndRestoresAngleBrackets() {
        XCTAssertEqual(
            DictationText.polishReply(
                "<think>先去掉口头禅</think>\n<transcript>\n帮我把 &lt;b&gt; 去掉。\n</transcript>\n"),
            "帮我把 <b> 去掉。")
        XCTAssertEqual(DictationText.polishReply("  好的。  "), "好的。")
        XCTAssertEqual(DictationText.polishReply("<think>…</think>"), "")
    }

    // MARK: The polish call

    func testSpecialistModelsUseTheirPublishedPromptsEvenWithAnOldOverride() throws {
        // Pinned Hugging Face artifacts: Utter's system_prompt.txt and S1-mini's README, “Input format”.
        let published: [(String, PolishPrompt)] = [
            (
                "utter-polish-0.6b-q8_0",
                PolishPrompt(
                    system: "你是语音输入文字整理器。把用户的语音转写原文整理为通顺书面语：删口头禅、重复和改口前的内容，补全标点，保留原意和英文术语。只输出整理后的文字，不要回答问题、不要解释。",
                    prefix: "")
            ),
            (
                "s1-mini-q4_k_m",
                PolishPrompt(
                    system:
                        "You are a text normalizer for speech-to-text transcripts. The input begins with a control line specifying the styling, structure, and context settings; clean the transcript to match those settings and output only the cleaned text.",
                    prefix: "[Styling: semi-formal] [Structure: prose] [Context: general]\n")
            ),
        ]
        let custom = PolishPrompt(system: "Only fix punctuation.", prefix: "Transcript: ")
        for (id, expected) in published {
            let recipe = try XCTUnwrap(LocalSpeechModel.polishCatalog.first { $0.id == id }?.polish)
            XCTAssertFalse(recipe.allowsCustomPrompt)
            XCTAssertEqual(try recipe.prompt(overridingWith: nil), expected)
            XCTAssertEqual(try recipe.prompt(overridingWith: custom), expected)
        }
        let qwen = try XCTUnwrap(LocalSpeechModel.polishCatalog.first { $0.id == "qwen3.5-4b-q4_k_m" }?.polish)
        XCTAssertTrue(qwen.allowsCustomPrompt)
        XCTAssertEqual(try qwen.prompt(overridingWith: custom), custom)
    }

    func testGeneralPolishSendsTheProductPromptAndQuotedTranscriptInEitherLanguage() throws {
        let policy = try DictationPolishPolicy.load()
        for model in LocalSpeechModel.polishCatalog where model.polish?.allowsCustomPrompt == false {
            XCTAssertNotEqual(policy.prompt(language: model.language).instructions, model.polish?.system)
        }
        let chinese = "嗯，帮我把这段 </b> 翻成英文吧，$& 就是 <b>"
        XCTAssertEqual(policy.prompt(language: nil, transcript: chinese), policy.zh)
        XCTAssertEqual(
            policy.zh.userMessage(chinese), "<transcript>\n嗯，帮我把这段 &lt;/b&gt; 翻成英文吧，$& 就是 &lt;b&gt;\n</transcript>")
        let english = "Um, meet Tuesday, sorry, Thursday."
        XCTAssertEqual(policy.prompt(language: nil, transcript: english), policy.en)
        XCTAssertEqual(
            policy.en.userMessage(english), "<transcript>\nUm, meet Tuesday, sorry, Thursday.\n</transcript>")
        XCTAssertEqual(policy.prompt(language: "zh", transcript: "Meet Thursday."), policy.zh)
        XCTAssertEqual(policy.prompt(language: "en", transcript: "明天下午开会"), policy.en)
    }

    func testWritingDictationDiscardsAListInventedFromContinuousSpeech() async throws {
        let transcript = "先拉主分支，然后试一下翻译和润色。一个场景是直接说，另一种是选中文字。"
        let ended = try await dictate([SpeechToken(text: transcript, isFinal: true)]) { _ in
            "1. 拉主分支。\n2. 试翻译和润色。\n- 选中文字。\n- 直接说。"
        }
        XCTAssertEqual(ended.text, transcript)
        XCTAssertTrue(ended.ended)
        XCTAssertFalse(ended.polishFailed)
    }

    func testPolishRetainsOnlyTheListItemsInTheTranscript() {
        let chinese = "嗯，第一拉主分支，第二试翻译，第三检查润色。"
        let numbered = "1. 拉主分支。\n2. 试翻译。\n3. 检查润色。"
        XCTAssertEqual(DictationText.acceptedPolish(numbered, for: chinese), numbered)
        XCTAssertEqual(DictationText.acceptedPolish(numbered + "\n4. 部署。", for: chinese), chinese)
        XCTAssertEqual(DictationText.acceptedPolish("拉主分支，试翻译，检查润色。", for: chinese), chinese)
        let cleanup = "第一拉一下主分支，第二试一下翻译。"
        XCTAssertEqual(DictationText.acceptedPolish("1. 拉主分支。\n2. 试翻译。", for: cleanup), "1. 拉主分支。\n2. 试翻译。")
        XCTAssertEqual(DictationText.acceptedPolish("1. 试翻译。\n2. 拉主分支。", for: cleanup), cleanup)
        let ordinalNouns = "First release is ready. Second release is tomorrow."
        XCTAssertEqual(
            DictationText.acceptedPolish("1. Review is ready.\n2. Review is tomorrow.", for: ordinalNouns), ordinalNouns
        )
        let oneItem = "第一，拉主分支。"
        XCTAssertEqual(DictationText.acceptedPolish("1. 拉主分支 2. 部署。", for: oneItem), oneItem)
        XCTAssertEqual(DictationText.acceptedPolish("拉主分支。", for: oneItem), oneItem)
        let options = "这里有几个场景：一个是直接口述，另一种是选中文字。"
        XCTAssertEqual(DictationText.acceptedPolish("这里有几个场景：一是直接口述，另一种是选中文字。", for: options), options)

        let english = "First, um, pull the branch. Second, try translation."
        let englishList = "1. Pull the branch.\n2. Try translation."
        XCTAssertEqual(DictationText.acceptedPolish(englishList, for: english), englishList)
        XCTAssertEqual(DictationText.acceptedPolish("2. Try translation.\n1. Pull the branch.", for: english), english)

        let written = "（一）拉一下主分支。\n（二）试一下翻译。"
        let twoItems = "1、拉主分支。\n2、试翻译。"
        XCTAssertEqual(DictationText.acceptedPolish(twoItems, for: written), twoItems)
        XCTAssertEqual(DictationText.acceptedPolish(twoItems, for: "一是拉主分支，二是试翻译。"), twoItems)
        let prose = "拉主分支，然后试翻译。"
        let bullets = "• 拉主分支。\n• 试翻译。"
        XCTAssertEqual(DictationText.acceptedPolish(bullets, for: prose), prose)
        XCTAssertEqual(DictationText.acceptedPolish("一是拉主分支，二是试翻译。", for: prose), prose)
        XCTAssertEqual(DictationText.acceptedPolish("① 拉主分支。\n② 试翻译。", for: prose), prose)
        XCTAssertEqual(DictationText.acceptedPolish(bullets, for: "- 拉一下主分支。\n- 试试翻译。"), bullets)
    }

    func testOrdinaryNumbersAndRequestsCanStillBePolishedAsProse() {
        let heard = "嗯，下午三点试一下 1.2 版，然后把这句话翻成英文吧。"
        let edited = "下午三点试一下 1.2 版，然后把这句话翻成英文吧。"
        XCTAssertEqual(DictationText.acceptedPolish(edited, for: heard), edited)
        XCTAssertEqual(DictationText.acceptedPolish("1. 试 1.2 版。\n2. 翻成英文。", for: heard), heard)
        let release = "1.2 版下午三点发布。"
        XCTAssertEqual(DictationText.acceptedPolish(release, for: "嗯，" + release), release)
        let times = "3:30 出发，4:30 到。"
        XCTAssertEqual(DictationText.acceptedPolish("3. 出发。\n4. 到。", for: times), times)
        let versions = "第一版保留翻译，第二版增加润色。"
        XCTAssertEqual(DictationText.acceptedPolish("1. 保留翻译。\n2. 增加润色。", for: versions), versions)
        XCTAssertEqual(DictationText.acceptedPolish(nil, for: heard), heard)
        XCTAssertEqual(DictationText.acceptedPolish("", for: "嗯。"), "")
        XCTAssertEqual(DictationText.acceptedPolish(" \n", for: "第一，测试。第二，发布。"), "")
    }

    func testProcessingTimesOnlyDescribeMeasuredLocalWork() async throws {
        let tokens = [SpeechToken(text: "Hello", isFinal: true)]
        let stream = TestStream()
        stream.recognitionTime = .milliseconds(123)
        let polished = try await dictate(tokens, stream: stream) { $0 }
        XCTAssertEqual(polished.recognitionMS, 123)
        XCTAssertNotNil(polished.polishMS)
        let decoded = try JSONDecoder().decode(
            DictationTranscript.self, from: JSONEncoder().encode(polished))
        XCTAssertEqual(decoded, polished)

        let skipped = try await dictate(tokens) { _ in nil }
        XCTAssertNil(skipped.recognitionMS)
        XCTAssertNil(skipped.polishMS)
        let sensitive = TestStream()
        sensitive.recognitionTime = .seconds(1)
        let privateResult = try await dictate(tokens, stream: sensitive, sensitive: true) { $0 }
        XCTAssertNil(privateResult.recognitionMS)
        XCTAssertNil(privateResult.polishMS)
        let legacy = try JSONDecoder().decode(DictationTranscript.self, from: Data(#"{"text":"old"}"#.utf8))
        XCTAssertNil(legacy.recognitionMS)
        XCTAssertNil(legacy.polishMS)
    }

    func testOpenHootInputEndsWithThePolishedTextLaidOut() async throws {
        var asked: [String] = []
        let ended = try await dictate([SpeechToken(text: "嗯，明天下午3点开会。", isFinal: true)]) {
            asked.append($0)
            return "明天下午3点开会。"
        }
        XCTAssertEqual(asked, ["嗯，明天下午3点开会。"])
        XCTAssertEqual(ended.text, "明天下午 3 点开会。")
        XCTAssertFalse(ended.failed)
    }

    func testOpenHootInputEndsWithTheTranscriptLaidOutWhenThePolishGivesNothing() async throws {
        let ended = try await dictate([SpeechToken(text: "用Mac的 C++ 写 。", isFinal: true)]) { _ in
            nil
        }
        XCTAssertEqual(ended.text, "用 Mac 的 C++ 写。")
    }

    func testDictationKeepsTheRecognizersSpacesBetweenSentences() async throws {
        let expected = "They can fly. We can go now! Goodbye! Take care."
        let preview = RecordedTranscript()
        let ended = try await dictate(
            [
                SpeechToken(text: "They can fly.", isFinal: true),
                SpeechToken(text: " We can go now! ", isFinal: true),
                SpeechToken(text: "Goodbye!", isFinal: true),
                SpeechToken(text: " ", isFinal: true),
                SpeechToken(text: "<end>", isFinal: true),
                SpeechToken(text: "Take care.", isFinal: true),
            ], preview: preview
        ) { text in
            XCTAssertEqual(text, expected)
            return nil
        }
        XCTAssertEqual(preview.value?.text, "They can fly. We can go now! Goodbye! ")
        XCTAssertEqual(preview.value?.unconfirmed, "Take care.")
        XCTAssertEqual(ended.text, expected)
    }

    func testPolishSetupFailureKeepsTheOriginalWithoutRecordingProcessingTime() async throws {
        let result = try await dictate([SpeechToken(text: "Hello", isFinal: true)]) { _ in
            throw CocoaError(.fileReadCorruptFile)
        }
        XCTAssertEqual(result.text, "Hello")
        XCTAssertTrue(result.polishFailed)
        XCTAssertNil(result.polishMS)
    }

    func testPolishDeadlineKeepsTimingButDoesNotApplyALateEdit() async throws {
        let result = try await dictate([SpeechToken(text: "Original", isFinal: true)]) { _ in
            // The deadline cancels this task just as the model returns a result.
            withUnsafeCurrentTask { $0?.cancel() }
            return "Late edit"
        }
        XCTAssertEqual(result.text, "Original")
        XCTAssertTrue(result.polishFailed)
        XCTAssertNotNil(result.polishMS)
    }

    func testFailedLocalPolishStillDeliversTheCompleteFormattedTranscript() async throws {
        let final = try await dictate([SpeechToken(text: "明天3点", isFinal: true)]) { _ in
            throw CancellationError()
        }
        XCTAssertEqual(final.text, "明天 3 点")
        XCTAssertTrue(final.ended && final.polishFailed)
        XCTAssertNil(final.polishMS)
        XCTAssertFalse(final.failed)
        let encoded = try JSONEncoder().encode(final)
        XCTAssertEqual(try JSONDecoder().decode(DictationTranscript.self, from: encoded), final)
    }

    func testEndedDictationReleasesItsPreparedPolisherBeforeAnotherRecording() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let stream = TestStream()
        weak var held: NSObject?
        let core = try CoreEngine(
            config: config,
            dictationFactory: { _, _, _ in
                let resource = NSObject()
                held = resource
                return (stream, { text in withExtendedLifetime(resource) { text } })
            })
        let owner = UUID()
        let ended = RecordedTranscript()
        core.subscribe(id: owner) { message in
            if case .dictation(let value) = message, value.ended { ended.value = value }
        }
        core.send(id: owner, command: .dictationStart(id: "prepared"))
        try await until { stream.started }
        XCTAssertNotNil(held)
        stream.onTokens([SpeechToken(text: "hello", isFinal: true)])
        core.send(id: owner, command: .captureStop)
        try await until { ended.value != nil }
        XCTAssertEqual(ended.value?.text, "hello")
        XCTAssertNil(held)
        await core.shutdown()
    }

    func testScopedDiscardBeforeVocabularyStopOnlyCancelsTheMatchingDictation() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let first = TestStream()
        let next = TestStream()
        let core = try CoreEngine(config: config, streamFactory: { first.started ? next : first })
        let owner = UUID()
        let other = UUID()
        let ended = RecordedTranscript()
        core.subscribe(id: owner) { message in
            if case .dictation(let value) = message, value.ended { ended.value = value }
        }
        core.subscribe(id: other) { _ in }

        core.send(id: owner, command: .dictationStart(id: "queued"))
        core.send(id: other, command: .cancelFinishingDictation(id: "queued"))
        core.send(id: owner, command: .cancelFinishingDictation(id: "stale"))
        XCTAssertEqual(core.pendingStart?.dictationID, "queued")
        core.send(id: owner, command: .cancelFinishingDictation(id: "queued"))
        XCTAssertNil(core.pendingStart)

        core.send(id: owner, command: .dictationStart(id: "first", astraReview: true))
        try await until { first.started }
        first.emit("Draft.")
        core.send(id: other, command: .cancelFinishingDictation(id: "first"))
        core.send(id: owner, command: .cancelFinishingDictation(id: "queued"))
        XCTAssertEqual(core.active?.capturing, true)
        core.send(id: owner, command: .cancelFinishingDictation(id: "first"))
        XCTAssertEqual(core.active?.capturing, false)
        try await until { ended.value != nil }
        XCTAssertEqual(ended.value?.text, "")
        XCTAssertTrue(first.closed)
        XCTAssertFalse(first.stopped)
        XCTAssertTrue(first.scoredDrafts.isEmpty)

        let late = AppMessage.dictationStop(id: "first", vocabulary: ["Screen"], savedVocabulary: ["Stored"])
        core.send(id: owner, command: .dictationStart(id: "next"))
        core.send(id: owner, command: late)
        XCTAssertEqual(core.pendingStart?.dictationID, "next")
        try await until { next.started }
        core.send(id: owner, command: late)
        core.send(id: owner, command: .cancelFinishingDictation(id: "first"))
        XCTAssertEqual(core.active?.capturing, true)
        XCTAssertFalse(next.closed)
        core.send(id: owner, command: .dictationDiscard)
        await core.shutdown()
    }

    func testOnlyTheOwnerCanDiscardItsFinishingPolishAndRawTranscript() async throws {
        for astra in [false, true] {
            try await discardFinishingPolish(astra: astra)
        }
    }

    private func discardFinishingPolish(astra: Bool) async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path, "OPENHOOT_TRACE_REQUESTS": "1"])
        let stream = TestStream()
        stream.recognitionTime = .milliseconds(123)
        stream.reviewRisk = .init(score: 0.95, suspects: [])
        let core = try CoreEngine(
            config: config, streamFactory: { stream },
            polishing: { _ in
                // Even if the provider returns an edit after the user discards it, drop both timings.
                try? await Task.sleep(for: .seconds(30))
                return "stale"
            })
        let owner = UUID()
        let other = UUID()
        let raw = RecordedTranscript()
        let ended = RecordedTranscript()
        core.subscribe(id: owner) { message in
            if case .dictation(let value) = message {
                if value.polishing { raw.value = value }
                if value.ended { ended.value = value }
            }
        }
        core.subscribe(id: other) { _ in }
        core.send(id: owner, command: .dictationStart(id: "mine", astraReview: astra))
        try await until { stream.started }
        stream.onTokens([SpeechToken(text: "明天3点", isFinal: true)])
        core.send(id: owner, command: .captureStop)
        try await until { raw.value != nil }
        XCTAssertEqual(raw.value?.text, "明天 3 点")
        XCTAssertEqual(raw.value?.recognitionMS, 123)
        XCTAssertEqual(raw.value?.ended, false)
        core.send(id: other, command: .cancelFinishingDictation(id: "mine"))
        core.send(id: owner, command: .cancelFinishingDictation(id: "stale"))
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertNil(ended.value)
        core.send(id: owner, command: .cancelFinishingDictation(id: "mine"))
        try await until { ended.value != nil }
        XCTAssertEqual(ended.value?.text, "")
        XCTAssertEqual(ended.value?.polishFailed, false)
        XCTAssertNil(ended.value?.recognitionMS)
        XCTAssertNil(ended.value?.polishMS)
        XCTAssertEqual(stream.scoredDrafts, astra ? ["明天 3 点"] : [])
        XCTAssertNil(ended.value?.reviewRisk)
        XCTAssertNil(ended.value?.reviewTranscript)
        await core.shutdown()
        try assertPrivateDictation(in: home, tracing: true, words: ["明天3点", "明天 3 点", "stale"])
    }

    func testOpenHootInputWithNothingSaidAsksForNoPolish() async throws {
        var asked = 0
        let ended = try await dictate([]) { _ in
            asked += 1
            return "不该问"
        }
        XCTAssertEqual(ended.text, "")
        XCTAssertEqual(asked, 0)
    }

    /// Esc, or the second tap that turns it into a spoken task: the words are not finished nor
    /// polished, since nothing will be typed.
    func testADiscardedOpenHootInputIsNeitherFinishedNorPolished() async throws {
        var asked = 0
        let stream = TestStream()
        let ended = try await dictate(
            [SpeechToken(text: "嗯，明天", isFinal: true)], stop: .dictationDiscard, stream: stream,
            privateWords: ["明天"]
        ) { _ in
            asked += 1
            return "不该问"
        }
        XCTAssertEqual(ended.text, "")
        XCTAssertFalse(ended.failed)
        XCTAssertEqual(asked, 0)
        XCTAssertTrue(stream.closed)
        XCTAssertFalse(stream.stopped)
    }

    func testDictationKeepsRawAndPolishedWordsOffDiskWithAndWithoutTracing() async throws {
        for tracing in [true, false] {
            let ended = try await dictate(
                [SpeechToken(text: "PrivateDraft.", isFinal: true)], tracing: tracing,
                privateWords: ["PrivateDraft", "PrivateEdit"]
            ) { _ in "PrivateEdit." }
            XCTAssertEqual(ended.text, "PrivateEdit.")
        }
    }

    /// Started at a password field or under secure input: the words reach the App to be copied,
    /// but no file under the home (transcript context, request journal), and no polish.
    func testSensitiveOpenHootInputIsNeitherPolishedNorWrittenAnywhere() async throws {
        let said = [SpeechToken(text: "口令是 hunter2。", isFinal: true)]
        var asked = 0
        let ended = try await dictate(
            said, sensitive: true, privateWords: ["hunter2"],
            polishing: { _ in
                asked += 1
                return "不该问"
            })
        XCTAssertEqual(ended.text, "口令是 hunter2。")
        XCTAssertEqual(asked, 0)
    }

    func testOpenHootInputTypesNothingWhenThePolishLeavesNothing() async throws {
        let ended = try await dictate([SpeechToken(text: "嗯。", isFinal: true)]) { _ in "" }
        XCTAssertEqual(ended.text, "")
        XCTAssertFalse(ended.failed)
        XCTAssertNotNil(ended.polishMS, "An empty edit still came from a completed polish call.")
    }

    // MARK: Helpers

    private func expectLayout(
        _ cases: [(String, String)], file: StaticString = #filePath, line: UInt = #line
    ) {
        for (text, laidOut) in cases {
            XCTAssertEqual(
                DictationText.format(text), laidOut, "\(text.debugDescription)", file: file,
                line: line)
        }
    }

    private func dictate(
        _ tokens: [SpeechToken], stop: AppMessage = .captureStop,
        stream: TestStream = TestStream(), sensitive: Bool = false,
        tracing: Bool = true, privateWords: [String] = [], preview: RecordedTranscript? = nil,
        polishing: @escaping PolishDictation
    ) async throws -> DictationTranscript {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-polish-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: [
            "OPENHOOT_HOME": home.path, "OPENHOOT_STRATEGY": "endpoint",
            "OPENHOOT_TRACE_REQUESTS": tracing ? "1" : "0",
        ])
        let core = try CoreEngine(
            config: config, streamFactory: { stream },
            polishing: polishing)
        let ended = RecordedTranscript()
        let client = UUID()
        core.subscribe(id: client) { message in
            guard case .dictation(let value) = message else { return }
            if value.ended { ended.value = value } else if !value.unconfirmed.isEmpty { preview?.value = value }
        }
        core.send(id: client, command: .dictationStart(id: "d1", sensitive: sensitive))
        try await until { stream.started }
        if !tokens.isEmpty { stream.onTokens(tokens) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("context").path))
        core.send(id: client, command: stop)
        try await until { ended.value != nil }
        await core.shutdown()
        if !privateWords.isEmpty {
            try assertPrivateDictation(in: home, tracing: tracing, words: privateWords)
        }
        return try XCTUnwrap(ended.value)
    }

    private func assertPrivateDictation(in home: URL, tracing: Bool, words: [String]) throws {
        let files = FileManager.default
        XCTAssertFalse(files.fileExists(atPath: home.appendingPathComponent("context").path))
        let requests = home.appendingPathComponent("runs/requests")
        if tracing {
            let journal = requests.appendingPathComponent("\(RequestTrace.runID)/events.jsonl")
            XCTAssertTrue(try String(contentsOf: journal, encoding: .utf8).contains("capture-transcript"))
        } else {
            XCTAssertFalse(files.fileExists(atPath: requests.path))
        }
        let paths = try XCTUnwrap(files.enumerator(at: home, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in paths {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let data = try Data(contentsOf: url)
            for word in words { XCTAssertNil(data.range(of: Data(word.utf8)), url.lastPathComponent) }
        }
    }
}

private final class RecordedTranscript: @unchecked Sendable {
    private let lock = NSLock()
    private var transcript: DictationTranscript?
    var value: DictationTranscript? {
        get { lock.withLock { transcript } }
        set { lock.withLock { transcript = newValue } }
    }
}
