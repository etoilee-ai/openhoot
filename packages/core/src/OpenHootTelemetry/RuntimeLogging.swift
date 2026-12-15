import Foundation

package enum LogLevel: String, Sendable, Comparable {
    case debug, info, warn, error

    private var rank: Int {
        switch self {
        case .debug: 0
        case .info: 1
        case .warn: 2
        case .error: 3
        }
    }
    package static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rank < rhs.rank }
}

/// The process that wrote a record. App and core keep separate files under `logs/<process>/`.
package enum LogProcess: String, Sendable, CaseIterable {
    case app, core
}

/// One frame of a crash's call stack (catalog type `call_stack`), as MetricKit reports it: the
/// binary's file name and UUID and the offset into its text segment. No symbol, address or path;
/// nil fields are unknown.
package struct CallFrame: Sendable, Equatable {
    package var binaryName: String?
    package var binaryUUID: String?
    package var offset: Int?

    package init(binaryName: String?, binaryUUID: String?, offset: Int?) {
        self.binaryName = binaryName
        self.binaryUUID = binaryUUID
        self.offset = offset
    }
}

/// A runtime log attribute. Strings are closed tokens (enum values, IDs, versions), never prose:
/// anything else is replaced with `UNREGISTERED` so meeting text, paths or messages cannot leak in.
package enum LogValue: Sendable, Equatable {
    case int(Int)
    case double(Double)
    case bool(Bool)
    case token(String)
    /// A crash call stack; only the catalog's `call_stack` type accepts it.
    case frames([CallFrame])

    package static let unregistered = "UNREGISTERED"

    package static func isToken(_ value: String) -> Bool {
        guard (1...64).contains(value.utf8.count) else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar))
                || "_.:-".unicodeScalars.contains(scalar)
        }
    }

    var json: Any? {
        switch self {
        case .int(let value): value
        case .double(let value): value.isFinite ? (value * 10).rounded() / 10 : nil
        case .bool(let value): value
        case .token(let value): Self.isToken(value) ? value : Self.unregistered
        case .frames: TelemetryCatalog.value(.named("call_stack"), self)
        }
    }

    /// The local form of an attribute declared as `type`: a closed token as is, and a string that is
    /// not a token only when the declared catalog pattern accepts it (a termination reason such as
    /// `Namespace SIGNAL, Code 0xb` has spaces). Anything else is `UNREGISTERED`.
    func json(declared type: TelemetryType?) -> Any? {
        guard case .token(let value) = self, !Self.isToken(value), let type,
            let checked = TelemetryCatalog.value(type, self) as? String,
            checked != Self.unregistered
        else { return json }
        return checked
    }
}

extension LogValue: ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByStringLiteral, ExpressibleByFloatLiteral
{
    package init(integerLiteral value: Int) { self = .int(value) }
    package init(booleanLiteral value: Bool) { self = .bool(value) }
    package init(stringLiteral value: String) { self = .token(value) }
    package init(floatLiteral value: Double) { self = .double(value) }
}

/// Correlation IDs that link a record to local request traces and meeting data.
package struct LogContext: Sendable, Equatable {
    package var captureID: String?
    package var taskID: String?
    package var revision: Int?
    /// Set only for a record written on behalf of an earlier helper run, such as a recovered
    /// capture: its run and App session replace this process's.
    package var origin: LogOrigin?
    /// The App build the record reports on: its uploaded `app_version`, also written to the local
    /// line when it is not this build.
    package var build: LogBuild

    package init(
        captureID: String? = nil, taskID: String? = nil, revision: Int? = nil,
        origin: LogOrigin? = nil, build: LogBuild = .writer
    ) {
        self.captureID = captureID
        self.taskID = taskID
        self.revision = revision
        self.origin = origin
        self.build = build
    }
}

/// The App build whose facts a record reports. Every record reports the build that writes it,
/// except a crash MetricKit delivers at a later launch, which may come from an earlier version.
package enum LogBuild: Sendable, Equatable {
    case writer
    /// The version named by the report itself; nil when it names none (uploaded as null).
    case reported(version: String?)
}

/// The helper run and App session that produced the facts of a record.
package struct LogOrigin: Sendable, Equatable {
    package var runID: String
    package var appSessionID: String?

    package init(runID: String, appSessionID: String?) {
        self.runID = runID
        self.appSessionID = appSessionID
    }
}

/// Records closed-catalog runtime events. Implementations never throw: logging must not change
/// business results.
package protocol RuntimeLogging: Sendable {
    func record(
        _ event: LogEvent, level: LogLevel?, code: TelemetryCode?, context: LogContext,
        attributes: [String: LogValue])
}

extension RuntimeLogging {
    package func record(
        _ event: LogEvent, level: LogLevel? = nil, code: TelemetryCode? = nil,
        context: LogContext = .init(), _ attributes: [String: LogValue] = [:]
    ) {
        record(event, level: level, code: code, context: context, attributes: attributes)
    }
}

package struct DisabledRuntimeLog: RuntimeLogging {
    package init() {}
    package func record(
        _ event: LogEvent, level: LogLevel?, code: TelemetryCode?, context: LogContext,
        attributes: [String: LogValue]
    ) {}
}
