import Foundation
import OpenHootContracts

/// Codex may interleave shell and web items with one another and with host tools.
struct SkydiveCodexActivityTracker {
    private var pending = [String: SkydiveCodexActivity]()

    /// Don't serialize an app-server item. It may also contain output, paths,
    /// process metadata and environment variables unrelated to the request.
    private static func arguments(_ tool: SkydiveCodexActivity.Tool, item: [String: Any]) -> String? {
        guard var text = item[tool == .shell ? "command" : "query"] as? String, text.utf8.count <= 1024
        else { return nil }
        if tool == .shell {
            // A shell program can put credentials anywhere, even in positional
            // arguments. Show only simple inspection commands without shell syntax.
            if let wrapper = text.wholeMatch(of: #/(?:/bin/)?(?:zsh|bash|sh) -l?c '([^'\n]+)'/#) {
                text = String(wrapper.1)
            }
            guard
                text.wholeMatch(
                    of:
                        #/(?:(?:/usr)?/bin/)?(?:pwd|ls|find|file|stat|wc|head|tail|cat|date|uname|whoami|which|git (?:status|diff|log|branch|rev-parse))(?: [\p{L}\p{N} ._/@+-]+)?/#
                ) != nil
            else { return nil }
        }
        return SkydiveToolArguments.preview(tool, value: text)
    }

    /// Ignore turn IDs and elapsed times. Different successful queries or outputs may
    /// advance a long task even when every stage uses the same native tool.
    static func signature(_ event: SkydiveCodexActivity, item: [String: Any]?) -> Int? {
        guard event.state == .returned, let item else { return nil }
        var hash = Hasher()
        hash.combine(event.tool.rawValue)
        for key in ["command", "aggregatedOutput", "query"] {
            hash.combine(item[key] as? String)
        }
        return hash.finalize()
    }

    mutating func observe(_ method: String, item: [String: Any]?) -> SkydiveCodexActivity? {
        guard let item, let id = item["id"] as? String, !id.isEmpty else { return nil }
        let tool: SkydiveCodexActivity.Tool
        switch item["type"] as? String {
        case "commandExecution": tool = .shell
        case "webSearch": tool = .search
        default: return nil
        }
        switch method {
        case "item/started":
            guard pending[id] == nil else { return nil }
            let event = SkydiveCodexActivity(
                id: UUID(), tool: tool, state: .started, arguments: Self.arguments(tool, item: item))
            pending[id] = event
            return event
        case "item/completed":
            guard let event = pending[id], event.tool == tool else { return nil }
            pending.removeValue(forKey: id)
            let status = item["status"] as? String
            let succeeded =
                (status == "completed" || (tool == .search && status == nil))
                && (item["exitCode"] as? Int ?? 0) == 0
            return .init(
                id: event.id, tool: tool, state: succeeded ? .returned : .failed,
                arguments: Self.arguments(tool, item: item))
        default: return nil
        }
    }
}
