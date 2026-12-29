import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// 语音记录: what was said, by day, spoken tasks and dictations together. Each day's name stays at the
/// top while its entries scroll.
struct OpenHootHistoryList: View {
    static let width: CGFloat = 348
    /// The rows keep their width beside a scroll bar that is always shown.
    private static let rowWidth: CGFloat = 324

    let days: [OpenHootHistory.Day]
    let chosen: String
    /// What was searched for.
    let words: String
    let now: Date
    let choose: (OpenHootHistory.Entry) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
            ForEach(days) { day in
                Section {
                    ForEach(day.entries) { entry in
                        OpenHootHistoryRow(entry: entry, chosen: entry.id == chosen, words: words) { choose(entry) }
                            .id(entry.id)
                    }
                } header: {
                    OpenHootHistoryDay(day: day.id, count: day.entries.count, now: now)
                }
            }
        }
        .frame(width: Self.rowWidth).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The names of days and moments in History.
enum HistoryDate {
    /// `Today`, `Yesterday` or `Dec 3`.
    static func name(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return L10n.text("今天", "Today") }
        return isYesterday(date, now: now, calendar: calendar)
            ? L10n.text("昨天", "Yesterday") : PageText.day(date, now: now, calendar: calendar)
    }

    /// What follows the name: `Thu, Dec 3` for today and yesterday, otherwise `Thursday`.
    static func detail(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) || isYesterday(date, now: now, calendar: calendar) {
            return PageText.weekdayAndDay(date, now: now, calendar: calendar)
        }
        let style = Date.FormatStyle(locale: PageText.locale(), calendar: calendar, timeZone: calendar.timeZone)
        return date.formatted(style.weekday(.wide))
    }

    private static func isYesterday(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        calendar.date(byAdding: .day, value: -1, to: now).map { calendar.isDate(date, inSameDayAs: $0) } ?? false
    }
}

extension OpenHootHistory.Entry {
    var date: Date { Date(timeIntervalSince1970: at / 1000) }

    /// Where the words went; nil where it was not kept.
    var place: String? { kind == .task ? ShortcutPurpose.openHootTask.title : app?.name }
}

private struct OpenHootHistoryDay: View {
    let day: Date
    let count: Int
    let now: Date

    var body: some View {
        let (name, detail) = (HistoryDate.name(day, now: now), HistoryDate.detail(day, now: now))
        HStack(spacing: 6) {
            Text(name).fontWeight(.semibold)
            Text(detail).foregroundStyle(MainTheme.muted)
            Spacer(minLength: 0)
            Text("\(count)").foregroundStyle(MainTheme.muted)
        }
        .font(.system(size: 13)).monospacedDigit().lineLimit(1)
        .frame(height: 44).background(MainTheme.panel)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("\(name)，\(detail)，\(count) 条", "\(name), \(detail), \(count) listed"))
        .accessibilityAddTraits(.isHeader)
    }
}

private struct OpenHootHistoryRow: View {
    let entry: OpenHootHistory.Entry
    let chosen: Bool
    let words: String
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        let place = [entry.place, PageText.time(entry.date)].compactMap(\.self)
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 4) {
                // Not selectable: in the page's lazy stack, selectable rows sent SwiftUI into a layout
                // loop that froze the App while scrolling. The open entry's text is selectable.
                Text(HistoryText.marked(entry.preview, words: words, size: 14))
                    .font(.system(size: 14, weight: chosen ? .semibold : .medium))
                    .lineSpacing(3).lineLimit(2).multilineTextAlignment(.leading).padding(.vertical, 1.5)
                Text(place.joined(separator: L10n.text(" · ", ", ")))
                    .font(.system(size: 13)).monospacedDigit().foregroundStyle(MainTheme.muted)
                    .lineLimit(1).frame(height: 18)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, chosen ? 16 : 0)
            .overlay(alignment: .leading) {
                if chosen { Capsule().fill(MainTheme.text).frame(width: 5) }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .opacity(hovering && !chosen ? 0.7 : 1)
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .padding(.bottom, 1).overlay(alignment: .bottom) { Hairline() }
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("history.entry")
    }
}
