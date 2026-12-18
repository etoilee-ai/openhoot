import Foundation
import OpenHootContracts

/// An absent archive means learning is off, including within the current
/// session. Scoped guides replace legacy role sequences but still use timings.
struct SkydiveExperience {
    private var learning: SkydiveLearning?
    private let scoped: Bool

    init(memory: Data?, scoped: Bool = false) throws {
        self.scoped = scoped
        learning = try memory.map { try SkydiveLearning(data: $0) }
    }

    mutating func observeControls(_ text: String, in context: SkydiveScreenContext) {
        guard !scoped else { return }
        learning?.observeControls(text, in: context)
    }

    mutating func correct(context: SkydiveScreenContext?) {
        learning?.correct(context: context)
    }

    mutating func finish(verified: Bool) { learning?.finish(verified: verified) }
    mutating func archive() -> Data? { learning?.archive() }

    func predictedWait(tool: String, target: String, next: String, in context: SkydiveScreenContext) -> Int? {
        guard !scoped || context.knowledge != nil else { return nil }
        return learning?.predictedWait(tool: tool, target: target, next: next, in: context)
    }

    mutating func recordVerifiedWait(
        tool: String, target: String, next: String, in context: SkydiveScreenContext, milliseconds: Int
    ) {
        guard !scoped || context.knowledge != nil else { return }
        learning?.recordVerifiedWait(tool: tool, target: target, next: next, in: context, milliseconds: milliseconds)
    }

    mutating func invalidateWait(tool: String, target: String, next: String, in context: SkydiveScreenContext) {
        guard !scoped || context.knowledge != nil else { return }
        learning?.invalidateWait(tool: tool, target: target, next: next, in: context)
    }

    private static let readers: Set<String> = ["desktop_find", "desktop_snapshot"]

    static func role(_ raw: Substring) -> SkydiveMemory.Role? {
        SkydiveMemory.Role(rawValue: raw.lowercased().replacingOccurrences(of: "_", with: ""))
    }

    static func control(_ line: Substring) -> (id: Int, role: SkydiveMemory.Role)? {
        guard line.first == "@" else { return nil }
        let fields = line.split(separator: " ", maxSplits: 2)
        guard fields.count > 1, fields[0].wholeMatch(of: #/@[a-zA-Z0-9_-]{1,64}:e[0-9]{1,10}/#) != nil,
            let role = role(fields[1])
        else { return nil }
        return (fields[0].hashValue, role)
    }

    mutating func record(
        _ action: SkydiveAction, result: SkydiveOutcome, before: SkydiveScreenContext?,
        after: SkydiveScreenContext?
    ) {
        guard learning != nil, !scoped else { return }
        let tool = action.target
        guard let before, let after, before.bundle == after.bundle, before.appVersion == after.appVersion,
            before.title == after.title
        else {
            learning?.reset()
            return
        }
        if !Self.readers.contains(tool), SkydiveMemory.Tool(rawValue: tool) == nil {
            // Read-only diagnostics carry no evidence of an effect, but need
            // not discard observations that have already been verified.
            if before.id != after.id || !(SkydiveAction.readOnlyTools.contains(tool) || action.isScreenshot) {
                learning?.reset()
            }
            return
        }
        var fields = [String: Any]()
        if let bytes = action.arguments {
            guard let parsed = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                parsed["window_id"] == nil, parsed["pid"] == nil
            else {
                learning?.reset()
                return
            }
            fields = parsed
            if let requested = fields["app"] {
                guard let app = requested as? String, app == before.app || app == before.bundle
                else {
                    learning?.reset()
                    return
                }
            }
        }
        learning?.record(action, result: result, before: before, after: after, fields: fields)
    }

    func hints(for context: SkydiveScreenContext?) -> String? {
        guard !scoped, let context else { return nil }
        return learning?.hint(for: context)
    }

    mutating func clear() {
        learning?.reset()
    }
}
