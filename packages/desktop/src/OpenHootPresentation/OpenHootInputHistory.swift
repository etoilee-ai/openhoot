import Foundation
import Observation
import OpenHootInterface

/// Every dictation that was typed in or copied, kept on this Mac only (owner 2026-12-02) for as
/// long as the person chose: 语音记录 lists it beside the spoken tasks, each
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

        /// The words as recognized, kept only while they differ from `text`.
        package fileprivate(set) var spoken: String?
        /// The bundle identifier of the app that received the text.
        package let app: String?
        /// How long the person spoke.
        package let seconds: Double?
        /// The microphone recording was saved with this dictation.
        package fileprivate(set) var recorded: Bool?

        package init(
            id: String, text: String, at: Double, countsAsDictation: Bool? = nil, spoken: String? = nil,
            app: String? = nil, seconds: Double? = nil, recorded: Bool? = nil
        ) {
            self.countsAsDictation = countsAsDictation
            self.id = id
            self.text = text
            self.at = at
            self.spoken = spoken == text ? nil : spoken
            self.app = app
            self.seconds = seconds
            self.recorded = recorded
        }

        fileprivate func revised(to text: String) -> Item {
            Item(
                id: id, text: text, at: at, countsAsDictation: countsAsDictation, spoken: spoken ?? self.text,
                app: app, seconds: seconds, recorded: recorded)
        }
    }

    private struct Saved: Codable {
        var version = 1
        var items: [Item]
    }

    package private(set) var retention: RecordingRetention
    package private(set) var items: [Item]
    @ObservationIgnored private let save: (Data) -> Void

    /// Older items are dropped at once, from the list and from the saved file.
    package init(
        items: [Item] = [], retention: RecordingRetention = .week, now: Date = Date(),
        save: @escaping (Data) -> Void = { _ in }
    ) {
        let recent = Self.recent(items, at: now, retention: retention)
        self.items = recent
        self.retention = retention
        self.save = save
        if recent != items { persist() }
    }

    package static func decode(_ data: Data) throws -> [Item] {
        try JSONDecoder().decode(Saved.self, from: data).items
    }

    /// Keeps a dictation's text once; empty text is not kept.
    package func record(
        _ text: String, id: String, at: Date = Date(), countsAsDictation: Bool = true, spoken: String? = nil,
        app: String? = nil, seconds: Double? = nil
    ) {
        let spoken = spoken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !items.contains(where: { $0.id == id }) else { return }
        items = Self.recent(items, at: at, retention: retention)
        items.append(
            Item(
                id: id, text: text, at: at.timeIntervalSince1970 * 1000, countsAsDictation: countsAsDictation,
                spoken: spoken?.isEmpty == false ? spoken : nil, app: app, seconds: seconds))
        persist()
    }

    /// The recording is on disk. False when its dictation was deleted meanwhile.
    @discardableResult
    package func attachRecording(id: String) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        items[index].recorded = true
        persist()
        return true
    }

    package func delete(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        persist()
    }

    /// Apply a verified correction or its undo only to the original, still-present delivery.
    @discardableResult
    package func revise(id: String, from expected: String, to text: String) -> Bool {
        guard !text.isEmpty, let index = items.firstIndex(where: { $0.id == id }),
            items[index].text.utf16.elementsEqual(expected.utf16)
        else { return false }
        items[index] = items[index].revised(to: text)
        persist()
        return true
    }

    /// A shorter time applies at once.
    package func retain(_ retention: RecordingRetention, now: Date = Date()) {
        self.retention = retention
        expire(at: now)
    }

    /// Whether changing to `retention` removes anything now.
    package func loses(to retention: RecordingRetention, now: Date = Date()) -> Bool {
        Self.recent(items, at: now, retention: retention) != items
    }

    /// Drops what is past its time while OpenHoot keeps running.
    package func expire(at now: Date = Date()) {
        let recent = Self.recent(items, at: now, retention: retention)
        guard recent != items else { return }
        items = recent
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(Saved(items: items)) else { return }
        save(data)
    }

    private static func recent(_ items: [Item], at now: Date, retention: RecordingRetention) -> [Item] {
        func isKept(_ item: Item, for time: TimeInterval?) -> Bool {
            time.map { item.at >= (now.timeIntervalSince1970 - $0) * 1000 } ?? true
        }
        return items.filter { isKept($0, for: retention.words) }.map { item in
            guard item.recorded == true, !isKept(item, for: retention.recordings) else { return item }
            var item = item
            item.recorded = nil
            return item
        }
    }
}
