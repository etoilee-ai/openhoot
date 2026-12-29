import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// What was said, dictated or asked of Voice Assistant: a list by day, and the chosen one beside it.
struct HistoryPage: View {
    let records: DictationStores
    let model: ActivityOverlayModel
    @Bindable var state: MainWindowState

    var body: some View {
        // Gathered here, so that searching and choosing do not gather them again.
        HistoryContent(
            entries: OpenHootHistory.entries(model.allTasks, inputs: records.history.items), records: records,
            model: model, state: state)
    }
}

private struct HistoryContent: View {
    let entries: [OpenHootHistory.Entry]
    let records: DictationStores
    let model: ActivityOverlayModel
    let state: MainWindowState
    @State private var query = OpenHootHistory.Query()
    @FocusState private var searching: Bool
    @FocusState private var browsing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: MainSection.records.title) {
                if !entries.isEmpty { controls }
            }
            .padding(.top, PageMetrics.top).padding(.bottom, PageMetrics.titleGap)
            PageRule()
            HistoryBrowser(
                listing: OpenHootHistory.Listing(entries, query: query), query: query, any: !entries.isEmpty,
                records: records, model: model, state: state, focused: $browsing, searching: searching)
        }
        .padding(.horizontal, MainTheme.pageInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: state.visible) { _, visible in
            if visible { browsing = true }
        }
        // An entry opened from another page must not be hidden by what was searched for here.
        .onChange(of: state.recordFocus, initial: true) { _, id in
            if id != nil { query = .init() }
        }
        .onChange(of: entries) { _, entries in
            if let app = query.app, !entries.contains(where: { $0.app?.bundleID == app }) { query.app = nil }
        }
    }

    private var controls: some View {
        HStack(spacing: 28) {
            WordTabs(
                L10n.text("显示", "Show"),
                options: OpenHootHistory.Filter.allCases.map { ($0, title($0)) }, selection: query.filter
            ) { query.filter = $0 }
            HistoryAppMenu(apps: OpenHootHistory.apps(entries), app: $query.app)
            PageSearchField(
                prompt: L10n.text("搜索语音记录", "Search history"), text: $query.search, focused: $searching,
                left: { browsing = true }
            )
            .background {
                Button(L10n.text("搜索语音记录", "Search history")) { searching = true }
                    .keyboardShortcut("f").opacity(0).accessibilityHidden(true)
            }
        }
    }

    private func title(_ filter: OpenHootHistory.Filter) -> String {
        switch filter {
        case .all: L10n.text("全部", "All")
        case .dictation: ShortcutPurpose.openHootInput.title
        case .assistant: ShortcutPurpose.openHootTask.title
        }
    }
}

/// Shows the entries of one app.
struct HistoryAppMenu: View {
    let apps: [OpenHootHistory.AppCount]
    @Binding var app: String?

    var body: some View {
        // Entries of earlier versions name no app.
        if !apps.isEmpty {
            let chosen = apps.first { $0.id == app }?.app.name
            let all = HistoryAppChoices.all
            Menu {
                HistoryAppChoices(apps: apps, app: $app)
            } label: {
                HStack(spacing: 4) {
                    AtMost(width: 140) { Text(chosen ?? all).lineLimit(1).truncationMode(.tail) }
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .frame(height: 28)
            }
            .menuStyle(.button).buttonStyle(PlainWordStyle(color: chosen == nil ? MainTheme.muted : MainTheme.text))
            .menuIndicator(.hidden)
            .accessibilityLabel(L10n.text("App", "App")).accessibilityValue(chosen ?? all)
            .accessibilityIdentifier("history.apps")
        }
    }
}

/// The apps found in History, with how many entries each has whatever is searched for.
struct HistoryAppChoices: View {
    let apps: [OpenHootHistory.AppCount]
    @Binding var app: String?

    static var all: String { L10n.text("所有 App", "All apps") }

    var body: some View {
        Toggle(Self.all, isOn: choice(nil))
        Divider()
        ForEach(apps) { item in
            Toggle(isOn: choice(item.id)) {
                Label {
                    Text(item.app.name)
                } icon: {
                    Image(nsImage: Self.icon(item.id))
                }
            }
            .badge(item.count)
        }
    }

    private func choice(_ id: String?) -> Binding<Bool> {
        Binding(get: { app == id }, set: { _ in app = id })
    }

    /// A menu shows a picture at its own size.
    private static func icon(_ id: String) -> NSImage {
        let icon = DictationAppIcon.image(id).copy() as? NSImage ?? NSImage()
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}

/// As wide as its content, up to a limit and the room there is.
private struct AtMost: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(limited(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: limited(ProposedViewSize(bounds.size)))
    }

    private func limited(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(width, proposal.width ?? width), height: proposal.height)
    }
}

/// The list and the open entry. It stays while a search finds nothing, so what was open comes back.
private struct HistoryBrowser: View {
    let listing: OpenHootHistory.Listing
    let query: OpenHootHistory.Query
    /// Anything at all is kept, whatever the query leaves.
    let any: Bool
    let records: DictationStores
    let model: ActivityOverlayModel
    let state: MainWindowState
    let focused: FocusState<Bool>.Binding
    let searching: Bool
    /// The newest entry on arrival. It stays open when a newer one arrives.
    @State private var first: String?
    @State private var recording: HistoryRecording?
    @State private var player = RecordingPlayer()
    @State private var deleting: OpenHootHistory.Entry?
    /// The entry to bring to the middle of the list; the number asks again for the same one.
    @State private var centred = Centred()
    @State private var now = Date()
    @ReduceMotion private var reduceMotion

