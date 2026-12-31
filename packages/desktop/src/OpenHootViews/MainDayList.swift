import OpenHootInterface
import SwiftUI

/// The left side of History and Tasks: one row per item under its day, newest first. The chosen row
/// carries a black bar and fills the right side. With focus, the arrow keys move between rows.
struct MainDayList<Item: Identifiable, Meta: View>: View where Item.ID == String {
    let items: [Item]
    let selection: String?
    /// Epoch milliseconds.
    let at: (Item) -> Double
    let title: (Item) -> String
    let accessibility: String
    let open: (String) -> Void
    /// Space and Delete act on the chosen row where the page offers it.
    var play: (() -> Void)?
    var delete: (() -> Void)?
    /// Words to mark in the titles.
    var highlight = ""
    /// Each day's number of items, at the right of its name.
    var counts = false
    @ViewBuilder let meta: (Item) -> Meta
    @FocusState private var focused: Bool
    @Environment(\.locale) private var locale

    struct Day: Identifiable {
        let id: Date
        let items: [Item]
    }

    /// Days newest first; a day keeps the order its items came in.
    static func days(_ items: [Item], at: (Item) -> Double) -> [Day] {
        Dictionary(grouping: items) {
            Calendar.current.startOfDay(for: Date(timeIntervalSince1970: at($0) / 1000))
        }
        .map { Day(id: $0.key, items: $0.value) }.sorted { $0.id > $1.id }
    }

    var body: some View {
        let days = Self.days(items, at: at)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(days) { day in
                        heading(day)
                        ForEach(day.items) { row($0) }
                    }
                }
                .padding(.trailing, MainTheme.sectionGap).padding(.bottom, MainTheme.pageBottom)
            }
            .scrollIndicators(.never)
            .focusable().focusEffectDisabled().focused($focused)
            .onKeyPress(.upArrow) { move(-1, in: days, proxy: proxy) }
            .onKeyPress(.downArrow) { move(1, in: days, proxy: proxy) }
            .onKeyPress(.space) { act(play) }
            .onKeyPress(.delete) { act(delete) }
            // Deletion or expiry can change the selection without a key press.
            .task(id: selection) { if let selection { proxy.scrollTo(selection) } }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(accessibility)
    }

    private func heading(_ group: Day) -> some View {
        let day = group.id
        let calendar = Calendar.current
        let date = day.formatted(.dateTime.month(.wide).day().locale(locale))
        let near: String? =
            calendar.isDateInToday(day)
            ? L10n.text("今天", "Today")
            : calendar.isDateInYesterday(day) ? L10n.text("昨天", "Yesterday") : nil
        return HStack(spacing: 6) {
            Text(near ?? date).fontWeight(.semibold).foregroundStyle(MainTheme.text)
            Text(near == nil ? day.formatted(.dateTime.weekday(.wide).locale(locale)) : date)
            if counts {
                Spacer(minLength: 0)
                Text(group.items.count, format: .number).monospacedDigit()
            }
        }
        .font(.system(size: 13)).foregroundStyle(MainTheme.muted).frame(height: 44)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func row(_ item: Item) -> some View {
        let selected = item.id == selection
        return Button {
            open(item.id)
            focused = true
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(highlighted(AttributedString(title(item)), highlight, size: 14)).font(
                    .system(size: 14, weight: selected ? .semibold : .medium)
                )
                .lineSpacing(3).lineLimit(2).multilineTextAlignment(.leading)
                .foregroundStyle(MainTheme.text)
                HStack(spacing: 8) { meta(item) }
                    .font(.system(size: 13)).foregroundStyle(MainTheme.muted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, MainTheme.controlGap)
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(MainTheme.text).frame(width: 4).accessibilityHidden(true) }
            }
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) {
                Rectangle().fill(MainTheme.line).frame(height: 1).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .id(item.id)
    }

    private func act(_ action: (() -> Void)?) -> KeyPress.Result {
        guard let action else { return .ignored }
        action()
        return .handled
    }

    private func move(_ step: Int, in days: [Day], proxy: ScrollViewProxy) -> KeyPress.Result {
        let ids = days.flatMap(\.items).map(\.id)
        guard !ids.isEmpty else { return .ignored }
        let current = selection.flatMap(ids.firstIndex(of:))
        let next = ids[current.map { min(max($0 + step, 0), ids.count - 1) } ?? 0]
        if next != selection {
            open(next)
        } else {
            proxy.scrollTo(next)
        }
        return .handled
    }
}

enum MainSplitWidth {
    /// The list's width on a page whose content is this wide.
    static func list(in content: CGFloat) -> CGFloat { min(360, max(256, (content * 0.36).rounded())) }
}

/// A list beside what is chosen in it, under the page's black line. The detail reaches the window's
/// edge, so its scroll bar stays clear of the words; it keeps the page's margin itself.
struct MainSplit<List: View, Detail: View>: View {
    let side: CGFloat
    var showsList = true
    @ViewBuilder let list: () -> List
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        VStack(spacing: 0) {
            MainPageRule().padding(.trailing, side)
            GeometryReader { panel in
                let contentWidth = panel.size.width - side
                HStack(spacing: 0) {
                    if showsList {
                        list().frame(width: MainSplitWidth.list(in: contentWidth))
                        Rectangle().fill(MainTheme.line).frame(width: 1).accessibilityHidden(true)
                    }
                    detail().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .padding(.leading, side)
    }
}

/// The time of day a record was made.
func recordTime(_ at: Double) -> Text {
    Text(Date(timeIntervalSince1970: at / 1000), style: .time)
}
