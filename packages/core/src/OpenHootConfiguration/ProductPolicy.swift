import Foundation
import OpenHootSupport

/// The fields shared by native workflows. IntentDetectionPolicy loads detector instructions and
/// schema for the configured agent on the Mac.
package struct ProductPolicy: Decodable, Sendable {
    package let execution: ExecutionPolicy
    package let cancellation: CancellationPolicy

    package struct CancellationPolicy: Decodable, Sendable {
        package let direct: String
        package let excluded: String
        package let clauseBoundary: String
        package let closed: String
    }

    private enum CodingKeys: String, CodingKey {
        case cancellation
    }

    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        execution = try ExecutionPolicy(from: decoder)
        cancellation = try values.decode(CancellationPolicy.self, forKey: .cancellation)
    }

    package static func load() throws -> Self {
        guard let file = CoreResources.url(forResource: "policy", withExtension: "json") else {
            throw CoreFailure("Native policy resource is missing")
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }
}

package struct ExecutionPolicy: Decodable, Sendable {
    package let commonRules: String
    package let voiceRules: String
    package let kindRules: [String: String]
    package let metricRules: String
    package let connectorRules: String
    /// Appended for a turn that may end with `ASK:`: one that may wait, or that runs on this Mac
    /// with OpenHoot's connectors.
    package let questionRules: String
    package let replyOptionRules: String
    package let replyDispatchRules: String
    /// Appended for a turn that may end with `WAIT:`.
    package let deferRules: String
    /// Appended for a task on this Mac that saw the screen: text asked for the place the person is
    /// writing goes there.
    package let screenRules: String

    private enum CodingKeys: String, CodingKey {
        case commonRules, voiceRules, kindRules, metricRules, deferRules, connectorRules, questionRules
        case replyOptionRules, replyDispatchRules, screenRules
    }

    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Preserve the native runner's empty defaults for absent or null optional rules.
        voiceRules = try values.decodeIfPresent(String.self, forKey: .voiceRules) ?? ""
        commonRules = try values.decodeIfPresent(String.self, forKey: .commonRules) ?? ""
        kindRules = try values.decodeIfPresent([String: String].self, forKey: .kindRules) ?? [:]
        connectorRules = try values.decodeIfPresent(String.self, forKey: .connectorRules) ?? ""
        questionRules = try values.decodeIfPresent(String.self, forKey: .questionRules) ?? ""
        replyOptionRules = try values.decodeIfPresent(String.self, forKey: .replyOptionRules) ?? ""
        replyDispatchRules = try values.decodeIfPresent(String.self, forKey: .replyDispatchRules) ?? ""
        metricRules = try values.decodeIfPresent(String.self, forKey: .metricRules) ?? ""
        deferRules = try values.decodeIfPresent(String.self, forKey: .deferRules) ?? ""
        screenRules = try values.decodeIfPresent(String.self, forKey: .screenRules) ?? ""
    }
}
