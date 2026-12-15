import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// 语音记录: the time and what was said, by day, spoken tasks and dictations together. Every
/// entry copies its words; one that became a task also opens it on the tasks page
/// (owner 2026-12-02). Rows sit on the page with only a line between them, no card around a day
/// (owner 2026-12-04).
struct OpenHootHistoryList: View {
    let entries: [OpenHootHistory.Entry]
    let openTask: (String) -> Void

    var body: some View {
        let days = Dictionary(grouping: entries) {
            Calendar.current.startOfDay(for: Date(timeIntervalSince1970: $0.at / 1000))
        }
        ForEach(days.keys.sorted(by: >), id: \.self) { day in
            Text(Self.dayLabel(day)).font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(MainTheme.muted).padding(.top, 16)
            VStack(spacing: 0) {
                let rows = (days[day] ?? []).sorted { $0.at > $1.at }
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Divider() }
                    OpenHootHistoryRow(entry: entry, openTask: openTask)
                }
            }
        }
    }

    private static func dayLabel(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return L10n.text("今天", "Today") }
        if calendar.isDateInYesterday(day) { return L10n.text("昨天", "Yesterday") }
        return day.formatted(.dateTime.month().day().weekday())
    }
}

private struct OpenHootHistoryRow: View {
    let entry: OpenHootHistory.Entry
    let openTask: (String) -> Void
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(
                Date(timeIntervalSince1970: entry.at / 1000).formatted(
                    date: .omitted, time: .shortened)
            )
            .font(.system(size: 12.5)).monospacedDigit().foregroundStyle(MainTheme.muted)
            .frame(width: 52, alignment: .leading)
            // Not selectable: in the page's lazy stack, selectable rows sent SwiftUI into a layout
            // loop that froze the App while scrolling. The copy button copies the words.
            Text(entry.said).font(.system(size: 15)).lineSpacing(5).lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            CopyTextButton(
                text: entry.said, title: L10n.text("复制", "Copy"), compact: true,
                visible: hovered)
            if entry.kind == .task {
                Button(L10n.text("查看任务", "View task")) { openTask(entry.id) }
                    .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(MainTheme.accent)
            }
        }
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}
