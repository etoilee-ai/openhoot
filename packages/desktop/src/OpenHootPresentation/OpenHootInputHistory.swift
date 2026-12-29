import Foundation
import Observation

/// The app a dictation went to, named as macOS named it at the time.
package struct DictationApp: Codable, Equatable, Hashable, Sendable {
    package let bundleID: String
    package let name: String

    package init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// Every dictation that was typed in or copied, kept on this Mac only for 30 days (owner
/// 2026-12-02): 语音记录 lists it beside the spoken tasks, each
/// with a copy button. The app excludes private dictation even if it was pasted.
/// This type only says what to save.
@MainActor
@Observable
package final class OpenHootInputHistory {
    package struct Item: Codable, Equatable, Identifiable, Sendable {
        /// The dictation's id.
        package let id: String
        /// What was typed or copied.
        package let text: String
        /// Epoch milliseconds, like task times.
        package let at: Double
        /// The words as recognised, before polish, the dictionary and proofreading. Nil in records
        /// saved by earlier versions, which kept only the text and the time.
        package let spoken: String?
        /// How long the person spoke.
        package let seconds: Double?
        /// The app the words went to.
        package let app: DictationApp?
        /// Voice Assistant wrote the text for the person, who said something else.
        package let assistant: Bool?

        package init(
            id: String, text: String, at: Double, spoken: String? = nil, seconds: Double? = nil,
            app: DictationApp? = nil, assistant: Bool? = nil
        ) {
            self.id = id
            self.text = text
            self.at = at
            self.spoken = spoken
            self.seconds = seconds
            self.app = app
            self.assistant = assistant
        }
    }

    private struct Saved: Codable {
        var version = 1
        var items: [Item]
    }

    /// How long a dictation stays listed.
    package static let keptFor: TimeInterval = 30 * 24 * 60 * 60

    package private(set) var items: [Item]
    /// The dictation whose recording was saved last. Its text is listed a moment earlier.
    package private(set) var recorded: String?
    @ObservationIgnored private let save: (Data) -> Void

    /// Older items are dropped at once, from the list and from the saved file.
    package init(
        items: [Item] = [], now: Date = Date(), save: @escaping (Data) -> Void = { _ in }
    ) {
        let recent = Self.recent(items, at: now)
        self.items = recent
        self.save = save
        if recent.count < items.count { persist() }
    }

    package static func decode(_ data: Data) throws -> [Item] {
        try JSONDecoder().decode(Saved.self, from: data).items
    }

    /// Keeps a dictation's text once; empty text is not kept.
    package func record(
        _ text: String, id: String, at: Date = Date(), spoken: String? = nil, seconds: Double? = nil,
        app: DictationApp? = nil, assistant: Bool? = nil
    ) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !items.contains(where: { $0.id == id }) else { return }
        items = Self.recent(items, at: at)
        items.append(
            Item(
                id: id, text: text, at: at.timeIntervalSince1970 * 1000,
                spoken: spoken?.trimmingCharacters(in: .whitespacesAndNewlines), seconds: seconds, app: app,
                assistant: assistant))
        persist()
    }

    package func recordingSaved(_ id: String) { recorded = id }

    /// Apply a verified correction or its undo only to the original, still-present delivery.
    package func revise(id: String, from expected: String, to text: String) {
        guard !text.isEmpty, let index = items.firstIndex(where: { $0.id == id }),
            items[index].text.utf16.elementsEqual(expected.utf16)
        else { return }
        let item = items[index]
        items[index] = Item(
            id: id, text: text, at: item.at, spoken: item.spoken, seconds: item.seconds, app: item.app,
            assistant: item.assistant)
        persist()
    }

    /// Delete one dictation at the person's request. Home and Insights keep its numbers, which
    /// hold no words.
    package func remove(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        persist()
    }

    /// Drops dictations kept longer than `keptFor` while OpenHoot keeps running.
    package func expire(at now: Date = Date()) {
        let recent = Self.recent(items, at: now)
        guard recent.count < items.count else { return }
        items = recent
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(Saved(items: items)) else { return }
        save(data)
    }

    private static func recent(_ items: [Item], at now: Date) -> [Item] {
        let oldest = (now.timeIntervalSince1970 - keptFor) * 1000
        return items.filter { $0.at >= oldest }
    }
}
