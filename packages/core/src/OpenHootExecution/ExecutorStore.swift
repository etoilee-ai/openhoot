import Foundation
import OpenHootConfiguration
import OpenHootPorts
import OpenHootSupport

import struct OpenHootContracts.CoreProblem
import struct OpenHootContracts.ExecutorTaskModel
import struct OpenHootContracts.ExecutorTaskTuning

/// The executor locations a person confirmed, in `<OPENHOOT_HOME>/executors.json`.
package struct ExecutorSettings: Codable, Equatable, Sendable {
    package struct Choice: Codable, Equatable, Sendable {
        package var path: String
        /// The Node that runs `path` when it is a Node script; nil for native binaries.
        package var node: String?
        package var version: String?
        /// Epoch milliseconds of the last successful login check.
        package var verifiedAt: Double?
        /// Earlier candidates rejected by --version before this working copy was chosen.
        var failedCopies: [String: CLIFileIdentity]?

        package init(
            path: String, node: String? = nil, version: String? = nil, verifiedAt: Double? = nil
        ) {
            self.path = path
            self.node = node
            self.version = version
            self.verifiedAt = verifiedAt
        }
    }

    package var schema = 1
    package var preferred: ExecutorID?
    /// Older configurations can have an installed agent without an explicit preference.
    var taskExecutor: ExecutorID { preferred ?? .codex }
    /// Only explicit task-model choices. Older files inherit the environment or the product default.
    package var taskModels: [String: String]?
    package var taskTuning: [String: ExecutorTaskTuning]?
    /// The login shell's PATH when executors were last located, so agents find the same tools.
    package var shellPath: String?
    /// The proxy variables the login shell exported at the same time; nil when it exports none.
    package var shellProxy: [String: String]?
    package var executors: [String: Choice] = [:]

    package init() {}

    package func taskModel(for id: ExecutorID, environment: [String: String]) -> ExecutorTaskModel {
        let selected = taskModels?[id.rawValue]
        let tuning = taskTuning?[id.rawValue]
        switch id {
        case .codex:
            return .init(
                defaultModel: environment["OPENHOOT_CODEX_MODEL"] ?? "default", selected: selected,
                defaultEffort: environment["OPENHOOT_CODEX_EFFORT"] ?? "low",
                defaultServiceTier: environment["OPENHOOT_CODEX_SERVICE_TIER"] ?? "fast", tuning: tuning)
        case .claude:
            return .init(
                defaultModel: environment["OPENHOOT_CLAUDE_MODEL"] ?? "default", selected: selected,
                defaultEffort: "low", tuning: tuning)
        }
    }

    /// Apply only the supplied fields, or restore every default for this CLI when both are nil.
    mutating func setTaskModel(_ model: String?, tuning: ExecutorTaskTuning?, for id: ExecutorID) {
        if model != nil || tuning == nil {
            var models = taskModels ?? [:]
            models[id.rawValue] = model
            taskModels = models.isEmpty ? nil : models
        }
        var options = taskTuning ?? [:]
        if let tuning {
            var next = options[id.rawValue] ?? .init()
            if let effort = tuning.effort { next.effort = effort }
            if let fast = tuning.fast { next.fast = fast }
            if next != .init() { options[id.rawValue] = next }
        } else if model == nil {
            options.removeValue(forKey: id.rawValue)
        }
        taskTuning = options.isEmpty ? nil : options
    }

    fileprivate func validateTaskModels() throws {
        if taskModels?.values.allSatisfy(IntentModelSettings.validModel) == false {
            throw CoreFailure(CoreProblem("executor.invalid_model", text: "任务模型名称无效。"))
        }
        for agent in IntentModelSettings.Source.allCases {
            if let effort = taskTuning?[agent.rawValue]?.effort, !agent.efforts.contains(effort) {
                throw CoreFailure(CoreProblem("executor.invalid_effort", text: "此 Agent 不支持这个推理强度。"))
            }
        }
    }

    package subscript(id: ExecutorID) -> Choice? {
        get { executors[id.rawValue] }
        set { executors[id.rawValue] = newValue }
    }
}

/// Reads and atomically replaces the saved choices. An unreadable file is never overwritten in place:
/// it is kept beside the new one so the person's earlier data survives.
package struct ExecutorStore: Sendable {
    package let file: URL

    package init(home: URL) {
        file = home.appendingPathComponent("executors.json")
    }

    package func load() throws -> ExecutorSettings {
        guard FileManager.default.fileExists(atPath: file.path) else { return ExecutorSettings() }
        do {
            let settings = try JSONDecoder().decode(
                ExecutorSettings.self, from: Data(contentsOf: file))
            guard settings.schema == 1 else {
                throw CoreFailure(
                    CoreProblem(
                        "executor.settings_version", ["version": "\(settings.schema)"],
                        text: "未知的 executors.json 版本 \(settings.schema)"))
            }
            try settings.validateTaskModels()
            return settings
        } catch let failure as CoreFailure {
            throw failure
        } catch {
            let reason = error.localizedDescription
            throw CoreFailure(
                CoreProblem(
                    "executor.settings_invalid", ["file": file.path, "error": reason],
                    text: "\(file.path) 无法读取：\(reason)"))
        }
    }

    package func save(_ settings: ExecutorSettings) throws {
        try settings.validateTaskModels()
        let files = FileManager.default
        try files.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if files.fileExists(atPath: file.path), (try? load()) == nil {
            let kept = file.deletingLastPathComponent().appendingPathComponent(
                "executors.unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try files.moveItem(at: file, to: kept)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // The file can hold a proxy URL with credentials, so it is created owner-only and then
        // renamed over the old one in a single step.
        let staged = file.deletingLastPathComponent().appendingPathComponent(
            ".executors-\(UUID().uuidString).json")
        guard
            files.createFile(
                atPath: staged.path, contents: try encoder.encode(settings),
                attributes: [.posixPermissions: 0o600])
        else {
            throw CoreFailure(
                CoreProblem(
                    "executor.settings_unwritable", ["file": file.path], text: "无法写入 \(file.path)"))
        }
        guard rename(staged.path, file.path) == 0 else {
            let reason = String(cString: strerror(errno))
            try? files.removeItem(at: staged)
            throw CoreFailure(
                CoreProblem(
                    "executor.settings_unwritable", ["file": file.path, "error": reason],
                    text: "无法写入 \(file.path)：\(reason)"))
        }
    }
}
