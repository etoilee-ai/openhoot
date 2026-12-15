import Foundation

/// A literal of a closed enumeration in the shared telemetry catalog.
package enum TelemetryLiteral: Sendable, Hashable {
    case text(String)
    case flag(Bool)
}

/// The value type of one declared attribute or property: a named type of the shared catalog
/// (`tests/telemetry-catalog.json` `types`) or an inline enumeration.
package enum TelemetryType: Sendable, Hashable {
    case named(String)
    case oneOf([TelemetryLiteral])

    package static let int = TelemetryType.named("int")
    package static let number = TelemetryType.named("number")
    package static let bool = TelemetryType.named("bool")
    package static let uuid = TelemetryType.named("uuid")
    package static let version = TelemetryType.named("version")
    package static let errorCode = TelemetryType.named("error_code")

    package static func choice(_ values: String...) -> TelemetryType {
        .oneOf(values.map(TelemetryLiteral.text))
    }
}

/// How a named catalog type validates a value. Every string type is a closed pattern or enumeration,
/// so meeting text, paths, e-mail addresses or keys can never pass.
package enum TelemetryKind: Sendable, Equatable {
    case bool
    case integer
    case number
    case text(pattern: String, lowercase: Bool, maxLength: Int?)
    case oneOf([TelemetryLiteral])
    case errorCode
    case callStack(maxFrames: Int, binaryName: String)
}

