import Foundation
import OpenHootContracts

/// 语音记录 (History): everything the person said, newest first — spoken tasks with the task they
/// became, and dictations with the text typed or copied (owner 2026-12-02).
/// Records of earlier whole-meeting captures are not listed.
package enum OpenHootHistory {
    package enum Kind: Equatable, Sendable {
        case task
        case input
    }

    package struct Entry: Identifiable, Equatable {
        /// For a spoken task, the first task the words became, which the entry opens; for a voice
        /// input, its own id.
        package let id: String
        package let kind: Kind
        package let said: String
        /// Epoch milliseconds.
        package let at: Double
        package let taskIDs: [String]
        /// A dictation's words as recognised, its speaking time and the app it went to. Nil for
        /// spoken tasks and for records saved before OpenHoot kept them.
        package var spoken: String?
        package var seconds: Double?
        package var app: DictationApp?
        /// Text that Voice Assistant wrote.
        package var assistant = false
    }

    /// OpenHoot tasks and dictations in one list, newest first.
    package static func entries(_ tasks: [TaskSnapshot], inputs: [OpenHootInputHistory.Item])
        -> [Entry]
    {
        let typed = inputs.map {
            Entry(
                id: $0.id, kind: .input, said: $0.text, at: $0.at, taskIDs: [], spoken: $0.spoken,
                seconds: $0.seconds, app: $0.app, assistant: $0.assistant == true)
        }
        return (entries(tasks) + typed).sorted { $0.at > $1.at }
    }

    /// One entry per thing said as a spoken task: tasks dispatched from the same words within a
    /// minute share it.
    package static func entries(_ tasks: [TaskSnapshot]) -> [Entry] {
        var entries: [Entry] = []
        let ordered = tasks.filter { $0.source == nil }.sorted { $0.startedAt > $1.startedAt }
        for task in ordered {
            let said = (task.sources?.first?.quote ?? task.dispatchText)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !said.isEmpty else { continue }
            if let index = entries.firstIndex(where: {
                $0.said == said && abs($0.at - task.startedAt) < 60_000
            }) {
                let entry = entries[index]
                entries[index] = Entry(
                    id: task.id, kind: .task, said: said, at: min(entry.at, task.startedAt),
                    taskIDs: [task.id] + entry.taskIDs)
            } else {
                entries.append(
                    Entry(
                        id: task.id, kind: .task, said: said, at: task.startedAt,
                        taskIDs: [task.id]))
            }
        }
        return entries
    }
}

extension OpenHootHistory.Entry {
    /// Said to Voice Assistant, or written by it.
    package var byAssistant: Bool { kind == .task || assistant }

    /// Saved by a version that kept only the text and the time.
    package var textOnly: Bool { kind == .input && !assistant && spoken == nil && seconds == nil && app == nil }

    /// Enough for two lines of a list, on one line.
    package var preview: String {
        String(said.prefix(200)).split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}

/// What the History page lists, and which entry it opens.
extension OpenHootHistory {
    package enum Filter: CaseIterable, Sendable {
        case all
        case dictation
        case assistant

        package func includes(_ entry: Entry) -> Bool {
            switch self {
            case .all: true
            case .dictation: !entry.byAssistant
            case .assistant: entry.byAssistant
            }
        }
    }

    /// All three have to hold.
    package struct Query: Equatable, Sendable {
        package var filter = Filter.all
        /// The bundle identifier of the app the words went to; nil for every app.
        package var app: String?
        /// Looked for in the text and in the words as spoken.
        package var search = ""

        package init(filter: Filter = .all, app: String? = nil, search: String = "") {
            self.filter = filter
            self.app = app
            self.search = search
        }

        package var words: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

        package func includes(_ entry: Entry) -> Bool {
            guard filter.includes(entry), app == nil || entry.app?.bundleID == app else { return false }
            let words = words
            return words.isEmpty || OpenHootHistory.match(words, in: entry.said) != nil
                || entry.spoken.map { OpenHootHistory.match(words, in: $0) != nil } ?? false
        }
    }

