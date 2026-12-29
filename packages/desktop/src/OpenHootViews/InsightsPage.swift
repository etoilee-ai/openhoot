import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Dictation in numbers, counted on this Mac only.
struct InsightsPage: View {
    let records: DictationStores
    @Bindable var state: MainWindowState
    /// History texts that contain each dictionary word; nil until counted.
    @State private var uses: [String: Int]?

    var body: some View {
        // The days move on while the page stays open.
        TimelineView(.everyMinute) { time in
            ScrollView {
                InsightsContent(records: records, days: $state.usageDays, uses: uses, now: time.date)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .modifier(DictionaryUses(records: records, visible: state.visible) { uses = $0 })
    }
}

struct InsightsContent: View {
    let records: DictationStores
    /// The range of the four figures. The parts below always show the latest weeks.
    @Binding var days: Int
    let uses: [String: Int]?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: MainSection.insights.title) {
                WordTabs(
                    L10n.text("时间范围", "Range"),
                    options: MainWindowState.usageDays.map { ($0, L10n.text("\($0) 天", "\($0) days")) },
                    selection: days
                ) { days = $0 }
            }
            .padding(.bottom, PageMetrics.titleGap)
            PageRule()
            InsightsFigures(figures: InsightsFigure.all(records.usage, days: days, now: now))
            Hairline()
            InsightsDays(usage: records.usage, now: now).padding(.vertical, 16)
            Hairline()
            HStack(alignment: .top, spacing: 64) {
                InsightsApps(usage: records.usage, now: now).frame(maxWidth: .infinity, alignment: .leading)
                InsightsWords(words: records.dictionary.words, uses: uses)
                    .frame(width: 320, alignment: .leading)
            }
            .padding(.top, 14)
        }
        .padding(.top, PageMetrics.top).padding(.bottom, PageMetrics.bottom)
        .padding(.horizontal, MainTheme.pageInset)
    }
}

// MARK: Figures

struct InsightsFigure: Equatable {
    let value: String
    let label: String
    var help = ""

    /// Speaking time is known only from the version that began to keep it, and the labels say so
    /// when the range reaches back further.
    @MainActor
    static func all(_ usage: DictationUsage, days: Int, now: Date) -> [InsightsFigure] {
        let total = usage.total(days, now: now)
        let since = usage.partlyKept(days, now: now)
        let from = since.map { InsightsText.from($0, now: now) }
        let speaking = L10n.text("说话时间", "speaking")
        let saved = L10n.text("比打字省下", "saved over typing")
        let typing = L10n.text(
            "按每分钟打 40 个英文单词或 50 个汉字估算。",
            "Compared with typing 40 English words or 50 Chinese characters a minute.")
        return [
            .init(
                value: total.wordsPerMinute.map(PageText.number) ?? "–",
                label: L10n.text("每分钟字数", "words a minute"),
                help: L10n.text(
                    "说话时的速度。一个汉字算一个字，一个英文单词也算一个字。",
                    "While you speak. A Chinese character counts as a word.")),
            .init(
                value: PageText.number(total.dictations),
                label: L10n.text("次语音输入", total.dictations == 1 ? "dictation" : "dictations"),
                help: L10n.text("完成的语音输入次数。", "Counts finished dictations.")),
            .init(
                value: PageText.duration(total.seconds),
                label: total.seconds > 0
                    ? from.map { L10n.text("\(speaking) · \($0)", "\(speaking) \($0)") } ?? speaking : speaking,
                help: since.map { InsightsText.kept(since: $0, now: now) } ?? ""),
            .init(
                value: total.savedMinutes.map { PageText.minutes($0) } ?? "–",
                label: total.savedMinutes != nil
                    ? from.map { L10n.text("\(saved) · \($0)", "saved \($0)") } ?? saved : saved,
                help: typing),
        ]
    }

    /// Numbers at full size with their units small beside them.
    var text: AttributedString {
        var text = AttributedString()
        for (index, part) in value.split(separator: " ").enumerated() {
            let unit = part.contains(where: \.isLetter) && !part.contains(where: \.isNumber)
            var run = AttributedString(index == 0 ? String(part) : " \(part)")
            run.font = .system(size: unit ? 26 : 54, weight: .semibold)
            run.tracking = unit ? -0.6 : -2
            text += run
        }
        // Negative tracking clips the last glyph.
        if let last = text.characters.indices.last { text[last...].tracking = 0 }
        return text
    }
}

private struct InsightsFigures: View {
    let figures: [InsightsFigure]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(figures.enumerated()), id: \.offset) { index, figure in
                VStack(alignment: .leading, spacing: 0) {
                    Text(figure.text).lineLimit(1).minimumScaleFactor(0.5).frame(height: 64)
                    Text(figure.label).foregroundStyle(MainTheme.muted).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(height: 20)
                }
                .padding(.top, 10).padding(.bottom, 16)
                .padding(.leading, index == 0 ? 0 : 21).padding(.trailing, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) { if index > 0 { Hairline(vertical: true) } }
                .contentShape(Rectangle()).help(figure.help)
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(L10n.text("你的数字", "Your numbers"))
    }
}

// MARK: Lists

