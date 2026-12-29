import Foundation
import Observation

/// Day-by-day dictation numbers for Home and Insights, counted on this Mac only. It holds counts and
/// app names, never words, so it outlasts the 30 days that History keeps text.
@MainActor
@Observable
package final class DictationUsage {
    /// Typing speeds that saved time is estimated against, a minute.
    nonisolated package static let typedWords = 40.0
    nonisolated package static let typedCharacters = 50.0
    /// The first hour of each part of the day on the Insights grid.
    nonisolated package static let slotStarts = [0, 6, 9, 12, 15, 18, 21]

    /// Day names in the file stay readable to a Mac set to another calendar.
    package static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    package struct Day: Codable, Equatable, Sendable {
        /// Words in each part of the day.
        package var slots = Array(repeating: 0, count: DictationUsage.slotStarts.count)
        package var dictations = 0
        /// Words whose speaking time is known, the time they took, and the time typing them takes.
        package var timedWords = 0
        package var seconds = 0.0
        package var typingSeconds = 0.0
        /// Words by app, keyed by bundle identifier.
        package var apps: [String: Int] = [:]

        package var words: Int { slots.reduce(0, +) }

        package init() {}
    }

    package struct Saved: Codable, Equatable, Sendable {
        var version = 1
        /// When speaking time and apps began to be kept, in epoch seconds.
        package var since: Double
        /// Keyed by local calendar day, such as `2026-12-29`.
        package var days: [String: Day] = [:]
        package var appNames: [String: String] = [:]

        package init(since: Date) { self.since = since.timeIntervalSince1970 }
    }

    package struct Total: Equatable, Sendable {
        package var words = 0
        package var dictations = 0
        package var timedWords = 0
        package var seconds = 0.0
        package var typingSeconds = 0.0

        /// Shorter speaking times say little about someone's pace.
        nonisolated package static let enoughSeconds = 120.0
        package var wordsPerMinute: Int? {
            seconds >= Self.enoughSeconds ? Int((Double(timedWords) / seconds * 60).rounded()) : nil
        }
        /// Whole minutes against typing the same words; never negative.
        package var savedMinutes: Int? {
            seconds >= Self.enoughSeconds ? max(0, Int(((typingSeconds - seconds) / 60).rounded())) : nil
        }
    }

    package struct Point: Equatable, Sendable {
        package let date: Date
        package let day: Day
    }

    package struct AppShare: Equatable, Sendable {
        package let app: DictationApp
        package let words: Int
        /// Of the words whose app is known, 0 to 1.
        package let share: Double
    }

    package private(set) var saved: Saved
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let save: (Data) -> Void

    /// Without a saved file, count what History still has: its words and times, with no speaking
    /// time and no apps.
    package init(
        saved: Saved? = nil, history: [OpenHootInputHistory.Item] = [], now: Date = Date(),
        calendar: Calendar = DictationUsage.calendar, save: @escaping (Data) -> Void = { _ in }
    ) {
        self.saved = saved ?? Saved(since: now)
        self.calendar = calendar
        self.save = save
        guard saved == nil else { return }
        for item in history where item.assistant != true {
            add(item.text, at: Date(timeIntervalSince1970: item.at / 1000), seconds: item.seconds, app: item.app)
        }
        persist()
    }

    package static func decode(_ data: Data) throws -> Saved {
        try JSONDecoder().decode(Saved.self, from: data)
    }

    package func record(_ text: String, at: Date = Date(), seconds: Double?, app: DictationApp?) {
        guard add(text, at: at, seconds: seconds, app: app) else { return }
        persist()
    }

    @discardableResult
    private func add(_ text: String, at: Date, seconds: Double?, app: DictationApp?) -> Bool {
        let counts = OpenHootInputTally.counts(text)
        let words = counts.characters + counts.words
        guard words > 0 else { return false }
        let key = key(at)
        var day = saved.days[key] ?? Day()
        day.slots[slot(at)] += words
        day.dictations += 1
        if let seconds, seconds > 0 {
            day.timedWords += words
            day.seconds += seconds
            day.typingSeconds +=
                (Double(counts.words) / Self.typedWords + Double(counts.characters) / Self.typedCharacters) * 60
        }
        if let app {
            day.apps[app.bundleID, default: 0] += words
            saved.appNames[app.bundleID] = app.name
        }
        saved.days[key] = day
        return true
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(saved) else { return }
        save(data)
    }

    // MARK: Reading

    package var since: Date { Date(timeIntervalSince1970: saved.since) }

    /// The oldest day with a dictation.
    package var firstDay: Date? { saved.days.keys.min().flatMap(date) }

    /// The last `count` days, oldest first, ending on the day of `now`.
    package func days(_ count: Int, now: Date = Date()) -> [Point] {
        let today = calendar.startOfDay(for: now)
        return (0..<count).reversed().compactMap { back in
            calendar.date(byAdding: .day, value: -back, to: today).map {
                Point(date: $0, day: saved.days[key($0)] ?? Day())
            }
        }
    }

    package func total(_ count: Int, now: Date = Date()) -> Total { Self.total(days(count, now: now)) }

    private static func total(_ points: some Sequence<Point>) -> Total {
        points.reduce(into: Total()) { total, point in
            total.words += point.day.words
            total.dictations += point.day.dictations
            total.timedWords += point.day.timedWords
            total.seconds += point.day.seconds
            total.typingSeconds += point.day.typingSeconds
        }
    }

    /// The change in words against the same number of days before, in percent. Nil unless
    /// dictations go back that far and there is something to compare with.
    package func change(_ count: Int, now: Date = Date()) -> Int? {
        let points = days(count * 2, now: now)
        guard let start = points.first?.date, let firstDay, firstDay <= start else { return nil }
        let before = Self.total(points.prefix(count)).words
        guard before > 0 else { return nil }
        let words = Self.total(points.suffix(count)).words
        return Int((Double(words - before) / Double(before) * 100).rounded())
    }

    /// Days in a row with a dictation, up to today or, before today's first one, yesterday.
    package func streak(now: Date = Date()) -> Int {
        var day = calendar.startOfDay(for: now)
        if !active(day) { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        var count = 0
        while active(day), let before = calendar.date(byAdding: .day, value: -1, to: day) {
            count += 1
            day = before
        }
        return count
    }

    package var longestStreak: Int {
        var longest = 0
        var run = 0
        var previous: Date?
        for day in saved.days.filter({ $0.value.dictations > 0 }).keys.sorted().compactMap(date) {
            let follows = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) } == day
            run = follows ? run + 1 : 1
            longest = max(longest, run)
            previous = day
        }
        return longest
    }

    /// The apps with the most words in the last `count` days, most first.
    package func topApps(_ limit: Int, days count: Int = 30, now: Date = Date()) -> [AppShare] {
        var words: [String: Int] = [:]
        for point in days(count, now: now) { words.merge(point.day.apps, uniquingKeysWith: +) }
        let total = words.values.reduce(0, +)
        guard total > 0 else { return [] }
        return words.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(limit).map {
            AppShare(
                app: DictationApp(bundleID: $0.key, name: saved.appNames[$0.key] ?? $0.key), words: $0.value,
                share: Double($0.value) / Double(total))
        }
    }

    /// When speaking time and apps began to be kept, if the last `count` days reach back further.
    package func partlyKept(_ count: Int, now: Date = Date()) -> Date? {
        guard let first = calendar.date(byAdding: .day, value: 1 - count, to: calendar.startOfDay(for: now)),
            first < calendar.startOfDay(for: since)
        else { return nil }
        return since
    }

    /// The last days as Insights draws them: a column for each day, a square for each part of it.
    package struct Grid: Equatable, Sendable {
        package let days: [Point]
        /// 0 without words, else 1 to 4 by rank, so one very long day does not make the others look empty.
        package let levels: [[Int]]
        package let activeDays: Int
        /// The first dictation's day, or the first one here when dictations go back further.
        package let since: Date?
        /// The part of the day with the most words, the earlier one when two are equal.
        package let busiestSlot: Int?
        /// The part of the last day that `now` is in; the later ones have not begun.
        package let currentSlot: Int

        package func hasBegun(day: Int, slot: Int) -> Bool { day < days.count - 1 || slot <= currentSlot }
    }

    package func grid(_ count: Int = 50, now: Date = Date()) -> Grid {
        let days = days(count, now: now)
        let slots = days.map(\.day.slots)
        let totals = Self.slotStarts.indices.map { slot in slots.reduce(0) { $0 + $1[slot] } }
        let busiest = totals.indices.max { totals[$0] < totals[$1] }
        return Grid(
            days: days, levels: Self.levels(slots), activeDays: days.count { $0.day.dictations > 0 },
            since: firstDay.map { first in max(first, days.first?.date ?? first) },
            busiestSlot: busiest.flatMap { totals[$0] > 0 ? $0 : nil }, currentSlot: slot(now))
    }

    /// The share of squares with words that have no more words than this one, in quarters.
    nonisolated package static func levels(_ slots: [[Int]]) -> [[Int]] {
        let filled = slots.joined().filter { $0 > 0 }.sorted()
        var rank: [Int: Int] = [:]
        for (index, words) in filled.enumerated() { rank[words] = index + 1 }
        return slots.map { $0.map { words in rank[words].map { (4 * $0 + filled.count - 1) / filled.count } ?? 0 } }
    }

    private func active(_ day: Date) -> Bool { (saved.days[key(day)]?.dictations ?? 0) > 0 }

    private func slot(_ date: Date) -> Int {
        let hour = calendar.component(.hour, from: date)
        return Self.slotStarts.lastIndex { $0 <= hour } ?? 0
    }

    private func key(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func date(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
