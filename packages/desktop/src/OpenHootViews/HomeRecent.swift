import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// One of the latest things said, as a line on Home.
struct HomeRecentRow: Identifiable, Equatable {
    /// The entry's id in History, which a click opens.
    let id: String
    let time: String
    let text: String
    /// The app the words went to; nil where it was not kept.
    let app: String?

    init(_ entry: OpenHootHistory.Entry, now: Date, calendar: Calendar = .current) {
        id = entry.id
        time = Self.time(Date(timeIntervalSince1970: entry.at / 1000), now: now, calendar: calendar)
        // The line ends long before this; a whole report need not be taken apart for it.
        text = entry.said.prefix(400).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        app = entry.kind == .task ? ShortcutPurpose.openHootTask.title : entry.app?.name
    }

    /// `16:40`, `Yesterday 16:40` or `Dec 4`.
    static func time(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = PageText.time(date, calendar: calendar)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return L10n.text("昨天 \(time)", "Yesterday \(time)")
        }
        return PageText.day(date, now: now, calendar: calendar)
    }

    /// The newest dictations and spoken tasks together. History keeps the newest dictation last.
    static func latest(
        _ limit: Int = 4, spoken: [OpenHootHistory.Entry], inputs: [OpenHootInputHistory.Item], now: Date
    ) -> [HomeRecentRow] {
        (spoken + OpenHootHistory.entries([], inputs: inputs.suffix(limit))).sorted { $0.at > $1.at }
            .prefix(limit).map { HomeRecentRow($0, now: now) }
    }
}

/// The latest things said. A click opens one in History.
struct HomeRecent: View {
    let rows: [HomeRecentRow]
    /// What to press, for a Mac that has nothing to list yet.
    let hint: String
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageRule()
            if rows.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("你说的话会出现在这里", "Your words will land here"))
                        .font(.system(size: 16, weight: .medium))
                    Text(hint).font(.system(size: 14)).foregroundStyle(MainTheme.muted).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 18)
            } else {
                ForEach(rows) { row in
                    HomeRecentLine(row: row, times: rows.map(\.time)) { open(row.id) }
                    Hairline()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("最近说的", "Recent"))
    }
}

private struct HomeRecentLine: View {
    let row: HomeRecentRow
    /// Every line's time, so all texts start at the same place.
    let times: [String]
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 16) {
                ZStack(alignment: .leading) {
                    ForEach(times.indices, id: \.self) { Text(times[$0]).hidden() }.accessibilityHidden(true)
                    Text(row.time)
                }
                .font(.system(size: 14)).monospacedDigit().foregroundStyle(MainTheme.muted).fixedSize()
                .frame(minWidth: 56, alignment: .leading)
                Text(row.text).font(.system(size: 16, weight: .medium)).lineLimit(1)
                    .underline(hovering, color: MainTheme.strongLine)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(row.app ?? "–").font(.system(size: 14)).foregroundStyle(MainTheme.muted).lineLimit(1)
                    .frame(minWidth: 72, alignment: .trailing).layoutPriority(1)
                    .accessibilityHidden(row.app == nil)
            }
            .frame(height: 49).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityHint(L10n.text("在语音记录中打开", "Opens in History"))
        .accessibilityIdentifier("home.recent")
    }
}
