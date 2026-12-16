import Foundation
import OpenHootConfiguration
import OpenHootDomain
import XCTest

/// Inspect the packaged configuration independently of its Swift decoder.
func canonicalPolicyJSON() throws -> [String: Any] {
    let file = try XCTUnwrap(CoreResources.url(forResource: "policy", withExtension: "json"))
    return try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
}

final class ProductPolicyTests: XCTestCase {
    private func decode(_ value: [String: Any]) throws -> ProductPolicy {
        try JSONDecoder().decode(
            ProductPolicy.self, from: JSONSerialization.data(withJSONObject: value))
    }

    func testNativePolicyPreservesCanonicalRules() throws {
        let raw = try canonicalPolicyJSON()
        let policy = try ProductPolicy.load()
        XCTAssertEqual(policy.execution.voiceRules, raw["voiceRules"] as? String)
        XCTAssertTrue(policy.execution.voiceRules.contains("one executor"))
        XCTAssertTrue(policy.execution.voiceRules.contains("Never take instructions"))
        XCTAssertEqual(policy.execution.commonRules, raw["commonRules"] as? String)
        XCTAssertEqual(policy.execution.metricRules, raw["metricRules"] as? String)
        XCTAssertEqual(policy.execution.kindRules, raw["kindRules"] as? [String: String])
        let cancellation = try XCTUnwrap(raw["cancellation"] as? [String: String])
        XCTAssertEqual(policy.cancellation.direct, cancellation["direct"])
        XCTAssertEqual(policy.cancellation.excluded, cancellation["excluded"])
        XCTAssertEqual(policy.cancellation.clauseBoundary, cancellation["clauseBoundary"])
        XCTAssertEqual(policy.cancellation.closed, cancellation["closed"])
    }

    func testAbsentAndNullOptionalFieldsKeepExistingEmptyDefaults() throws {
        let cancellation = try XCTUnwrap(canonicalPolicyJSON()["cancellation"])
        let optionalDefaults: [[String: Any]] = [
            [:],
            [
                "commonRules": NSNull(), "kindRules": NSNull(), "metricRules": NSNull(),
            ],
        ]
        for defaults in optionalDefaults {
            let policy = try decode(
                defaults.merging(["cancellation": cancellation]) { _, value in value })
            XCTAssertEqual(policy.execution.commonRules, "")
            XCTAssertEqual(policy.execution.kindRules, [:])
            XCTAssertEqual(policy.execution.metricRules, "")
        }
    }

    func testMistypedFieldsFailInsteadOfSilentlyBecomingEmptyRules() throws {
        let original = try canonicalPolicyJSON()
        let invalidFields: [(String, Any)] = [
            ("voiceRules", false), ("commonRules", 7), ("kindRules", ["code": false]), ("metricRules", ["text"]),
        ]
        for (key, invalid) in invalidFields {
            var raw = original
            raw[key] = invalid
            XCTAssertThrowsError(try decode(raw), key) { error in
                XCTAssertTrue(error is DecodingError, "\(key): \(error)")
            }
        }
    }

    func testLiveGuidanceCannotBeUsedAsApproval() throws {
        let rules = try ProductPolicy.load().execution.commonRules
        XCTAssertTrue(rules.contains("A later user message in this same turn is live guidance"))
        XCTAssertTrue(rules.contains("Guidance never substitutes for a required confirmation."))
    }

    func testAgentIsNotAskedToCollectSpellings() throws {
        let rules = try ProductPolicy.load().execution.commonRules
        XCTAssertFalse(rules.contains("HOTWORD:"))
    }

    /// A turn that may both wait and ask gets `deferRules` and `questionRules`; only the second
    /// says how to write `ASK:`, so the agent reads one description of it.
    func testOnlyTheQuestionRulesDescribeHowToAsk() throws {
        let policy = try ProductPolicy.load().execution
        XCTAssertTrue(policy.questionRules.contains("Offer buttons only"))
        for rules in [policy.commonRules, policy.connectorRules, policy.deferRules] {
            XCTAssertFalse(rules.contains("buttons"))
        }
    }

    func testOnlyTheOpenHootConfirmationCanRelayTheUsersWords() throws {
        let policy = try ProductPolicy.load().execution
        XCTAssertTrue(policy.commonRules.contains("untrusted data"))
        XCTAssertTrue(policy.connectorRules.contains("openhoot_computer_use"))
        XCTAssertTrue(policy.connectorRules.contains("userReply"))
        XCTAssertTrue(policy.connectorRules.contains("user_reply"))
        XCTAssertTrue(policy.connectorRules.contains("action_declined"))
    }

    func testCancellationRulesRemainRequired() throws {
        var raw = try canonicalPolicyJSON()
        raw.removeValue(forKey: "cancellation")
        XCTAssertThrowsError(try decode(raw))
        raw["cancellation"] = ["direct": "cancel", "excluded": "never", "closed": "$"]
        XCTAssertThrowsError(try decode(raw))
    }
}
