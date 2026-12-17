import Foundation
import OpenHootContracts

/// Codex may interleave shell and web items with one another and with host tools.
struct SkydiveCodexActivityTracker {
    private var pending = [String: SkydiveCodexActivity]()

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
            let event = SkydiveCodexActivity(id: UUID(), tool: tool, state: .started)
            pending[id] = event
            return event
        case "item/completed":
            guard let event = pending[id], event.tool == tool else { return nil }
            pending.removeValue(forKey: id)
            let status = item["status"] as? String
            let succeeded =
                (status == "completed" || (tool == .search && status == nil))
                && (item["exitCode"] as? Int ?? 0) == 0
            return .init(id: event.id, tool: tool, state: succeeded ? .returned : .failed)
        default: return nil
        }
    }
}
