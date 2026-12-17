import Foundation

/// One planning turn's most recent public summary. Raw reasoning, tool payloads,
/// observer output and assistant JSON are never sources of island text.
struct SkydiveSummaryPreview {
    private var itemID: String?
    private var index = -1
    private var tail = ""

    mutating func observe(_ method: String, params: [String: Any]) -> String? {
        switch method {
        case "item/started":
            let clear = !tail.isEmpty
            self = Self()
            if let item = params["item"] as? [String: Any], item["type"] as? String == "reasoning" {
                itemID = item["id"] as? String
            }
            return clear ? "" : nil
        case "item/reasoning/summaryTextDelta":
            guard let itemID, params["itemId"] as? String == itemID,
                let part = params["summaryIndex"] as? Int, part >= 0, part >= index,
                let delta = params["delta"] as? String, !delta.isEmpty
            else { return nil }
            if index != part { tail = "" }
            index = part
            let next = String((tail + delta.suffix(240)).suffix(240))
            guard next != tail, next.utf8.count <= 4096 else { return nil }
            tail = next
            return next
        case "item/completed":
            guard let itemID, let item = params["item"] as? [String: Any],
                item["type"] as? String == "reasoning", item["id"] as? String == itemID
            else { return nil }
            self.itemID = nil
            guard let parts = item["summary"] as? [String], let last = parts.last,
                !last.isEmpty, parts.count - 1 >= index
            else { return nil }
            let next = String(last.suffix(240))
            guard next != tail, next.utf8.count <= 4096 else { return nil }
            tail = next
            return next
        default: return nil
        }
    }
}

/// Deltas carry fragments of an outcome object. Only its display string may reach
/// the UI. The actual decision always uses the final, complete message.
struct SkydiveMessagePreview {
    private var itemID: String?
    private var bytes = Data()
    private var last = ""

    mutating func observe(_ method: String, params: [String: Any]) -> String? {
        switch method {
        case "item/started":
            guard let item = params["item"] as? [String: Any], item["type"] as? String == "agentMessage"
            else { return nil }
            self = Self()
            if item["phase"] as? String != "commentary" { itemID = item["id"] as? String }
        case "item/completed":
            if let itemID, (params["item"] as? [String: Any])?["id"] as? String == itemID {
                self = Self()
            }
        case "item/agentMessage/delta":
            guard let itemID, params["itemId"] as? String == itemID, let delta = params["delta"] as? String,
                !delta.isEmpty
            else { return nil }
            // Bound speculative decoding independently of the final reply.
            guard bytes.count + delta.utf8.count <= 8192 else {
                self = Self()
                return nil
            }
            bytes.append(contentsOf: delta.utf8)
            guard let outcome = partialOutcome(), !outcome.shouldContinue,
                outcome.state == .completed || outcome.state == .blocked
            else { return nil }
            let visible = outcome.message.trimmingCharacters(in: .whitespacesAndNewlines)
            let reserved = ["ACTION ", "TOOL ", "WAIT_FOR_SPEECH", "NEED_HELP", "—"]
            guard !visible.isEmpty, visible != last,
                !reserved.contains(where: { $0.hasPrefix(visible) || visible.hasPrefix($0) })
            else { return nil }
            last = visible
            return visible
        default: break
        }
        return nil
    }

    private func partialOutcome() -> SkydiveNativeTools.Outcome? {
        // In schema order, message is last. An incomplete escape or Unicode
        // surrogate fails decoding until its remaining bytes arrive.
        let decoder = JSONDecoder()
        for ending in ["\"}", "}", ""] {
            if let value = try? decoder.decode(SkydiveNativeTools.Outcome.self, from: bytes + Data(ending.utf8)) {
                return value
            }
        }
        return nil
    }
}
