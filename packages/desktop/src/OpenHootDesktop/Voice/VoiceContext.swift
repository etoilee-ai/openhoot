import Foundation

/// A rolling context for ordinary voice turns. These are retention thresholds, never
/// a limit on execution. The caller starts a fresh response chain after an actual trim.
enum VoiceContext {
    private struct Group {
        let range: Range<Int>
        let bytes: Int
    }

    static func compact(_ input: inout [VoiceItem], force: Bool = false) -> Bool {
        // A response can contain reasoning, several messages and one function call.
        // The native receipt ends the entire group, regardless of transport.
        var groups: [Group] = []
        var start = 0
        var bytes = 0
        var total = 0
        var picture: Int?
        for (index, item) in input.enumerated() {
            switch item {
            case .words, .screen:
                guard start == index else { return false }
                start = index + 1
            case .directive, .output:
                bytes += item.size
            case .result(_, let text, let images):
                if !images.isEmpty { picture = index }
                bytes += text.utf8.count
                groups.append(Group(range: start..<(index + 1), bytes: bytes))
                total += bytes
                start = index + 1
                bytes = 0
            }
        }

        // Ignore the current image and the fixed conversation prefix in the byte
        // budget. Keep a gap between thresholds to avoid resetting the socket cursor
        // at every step. An incomplete response is never cut.
        guard start == input.endIndex, groups.count > 1, force || groups.count > 16 || total > 196_608 else {
            return false
        }
        var retained = IndexSet(integersIn: input.indices)
        var recentBytes = 0
        var hasPlan = false
        var hasAction = false
        for (offset, group) in groups.reversed().enumerated() {
            let end = group.range.upperBound
            recentBytes += group.bytes
            let name = operation(in: input[group.range])
            let latestPlan = name == "session_plan" && !hasPlan
            if latestPlan { hasPlan = true }
            // A forced rebuild may follow a write and then an inspect. Retain both
            // the submitted action and what was subsequently observed.
            if !hasAction, let name, !observations.contains(name) {
                hasAction = true
                continue
            }
            // Keep the original question next to its answer, including a correction
            // spoken in response to a review. Never infer either role from screen text.
            if end < input.endIndex, case .words("user", _) = input[end] { continue }
            if offset == 0 || picture == end - 1 || latestPlan || name == "ask" { continue }
            if !force && offset < 8 && recentBytes <= 98_304 { continue }
            retained.remove(integersIn: group.range)
        }
        guard retained.count < input.count else { return false }
        input = retained.compactMap { index in
            if let picture, index < picture { return input[index].withoutPictures }
            return input[index]
        }
        return true
    }

    private static let observations: Set<String> = [
        "inspect", "observe", "find_elements", "wait_for", "preview_commands", "session_plan", "ask", "voice_reply",
    ]

    private static func operation(in group: ArraySlice<VoiceItem>) -> String? {
        guard case .result(let call, _, _) = group.last else { return nil }
        for item in group.reversed() {
            switch item {
            case .directive(let name, _): return name
            case .output(let data):
                if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                    object["type"] as? String == "function_call", object["call_id"] as? String == call
                {
                    return object["name"] as? String
                }
            default: continue
            }
        }
        return nil
    }
}
