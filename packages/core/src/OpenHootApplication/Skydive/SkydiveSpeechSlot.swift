import Foundation
import OpenHootContracts

/// A changing literal may fill one field of a proposal. A different instruction,
/// target, or second clause invalidates it. No predicted literal is ever typed.
struct SkydiveSpeechSlot {
    private static let quotes: [Character: Character] = ["“": "”", "「": "」", "\"": "\""]
    private static let token = "⟪VALUE⟫"
    private let prefix: String
    private let closing: Character
    private let reference: String

    var tentative: String { prefix + Self.token + String(closing) }

    init?(_ text: String, surface: SkydiveScreenContext, controls: String) {
        guard let start = text.firstIndex(where: { Self.quotes[$0] != nil }),
            let end = Self.quotes[text[start]], !text.contains(Self.token),
            let roles = surface.controlRoles
        else { return nil }
        let head = String(text[..<start])
        let candidates = zip(surface.controls, roles).filter { label, role in
            label.count >= 2 && ["text_field", "search_field"].contains(role)
                && head.localizedCaseInsensitiveContains(label)
        }
        guard candidates.count == 1, let field = candidates.first else { return nil }
        let rows = controls.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: " ", maxSplits: 2)
            guard parts.count == 3, parts[0].hasPrefix("@"),
                parts[1].filter(\.isLetter).lowercased() == field.1.filter(\.isLetter),
                String(parts[2]).components(separatedBy: " [").first == field.0
            else { return nil }
            return String(parts[0])
        }
        guard rows.count == 1, let ref = rows.first else { return nil }
        prefix = String(text[...start])
        closing = end
        reference = ref
        guard accepts(text) else { return nil }
    }

    func accepts(_ text: String, final: Bool = false) -> Bool {
        guard text.utf8.starts(with: prefix.utf8) else { return false }
        let tail = text.dropFirst(prefix.count)
        guard let end = tail.firstIndex(of: closing) else { return !final }
        let value = tail[..<end]
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !value.contains(Self.token) && value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            && tail[tail.index(after: end)...].allSatisfy { $0.isWhitespace || ".。".contains($0) }
    }

    func bind(_ proposal: SkydiveProposal, to text: String) -> SkydiveProposal? {
        guard accepts(text, final: true), ["desktop_type", "desktop_set_value"].contains(proposal.name),
            var fields = try? JSONSerialization.jsonObject(with: proposal.arguments) as? [String: String],
            fields.count == 2, fields["ref_id"] == reference
        else { return nil }
        let key = proposal.name == "desktop_type" ? "text" : "value"
        guard fields[key] == Self.token else { return nil }
        fields[key] = String(text.dropFirst(prefix.count).prefix(while: { $0 != closing }))
        guard let data = try? JSONEncoder().encode(fields) else { return nil }
        return SkydiveProposal(name: proposal.name, arguments: data)
    }
}