    private var chosen: String? { state.recordChosen ?? first }

    private struct Centred: Equatable {
        var query = OpenHootHistory.Query()
        var times = 0
    }

    var body: some View {
        Group {
            if let entry = listing.entry(chosen) {
                ScrollViewReader { proxy in
                    HStack(spacing: 0) {
                        list(entry, proxy)
                        Hairline(vertical: true)
                        detail(entry).padding(.top, 20).padding(.leading, 40)
                    }
                    .task(id: Centred(query: query, times: centred.times)) {
                        proxy.scrollTo(entry.id, anchor: .center)
                        // A lazy list knows where a distant row is only after coming near it.
                        try? await Task.sleep(for: .milliseconds(50))
                        if !Task.isCancelled { proxy.scrollTo(entry.id, anchor: .center) }
                    }
                }
            } else {
                nothing
            }
        }
        .onChange(of: state.recordFocus, initial: true) { _, id in
            guard let id else { return }
            state.recordChosen = id
            centred.times += 1
            state.recordFocus = nil
        }
        .onChange(of: listing.entry(chosen)?.id, initial: true) { open(listing.entry(chosen)) }
        .onChange(of: state.visible) { _, visible in
            now = Date()
            if !visible { player.stop() }
        }
        .onChange(of: model.microphoneOn, initial: true) { _, on in player.microphoneOn = on }
        // The text is listed before its recording is written.
        .onChange(of: records.history.recorded) { _, id in
            if let entry = listing.entry(chosen), entry.id == id, recording == nil { open(entry) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            now = Date()
        }
        .onDisappear { player.close() }
        .alert(
            L10n.text("删除这条语音记录？", "Delete this dictation?"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting
        ) { entry in
            Button(L10n.text("删除", "Delete"), role: .destructive) { delete(entry) }
            Button(L10n.text("取消", "Cancel"), role: .cancel) {}
        } message: { entry in
            Text(
                recording?.entry == entry.id
                    ? L10n.text(
                        "它的文字和录音会从这台 Mac 上删除，不能撤销。",
                        "Its text and recording will be removed from this Mac. You can’t undo this.")
                    : L10n.text(
                        "它的文字会从这台 Mac 上删除，不能撤销。",
                        "Its text will be removed from this Mac. You can’t undo this."))
        }
    }

    // MARK: Parts

    private func list(_ entry: OpenHootHistory.Entry, _ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            OpenHootHistoryList(days: listing.days, chosen: entry.id, words: query.words, now: now) {
                state.recordChosen = $0.id
                focused.wrappedValue = true
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: OpenHootHistoryList.width)
        .focusable().focusEffectDisabled().focused(focused)
        // On arrival, and back from a search that found nothing, but not while one is typed. Only a
        // list that is already there can take the keyboard.
        .task { if !searching { focused.wrappedValue = true } }
        .onKeyPress(.upArrow) { move(-1, from: entry, proxy) }
        .onKeyPress(.downArrow) { move(1, from: entry, proxy) }
        .onKeyPress(.space, phases: .down) { _ in
            guard recording?.playable == true else { return .ignored }
            player.toggle()
            return .handled
        }
        .onKeyPress(keys: [.delete, KeyEquivalent("\u{7F}")], phases: .down) { _ in
            guard entry.kind == .input else { return .ignored }
            deleting = entry
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("语音记录列表", "Entries"))
    }

    private func detail(_ entry: OpenHootHistory.Entry) -> some View {
        HistoryDetail(
            entry: entry, words: query.words, now: now,
            recording: recording?.entry == entry.id ? recording : nil, player: player,
            dictionary: records.dictionary, copyKey: focused.wrappedValue,
            openTask: { state.revealTask($0) }, delete: { deleting = entry }
        )
        // Each entry opens on its final text, from the top.
        .id(entry.id)
    }

    private var nothing: some View {
        VStack(alignment: .leading, spacing: 4) {
            TightText(
                !any
                    ? L10n.text("这里还没有记录", "Nothing here yet")
                    : query.words.isEmpty
                        ? L10n.text("没有内容", "Nothing to show")
                        : L10n.text("没有找到“\(query.words)”", "Nothing matches “\(query.words)”"),
                size: 22, tracking: -0.4
            )
            .lineLimit(2)
            if !any {
                Text(L10n.text("你说的话只保存在这台 Mac 上。", "What you dictate is kept here, on this Mac only."))
                    .font(.system(size: 14)).foregroundStyle(MainTheme.muted)
            }
        }
        .padding(.top, 24)
    }

    // MARK: Actions

    private func open(_ entry: OpenHootHistory.Entry?) {
        player.close()
        recording = nil
        if chosen == nil { first = entry?.id }
        guard let entry, entry.kind == .input, let recordings = records.recordings,
            let url = recordings.url(for: entry.id)
        else { return }
        recording = HistoryRecording(
            entry: entry.id, keptUntil: recordings.keptUntil(entry.id), playable: player.open(url))
    }

    private func move(_ step: Int, from entry: OpenHootHistory.Entry, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let next = listing.neighbour(of: entry.id, by: step) else { return .handled }
        state.recordChosen = next.id
        // Upwards, the row above it comes into view as well, or the day's name would cover it.
        let target = step < 0 ? listing.neighbour(of: next.id, by: -1) ?? next : next
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { proxy.scrollTo(target.id) }
        return .handled
    }

    private func delete(_ entry: OpenHootHistory.Entry) {
        if listing.entry(chosen)?.id == entry.id { state.recordChosen = listing.successor(of: entry.id) }
        records.delete(entry.id)
    }
}
