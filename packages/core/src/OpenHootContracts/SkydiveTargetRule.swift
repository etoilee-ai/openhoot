import Foundation

/// Native tools/list omits alternatives between targeting fields. Keep the
/// named batch signature, direct tool help and preflight on the same rule.
struct SkydiveTargetRule: Sendable {
    private let forms: [[String]]
    private let keys: Set<String>
    private let combined: Bool

    init?(_ name: String, fields: Set<String>) {
        let candidates: [[String]]
        switch name {
        case "desktop_mouse_click": candidates = [["xy"], ["window_id", "window_xy"]]
        case "desktop_hover": candidates = [["ref_id"], ["xy"]]
        case "desktop_drag":
            candidates = [["from", "to"], ["from_xy", "to_xy"], ["from", "to_xy"], ["from_xy", "to"]]
        case "desktop_focus_window": candidates = [["window_id"], ["app"], ["title"]]
        default: return nil
        }
        forms = candidates.filter { fields.isSuperset(of: $0) }
        guard !forms.isEmpty else { return nil }
        keys = Set(forms.joined())
        combined = name == "desktop_focus_window"
    }

    var signature: String {
        forms.map { $0.joined(separator: "+") }.joined(separator: "|")
    }

    var help: String {
        let selection = combined ? "At least one" : "Exactly one"
        return "\(selection) string target: \(signature)."
    }

    func issue(_ args: [String: Any]) -> String? {
        let supplied = keys.intersection(args.keys)
        guard !supplied.isEmpty, combined || forms.contains(where: { supplied == Set($0) }),
            supplied.allSatisfy({
                (args[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            })
        else { return help }
        return nil
    }
}
