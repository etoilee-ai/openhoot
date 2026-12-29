import OpenHootInterface
import SwiftUI

/// Shared parts of the main window's pages: large titles, ink rules between parts, hairlines
/// between rows, and words with a line under the chosen one in place of boxes.
enum PageMetrics {
    /// Above a page's title, below the top bar.
    static let top: CGFloat = 16
    static let bottom: CGFloat = 24
    /// Between a page's title row and its first rule.
    static let titleGap: CGFloat = 18
}

/// Negative tracking clips the last glyph of large text, so that one keeps its own width.
struct TightText: View {
    let text: String
    let size: CGFloat
    var weight: Font.Weight = .semibold
    let tracking: CGFloat
    /// Figures in very large type stand closer with digits of their own widths.
    var tabular = true

    init(
        _ text: String, size: CGFloat, weight: Font.Weight = .semibold, tracking: CGFloat, tabular: Bool = true
    ) {
        self.text = text
        self.size = size
        self.weight = weight
        self.tracking = tracking
        self.tabular = tabular
    }

    var body: some View {
        let font = Font.system(size: size, weight: weight)
        (Text(text.dropLast()).tracking(tracking) + Text(text.suffix(1)))
            .font(tabular ? font.monospacedDigit() : font)
            .accessibilityLabel(text)
    }
}

/// A page's title with its controls at the right, on one baseline.
struct PageHeader<Controls: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        HStack(alignment: .bottom, spacing: 24) {
            VStack(alignment: .leading, spacing: 2) {
                TightText(title, size: 44, tracking: -1.5).lineLimit(1).frame(height: 53)
                    .padding(.leading, -2).accessibilityAddTraits(.isHeader)
                if let note {
                    Text(note).font(.system(size: 14)).foregroundStyle(MainTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .fixedSize(horizontal: note == nil, vertical: false)
            Spacer(minLength: 0)
            controls().padding(.bottom, 4)
        }
    }
}

extension PageHeader where Controls == EmptyView {
    init(title: String, note: String? = nil) {
        self.init(title: title, note: note) { EmptyView() }
    }
}

/// The ink rule that opens a part of a page; `Hairline` separates its rows.
struct PageRule: View {
    var body: some View {
        Rectangle().fill(MainTheme.text).frame(height: 1).accessibilityHidden(true)
    }
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(MainTheme.line)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1).accessibilityHidden(true)
    }
}

/// A choice between a few words: the chosen one is bold with an ink line under it. Every word keeps
/// the width of its bold form, so nothing moves when the choice changes.
struct WordTabs<Value: Hashable>: View {
    let label: String
    let options: [(value: Value, title: String)]
    let selection: Value
    let select: (Value) -> Void

    init(
        _ label: String, options: [(value: Value, title: String)], selection: Value,
        select: @escaping (Value) -> Void
    ) {
        self.label = label
        self.options = options
        self.selection = selection
        self.select = select
    }

    var body: some View {
        HStack(spacing: 18) {
            ForEach(options, id: \.value) { option in
                WordTab(title: option.title, selected: option.value == selection) { select(option.value) }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

private struct WordTab: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            StableWord(title: title, selected: selected)
                .foregroundStyle(selected || hovering ? MainTheme.text : MainTheme.muted)
                .frame(height: 28)
                .overlay(alignment: .bottom) {
                    if selected { Rectangle().fill(MainTheme.text).frame(height: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A word that turns bold when chosen without changing its width.
struct StableWord: View {
    let title: String
    let selected: Bool

    var body: some View {
        ZStack {
            Text(title).font(.system(size: 14, weight: .semibold)).hidden().accessibilityHidden(true)
            Text(title).font(.system(size: 14, weight: selected ? .semibold : .medium))
        }
        .monospacedDigit().lineLimit(1).fixedSize()
    }
}

/// Search with only a line under it, ink while typing. Esc and the round button clear it.
struct PageSearchField: View {
    let prompt: String
    @Binding var text: String
    let focused: FocusState<Bool>.Binding
    var width: CGFloat = 200
    /// Esc left the field, which has let go of the keyboard by then: asked for in the same moment,
    /// it would stay nowhere.
    var left: () -> Void = {}
    @State private var leaving = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium))
                .foregroundStyle(MainTheme.muted).accessibilityHidden(true)
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(MainTheme.muted))
                .textFieldStyle(.plain).font(.system(size: 14)).focused(focused)
                .onExitCommand {
                    text = ""
                    leaving = true
                    focused.wrappedValue = false
                }
                .onChange(of: focused.wrappedValue) { _, focused in
                    if !focused, leaving { left() }
                    leaving = false
                }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13))
                        .foregroundStyle(MainTheme.faint).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.text("清空", "Clear"))
            }
        }
        .frame(width: width, height: 34)
        .overlay(alignment: .bottom) {
            Rectangle().fill(focused.wrappedValue ? MainTheme.text : MainTheme.strongLine)
                .frame(height: focused.wrappedValue ? 2 : 1).accessibilityHidden(true)
        }
    }
}

