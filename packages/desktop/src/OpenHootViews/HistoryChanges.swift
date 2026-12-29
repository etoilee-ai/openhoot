import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// History's marks inside a text: what was searched for in bold, and what changed between the words
/// as spoken and the final text, in black and grey only.
enum HistoryText {
    /// The words searched for in bold, in a text of this size.
    static func marked(_ text: String, words: String, size: CGFloat) -> AttributedString {
        var marked = AttributedString(text)
        bold(words, in: text, of: &marked, size: size)
        return marked
    }

    /// The final text with a pale line under what was not said that way.
    static func polished(_ text: String, changes: DictationChanges?, words: String, size: CGFloat) -> AttributedString {
        guard let changes, changes.changed, !changes.rewritten else { return marked(text, words: words, size: size) }
        var polished = AttributedString()
        for part in changes.parts where part.kind != .removed {
            polished += decorated(part) { $0.underlineStyle = .init(color: MainTheme.strongLine) }
        }
        bold(words, in: text, of: &polished, size: size)
        return polished
    }

    /// Removed words struck through before the ones that took their place.
    static func changed(_ changes: DictationChanges) -> AttributedString {
        var changed = AttributedString()
        let parts = changes.drawn
        for (index, part) in parts.enumerated() {
            if part.kind == .added, index > 0, parts[index - 1].kind == .removed,
                parts[index - 1].text.last?.isWhitespace == false, part.text.first?.isWhitespace == false
            {
                changed += AttributedString("\u{2009}")
            }
            changed += decorated(part) {
                if part.kind == .removed {
                    $0.strikethroughStyle = .init(color: MainTheme.muted)
                    $0.foregroundColor = MainTheme.muted
                } else {
                    $0.underlineStyle = .init(color: MainTheme.text)
                }
            }
        }
        return changed
    }

    /// `changed` for VoiceOver, which does not read lines.
    static func described(_ changes: DictationChanges) -> String {
        changes.drawn.map { part in
            switch part.kind {
            case .same: part.text
            case .removed: L10n.text("（删去：\(part.text)）", "(removed: \(part.text))")
            case .added: L10n.text("（改为：\(part.text)）", "(added: \(part.text))")
            }
        }.joined()
    }

    /// Only the words of a change carry its line, not the spaces around them.
    private static func decorated(
        _ part: DictationChanges.Part, _ decorate: (inout AttributedString) -> Void
    ) -> AttributedString {
        guard part.kind != .same, let first = part.text.firstIndex(where: { !$0.isWhitespace }),
            let last = part.text.lastIndex(where: { !$0.isWhitespace })
        else { return AttributedString(part.text) }
        var words = AttributedString(part.text[first...last])
        decorate(&words)
        return AttributedString(part.text[..<first]) + words
            + AttributedString(part.text[part.text.index(after: last)...])
    }

    private static func bold(_ words: String, in text: String, of marked: inout AttributedString, size: CGFloat) {
        for range in OpenHootHistory.matches(words, in: text) {
            guard let range = Range(range, in: marked) else { continue }
            marked[range].font = .system(size: size, weight: .bold)
        }
    }
}

/// The ways to read an entry.
enum HistoryVersion: Hashable {
    case polished
    case changes
    case spoken
}

extension OpenHootHistory.TextSize {
    var points: CGFloat {
        switch self {
        case .large: 28
        case .medium: 20
        case .small: 16
        }
    }

    fileprivate var lineSpacing: CGFloat { self == .large ? 4.5 : 6 }
    fileprivate var tracking: CGFloat { self == .large ? -0.5 : 0 }
}

/// The text of the open entry. Every version keeps the size of the final text, so nothing jumps
/// between them.
struct HistoryWords: View {
    let entry: OpenHootHistory.Entry
    let changes: DictationChanges?
    let version: HistoryVersion
    let words: String

    var body: some View {
        let size = OpenHootHistory.TextSize(entry.said)
        switch version {
        case .polished:
            text(HistoryText.polished(entry.said, changes: changes, words: words, size: size.points), size)
        case .changes:
            if let changes, changes.rewritten {
                VStack(alignment: .leading, spacing: 20) {
                    block(L10n.text("原话", "As spoken"), entry.spoken ?? "", size)
                    block(L10n.text("润色后", "Polished"), entry.said, size)
                }
            } else if let changes {
                text(HistoryText.changed(changes), size).accessibilityLabel(HistoryText.described(changes))
            }
        case .spoken:
            text(AttributedString(entry.spoken ?? ""), size)
        }
    }

    private func block(_ title: String, _ words: String, _ size: OpenHootHistory.TextSize) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(MainTheme.muted)
            text(AttributedString(words), size)
        }
    }

    private func text(_ words: AttributedString, _ size: OpenHootHistory.TextSize) -> some View {
        var words = words
        words.tracking = size.tracking
        // Negative tracking clips the last glyph of large text.
        if let last = words.characters.indices.last { words[last...].tracking = 0 }
        return Text(words).font(.system(size: size.points, weight: .medium)).lineSpacing(size.lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}
