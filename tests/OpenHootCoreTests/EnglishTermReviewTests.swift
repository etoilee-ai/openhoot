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
}