private struct InsightsPart<Rows: View>: View {
    let title: String
    var help = ""
    /// Said in place of the rows while there are none.
    let empty: String?
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 15, weight: .semibold)).frame(height: 28)
                .accessibilityAddTraits(.isHeader).help(help)
            if let empty {
                Text(empty).foregroundStyle(MainTheme.muted).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            } else {
                rows()
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct InsightsApps: View {
    let usage: DictationUsage
    let now: Date
    private static let days = 30

    var body: some View {
        let apps = usage.topApps(5, days: Self.days, now: now)
        InsightsPart(
            title: L10n.text("这些字用在了哪里", "Where your words went"),
            help: usage.partlyKept(Self.days, now: now).map { InsightsText.kept(since: $0, now: now) }
                ?? L10n.text("最近 30 天", "The last 30 days"),
            empty: apps.isEmpty
                ? L10n.text("你最常用语音输入的 App 会显示在这里。", "The apps you dictate in most will show here.") : nil
        ) {
            ForEach(apps, id: \.app.bundleID) { row($0, most: apps[0].words) }
        }
    }

    private func row(_ share: DictationUsage.AppShare, most: Int) -> some View {
        let percent = InsightsText.percent(share.share)
        return HStack(spacing: 12) {
            HStack(spacing: 8) {
                DictationAppIcon(bundleID: share.app.bundleID, size: 20)
                Text(share.app.name).lineLimit(1)
            }
            .frame(width: 124, alignment: .leading)
            ShareBar(share: Double(share.words) / Double(most), thickness: 10)
            Text(percent).monospacedDigit().foregroundStyle(MainTheme.muted).frame(width: 40, alignment: .trailing)
        }
        .frame(height: 27).contentShape(Rectangle())
        .help("\(share.app.name) · \(percent) · \(PageText.words(share.words))")
        .accessibilityRepresentation {
            Text("\(share.app.name), \(percent), \(PageText.words(share.words))")
        }
    }
}

private struct InsightsWords: View {
    let words: [DictationDictionary.Word]
    let uses: [String: Int]?

    var body: some View {
        let top = InsightsText.mostUsed(words, uses: uses ?? [:])
        InsightsPart(
            title: L10n.text("词典里的词出现了几次", "Your dictionary in your dictations"),
            help: L10n.text(
                "词典里的词，出现在这台 Mac 最近 30 天的多少条语音记录里",
                "Words in your dictionary, in the last 30 days of history on this Mac"),
            empty: top.isEmpty && uses != nil
                ? L10n.text(
                    "这里最多列出五个词典里的词，按这台 Mac 上有多少条语音记录包含它们排序。",
                    "Up to five dictionary words appear here, ranked by how many results on this Mac contain them.")
                : nil
        ) {
            ForEach(top, id: \.word.id) { item in
                HStack(spacing: 12) {
                    Text(item.word.word).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(PageText.dictations(item.uses)).monospacedDigit().foregroundStyle(MainTheme.muted)
                        .lineLimit(1).fixedSize()
                }
                .frame(height: 27).accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: Wording

enum InsightsText {
    /// Every date here is of the last weeks, so it needs no year, not even in January.
    static func day(_ date: Date) -> String { PageText.day(date, now: date) }

    /// `Thu, Jan 14`.
    static func weekday(_ date: Date) -> String { PageText.weekdayAndDay(date, now: date) }

    private static func start(_ since: Date, now: Date) -> String {
        Calendar.current.isDate(since, inSameDayAs: now) ? L10n.text("今天", "today") : day(since)
    }

    /// `since Jan 4`, after what is counted.
    static func from(_ since: Date, now: Date) -> String {
        let day = start(since, now: now)
        return L10n.text("\(day)起", "since \(day)")
    }

    static func kept(since: Date, now: Date) -> String {
        let day = start(since, now: now)
        return L10n.text("从\(day)起，OpenHoot 才开始记这一项。", "Since \(day), when OpenHoot began to keep this.")
    }

    static func percent(_ share: Double) -> String {
        let percent = Int((share * 100).rounded())
        return percent == 0 && share > 0 ? "<1%" : "\(percent)%"
    }

    /// The dictionary words that the most History texts contain, most first; the newer one when two are equal.
    static func mostUsed(
        _ words: [DictationDictionary.Word], uses: [String: Int], limit: Int = 5
    ) -> [(word: DictationDictionary.Word, uses: Int)] {
        Array(
            words.map { (word: $0, uses: uses[$0.id] ?? 0) }.filter { $0.uses > 0 }
                .sorted { ($0.uses, $0.word.added) > ($1.uses, $1.word.added) }.prefix(limit))
    }

    /// A part of the day, as `DictationUsage.slotStarts` divides it.
    static func slot(_ index: Int) -> String {
        switch index {
        case 0: L10n.text("0–6 点", "midnight–6 am")
        case 1: L10n.text("6–9 点", "6–9 am")
        case 2: L10n.text("9–12 点", "9 am–noon")
        case 3: L10n.text("12–15 点", "noon–3 pm")
        case 4: L10n.text("15–18 点", "3–6 pm")
        case 5: L10n.text("18–21 点", "6–9 pm")
        default: L10n.text("21–24 点", "9 pm–midnight")
        }
    }

    static func streak(_ days: Int) -> String {
        switch days {
        case 0: L10n.text("现在没有连续的天数", "No days in a row right now")
        case 1: L10n.text("连续 1 天", "1 day in a row")
        default: L10n.text("连续 \(days) 天", "\(days) days in a row")
        }
    }

    static func longest(_ days: Int) -> String {
        L10n.text("最长 \(days) 天", days == 1 ? "Longest: 1 day" : "Longest: \(days) days")
    }

    /// `33 active days since Dec 6 · busiest 9 am–noon`; nil before the first dictation.
    static func summary(_ grid: DictationUsage.Grid, now: Date) -> String? {
        guard grid.activeDays > 0, let since = grid.since else { return nil }
        let days = grid.activeDays
        let start = from(since, now: now)
        let active = L10n.text(
            "\(start)用了 \(days) 天", days == 1 ? "1 active day \(start)" : "\(days) active days \(start)")
        guard let busiest = grid.busiestSlot.map(slot) else { return active }
        return L10n.text("\(active) · \(busiest)最多", "\(active) · busiest \(busiest)")
    }
}
