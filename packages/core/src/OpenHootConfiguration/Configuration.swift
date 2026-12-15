import Foundation
import OpenHootSupport

public struct Configuration: Sendable {
    public let environment: [String: String]
    public let home: URL
    /// Holds the downloaded speech models (`OpenHootEnvironment.modelHome`).
    public let modelHome: URL
    public let port: Int
    package let detectorHedge: Double
    package let detectorTimeout: Double
    package let executorTimeout: TaskTimeout?
    package let metricTimeout: TaskTimeout?
    package let maxExecutors: Int
    package let strategy: String

    public init(
        environment initial: [String: String] = ProcessInfo.processInfo.environment
    ) throws {
        var env = initial
        let home = OpenHootEnvironment.home(environment: initial)
        let file = home.appendingPathComponent(".env")
        if FileManager.default.fileExists(atPath: file.path) {
            for (key, value) in try Self.parseEnvironment(String(contentsOf: file, encoding: .utf8))
            where env[key] == nil {
                env[key] = value
            }
        }
        let portRange = env["OPENHOOT_PARENT_PIPE"] == "1" ? 0...65535 : 1...65535
        guard let port = Int(env["OPENHOOT_PORT"] ?? "47601"), portRange.contains(port),
            let timeout = Double(env["OPENHOOT_DETECTOR_TIMEOUT_MS"] ?? "15000"), timeout.isFinite,
            timeout > 0,
            let concurrency = Int(env["OPENHOOT_MAX_EXECUTORS"] ?? "3"),
            (1...16).contains(concurrency)
        else {
            throw CoreFailure("Invalid native core configuration")
        }
        self.environment = env
        self.home = home
        modelHome = OpenHootEnvironment.modelHome(env, home: home)
        self.port = port
        self.detectorTimeout = timeout / 1000
        self.detectorHedge = 0
        self.maxExecutors = concurrency
        // Preserve the existing configuration and health field. Only an explicit task submission runs detection.
        let strategy = env["OPENHOOT_STRATEGY"] ?? "endpoint"
        let parts = strategy.replacingOccurrences(of: "hybrid:", with: "").split(separator: "+")
            .map(
                String.init)
        for part in parts {
            if part == "sentence" || part == "endpoint" { continue }
            let pieces = part.split(separator: ":")
            guard pieces.count == 2, pieces[0] == "poll" || pieces[0] == "settle",
                let duration = Double(pieces[1]), duration.isFinite,
                duration >= 100,
                duration <= 60_000
            else { throw CoreFailure("Unsupported native request strategy") }
        }
        guard !parts.isEmpty else { throw CoreFailure("Empty native request strategy") }
        self.strategy = strategy
        executorTimeout = try env["OPENHOOT_EXECUTOR_TIMEOUT_MS"].map(TaskTimeout.init)
        metricTimeout = try env["OPENHOOT_METRIC_TIMEOUT_MS"].map(TaskTimeout.init)
        for name in ["runs", "tasks", "cache"] {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent(name), withIntermediateDirectories: true)
        }
    }

    /// Keep the configured precision for scheduling and validate the integer used in task reports.
    package struct TaskTimeout: Sendable {
        package let seconds: Double
        package let milliseconds: Int

        fileprivate init(_ raw: String) throws {
            guard let value = Double(raw), value.isFinite, value > 0,
                let reported = Int(raw) ?? Int(exactly: value.rounded())
            else { throw CoreFailure("Invalid executor timeout") }
            seconds = value / 1000
            milliseconds = reported
        }
    }

    package static func parseEnvironment(_ text: String) throws -> [String: String] {
        var result: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            var line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line.removeFirst(7) }
            guard let equal = line.firstIndex(of: "=") else {
                throw CoreFailure("Invalid .env assignment")
            }
            let key = line[..<equal].trimmingCharacters(in: .whitespaces)
            guard key.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil
            else {
                throw CoreFailure("Invalid .env key")
            }
            var value = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") || value.hasPrefix("'") {
                guard value.count >= 2, value.last == value.first else {
                    throw CoreFailure("Native .env requires single-line quoted values")
                }
                value = String(value.dropFirst().dropLast())
            } else {
                value = String(value.prefix { $0 != "#" }).trimmingCharacters(in: .whitespaces)
            }
            result[key] = value
        }
        return result
    }
}
