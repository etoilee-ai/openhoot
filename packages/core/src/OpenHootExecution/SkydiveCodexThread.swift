import Foundation
import OpenHootConfiguration

/// The app-server owns history and compaction. A small local guard rejects late notifications.
struct SkydiveCodexThread {
    let id: String
    let instructions: String
    let options: IntentModelSettings.Options

    static func matches(_ result: [String: Any], options: IntentModelSettings.Options) -> Bool {
        guard result["model"] as? String == options.model, result["reasoningEffort"] as? String == options.effort
        else { return false }
        let tier = result["serviceTier"]
        if options.fast { return ["fast", "priority"].contains(tier as? String ?? "") }
        return tier == nil || tier is NSNull || tier as? String == "default"
    }

    private(set) var finished = [String]()

    mutating func completed(turn: String?) {
        guard let turn else { return }
        finished.append(turn)
        if finished.count > 64 { finished.removeFirst() }
    }
}
