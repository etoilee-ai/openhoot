import Foundation

/// What History lists: a kind, the app that received the text and words to find.
package struct HistoryFilter: Hashable, Sendable {
    package var kind: OpenHootHistory.Kind?
    /// A bundle identifier. Spoken tasks have no app, so it rests while only they show.
    package var app: String?
    package var query = ""

    package init(kind: OpenHootHistory.Kind? = nil, app: String? = nil, query: String = "") {
        self.kind = kind
        self.app = app
        self.query = query
    }

    package var words: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    package func entries(in all: [OpenHootHistory.Entry]) -> [OpenHootHistory.Entry] {
        let app = shownApp(in: all)
        let words = words
        return all.filter { entry in
            (kind == nil || entry.kind == kind) && (app == nil || entry.input?.app == app)
                && (words.isEmpty || !Self.matches(of: words, in: entry.said).isEmpty)
        }
    }

    /// The chosen app while it applies: not to spoken tasks, nor after its last record is gone.
    package func shownApp(in all: [OpenHootHistory.Entry]) -> String? {
        guard kind != .task, let app, all.contains(where: { $0.input?.app == app }) else { return nil }
        return app
    }

    /// The apps that received text, the most used first.
    package static func apps(in all: [OpenHootHistory.Entry]) -> [(app: String, count: Int)] {
        Dictionary(grouping: all.compactMap { $0.input?.app }) { $0 }
            .map { (app: $0.key, count: $0.value.count) }
            .sorted { ($1.count, $0.app) < ($0.count, $1.app) }
    }

    /// Case, accents and full-width letters make no difference.
    package static func matches(of words: String, in text: String) -> [Range<String.Index>] {
        guard !words.isEmpty else { return [] }
        var found: [Range<String.Index>] = []
        var start = text.startIndex
        while start < text.endIndex,
            let range = text.range(
                of: words, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                range: start..<text.endIndex), !range.isEmpty
        {
            found.append(range)
            start = range.upperBound
        }
        return found
    }
}
