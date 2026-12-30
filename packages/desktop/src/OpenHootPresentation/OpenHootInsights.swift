import Foundation
import Observation
import OpenHootInterface

/// What Insights counts: numbers for each day, on this Mac only. It keeps no words; private
/// dictation is never passed to it. Days follow the clock where the person was speaking.
@MainActor
@Observable
package final class OpenHootInsights {
    package struct Day: Codable, Equatable, Sendable {
        package var dictations = 0
        package var words = 0
        /// Words whose speaking time is known. Dictations carried over from History have none.
        package var timedWords = 0
        package var seconds = 0.0
        /// Words by the hour of the day they were spoken in.
        package var hours: [Int: Int] = [:]
        /// Words by the bundle identifier of the app they were typed in, for `appDays`.
        package var apps: [String: Int] = [:]
    }

    private struct Saved: Codable {
        var version = 1
        var days: [String: Day]
    }

    /// Retain app identifiers only as long as the largest selectable range.
    package nonisolated static let appDays = 30

    package private(set) var days: [String: Day]
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let save: (Data) throws -> Void
    @ObservationIgnored private var needsSave = false

    package init(
        days: [String: Day] = [:], calendar: Calendar = OpenHootInsights.calendar, now: Date = Date(),
        save: @escaping (Data) throws -> Void = { _ in }
    ) {
        self.days = days
        self.calendar = calendar
        self.save = save
        expireApps(at: now)
    }

    /// The first run starts from the dictations History still keeps. Their speaking time and app
    /// were never recorded, so neither is guessed.
    package convenience init(
        history: [OpenHootInputHistory.Item], calendar: Calendar = OpenHootInsights.calendar,
        save: @escaping (Data) throws -> Void = { _ in }
    ) {
        var days: [String: Day] = [:]
        for item in history where item.countsAsDictation != false {
            Self.add(
                OpenHootInputTally.count(item.text), at: Date(timeIntervalSince1970: item.at / 1000),
                in: calendar, to: &days)
        }
        self.init(days: days, calendar: calendar, save: save)
        // Mark the import complete even if History is empty. Later entries can include task output.
        persist()
    }

    /// Follows the Mac's time zone, always in the Gregorian calendar.
    package nonisolated static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    package static func decode(_ data: Data) throws -> [String: Day] {
        try JSONDecoder().decode(Saved.self, from: data).days
    }

    /// Held only for the active correction and its Undo. Neither text nor a history ID is persisted.
    package struct Delivery {
        fileprivate let day: String
        fileprivate let hour: Int
        fileprivate let timed: Bool
        fileprivate let app: String?
    }

    /// A delivered dictation: how much was said, for how long, and the app that received it.
    @discardableResult
    package func record(_ text: String, spoken: TimeInterval, app: String?, at: Date = Date()) -> Delivery? {
        let words = OpenHootInputTally.count(text)
        guard words > 0 else { return nil }
        Self.add(words, at: at, in: calendar, to: &days, spoken: spoken, app: app)
        removeExpiredApps(at: at)
        persist()
        return Delivery(
            day: Self.key(at, in: calendar), hour: calendar.component(.hour, from: at),
            timed: spoken.isFinite && spoken > 0, app: app)
    }

    /// A verified edit changes the original word counts, never elapsed time or the number of dictations.
    package func revise(_ delivery: Delivery, by delta: Int) {
        guard delta != 0, var day = days[delivery.day], let words = day.hours[delivery.hour] else { return }
        day.words += delta
        day.hours[delivery.hour] = words + delta
        if delivery.timed { day.timedWords += delta }
        if let app = delivery.app, let count = day.apps[app] { day.apps[app] = count + delta }
        days[delivery.day] = day
        persist()
    }

    /// Keep the same calendar days as the app ranking, even if dictation has stopped.
    package func expireApps(at now: Date = Date()) {
        if removeExpiredApps(at: now) || needsSave { persist() }
    }

    @discardableResult
    private func removeExpiredApps(at now: Date) -> Bool {
        guard let oldest = calendar.date(byAdding: .day, value: 1 - Self.appDays, to: now) else { return false }
        let cutoff = Self.key(oldest, in: calendar)
        var changed = false
        for (key, day) in days where key < cutoff && !day.apps.isEmpty {
            days[key]?.apps = [:]
            changed = true
        }
        return changed
    }

    private static func add(
        _ words: Int, at: Date, in calendar: Calendar, to days: inout [String: Day],
        spoken: TimeInterval? = nil, app: String? = nil
    ) {
        guard words > 0 else { return }
        var day = days[key(at, in: calendar)] ?? Day()
        day.dictations += 1
        day.words += words
        day.hours[calendar.component(.hour, from: at), default: 0] += words
        if let spoken, spoken.isFinite, spoken > 0 {
            day.timedWords += words
            day.seconds += spoken
        }
        if let app { day.apps[app, default: 0] += words }
        days[key(at, in: calendar)] = day
    }

    /// 2026-12-30, which also sorts by date.
    package nonisolated static func key(_ date: Date, in calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func persist() {
        do {
            try save(JSONEncoder().encode(Saved(days: days)))
            needsSave = false
        } catch {
            // The next hourly cleanup must retry even if no further identifiers expire.
            needsSave = true
        }
    }

    package func overview(_ range: InsightsOverview.Range, columns: Int, now: Date = Date()) -> InsightsOverview {
        InsightsOverview(days, range: range, columns: columns, now: now, calendar: calendar)
    }
}

/// The Insights page's numbers, worked out from the days.
package struct InsightsOverview: Equatable, Sendable {
    package enum Range: Int, CaseIterable, Identifiable, Sendable {
        case week = 7
        case month = 30

        package var id: Self { self }
        package var title: String { L10n.text("\(rawValue) 天", "\(rawValue) days") }
    }

    /// One time of one day in the grid.
    package struct Cell: Equatable, Sendable {
        package let day: Date
        package let slot: Int
        package let words: Int
        /// 0 for nothing, then the quarter its words rank in among the times with words.
        package var level = 0
        /// Later today than now.
        package let isLater: Bool
    }

    package struct App: Equatable, Sendable {
        package let bundleID: String
        package let words: Int
        /// Of words with a known destination within the selected range.
        package let share: Double
    }

    package struct OtherApps: Equatable, Sendable {
        package let count: Int
        package let words: Int
        package let share: Double
    }

    package static let mostApps = 5

    /// The night, then three hours each.
    package static let slots: [Swift.Range<Int>] = [0..<6, 6..<9, 9..<12, 12..<15, 15..<18, 18..<21, 21..<24]
    package private(set) var words = 0
    package private(set) var timedWords = 0
    package private(set) var dictations = 0
    /// Unknown when all the dictations in the range came from History.
    package private(set) var seconds: TimeInterval?
    /// Only words recorded with a duration belong in these two calculations.
    package private(set) var pace: Int?
    package private(set) var savedSeconds: TimeInterval?
    package var partlyTimed: Bool { timedWords < words }
    /// Oldest day first, each day's `slots` in order.
    package private(set) var grid: [Cell] = []
    package private(set) var activeDays = 0
    package private(set) var busiest: Int?
    /// Days in a row up to today, or to yesterday while today has none yet.
    package private(set) var streak = 0
    package private(set) var longest = 0
    /// Most words first: every app up to `mostApps`, or one fewer when `otherApps` takes the last place.
    package private(set) var apps: [App] = []
    /// The apps past those, summed.
    package private(set) var otherApps: OtherApps?

    package init(
        _ days: [String: OpenHootInsights.Day], range: Range, columns: Int, now: Date, calendar: Calendar
    ) {
        let today = calendar.startOfDay(for: now)
        func date(_ back: Int) -> Date { calendar.date(byAdding: .day, value: -back, to: today) ?? today }
        func day(_ back: Int) -> OpenHootInsights.Day? { days[OpenHootInsights.key(date(back), in: calendar)] }

        var byApp: [String: Int] = [:]
        var seconds = 0.0
        for back in 0..<range.rawValue {
            guard let day = day(back) else { continue }
            dictations += day.dictations
            words += day.words
            if day.timedWords > 0, day.seconds.isFinite, day.seconds > 0 {
                timedWords += day.timedWords
                seconds += day.seconds
            }
            byApp.merge(day.apps, uniquingKeysWith: +)
        }
        if seconds > 0 {
            self.seconds = seconds
            pace = Int(exactly: (Double(timedWords) * 60 / seconds).rounded())
            savedSeconds = max(0, Double(timedWords) * 60 / OpenHootInputTally.typingPerMinute - seconds)
        } else if dictations == 0 {
            self.seconds = 0
        }

        let hour = calendar.component(.hour, from: now)
        for back in stride(from: max(1, columns) - 1, through: 0, by: -1) {
            let hours = day(back)?.hours ?? [:]
            if day(back) != nil { activeDays += 1 }
            for (slot, span) in Self.slots.enumerated() {
                let count = hours.reduce(0) { span.contains($1.key) ? $0 + $1.value : $0 }
                // A time zone change can move the clock behind an existing entry.
                grid.append(
                    Cell(
                        day: date(back), slot: slot, words: count,
                        isLater: count == 0 && back == 0 && span.lowerBound > hour))
            }
        }
        let ranked = grid.map(\.words).filter { $0 > 0 }.sorted()
        for index in grid.indices where grid[index].words > 0 {
            let atMost = (ranked.lastIndex { $0 <= grid[index].words } ?? 0) + 1
            grid[index].level = (4 * atMost + ranked.count - 1) / ranked.count
        }
        let bySlot = Self.slots.indices.map { slot in grid.reduce(0) { $1.slot == slot ? $0 + $1.words : $0 } }
        if let most = bySlot.max(), most > 0 { busiest = bySlot.firstIndex(of: most) }

        var back = day(0) == nil ? 1 : 0
        while day(back) != nil {
            streak += 1
            back += 1
        }
        var run = 0
        var previous: Date?
        for key in days.keys.sorted() {
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                date <= today
            else { continue }
            let follows = previous.flatMap { calendar.dateComponents([.day], from: $0, to: date).day } == 1
            run = follows ? run + 1 : 1
            longest = max(longest, run)
            previous = date
        }

        byApp = byApp.filter { $0.value > 0 }
        let typed = byApp.values.reduce(0, +)
        let ranking = byApp.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map {
            App(bundleID: $0.key, words: $0.value, share: Double($0.value) / Double(typed))
        }
        apps = Array(ranking.prefix(ranking.count > Self.mostApps ? Self.mostApps - 1 : Self.mostApps))
        let others = ranking.dropFirst(apps.count)
        if !others.isEmpty {
            let words = others.reduce(0) { $0 + $1.words }
            otherApps = OtherApps(count: others.count, words: words, share: Double(words) / Double(typed))
        }
    }
}