/// The Swift copy of the shared catalog's types and value rules. `TelemetryCatalogTests` loads
/// `tests/telemetry-catalog.json` and requires these definitions, and every event the App or core
/// declares, to equal the website's whitelist.
package enum TelemetryCatalog {
    package static let unregistered = "UNREGISTERED"
    package static let maxRecords = 100
    package static let maxBytes = 65_536

    private static func choice(_ values: String...) -> TelemetryKind {
        .oneOf(values.map(TelemetryLiteral.text))
    }

    package static let types: [String: TelemetryKind] = [
        "bool": .bool,
        "int": .integer,
        "number": .number,
        "uuid": .text(
            pattern: "^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$",
            lowercase: true, maxLength: nil),
        "task_id": .text(pattern: "^t[0-9a-f]{8}$", lowercase: false, maxLength: nil),
        "version": .text(
            pattern: "^[0-9]{1,4}(\\.[0-9]{1,4}){1,3}([-+][0-9A-Za-z.-]{1,32})?$", lowercase: false,
            maxLength: nil),
        "build": .text(pattern: "^[0-9]{1,10}([.][0-9]{1,10}){0,2}$", lowercase: false, maxLength: nil),
        "commit": .text(pattern: "^[0-9a-f]{40}$", lowercase: false, maxLength: nil),
        "os_version": .text(pattern: "^[0-9]{1,2}\\.[0-9]{1,2}$", lowercase: false, maxLength: nil),
        "termination_reason": .text(
            pattern: "^Namespace [A-Z_]{1,32}, Code (0x[0-9A-Fa-f]{1,16}|[0-9]{1,20})$",
            lowercase: false, maxLength: nil),
        "utm": .text(pattern: "^[a-z0-9_-]{1,40}$", lowercase: false, maxLength: nil),
        "domain": .text(
            pattern:
                "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$",
            lowercase: false, maxLength: 253),
        "error_code": .errorCode,
        "call_stack": .callStack(maxFrames: 64, binaryName: "^[A-Za-z0-9 ._+-]{1,128}$"),
        "environment": choice("dev", "preview", "prod"),
        "release_channel": choice("preview", "stable"),
        "route": choice("openrouter-luna-fast"),
        "outcome": choice("done", "failed", "cancelled", "timeout"),
        "task_outcome": choice(
            "done", "failed", "cancelled", "blocked", "interrupted", "waiting", "asking"),
        "task_kind": choice("code", "metric", "research", "note", "action"),
        "executor": choice("codex", "claude"),
        "failure_phase": choice("persist", "spawn", "protocol", "running", "result_save"),
        "capture_source": choice("microphone", "replay"),
        "capture_reason": choice("user", "failure", "disconnect", "quit", "interrupted"),
        "mic_transport": choice("built_in", "usb", "bluetooth", "virtual", "other"),
        "mic_selection": choice("system_default", "selected"),
        "presentation": choice("summary", "page"),
        "storage": choice("sqlite", "context", "spend", "trace"),
        "home_section": choice("hero", "demo_scene_1", "demo_scene_2", "demo_scene_3", "signup"),
    ]

    /// Attributes every log record may carry (catalog `logs.common`).
    package static let commonLogAttributes: [String: TelemetryType] = ["repeat_count": .int]

    /// A JSON value for `input` declared as `type`: the input when valid, `NSNull` when absent, and
    /// `UNREGISTERED` otherwise. The same rule as the website whitelist, so a value the server would
    /// replace never leaves this device.
    package static func value(_ type: TelemetryType, _ input: LogValue?) -> Any {
        guard let input else { return NSNull() }
        let kind: TelemetryKind
        switch type {
        case .oneOf(let values): kind = .oneOf(values)
        case .named(let name):
            guard let named = types[name] else { return unregistered }
            kind = named
        }
        switch (kind, input) {
        case (.bool, .bool(let value)): return value
        case (.integer, .int(let value)) where value >= 0: return value
        case (.number, .int(let value)) where value >= 0: return value
        case (.number, .double(let value)) where value.isFinite && value >= 0:
            return (value * 10).rounded() / 10
        case (.text(let pattern, let lowercase, let maxLength), .token(let value)):
            guard value.utf16.count <= (maxLength ?? 128), matches(pattern, value) else {
                return unregistered
            }
            return lowercase ? value.lowercased() : value
        case (.oneOf(let values), .token(let value)) where values.contains(.text(value)):
            return value
        case (.oneOf(let values), .bool(let value)) where values.contains(.flag(value)):
            return value
        case (.errorCode, .token(let value))
        where TelemetryCode.registered.contains(TelemetryCode(rawValue: value)):
            return value
        case (.callStack(let maxFrames, let binaryName), .frames(let frames)):
            return callStack(frames, maxFrames: maxFrames, binaryName: binaryName)
        default: return unregistered
        }
    }

    /// The website's rule: an empty or longer stack is `UNREGISTERED` as a whole; otherwise every
    /// frame keeps exactly its three fields, each checked on its own, and a missing one is
    /// `UNREGISTERED`. A binary name with `/` (a path) never passes.
    private static func callStack(_ frames: [CallFrame], maxFrames: Int, binaryName: String)
        -> Any
    {
        guard !frames.isEmpty, frames.count <= maxFrames else { return unregistered }
        return frames.map { frame -> [String: Any] in
            let name = frame.binaryName.flatMap {
                $0.utf16.count <= 128 && matches(binaryName, $0) ? $0 : nil
            }
            return [
                "binary_name": name ?? unregistered,
                "binary_uuid": frame.binaryUUID.map { text(.uuid, $0) } ?? unregistered,
                "offset": frame.offset.map { value(.int, .int($0)) } ?? unregistered,
            ]
        }
    }

    /// Validates a string field such as a correlation ID; nil stays JSON null.
    package static func text(_ type: TelemetryType, _ input: String?) -> Any {
        value(type, input.map(LogValue.token))
    }

    /// NSCache is thread-safe.
    nonisolated(unsafe) private static let cache = NSCache<NSString, NSRegularExpression>()

    /// The whole string must match: `$` alone would also accept a trailing newline.
    package static func matches(_ pattern: String, _ value: String) -> Bool {
        let expression: NSRegularExpression
        if let cached = cache.object(forKey: pattern as NSString) {
            expression = cached
        } else {
            guard let compiled = try? NSRegularExpression(pattern: pattern) else { return false }
            cache.setObject(compiled, forKey: pattern as NSString)
            expression = compiled
        }
        let range = NSRange(value.startIndex..., in: value)
        return expression.firstMatch(in: value, range: range)?.range == range
    }
}
