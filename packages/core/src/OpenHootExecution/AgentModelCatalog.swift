import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootSupport

@MainActor
enum AgentModelCatalog {
    static func codex(page: @MainActor ([String: Any]) async throws -> [String: Any]) async throws
        -> (options: [IntentModelOption], defaultModel: String?)
    {
        var options: [IntentModelOption] = []
        var defaultModel: String?
        var ids: Set<String> = []
        var cursors: Set<String> = []
        var params: [String: Any] = ["includeHidden": false]
        while true {
            try Task.checkCancellation()
            let result = try await page(params)
            guard let rows = result["data"] as? [[String: Any]] else {
                throw CoreFailure("Codex did not return a model list.")
            }
            for row in rows where row["hidden"] as? Bool != true {
                guard let id = row["model"] as? String, IntentModelSettings.validModel(id) else {
                    throw CoreFailure("Codex returned an invalid model ID.")
                }
                if row["isDefault"] as? Bool == true {
                    guard defaultModel == nil || defaultModel == id else {
                        throw CoreFailure("Codex returned multiple default models.")
                    }
                    defaultModel = id
                }
                guard ids.insert(id).inserted else { continue }
                let efforts = (row["supportedReasoningEfforts"] as? [[String: Any]])?.compactMap {
                    $0["reasoningEffort"] as? String
                }
                let tiers =
                    (row["serviceTiers"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
                    ?? row["additionalSpeedTiers"] as? [String]
                options.append(
                    .init(
                        id: id, name: row["displayName"] as? String ?? id, efforts: efforts,
                        defaultEffort: row["defaultReasoningEffort"] as? String,
                        supportsFast: tiers.map { $0.contains("priority") || $0.contains("fast") },
                        supportsImages: (row["inputModalities"] as? [String])?.contains("image")))
            }
            if result["nextCursor"] == nil || result["nextCursor"] is NSNull { return (options, defaultModel) }
            guard let next = result["nextCursor"] as? String, !next.isEmpty, cursors.insert(next).inserted else {
                throw CoreFailure("Codex returned an invalid model list cursor.")
            }
            params["cursor"] = next
        }
    }

    static func claude(_ initialization: [String: Any]) throws -> [IntentModelOption] {
        guard let rows = initialization["models"] as? [[String: Any]] else {
            throw CoreFailure("Claude Code did not return a model list.")
        }
        var ids: Set<String> = []
        // Claude omits false capability flags. Older clients can omit capability metadata entirely.
        let reportsEffort = rows.contains { $0["supportsEffort"] != nil || $0["supportedEffortLevels"] != nil }
        let reportsFast = rows.contains { $0["supportsFastMode"] != nil } || initialization["fast_mode_state"] != nil
        return try rows.compactMap { row in
            guard let id = row["value"] as? String, IntentModelSettings.validModel(id) else {
                throw CoreFailure("Claude Code returned an invalid model ID.")
            }
            guard ids.insert(id).inserted else { return nil }
            let efforts =
                row["supportedEffortLevels"] as? [String]
                ?? (reportsEffort && row["supportsEffort"] as? Bool != true ? [] : nil)
            return .init(
                id: id, name: row["displayName"] as? String ?? id, efforts: efforts,
                defaultEffort: "default", supportsFast: reportsFast ? row["supportsFastMode"] as? Bool == true : nil)
        }
    }
}
