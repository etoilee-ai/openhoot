import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Beside the History title: which records the page lists. The tabs start where the open record
/// does and stay there; the search field opens into its own space at the right.
struct HistoryControls: View {
    let entries: [OpenHootHistory.Entry]
    @Bindable var state: MainWindowState
    let narrow: Bool

    static let kinds: [OpenHootHistory.Kind?] = [nil, .input, .task]

    var body: some View {
        HistoryControlsLayout(narrow: narrow) {
            HStack(spacing: narrow ? 16 : 20) {
                ForEach(Self.kinds, id: \.self) { kind in
                    MainTab(title: Self.title(kind), selected: state.historyFilter.kind == kind) {
                        state.historyFilter.kind = kind
                    }
                }
            }
            .accessibilityElement(children: .contain).accessibilityLabel(L10n.text("类型", "Kind"))
            HistoryAppMenu(entries: entries, filter: $state.historyFilter)
            HistorySearchField(query: $state.historyFilter.query)
        }
    }

    static func title(_ kind: OpenHootHistory.Kind?) -> String {
        switch kind {
        case nil: L10n.text("全部", "All")
        case .input: ShortcutPurpose.openHootInput.title
        case .task: ShortcutPurpose.openHootTask.title
        }
    }
}

/// Tabs, app menu and search field on one line. Nothing here depends on whether the field is open.
struct HistoryControlsLayout: Layout {
    let narrow: Bool

    static let height: CGFloat = 34
    /// The room the app menu always has; a longer name uses what is free before the field.
    private var menu: CGFloat { narrow ? 86 : 100 }
    private var gap: CGFloat { narrow ? 16 : 24 }
    var field: CGFloat { narrow ? 172 : 200 }

    /// The open record's edge, or further left when the window is too small for that.
    func start(tabs: CGFloat, in width: CGFloat) -> CGFloat {
        let record = MainSplitWidth.list(in: width) + 1 + MainTheme.sectionGap
        return max(0, min(record, width - field - gap - menu - gap - tabs))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.replacingUnspecifiedDimensions().width, height: Self.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let tabs = subviews[0].sizeThatFits(.unspecified).width
        let x = bounds.minX + start(tabs: tabs, in: bounds.width)
        subviews[0].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        let app = x + tabs + gap
        let free = max(0, bounds.maxX - field - gap - app)
        let ideal = subviews[1].sizeThatFits(.unspecified).width
        subviews[1].place(
            at: CGPoint(x: app, y: bounds.midY), anchor: .leading,
            proposal: ProposedViewSize(width: min(ideal, free), height: Self.height))
        subviews[2].place(
            at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
            proposal: ProposedViewSize(width: field, height: Self.height))
    }
}

/// Lists one app's dictations. It rests while only spoken tasks show: they have no app.
private struct HistoryAppMenu: View {
    let entries: [OpenHootHistory.Entry]
    @Binding var filter: HistoryFilter
    @State private var hovering = false

    private static var all: String { L10n.text("全部软件", "All apps") }

    var body: some View {
        let chosen = filter.shownApp(in: entries)
        let title = chosen.map { InstalledApp.known($0).name } ?? Self.all
        Menu {
            Picker(L10n.text("软件", "App"), selection: Binding(get: { chosen }, set: { filter.app = $0 })) {
                Text(Self.all).tag(String?.none)
                Divider()
                ForEach(HistoryFilter.apps(in: entries), id: \.app) { item in
                    let app = InstalledApp.known(item.app)
                    Label {
                        Text(app.name)
                    } icon: {
                        Image(nsImage: app.menuIcon)
                    }
                    .badge(item.count).tag(String?.some(item.app))
                }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 5) {
                Text(title).fontWeight(chosen == nil ? .medium : .semibold).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .font(.system(size: 14))
            .foregroundStyle(chosen != nil || hovering ? MainTheme.text : MainTheme.muted)
            .frame(height: HistoryControlsLayout.height).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .onHover { hovering = $0 }
        .disabled(filter.kind == .task)
        .accessibilityLabel(L10n.text("软件", "App")).accessibilityValue(title)
        .accessibilityIdentifier("history.app")
    }
}

/// A magnifying glass that opens to its left into a field. It closes when left empty and stays open
/// while it holds words.
struct HistorySearchField: View {
    @Binding var query: String
    @State private var open: Bool
    /// What the field itself last set: a different `query` came from outside.
    @State private var typed: String
    @State private var focus = 0
    @ReduceMotion private var reduceMotion

    init(query: Binding<String>, open: Bool = false) {
        _query = query
        _typed = State(initialValue: query.wrappedValue)
        _open = State(initialValue: open || !query.wrappedValue.isEmpty)
    }

    private static var title: String { L10n.text("搜索语音记录", "Search history") }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: expand) {
                Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium))
                    .frame(width: 16, height: HistoryControlsLayout.height)
                    .padding(.horizontal, 8).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, -8)
            .help(open ? "" : Self.title).accessibilityLabel(Self.title).accessibilityHidden(open)
            .accessibilityIdentifier("history.search.open")
            if open {
                HStack(spacing: 6) {
                    InlineTextField(
                        title: Self.title, identifier: "history.search",
                        text: Binding(get: { query }, set: { type($0) }), focus: focus, cancel: close)
                    if !query.isEmpty {
                        Button {
                            type("")
                            focus += 1
                        } label: {
                            Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                .foregroundStyle(.white, MainTheme.strongLine).frame(width: 16, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(L10n.text("清空", "Clear"))
                        .accessibilityLabel(L10n.text("清空", "Clear"))
                    }
                }
                // The field takes its place at once, so it waits until the glass has passed.
                .transition(
                    .asymmetric(
                        insertion: .opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.15).delay(0.15)),
                        removal: .identity))
            }
        }
        .font(.system(size: 14)).foregroundStyle(MainTheme.muted)
        .padding(.horizontal, open ? 12 : 0)
        .frame(maxWidth: open ? .infinity : 16, alignment: .leading)
        .frame(height: HistoryControlsLayout.height)
        .overlay {
            Capsule(style: .circular).strokeBorder(MainTheme.strongLine).opacity(open ? 1 : 0)
                .allowsHitTesting(false)
        }
        .background { OutsideClick(active: open && query.isEmpty, action: close) }
        .frame(maxWidth: .infinity, alignment: .trailing)
        // Show all history clears the words from outside.
        .onChange(of: query) { if query.isEmpty, !typed.isEmpty { close() } }
    }

    private func type(_ words: String) {
        typed = words
        query = words
    }

    private func expand() {
        if open {
            focus += 1
        } else {
            withAnimation(animation) { open = true }
        }
    }

    private func close() {
        type("")
        withAnimation(animation) { open = false }
    }

    private var animation: Animation? {
        reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.3)
    }
}

/// A text with the words that were searched for in bold on a pale ground.
func highlighted(_ text: AttributedString, _ words: String, size: CGFloat) -> AttributedString {
    var text = text
    let plain = String(text.characters)
    for range in HistoryFilter.matches(of: words, in: plain) {
        let start = plain.distance(from: plain.startIndex, to: range.lowerBound)
        let length = plain.distance(from: range.lowerBound, to: range.upperBound)
        let lower = text.index(text.startIndex, offsetByCharacters: start)
        let upper = text.index(lower, offsetByCharacters: length)
        text[lower..<upper].backgroundColor = MainTheme.accentSoft
        text[lower..<upper].font = .system(size: size, weight: .bold)
    }
    return text
}
