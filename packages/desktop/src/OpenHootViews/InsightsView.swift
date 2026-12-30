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
                let selected = state.insightsRange == range
                Button {
                    state.insightsRange = range
                } label: {
                    Text(range.title).font(.system(size: 14, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? MainTheme.text : MainTheme.muted)
                        .padding(.vertical, 5)
                        .overlay(alignment: .bottom) {
                            if selected { Capsule().fill(MainTheme.text).frame(height: 2) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("统计范围", "Range"))
    }
}

/// How much was dictated, when, and in which apps.
struct InsightsView: View {
    let overview: InsightsOverview

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MainPageRule()
            figures
            line
            if overview.partlyTimed {
                Text(
                    L10n.text(
                        "较早的语音输入没有记录时长，只计入次数。",
                        "Earlier dictations have no recorded length, so they only add to the count.")
                )
                .font(.system(size: 13)).foregroundStyle(MainTheme.muted).padding(.top, 12)
            }
            days.padding(.vertical, 20)
            line
            apps.padding(.top, 18)
        }
    }

    private var line: some View { Rectangle().fill(MainTheme.line).frame(height: 1) }

    // MARK: Figures

    private var figures: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                figure(
                    [(overview.pace.map { $0.formatted() } ?? "–", "")], L10n.text("每分钟字数", "words a minute"),
                    first: true)
                figure(
                    [(overview.dictations.formatted(), "")],
                    L10n.text("次语音输入", overview.dictations == 1 ? "dictation" : "dictations"))
                figure(Self.time(overview.seconds), L10n.text("说话时间", "speaking"))
                figure(
                    overview.savedMinutes.map(HomeStats.saved) ?? [("–", "")],
                    L10n.text("比打字节省", "saved over typing"), help: HomeStats.savedNote)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func figure(
        _ parts: [(String, String)], _ label: String, first: Bool = false, help: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Self.value(parts)).foregroundStyle(MainTheme.text).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.system(size: 14)).foregroundStyle(MainTheme.muted).lineLimit(1)
        }
        .padding(.leading, first ? 0 : 20).padding(.trailing, 12).padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .leading) {
            if !first { Rectangle().fill(MainTheme.line).frame(width: 1) }
        }
        .help(help ?? "")
        .accessibilityElement(children: .combine)
    }

    /// Numbers large, their units small, on one line.
    private static func value(_ parts: [(String, String)]) -> AttributedString {
        var text = AttributedString()
        for (index, part) in parts.enumerated() {
            var number = AttributedString((index > 0 ? " " : "") + part.0)
            number.font = .system(size: 34, weight: .semibold).monospacedDigit()
            number.tracking = -1
            text += number
            guard !part.1.isEmpty else { continue }
            var unit = AttributedString(" " + part.1)
            unit.font = .system(size: 17, weight: .semibold)
            text += unit
        }
        return text
    }

    static func time(_ seconds: TimeInterval?) -> [(String, String)] {
        guard let seconds else { return [("–", "")] }
        if seconds > 0, seconds < 60 { return [("<1", L10n.text("分钟", "min"))] }
        return HomeStats.saved(Int((seconds / 60).rounded()))
    }

    // MARK: Days

    private var days: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(
                    overview.streak > 0
                        ? L10n.text("连续 \(overview.streak) 天", Self.count(overview.streak, "day") + " in a row")
                        : L10n.text("最近没有连续使用", "No days in a row right now")
                )
                .font(.system(size: 20, weight: .semibold)).tracking(-0.4)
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

    // MARK: Apps

    private var apps: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("字都用在了哪里", "Where your words went"))
                    .font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                Text(
                    L10n.text("最近 \(OpenHootInsights.appDays) 天", "Last \(OpenHootInsights.appDays) days")
                )
                .foregroundStyle(MainTheme.muted)
            }
            if overview.apps.isEmpty {
                Text(
                    L10n.text("从现在起，你在哪些应用里说得最多会显示在这里。", "From now on, the apps you dictate in most will show here.")
                )
                .foregroundStyle(MainTheme.muted).padding(.top, 12)
            } else {
                InsightsShareBar(shares: overview.apps.map(\.share) + (overview.otherApps.map { [$0.share] } ?? []))
                    .padding(.top, 14)
                HStack(alignment: .top, spacing: 8) {
                    // The places stay put however many apps there are.
                    ForEach(0..<InsightsOverview.mostApps, id: \.self) { place in
                        Group {
                            if place < overview.apps.count {
                                let app = overview.apps[place]
                                let identity = InstalledApp(bundleID: app.bundleID)
                                appLabel(identity.name, share: app.share, words: app.words, place: place) {
                                    Image(nsImage: identity.icon).resizable().interpolation(.high)
                                }
                            } else if place == overview.apps.count, let others = overview.otherApps {
                                appLabel(
                                    L10n.text("其他 \(others.count) 个", "\(others.count) other apps"),
                                    share: others.share, words: others.words, place: place
                                ) {
                                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(MainTheme.muted)
                                        .frame(width: 18, height: 18)
                                        .background(
                                            MainTheme.soft, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                            } else {
                                Color.clear.frame(height: 1).accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 16)
            }
        }
    }

    private func appLabel(
        _ name: String, share: Double, words: Int, place: Int, @ViewBuilder icon: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                icon().frame(width: 20, height: 20).accessibilityHidden(true)
                Text(name).lineLimit(1)
            }
            .frame(height: 20)
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(InsightsShareBar.inks[place])
                    .frame(width: 11, height: 11).frame(width: 20).accessibilityHidden(true)
                Text(Self.percent(share)).monospacedDigit().foregroundStyle(MainTheme.muted)
            }
            .frame(height: 20)
        }
        .contentShape(Rectangle())
        .help(name + L10n.text("：\(words.formatted()) 字", ": " + Self.count(words, "word")))
        .accessibilityElement(children: .combine)
    }

    private static func percent(_ share: Double) -> String {
        share < 0.005 ? "<1%" : share.formatted(.percent.precision(.fractionLength(0)))
    }
}

/// All the words as one bar, a part for each app: the darker, the more words, and the lightest last.
struct InsightsShareBar: View {
    let shares: [Double]

    static let inks = [
        MainTheme.text, MainTheme.muted, InsightsGrid.inks[2], MainTheme.strongLine, MainTheme.line,
    ]
    private static let least: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: Self.gap(shares.count, in: geometry.size.width)) {
                ForEach(Array(Self.widths(shares, in: geometry.size.width).enumerated()), id: \.offset) {
                    place, width in
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Self.inks[place]).frame(width: width)
                }
            }
        }
        .frame(height: 28).accessibilityHidden(true)
    }

    /// Even when compressed, a gap takes no more room than a part.
    private static func gap(_ count: Int, in width: CGFloat) -> CGFloat {
        min(3, max(0, width) / CGFloat(max(1, 2 * count - 1)))
    }

    /// Reserve space for the smallest parts first, then split the remaining width proportionally.
    static func widths(_ shares: [Double], in width: CGFloat) -> [CGFloat] {
        guard !shares.isEmpty else { return [] }
        var room = max(0, width - gap(shares.count, in: width) * CGFloat(shares.count - 1))
        let minimum = min(least, room / CGFloat(shares.count))
        var widths = Array(repeating: minimum, count: shares.count)
        var remaining = shares.reduce(0, +)
        for index in shares.indices.sorted(by: { shares[$0] < shares[$1] }) {
            guard remaining > 0 else { break }
            widths[index] = max(minimum, room * CGFloat(shares[index] / remaining))
            room -= widths[index]
            remaining -= shares[index]
        }
        return widths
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
