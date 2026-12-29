import AppKit
import SwiftUI
import XCTest

@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// Insights over invented numbers.
@MainActor
final class InsightsPageTests: XCTestCase {
    private let calendar = DictationUsage.calendar

    private func date(_ month: Int, _ day: Int, _ hour: Int = 16, year: Int = 2027) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    /// Forty days that end on January 14, busiest in the morning. Speaking time and apps are known
    /// from January 4 on.
    private func usage(until now: Date, since: Date) -> DictationUsage {
        let words = [
            210, 0, 560, 480, 690, 130, 0, 620, 350, 500, 180, 640, 0, 520, 410, 730, 90, 0, 860, 300, 560, 0, 970,
            440, 615, 120, 0, 905, 335, 780, 260, 690, 0, 820, 310, 1_040, 540, 1_190, 405, 465,
        ]
        let apps = [
            ("com.apple.Notes", "Notes", 31), ("com.apple.MobileSMS", "Messages", 17),
            ("com.apple.Safari", "Safari", 15),
            ("com.apple.mail", "Mail", 11), ("com.apple.Terminal", "Terminal", 8), ("example.gone", "Sketchpad", 18),
        ]
        let shares = [0.03, 0.2, 1, 0.62, 0.8, 0.42, 0.28]
        var saved = DictationUsage.Saved(since: since)
        for app in apps { saved.appNames[app.0] = app.1 }
        var seed = 77
        func random() -> Double {
            seed = (seed * 16_807) % 2_147_483_647
            return Double(seed) / 2_147_483_647
        }
        let first = date(12, 6, 0, year: 2026)
        for (index, count) in words.enumerated() where count > 0 {
            let start = calendar.date(byAdding: .day, value: index, to: first)!
            guard start <= now else { break }
            let today = calendar.isDate(start, inSameDayAs: now)
            var weights = shares.enumerated().map { slot, share in
                random() < 0.22 || today && slot > 4 ? 0 : share * (0.25 + random())
            }
            if weights.allSatisfy({ $0 == 0 }) { weights[2] = 1 }
            var day = DictationUsage.Day()
            day.slots = weights.map { Int((Double(count) * $0 / weights.reduce(0, +)).rounded()) }
            day.dictations = max(1, count / 34)
            if start >= calendar.startOfDay(for: since), !calendar.isDate(since, inSameDayAs: now) {
                day.timedWords = day.words
                day.seconds = Double(day.words) / 140 * 60
                day.typingSeconds = Double(day.words) / 40 * 60
                for app in apps { day.apps[app.0] = count * app.2 / 100 }
            }
            let parts = calendar.dateComponents([.year, .month, .day], from: start)
            saved.days[String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)] = day
        }
        return DictationUsage(saved: saved)
    }

    private let words = ["OpenHoot", "林悦", "Sophie Durand", "release candidate", "canary release", "OKR"]
        .enumerated().map { DictationDictionary.Word(id: $0.element, word: $0.element, added: Double($0.offset)) }
    private let uses = [
        "OpenHoot": 41, "林悦": 26, "Sophie Durand": 17, "release candidate": 12, "canary release": 9, "OKR": 6,
    ]

    private func page(
        now: Date, since: Date, days: Int = 7, words: [DictationDictionary.Word]? = nil, width: CGFloat = 1_040,
        height: CGFloat = 720
    ) -> PagePreview {
        let records = DictationStores(
            usage: usage(until: now, since: since), dictionary: .init(words: words ?? self.words))
        // Without the page's scroll view, whose contents AppKit leaves out of the offscreen tree.
        return PagePreview(
            InsightsContent(records: records, days: .constant(days), uses: uses, now: now), width: width,
            height: height)
    }

    func testAWeekOfNumbers() async throws {
        let now = date(1, 14)
        try await withInterface(in: .english) {
            let page = page(now: now, since: date(1, 4))
            defer { page.close() }
            try renderPreview("insights", in: page.host)
            let spoken = page.spoken
            for text in [
                "140, words a minute", "34 min, speaking", "1 hr 25 min, saved over typing", "7 days in a row",
                "Longest: 7 days", "Where your words went", "Notes, 31%, 2,010 words",
            ] {
                XCTAssertTrue(spoken.contains(text), "\(text) in \(spoken)")
            }
            XCTAssertTrue(spoken.contains("33 active days since Dec 6 · busiest 9 am–noon"), "\(spoken)")
            XCTAssertEqual(spoken.count { $0.hasSuffix("Nothing dictated") }, 17, "Each day of the grid is an element")
        }
    }

    func testARangeOlderThanSpeakingTimeSaysSo() async throws {
        let now = date(1, 14)
        try await withInterface(in: .english) {
            let page = page(now: now, since: date(1, 4), days: 30)
            defer { page.close() }
            try renderPreview("insights-30", in: page.host)
            XCTAssertTrue(page.spoken.contains("46 min, speaking since Jan 4"))
            XCTAssertTrue(page.spoken.contains("1 hr 56 min, saved since Jan 4"))
        }
    }

    func testTheFirstDay() async throws {
        let now = date(1, 4)
        try await withInterface(in: .english) {
            let page = page(now: now, since: now, words: [])
            defer { page.close() }
            try renderPreview("insights-first", in: page.host)
            let spoken = page.spoken
            for text in ["–, words a minute", "0 min, speaking", "–, saved over typing"] {
                XCTAssertTrue(spoken.contains(text), "\(text) in \(spoken)")
            }
            XCTAssertTrue(spoken.contains("The apps you dictate in most will show here."))
        }
        try await withInterface(in: .chinese) {
            let page = page(now: now, since: now, words: [])
            defer { page.close() }
            try renderPreview("insights-first-zh", in: page.host)
        }
    }

    func testBeforeTheFirstDictation() async throws {
        try await withInterface(in: .english) {
            let page = PagePreview(
                InsightsContent(records: DictationStores(), days: .constant(7), uses: [:], now: date(1, 4)))
            defer { page.close() }
            try renderPreview("insights-none", in: page.host)
            XCTAssertTrue(page.spoken.contains("No days in a row right now"))
            XCTAssertFalse(page.spoken.contains { $0.hasPrefix("Longest") || $0.contains("active day") })
        }
    }

    func testChineseAndTheSmallestWindow() async throws {
        let now = date(1, 14)
        try await withInterface(in: .chinese) {
            let wide = page(now: now, since: date(1, 4), days: 30)
            try renderPreview("insights-zh", in: wide.host)
            wide.close()
            let small = page(now: now, since: date(1, 4), days: 30, width: 880, height: 800)
            try renderPreview("insights-zh-880", in: small.host)
            small.close()
        }
        try await withInterface(in: .english) {
            let small = page(now: now, since: date(1, 4), days: 30, width: 880, height: 800)
            try renderPreview("insights-880", in: small.host)
            small.close()
        }
    }

    /// The page as the window shows it, scrolled to its top, with its own counts.
    func testThePageInTheSmallestWindow() async throws {
        let now = Date()
        let usage = DictationUsage(now: now.addingTimeInterval(-86_400 * 3))
        let app = DictationApp(bundleID: "com.apple.Notes", name: "Notes")
        for back in 0..<6 {
            usage.record(
                "Ask 林悦 about OpenHoot", at: now.addingTimeInterval(-86_400 * Double(back)), seconds: 40, app: app)
        }
        let item = OpenHootInputHistory.Item(
            id: "1", text: "Ask 林悦 about OpenHoot", at: now.timeIntervalSince1970 * 1_000)
        let records = DictationStores(
            history: .init(items: [item]), usage: usage, dictionary: .init(words: words))
        for (language, name) in [(AppLanguage.english, "insights-page"), (.chinese, "insights-page-zh")] {
            try await withInterface(in: language) {
                let page = PagePreview(
                    InsightsPage(records: records, state: MainWindowState()), width: 880, height: 600)
                defer { page.close() }
                try await Task.sleep(for: .milliseconds(120))
                page.host.layoutSubtreeIfNeeded()
                try renderPreview(name, in: page.host)
            }
        }
    }

    func testTheSquareUnderThePointerIsNamed() async throws {
        let now = date(1, 14)
        let grid = usage(until: now, since: date(1, 4)).grid(now: now)
        let layout = InsightsGridLayout(width: 944, days: 50)
        for (language, name) in [(AppLanguage.english, "insights-hover"), (.chinese, "insights-hover-zh")] {
            try await withInterface(in: language) {
                let picture = PagePreview(
                    VStack(spacing: 40) {
                        ForEach([InsightsGridLayout.Spot(day: 45, slot: 2), .init(day: 3, slot: 1)], id: \.day) {
                            InsightsGridPicture(grid: grid, layout: layout, marked: $0)
                                .frame(width: 944, height: InsightsGridLayout.height)
                        }
                    }
                    .padding(48))
                defer { picture.close() }
                try renderPreview(name, in: picture.host)
            }
        }
    }

    func testSquaresAreFoundByPosition() {
        let layout = InsightsGridLayout(width: 944, days: 50)
        XCTAssertEqual(layout.first, 0)
        XCTAssertEqual(InsightsGridLayout.height, 145)
        XCTAssertEqual(layout.spot(at: CGPoint(x: 33, y: 22)), .init(day: 0, slot: 0))
        XCTAssertEqual(layout.spot(at: CGPoint(x: 33 + 49 * 18 + 7, y: 22 + 6 * 18 + 7)), .init(day: 49, slot: 6))
        XCTAssertNil(layout.spot(at: CGPoint(x: 33 + 16, y: 30)), "Between two days")
        XCTAssertNil(layout.spot(at: CGPoint(x: 20, y: 60)), "On the name of a row")
        XCTAssertNil(layout.spot(at: CGPoint(x: 940, y: 30)), "Past today")
        let narrow = InsightsGridLayout(width: 784, days: 50)
        XCTAssertEqual(narrow.first, 9)
        XCTAssertEqual(narrow.spot(at: CGPoint(x: 34, y: 23)), .init(day: 9, slot: 0))
        XCTAssertLessThanOrEqual(narrow.square(.init(day: 49, slot: 0)).maxX, 784)
    }

    func testWording() async {
        await withInterface(in: .english) {
            XCTAssertEqual(InsightsText.streak(1), "1 day in a row")
            XCTAssertEqual(InsightsText.longest(1), "Longest: 1 day")
            XCTAssertEqual(InsightsText.percent(0.004), "<1%")
            XCTAssertEqual(InsightsText.percent(0.314), "31%")
            XCTAssertEqual(
                InsightsText.kept(since: date(1, 4), now: date(1, 14)),
                "Since Jan 4, when OpenHoot began to keep this.")
            let figure = InsightsFigure(value: "1 hr 25 min", label: "")
            XCTAssertEqual(String(figure.text.characters), "1 hr 25 min")
            XCTAssertEqual(figure.text.runs.count { $0.font == .system(size: 26, weight: .semibold) }, 3)
        }
        XCTAssertEqual(
            InsightsText.mostUsed(words, uses: ["OKR": 3, "林悦": 3, "OpenHoot": 0], limit: 5).map(\.word.word),
            ["OKR", "林悦"], "The newer of two equal words comes first and unused ones stay out")
    }

    func testAnAppThatIsGoneKeepsAnIcon() {
        XCTAssertTrue(DictationAppIcon.image("example.gone") === DictationAppIcon.image("example.gone"))
    }
}
