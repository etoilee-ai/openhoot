import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Beside the Insights title: the days its figures sum up.
struct InsightsRangePicker: View {
    let state: MainWindowState

    var body: some View {
        HStack(spacing: 20) {
            ForEach(InsightsOverview.Range.allCases) { range in
                MainTab(title: range.title, selected: state.insightsRange == range) { state.insightsRange = range }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("统计范围", "Range"))
    }
}

/// How much was dictated, when, and in which apps.
struct InsightsView: View {
    let overview: InsightsOverview
    let dictionary: [DictionaryUsage.RankedTerm]
    let dictionaryError: String?
    /// The longest figures would not fit at full size.
    let narrow: Bool
    static let fullSizeWidth: CGFloat = 940

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MainPageRule()
            figures
            line
            days.padding(.vertical, MainTheme.rowInset)
            line
            rankings.padding(.top, 14)
            if overview.partlyTimed {
                let total = overview.words.formatted()
                let timed = overview.timedWords.formatted()
                Text(
                    overview.timedWords == 0
                        ? L10n.text("共 \(total) 字，旧记录未保存时长。", "\(total) words · No timing data for older dictations.")
                        : L10n.text(
                            "共 \(total) 字，其中 \(timed) 字有时长记录。语速和节省时间按这部分计算。",
                            "\(total) words · Speed and time saved are based on \(timed) timed words.")
                )
                .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted).padding(.top, 14)
            }
        }
    }

    private var line: some View { Rectangle().fill(MainTheme.line).frame(height: 1) }

    // MARK: Figures

    private var figures: some View {
        InsightsFigureRow {
            figure(
                [(overview.pace.map { $0.formatted() } ?? "–", "")], L10n.text("每分钟字数", "words a minute"),
                first: true)
            figure(
                [(overview.dictations.formatted(), "")],
                L10n.text("次语音输入", overview.dictations == 1 ? "dictation" : "dictations"))
            figure(Self.time(overview.seconds), L10n.text("说话时间", "speaking"))
            figure(
                Self.time(overview.savedSeconds),
                L10n.text("比打字节省", "saved over typing"), last: true, help: HomeStats.savedNote)
        }
    }

    static func figureInset(narrow: Bool) -> CGFloat { narrow ? 14 : 20 }
    static let figureTrailing: CGFloat = 12

    private func figure(
        _ parts: [(String, String)], _ label: String, first: Bool = false, last: Bool = false, help: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Self.value(parts, narrow: narrow)).foregroundStyle(MainTheme.text)
                .lineLimit(1).minimumScaleFactor(0.5)
                // The large digits' own side, so that they stand on the label's edge.
                .padding(.leading, narrow ? -1 : -1.5)
            Text(label).font(.system(size: 14)).foregroundStyle(MainTheme.muted).lineLimit(1)
        }
        .padding(.leading, first ? 0 : Self.figureInset(narrow: narrow))
        .padding(.trailing, last ? 0 : Self.figureTrailing)
        .padding(.top, 10).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .leading) {
            if !first { Rectangle().fill(MainTheme.line).frame(width: 1) }
        }
        .help(help ?? "")
        .accessibilityElement(children: .combine)
    }

    /// The numbers lead the page, larger than its title; their units are about half as large.
    static func value(_ parts: [(String, String)], narrow: Bool) -> AttributedString {
        var text = AttributedString()
        for (index, part) in parts.enumerated() {
            var number = AttributedString((index > 0 ? " " : "") + part.0)
            number.font = .system(size: narrow ? 40 : 54, weight: .semibold)
            number.tracking = narrow ? -1.5 : -2
            text += number
            guard !part.1.isEmpty else { continue }
            var unit = AttributedString(" " + part.1)
            unit.font = .system(size: narrow ? 18 : 26, weight: .semibold)
            unit.tracking = -0.6
            text += unit
        }
        return text
    }

    static func time(_ seconds: TimeInterval?) -> [(String, String)] {
        guard let seconds, seconds >= 0, let total = Int(exactly: seconds.rounded()) else { return [("–", "")] }
        if total >= 3600 { return HomeStats.saved(Int((seconds / 60).rounded())) }
        if total == 0 && seconds > 0 { return [("<1", L10n.text("秒", "sec"))] }
        let minutes = total / 60
        let remainder = total % 60
        if minutes == 0 { return [("\(remainder)", L10n.text("秒", "sec"))] }
        if remainder == 0 { return HomeStats.saved(minutes) }
        return [("\(minutes)", L10n.text("分", "min")), ("\(remainder)", L10n.text("秒", "sec"))]
    }

    // MARK: Days

    private var days: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(
                    overview.streak > 0
                        ? L10n.text("连续 \(overview.streak) 天", Self.count(overview.streak, "day") + " in a row")
                        : L10n.text("最近没有连续使用", "No days in a row right now")
                )
                .font(.system(size: 22, weight: .semibold)).tracking(-0.5)
                .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                if overview.longest > 0 {
                    Text(L10n.text("最长 \(overview.longest) 天", "Longest: " + Self.count(overview.longest, "day")))
                        .foregroundStyle(MainTheme.muted)
                }
            }
            InsightsGrid(cells: overview.grid)
            HStack(spacing: 4) {
                if let summary { Text(summary).lineLimit(1) }
                Spacer(minLength: 12)
                Text(L10n.text("少", "Less")).padding(.trailing, 2)
                ForEach(InsightsGrid.inks.indices, id: \.self) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(InsightsGrid.inks[$0])
                        .frame(width: 11, height: 11)
                }
                Text(L10n.text("多", "More")).padding(.leading, 2)
            }
            .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
            .padding(.leading, InsightsGrid.names)
        }
    }

    private var summary: String? {
        guard overview.activeDays > 0, let first = overview.grid.first?.day else { return nil }
        let since = InsightsGrid.date(first)
        let active = L10n.text(
            "\(since)以来用了 \(overview.activeDays) 天",
            Self.count(overview.activeDays, "active day") + " since \(since)")
        guard let busiest = overview.busiest else { return active }
        let slot = InsightsGrid.slotName(busiest)
        return active + L10n.text(" · \(slot)最多", " · busiest \(slot)")
    }

    private static func count(_ value: Int, _ noun: String) -> String { "\(value) \(noun)\(value == 1 ? "" : "s")" }

    // MARK: Apps and dictionary

    private var rankings: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 64) {
                apps.frame(minWidth: 340, idealWidth: 340, maxWidth: .infinity, alignment: .leading)
                terms.frame(minWidth: 248, idealWidth: 248, maxWidth: 320, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: MainTheme.sectionGap) {
                apps
                terms
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(MainTheme.text)
    }

    private func rankingHeader(_ title: String) -> some View {
        Text(title).font(.system(size: 15, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.9)
            .accessibilityAddTraits(.isHeader)
            .frame(height: 20, alignment: .leading).padding(.bottom, 8)
    }

    private var apps: some View {
        VStack(alignment: .leading, spacing: 0) {
            rankingHeader(L10n.text("字都用在了哪里", "Where your words went"))
                .help(L10n.text("按已记录目标应用的字数计算占比", "Shares include only words with a known destination app."))
            if overview.apps.isEmpty {
                Text(
                    L10n.text("暂无应用记录", "No app data for this period.")
                )
                .foregroundStyle(MainTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(overview.apps, id: \.bundleID) { app in
                let identity = InstalledApp(bundleID: app.bundleID)
                appRow(identity.name, share: app.share, words: app.words) {
                    Image(nsImage: identity.icon).resizable().interpolation(.high)
                }
            }
            if let others = overview.otherApps {
                appRow(
                    L10n.text("其他 \(others.count) 个", "\(others.count) other apps"),
                    share: others.share, words: others.words
                ) {
                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MainTheme.muted)
                        .frame(width: 18, height: 18)
                        .background(MainTheme.soft, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
            }
        }
    }

    private func appRow(
        _ name: String, share: Double, words: Int, @ViewBuilder icon: () -> some View
    ) -> some View {
        // The combined "other apps" row can have a larger share than the top individual app.
        let largest = max(overview.apps.first?.share ?? 0, overview.otherApps?.share ?? 0)
        let ratio = largest > 0 ? CGFloat(share / largest) : 0
        return HStack(spacing: 12) {
            HStack(spacing: 8) {
                icon().frame(width: 20, height: 20).accessibilityHidden(true)
                Text(name).lineLimit(1)
            }
            .frame(width: 124, alignment: .leading)
            GeometryReader { geometry in
                Capsule().fill(MainTheme.text)
                    .frame(width: min(geometry.size.width, max(2, geometry.size.width * ratio)))
            }
            .frame(height: 10).accessibilityHidden(true)
            Text(Self.percent(share)).monospacedDigit().foregroundStyle(MainTheme.muted)
                .frame(width: 48, alignment: .trailing)
        }
        .frame(height: 26)
        .contentShape(Rectangle())
        .help(name + L10n.text("：\(words.formatted()) 字", ": " + Self.count(words, "word")))
        .accessibilityElement(children: .combine)
    }

    private static func percent(_ share: Double) -> String {
        share < 0.005 ? "<1%" : share.formatted(.percent.precision(.fractionLength(0)))
    }

    private var terms: some View {
        VStack(alignment: .leading, spacing: 0) {
            rankingHeader(L10n.text("常用词条", "Your dictionary in your dictations"))
            if let dictionaryError {
                Text(dictionaryError).foregroundStyle(MainTheme.danger).fixedSize(horizontal: false, vertical: true)
            } else if dictionary.isEmpty {
                Text(L10n.text("暂无词典使用记录", "No dictionary words used in this period."))
                    .foregroundStyle(MainTheme.muted)
            }
            ForEach(dictionary) { entry in
                HStack(spacing: 12) {
                    Text(entry.term).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(L10n.text("\(entry.count.formatted()) 次", Self.count(entry.count, "dictation")))
                        .monospacedDigit().foregroundStyle(MainTheme.muted).fixedSize()
                }
                .frame(height: 26)
                .contentShape(Rectangle()).help(entry.term)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The four figures side by side. Times are longer than counts and get wider columns, so every
/// figure keeps the same size.
struct InsightsFigureRow: Layout {
    private static let shares: [CGFloat] = [16, 15, 25, 28]

    static func widths(in width: CGFloat) -> [CGFloat] {
        shares.map { width * $0 / shares.reduce(0, +) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let heights = zip(subviews, Self.widths(in: width)).map {
            $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height
        }
        return CGSize(width: width, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, Self.widths(in: bounds.width)) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: width, height: bounds.height))
            x += width
        }
    }
}

/// A column a day, the latest on the right, and a square for each time of it: the darker, the more
/// words. Pointing at a square names it.
struct InsightsGrid: View {
    let cells: [InsightsOverview.Cell]
    @State var hovered: Int?

    static let names: CGFloat = 40
    static let inks = [
        MainTheme.soft, MainTheme.strongLine, Color(red: 0.55, green: 0.58, blue: 0.64), MainTheme.muted,
        MainTheme.text,
    ]
    private static let gap: CGFloat = 3
    private static let least: CGFloat = 18
    private static let top: CGFloat = 22
    /// The widest date over a column.
    private static var dateWidth: CGFloat { AppPreferences.language() == .chinese ? 58 : 48 }
    private static var rows: Int { InsightsOverview.slots.count }

    /// As many days as fit; the squares then stretch to end on the page's edge.
    static func columns(in width: CGFloat) -> Int { max(1, Int((width - names + gap) / least)) }

    private var columns: Int { cells.count / Self.rows }

    var body: some View {
        // The height follows the square, whose size follows the width.
        GeometryReader { geometry in
            let pitch = Self.pitch(columns, in: geometry.size.width)
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in draw(context, pitch: pitch) }
                ForEach([1, 3, 5], id: \.self) { row in
                    Text(Self.rowName(row)).frame(height: pitch - Self.gap)
                        // Beside the line where that time begins.
                        .offset(y: Self.top + CGFloat(row) * pitch - pitch / 2)
                }
                ForEach(mondays, id: \.self) { column in
                    let x = Self.names + CGFloat(column) * pitch
                    // A date that would pass the page's edge is left out.
                    if x + Self.dateWidth <= geometry.size.width {
                        Text(Self.date(cells[column * Self.rows].day)).fixedSize().offset(x: x)
                    }
                }
                if let hovered, cells.indices.contains(hovered) {
                    name(hovered, pitch: pitch, width: geometry.size.width)
                }
            }
            .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let point) = phase { hovered = index(at: point, pitch: pitch) } else { hovered = nil }
            }
        }
        .frame(height: Self.top + CGFloat(Self.rows) * (Self.least + 0.5) - Self.gap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("每天各时段的语音输入", "When you dictated, day by day"))
        .accessibilityChildren {
            ForEach(cells.indices.filter { cells[$0].words > 0 }, id: \.self) {
                Text("\(title($0)), \(detail($0))")
            }
        }
    }

    private static func pitch(_ columns: Int, in width: CGFloat) -> CGFloat {
        (width - names + gap) / CGFloat(max(1, columns))
    }

    private var mondays: [Int] {
        (0..<columns).filter { OpenHootInsights.calendar.component(.weekday, from: cells[$0 * Self.rows].day) == 2 }
    }

    private func square(_ index: Int, pitch: CGFloat) -> CGRect {
        CGRect(
            x: Self.names + CGFloat(index / Self.rows) * pitch, y: Self.top + CGFloat(index % Self.rows) * pitch,
            width: pitch - Self.gap, height: pitch - Self.gap)
    }

    private func draw(_ context: GraphicsContext, pitch: CGFloat) {
        for index in cells.indices where !cells[index].isLater {
            let shape = RoundedRectangle(cornerRadius: 4, style: .continuous).path(in: square(index, pitch: pitch))
            context.fill(shape, with: .color(Self.inks[min(max(cells[index].level, 0), Self.inks.count - 1)]))
            if index == hovered { context.stroke(shape, with: .color(MainTheme.text), lineWidth: 1.5) }
        }
    }

    private func index(at point: CGPoint, pitch: CGFloat) -> Int? {
        guard point.x >= Self.names, point.y >= Self.top else { return nil }
        let row = Int((point.y - Self.top) / pitch)
        let index = Int((point.x - Self.names) / pitch) * Self.rows + row
        guard row < Self.rows, cells.indices.contains(index), !cells[index].isLater,
            square(index, pitch: pitch).contains(point)
        else { return nil }
        return index
    }

    private func name(_ index: Int, pitch: CGFloat, width: CGFloat) -> some View {
        let square = square(index, pitch: pitch)
        let leading = square.midX < width / 2
        return HStack(spacing: 8) {
            Text(title(index)).fontWeight(.semibold)
            Text(detail(index)).opacity(0.75)
        }
        .foregroundStyle(.white).fixedSize().padding(.horizontal, 12).frame(height: 24)
        .background(MainTheme.text, in: Capsule())
        .frame(width: width, alignment: leading ? .leading : .trailing)
        .offset(
            x: leading ? max(0, square.midX - 18) : min(0, square.midX + 18 - width), y: square.minY - 28
        )
        .allowsHitTesting(false)
    }

    private func title(_ index: Int) -> String {
        "\(Self.date(cells[index].day)) · \(Self.slotName(cells[index].slot))"
    }

    private func detail(_ index: Int) -> String {
        let words = cells[index].words
        guard words > 0 else { return L10n.text("没有语音输入", "Nothing dictated") }
        return L10n.text("\(words.formatted()) 字", "\(words.formatted()) \(words == 1 ? "word" : "words")")
    }

    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().locale(AppPreferences.language().locale))
    }

    static func slotName(_ slot: Int) -> String {
        let span = InsightsOverview.slots[slot]
        let english = [
            "midnight–6 am", "6–9 am", "9 am–noon", "noon–3 pm", "3–6 pm", "6–9 pm", "9 pm–midnight",
        ]
        return L10n.text("\(span.lowerBound)–\(span.upperBound) 点", english[slot])
    }

    private static func rowName(_ row: Int) -> String {
        L10n.text("\(InsightsOverview.slots[row].lowerBound) 点", [1: "6 am", 3: "Noon", 5: "6 pm"][row] ?? "")
    }
}
