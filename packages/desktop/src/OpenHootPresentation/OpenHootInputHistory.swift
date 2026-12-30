import Foundation
import Observation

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

        /// Entries predating delivery tracking have no source.
        package let countsAsDictation: Bool?

        package init(id: String, text: String, at: Double, countsAsDictation: Bool? = nil) {
            self.countsAsDictation = countsAsDictation
            self.id = id
            self.text = text
            self.at = at
        }
    }

    private struct Saved: Codable {
        var version = 1
        var items: [Item]
    }

    /// How long a dictation stays listed.
    package static let keptFor: TimeInterval = 30 * 24 * 60 * 60

    package private(set) var items: [Item]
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
    package func record(_ text: String, id: String, at: Date = Date(), countsAsDictation: Bool = true) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !items.contains(where: { $0.id == id }) else { return }
        items = Self.recent(items, at: at)
        items.append(
            Item(id: id, text: text, at: at.timeIntervalSince1970 * 1000, countsAsDictation: countsAsDictation))
        persist()
    }

    /// Apply a verified correction or its undo only to the original, still-present delivery.
    @discardableResult
    package func revise(id: String, from expected: String, to text: String) -> Bool {
        guard !text.isEmpty, let index = items.firstIndex(where: { $0.id == id }),
            items[index].text.utf16.elementsEqual(expected.utf16)
        else { return false }
        items[index] = Item(id: id, text: text, at: items[index].at, countsAsDictation: items[index].countsAsDictation)
        persist()
        return true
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
