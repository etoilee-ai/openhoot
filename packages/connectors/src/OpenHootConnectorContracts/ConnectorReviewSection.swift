import Foundation

/// A document and its review labels have separate rendering boundaries. The relay's summary
/// stays readable to older clients: every literal line is a Markdown block quote under its role.
public struct ConnectorReviewSection: Equatable, Sendable {
    public enum Role: String, Sendable {
        case page = "Page"
        case edit = "Edit"
        case title = "Title"
        case fields = "Properties"
        case document = "Content"
        case current = "Current text"
        case replacement = "New text"
        case recipient = "To"
        case sender = "From"
        case signature = "Signature"
        case detail = "Detail"
    }

    public let role: Role
    public let text: String

    package init(_ role: Role, _ text: String) {
        self.role = role
        self.text = text
    }

    public var isMarkdown: Bool { role == .document || role == .current || role == .replacement }

    package static func detail(_ label: String, _ value: String) -> Self {
        Self(.detail, label + "\n" + value)
    }

    public var labeledDetail: (label: String, value: String)? {
        guard role == .detail, let end = text.firstIndex(of: "\n") else { return nil }
        return (String(text[..<end]), String(text[text.index(after: end)...]))
    }

    package static func summary(_ sections: [Self]) -> String {
        sections.map { section in
            let quoted = lines(section.text).map { "> " + $0 }.joined(separator: "\n")
            return "## " + section.role.rawValue + "\n" + quoted
        }.joined(separator: "\n\n")
    }

    package static func read(_ summary: String) -> [Self]? {
        var sections: [Self] = []
        for block in lines(summary).split(separator: "", omittingEmptySubsequences: false) {
            guard let heading = block.first, heading.hasPrefix("## "),
                let role = Role(rawValue: String(heading.dropFirst(3))), block.count > 1
            else { return nil }
            let body = block.dropFirst()
            guard body.allSatisfy({ $0.utf8.starts(with: "> ".utf8) }) else { return nil }
            let text = body.map { String(decoding: $0.utf8.dropFirst(2), as: UTF8.self) }.joined(separator: "\n")
            sections.append(Self(role, text))
        }
        return sections.isEmpty ? nil : sections
    }

    // Split on the LF byte so CRLF, other Unicode separators and trailing whitespace round-trip.
    private static func lines(_ text: String) -> [String] {
        text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }
}