/// The pages' button: a capsule, ink for the one main action, outlined otherwise.
struct PageButtonStyle: ButtonStyle {
    var primary = false
    var small = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: small ? 13 : 14, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, small ? 12 : 16).frame(height: small ? 28 : 34)
            .foregroundStyle(primary ? MainTheme.panel : MainTheme.text)
            .background(
                primary ? MainTheme.text.opacity(hovering ? 0.84 : 1) : MainTheme.panel, in: Capsule(style: .circular)
            )
            .overlay {
                if !primary {
                    Capsule(style: .circular).strokeBorder(hovering ? MainTheme.text : MainTheme.strongLine)
                }
            }
            .contentShape(Capsule(style: .circular))
            .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.7 : 1)
            .onHover { hovering = $0 }
    }
}

/// An action that is only a word: grey, ink under the pointer.
struct PlainWordStyle: ButtonStyle {
    var color = MainTheme.muted
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .medium)).lineLimit(1)
            .foregroundStyle(hovering && enabled ? MainTheme.text : color)
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.7 : 1)
            .onHover { hovering = $0 }
    }
}

/// A share of the longest one, as a round-ended ink bar without a track; nothing is one pale dot.
struct ShareBar: View {
    /// 0 to 1.
    let share: Double
    var thickness: CGFloat = 8

    var body: some View {
        GeometryReader { space in
            Capsule().fill(share > 0 ? MainTheme.text : MainTheme.active)
                .frame(width: max(thickness, space.size.width * min(1, max(0, share))), height: thickness)
        }
        .frame(height: thickness).accessibilityHidden(true)
    }
}

/// What the pointer rests on in a chart: black, with the date in bold.
struct ChartLabel: View {
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title).fontWeight(.semibold)
            Text(detail).opacity(0.75)
        }
        .font(.system(size: 13)).monospacedDigit().foregroundStyle(MainTheme.panel)
        .lineLimit(1).fixedSize()
        .padding(.horizontal, 12).frame(height: 24)
        .background(MainTheme.text, in: Capsule())
    }
}

/// Dates and lengths of time in the pages' own short form.
enum PageText {
    static func locale(_ language: AppLanguage = AppPreferences.language()) -> Locale { language.locale }

    /// `16:40`, on every Mac.
    static func time(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// `Dec 3`, or with the year when it is not this one.
    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let style = Date.FormatStyle(locale: locale(), calendar: calendar, timeZone: calendar.timeZone).month().day()
        let thisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        return date.formatted(thisYear ? style : style.year())
    }

    /// `Thu`.
    static func weekday(_ date: Date, calendar: Calendar = .current) -> String {
        date.formatted(
            Date.FormatStyle(locale: locale(), calendar: calendar, timeZone: calendar.timeZone).weekday(.abbreviated))
    }

    /// `Thu, Dec 3`.
    static func weekdayAndDay(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let (weekday, day) = (weekday(date, calendar: calendar), day(date, now: now, calendar: calendar))
        return L10n.text("\(day) \(weekday)", "\(weekday), \(day)")
    }

    /// `0 min`, `under 1 min`, `24 min`, `1 hr 38 min` or `2 hr`.
    static func minutes(_ minutes: Int, any: Bool = false) -> String {
        if minutes < 1 { return any ? L10n.text("不到 1 分钟", "under 1 min") : L10n.text("0 分钟", "0 min") }
        let (hours, rest) = (minutes / 60, minutes % 60)
        guard hours > 0 else { return L10n.text("\(rest) 分钟", "\(rest) min") }
        guard rest > 0 else { return L10n.text("\(hours) 小时", "\(hours) hr") }
        return L10n.text("\(hours) 小时 \(rest) 分", "\(hours) hr \(rest) min")
    }

    static func duration(_ seconds: Double) -> String {
        minutes(Int((seconds / 60).rounded()), any: seconds > 0)
    }

    /// Thousands take a comma everywhere.
    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    static func words(_ count: Int) -> String {
        L10n.text("\(number(count)) 字", count == 1 ? "1 word" : "\(number(count)) words")
    }

    static func dictations(_ count: Int) -> String {
        L10n.text("\(number(count)) 次语音输入", count == 1 ? "1 dictation" : "\(number(count)) dictations")
    }
}
