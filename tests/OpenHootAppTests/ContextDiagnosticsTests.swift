import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct ContextDiagnosticsTests {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let queue = DispatchQueue(label: "OpenHoot.ContextDiagnosticsTests")
    private var file: URL { home.appendingPathComponent("openhoot-input/context-terms.json") }

    private func rows() throws -> [[String: Any]] {
        queue.sync {}
        let data = try Data(contentsOf: file)
        return try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func cleanUp() {
        queue.sync {}
        try? FileManager.default.removeItem(at: home)
    }

    @Test func onlyDeliveredTracesPublishAndOldCallbacksCannotOverwriteAnotherRecording() throws {
        defer { cleanUp() }
        let journal = ContextDiagnostics(home: home, queue: queue)
        let unpublished = ContextTrace()
        unpublished.firstPass(["NeverDelivered"])
        unpublished.status("interrupted")
        queue.sync {}
        #expect(!FileManager.default.fileExists(atPath: file.path))

        let captures = (0...20).map { _ in ContextTrace() }
        for trace in captures { journal.delivered(trace) }
        journal.delivered(captures[20])
        captures[20].status("checking")
        captures[1].status("applied")
        captures[0].status("expired")
        unpublished.status("stale")
        let entries = try rows()
        #expect(entries.count == 20)
        let ids = captures.dropFirst().reversed().map { $0.entry.id.uuidString }
        #expect(entries.compactMap { $0["id"] as? String } == ids)
        #expect(entries.first?["status"] as? String == "checking")
        #expect(entries.last?["status"] as? String == "applied")
        #expect(entries.compactMap { $0["status"] as? String } == ["checking", "applied"])
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let contents = try String(contentsOf: file, encoding: .utf8)
        #expect(!contents.contains("NeverDelivered"))
    }

    @Test func onlyVisibleTermsAreLoggedDuringParallelReview() async throws {
        defer { cleanUp() }
        let journal = ContextDiagnostics(home: home, queue: queue)
        let trace = ContextTrace()
        let names = ["Boreal", "Arvo", "Kite"]
        let dictionary = ProofreadingDictionary()
        let hidden = ["SavedOnly", "HiddenExact"]
        for word in hidden + ["Boreal"] { try dictionary.save(.init(term: word, enabled: true)) }
        let context = TemporaryDictionary(
            enabled: { true }, trace: trace,
            prepareExtraction: { trace.timing.reviewer("context", "prepare") },
            extract: { _ in
                trace.timing.reviewer("context", "turn")
                return names
            },
            read: {
                .init(lines: ["BodyMarker Boreal Arvo Kite"], frontmost: { true }, isCurrent: { true })
            })
        let driver = AstraDictationReview(
            enabled: { true },
            prepare: {
                .init(
                    request: { _, _, matches in
                        #expect(Set(matches.spellings) == Set(names + hidden))
                        #expect(Set(matches.dictionaryMatches) == ["Boreal", "HiddenExact"])
                        return .init(edits: [.init(original: "Aero", replacement: "Arvo")], returnedCount: 2)
                    }, cancel: {},
                    luna: .init(
                        request: { _, _, lines, spellings in
                            #expect(lines.isEmpty)
                            #expect(Set(spellings) == Set(names + hidden))
                            return .init(review: true, terms: ["Arvo", "SavedOnly"], rejectedEditCount: 1)
                        }, cancel: {}, enabled: { true }))
            })
        driver.begin(id: "capture") { context }
        driver.append(Data([0, 0]), id: "capture")
        await context.work?.value
        await context.extraction?.value
        trace.timing.reviewer("luna", "thread")
        trace.timing.reviewer("luna", "BodyMarker")
        driver.seal(id: "capture", dictionary: dictionary, includeSaved: true) { nearby, saved in
            #expect(Set(saved) == Set(hidden))
            trace.firstPass(nearby)
        }
        await context.verification?.value
        let raw = "RawMarker ARVO KiteDeck"
        driver.stageDraft(raw, id: "capture")
        trace.draftReady("DraftMarker Boreal Aero HiddenExact", polishMS: 73, polishFailed: false)
        queue.sync {}
        #expect(!FileManager.default.fileExists(atPath: file.path))
        journal.delivered(trace)
        let result = await driver.finish(
            id: "capture", text: "DraftMarker Boreal Aero HiddenExact", risk: .init(score: 0.99, suspects: []),
            transcript: raw, dictionary: dictionary)
        #expect(result.edits.count == 1)
        trace.editorText("EditorMarker Boreal Arvo HiddenExact")
        trace.timing.reviewer("astra", "turn")
        trace.status("applied")
        let records = try rows()
        #expect(records.count == 1)
        let row = try #require(records.first)
        let times = try #require(row["sinceStopMS"] as? [String: Int])
        #expect(times["stop"] == 0)
        let readReady = try #require(times["readReady"])
        #expect(try #require(times["context.prepare"]) <= readReady)
        #expect(try #require(times["context.turn"]) >= readReady)
        #expect(try #require(times["context.turn"]) <= 0)
        #expect(try #require(times["luna.thread"]) <= 0)
        #expect(try #require(times["delivery"]) >= 0)
        #expect(try #require(times["astra.turn"]) <= #require(times["applied"]))
        #expect(row["phase"] as? String == "ready")
        #expect(row["extraction"] as? String == "duringRecording")
        #expect(row["extracted"] as? [String] == names)
        #expect(row["firstPassHints"] as? [String] == names)
        #expect(row["verifiedLines"] as? Int == 1 && row["lunaBodyLines"] as? Int == 0)
        #expect(row["lunaHints"] as? [String] == names)
        #expect(row["lunaSelected"] as? [String] == ["Arvo"])
        #expect(row["lunaDecision"] as? String == "refer")
        #expect(row["parallel"] as? Bool == true)
        #expect(row["astraTotal"] as? Int == 5 && row["lunaTotal"] as? Int == 5)
        #expect(row["lunaProposed"] as? Int == 1 && row["lunaEditCount"] as? Int == 0)
        #expect(row["astraProposed"] as? Int == 2 && row["astraEditCount"] as? Int == 1)
        #expect(row["matchedDictionaryCount"] as? Int == 2)
        #expect(row["matchedScreenTerms"] as? [String] == ["Boreal"])
        let hints = try #require(row["astraHints"] as? [String])
        #expect(Set(hints) == Set(names))
        #expect(row["proposed"] as? Int == 2 && row["valid"] as? Int == 1)
        #expect(row["firstPassCharacters"] as? Int == raw.count)
        #expect(row["draftCharacters"] as? Int == "DraftMarker Boreal Aero HiddenExact".count)
        #expect(row["editorCharacters"] as? Int == "EditorMarker Boreal Arvo HiddenExact".count)
        #expect(row["polishMS"] as? Int == 73 && row["polishFailed"] as? Bool == false)
        #expect(row["inFirstPass"] as? [String] == ["Arvo"])
        #expect(row["inDraft"] as? [String] == ["Boreal"])
        #expect(row["inEditor"] as? [String] == ["Boreal", "Arvo"])
        #expect(row["status"] as? String == "applied")
        let contents = try String(contentsOf: file, encoding: .utf8)
        for marker in hidden + ["BodyMarker", "RawMarker", "DraftMarker", "EditorMarker", "Aero", "KiteDeck"] {
            #expect(!contents.contains(marker))
        }
    }

    @Test func disablingIndependentExtractionKeepsTheVerifiedBodyForTheQuickCheck() async throws {
        let trace = ContextTrace()
        let body = ["BlueDock notes"]
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "SavedOnly", enabled: true))
        let context = TemporaryDictionary(
            enabled: { true }, trace: trace, extractDuringRecording: false,
            prepareExtraction: { Issue.record("Unexpected context preparation") },
            cancelExtraction: { Issue.record("No context session should exist") },
            extract: { _ in
                Issue.record("Unexpected independent extraction")
                return []
            },
            read: { .init(lines: body, frontmost: { true }, isCurrent: { true }) })
        context.recordingStarted()
        await context.work?.value
        #expect(context.extraction == nil)
        var delivered = [[String]]()
        context.sealVocabulary(dictionary: dictionary, includeSaved: true) { nearby, saved in
            #expect(nearby.isEmpty)
            delivered.append(saved)
        }
        await context.verification?.value
        #expect(delivered == [["SavedOnly"]])
        #expect(context.candidates == nil)
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: "Draft", raw: "Raw", temporary: context, dictionary: dictionary,
            session: .init(
                request: { audio, _, hints in
                    #expect(audio == Data([0, 0]) && hints.spellings == ["SavedOnly"])
                    return .init(edits: [])
                }, cancel: {},
                luna: .init(
                    request: { _, _, lines, spellings in
                        #expect(lines == body && spellings == ["SavedOnly"])
                        return .init(review: false, terms: [])
                    }, cancel: {}, enabled: { true })),
            allowAudioFallback: false, enabled: { true })
        #expect(result.releasedByLuna)
        #expect(trace.entry.extraction == "disabled" && trace.entry.lunaBodyLines == 1)
        context.cancel()
    }

    @Test func unavailableReadingLeavesNoScreenHintsAndReleaseDiscardsAudioEdits() async throws {
        defer { cleanUp() }
        let journal = ContextDiagnostics(home: home, queue: queue)
        let trace = ContextTrace()
        let temporary = TemporaryDictionary(enabled: { true }, trace: trace, read: { nil })
        await temporary.work?.value
        temporary.seal()
        journal.delivered(trace)
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: "DraftMarker", raw: "RawMarker", temporary: temporary,
            session: .init(
                request: { audio, _, hints in
                    #expect(audio == Data([0, 0]) && hints.spellings.isEmpty)
                    return .init(edits: [])
                }, cancel: {},
                luna: .init(
                    request: { _, _, _, _ in .init(review: false, terms: []) }, cancel: {}, enabled: { true })),
            allowAudioFallback: true, enabled: { true })
        #expect(result.releasedByLuna)
        let row = try #require(rows().first)
        #expect(row["phase"] as? String == "unavailable")
        #expect(row["extraction"] as? String == "notStarted")
        #expect(row["extracted"] as? [String] == [])
        #expect(row["lunaDecision"] as? String == "release")
        #expect(row["parallel"] as? Bool == true && row["astraTotal"] as? Int == 0)
        #expect(row["astraHints"] as? [String] == [] && row["valid"] == nil)
    }
}
