import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootKit
@testable import OpenHootLocalSpeech

final class EnglishTermReviewTests: XCTestCase {
    private func estimate(
        _ word: String, risk: Double, prefix: String = "打开 ", suffix: String = "。",
        score: Double = 0.42
    ) throws -> DictationRisk {
        let text = prefix + word + suffix
        let start = prefix.utf8.count
        let window = LocalRecognitionRisk(
            text: text, score: score,
            positions: [.init(bytes: start..<(start + word.utf8.count), risk: risk)])
        return try XCTUnwrap(DictationRisk(windows: [window], delivered: text))
    }

    func testSupplementPreservesScoreAndOnlyMarksNewDecisions() throws {
        let extra = try estimate("Zelvox", risk: 0.30)
        XCTAssertEqual(extra.score, 0.42)
        XCTAssertEqual(extra.englishTermReview, true)
        XCTAssertTrue(extra.shouldReview)
        let original = try estimate("Zelvox", risk: 0.40, score: 0.6391434499231643)
        XCTAssertNil(original.englishTermReview)
        XCTAssertTrue(original.shouldReview)
        XCTAssertTrue(try estimate("XZ", risk: 0.30).shouldReview)
        XCTAssertFalse(try estimate("Zelvox", risk: 0.30.nextDown).shouldReview)
        XCTAssertFalse(try estimate("is", risk: 0.60).shouldReview)
    }

    func testPhraseRequiresAnAdjacentEnglishWordInMixedSpeech() throws {
        XCTAssertTrue(try estimate("Cove", risk: 0.20, suffix: " Tools。").shouldReview)
        XCTAssertTrue(try estimate("Tools", risk: 0.20, prefix: "打开 Cove ").shouldReview)
        XCTAssertFalse(try estimate("Cove", risk: 0.20.nextDown, suffix: " Tools。").shouldReview)
        XCTAssertFalse(try estimate("Cove", risk: 0.20, suffix: "，Tools。").shouldReview)
        XCTAssertFalse(try estimate("Cove", risk: 0.20, suffix: "\n\nTools。").shouldReview)
        XCTAssertFalse(try estimate("Cove", risk: 0.55, prefix: "Open ", suffix: " Tools.").shouldReview)
        XCTAssertFalse(try estimate("打开", risk: 0.55, prefix: "", suffix: " Cove Tools。").shouldReview)
    }

    func testSupplementRequiresMappedEvidenceAndLegacyMessagesRemainCompatible() throws {
        let window = LocalRecognitionRisk(
            text: "试试Zelvox", score: 0.42, positions: [.init(bytes: 6..<12, risk: 0.38)])
        let mapped = try XCTUnwrap(DictationRisk(windows: [window], delivered: "试试 Zelvox"))
        XCTAssertTrue(mapped.shouldReview)
        XCTAssertEqual(mapped.suspects.first?.startUTF8, 7)
        let mismatch = try XCTUnwrap(DictationRisk(windows: [window], delivered: "试试 Zelvix"))
        XCTAssertFalse(mismatch.shouldReview)
        XCTAssertNil(mismatch.englishTermReview)
        let legacy = Data(#"{"score":0.42,"suspects":[{"startUTF8":7,"endUTF8":13,"risk":0.38}]}"#.utf8)
        let decoded = try JSONDecoder().decode(DictationRisk.self, from: legacy)
        XCTAssertNil(decoded.englishTermReview)
        XCTAssertFalse(decoded.shouldReview)
        XCTAssertEqual(try JSONDecoder().decode(DictationRisk.self, from: JSONEncoder().encode(mapped)), mapped)
        XCTAssertFalse(DictationRisk(score: 0.4, suspects: [], englishTermReview: true).shouldReview)
        XCTAssertFalse(DictationRisk(score: .nan, suspects: mapped.suspects, englishTermReview: true).shouldReview)
    }

    func testReviewChecksTheWholeDraftBeforeLimitingTheDisplayedPositions() throws {
        let repeated = LocalRecognitionRisk(
            text: String(repeating: "说", count: 12), score: 0.24, positions: [.init(bytes: 0..<3, risk: 0.5)])
        let windows = Array(repeating: repeated, count: 2050)
        let term = LocalRecognitionRisk(
            text: " Zelvox。", score: 0.35, positions: [.init(bytes: 1..<7, risk: 0.30)])
        let draft = windows.map(\.text).joined()
        XCTAssertGreaterThan(draft.utf8.count, 65_536)
        let risk = try XCTUnwrap(DictationRisk(windows: windows + [term], delivered: draft + term.text))
        XCTAssertEqual(risk.score, 0.35)
        XCTAssertTrue(risk.shouldReview)
        XCTAssertEqual(risk.englishTermReview, true)
        XCTAssertNil(risk.localWindowEvidence)
        XCTAssertEqual(risk.suspects.map(\.risk), [0.5, 0.5, 0.5])
        XCTAssertLessThan(try JSONEncoder().encode(risk).count, 512)
        let final = LocalRecognitionRisk(text: "结束。", score: 0.95, positions: [])
        let high = try XCTUnwrap(DictationRisk(windows: windows + [final], delivered: draft + final.text))
        XCTAssertEqual(high.score, 0.95)
        XCTAssertTrue(high.shouldReview)
        XCTAssertNil(high.englishTermReview)
    }

    func testOverlapChecksNativeTermEvidenceWithoutInventingMergedLocations() throws {
        let first = LocalRecognitionRisk(text: "打开 Cove", score: 0.12, positions: [])
        let draft = "打开 Cove Tools。"
        func estimate(bytes: Range<Int>, score: Double = 0.35) throws -> DictationRisk {
            let next = LocalRecognitionRisk(
                text: "Cove Tools。", score: score, positions: [.init(bytes: bytes, risk: 0.20)])
            return try XCTUnwrap(DictationRisk(windows: [first, next], delivered: draft))
        }
        let term = try estimate(bytes: 5..<10)
        XCTAssertTrue(term.shouldReview)
        XCTAssertEqual(term.englishTermReview, true)
        XCTAssertEqual(term.localWindowEvidence, true)
        XCTAssertTrue(term.suspects.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(DictationRisk.self, from: JSONEncoder().encode(term)), term)
        let invalid = try estimate(bytes: 5..<12)
        XCTAssertFalse(invalid.shouldReview)
        XCTAssertNil(invalid.localWindowEvidence)
        let high = try estimate(bytes: 5..<12, score: 0.98)
        XCTAssertTrue(high.shouldReview)
        XCTAssertTrue(high.suspects.isEmpty)
        XCTAssertNil(high.localWindowEvidence)
        XCTAssertFalse(DictationRisk(score: 0.2, suspects: [], localWindowEvidence: true).shouldReview)
    }
}