    package struct Day: Identifiable, Equatable {
        /// The start of the day.
        package let id: Date
        package let entries: [Entry]
    }

    /// The entries a query leaves, by day in the order they came.
    package struct Listing: Equatable {
        package let entries: [Entry]
        package let days: [Day]

        package init(_ all: [Entry], query: Query = Query(), calendar: Calendar = .current) {
            entries = all.filter(query.includes)
            days = entries.chunked { calendar.startOfDay(for: Date(timeIntervalSince1970: $0.at / 1000)) }
                .map { Day(id: $0, entries: $1) }
        }

        /// The chosen entry, or the first one while a filter hides it.
        package func entry(_ chosen: String?) -> Entry? {
            chosen.flatMap { id in entries.first { $0.id == id } } ?? entries.first
        }

        /// The entry so many rows down, or up when negative; nil past either end.
        package func neighbour(of id: String, by step: Int) -> Entry? {
            guard let index = entries.firstIndex(where: { $0.id == id }), entries.indices.contains(index + step)
            else { return nil }
            return entries[index + step]
        }

        /// What to open once this one is deleted: the next one down, or the one above the last.
        package func successor(of id: String) -> String? {
            (neighbour(of: id, by: 1) ?? neighbour(of: id, by: -1))?.id
        }
    }

    package struct AppCount: Identifiable, Equatable {
        /// Named as in its latest dictation.
        package let app: DictationApp
        package let count: Int
        package var id: String { app.bundleID }
    }

    /// The apps the words went to, the most used first and the latest first among equals. Entries
    /// come newest first.
    package static func apps(_ entries: [Entry]) -> [AppCount] {
        var order: [DictationApp] = []
        var counts: [String: Int] = [:]
        for case let app? in entries.map(\.app) {
            if counts[app.bundleID] == nil { order.append(app) }
            counts[app.bundleID, default: 0] += 1
        }
        return order.enumerated().map {
            ($0.offset, AppCount(app: $0.element, count: counts[$0.element.bundleID] ?? 0))
        }
        .sorted { ($1.1.count, $0.0) < ($0.1.count, $1.0) }.map(\.1)
    }

    private static func match(_ words: String, in text: String, from start: String.Index? = nil) -> Range<String.Index>?
    {
        // Searching a Swift string takes several times as long, which typing in the search would show.
        Range(
            (text as NSString).range(
                of: words, options: [.caseInsensitive, .diacriticInsensitive],
                range: NSRange((start ?? text.startIndex)..<text.endIndex, in: text)), in: text)
    }

    /// Every place the words stand in a text, ignoring case and accents.
    package static func matches(_ words: String, in text: String) -> [Range<String.Index>] {
        guard !words.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        while let range = match(words, in: text, from: ranges.last?.upperBound), !range.isEmpty { ranges.append(range) }
        return ranges
    }

    /// Short dictations open in large type, long ones as a page of text.
    package enum TextSize: Equatable, Sendable {
        case large
        case medium
        case small

        /// Chinese, Japanese, Korean and full-width characters take the room of two others.
        package init(_ text: String) {
            var width = 0
            for scalar in text.unicodeScalars {
                width += scalar.value >= 0x2E80 ? 2 : 1
                if width > 480 { break }
            }
            self = width <= 160 ? .large : width <= 480 ? .medium : .small
        }
    }

    /// `0:09` or `12:30`.
    package static func clock(_ seconds: Double) -> String {
        let seconds = Int(max(0, seconds))
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}

extension Array {
    /// Neighbours with the same key, in order.
    fileprivate func chunked<Key: Equatable>(by key: (Element) -> Key) -> [(Key, [Element])] {
        reduce(into: []) { chunks, element in
            let key = key(element)
            if chunks.last?.0 == key {
                chunks[chunks.count - 1].1.append(element)
            } else {
                chunks.append((key, [element]))
            }
        }
    }
}
