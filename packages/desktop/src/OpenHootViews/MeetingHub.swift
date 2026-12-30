import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct MeetingHub: View {
    let windows: MeetingWindows
    @State private var query = ""
    @State private var searching = false
    @FocusState private var inSearch: Bool
    @State private var selected: UUID?
    @Environment(\.colorScheme) private var scheme
    private var colors: MeetingNoteColors { .init(scheme: scheme) }
    private var live: Bool { windows.session?.isLive == true }
    private var locale: Locale { AppPreferences.language().locale }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = windows.history.filter { note in
            if live && note.id == windows.session?.note.id { return false }
            return term.isEmpty || note.displayTitle.localizedCaseInsensitiveContains(term)
                || note.thoughts.localizedCaseInsensitiveContains(term)
                || note.summary?.localizedCaseInsensitiveContains(term) == true
                || note.turns.contains { $0.text.localizedCaseInsensitiveContains(term) }
        }
        let preview = notes.first { $0.id == selected } ?? notes.first
        GeometryReader { proxy in
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    MeetingSharing(summaries: windows.summaries, colors: colors)
                    if searching { searchField }
                    Text(L10n.text("过往笔记", "Past notes"))
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.vertical, 14).overlay(alignment: .bottom) { colors.ink.frame(height: 2) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(alignment: .bottom) { colors.line.frame(height: 1) }
                        .padding(.top, searching ? 10 : 28)
                    if windows.readError {
                        Text(L10n.text("部分会议笔记无法读取。", "Some notes could not be read."))
                            .foregroundStyle(colors.muted).padding(.top, 16)
                    }
                    if notes.isEmpty {
                        Text(
                            !term.isEmpty
                                ? L10n.text("没有匹配的笔记", "No matching notes")
                                : L10n.text(
                                    "会议结束后，笔记会保存在这台 Mac 上。",
                                    "After you stop recording, your notes will appear here on this Mac.")
                        )
                        .foregroundStyle(colors.muted).padding(.top, 28)
                        Spacer()
                    } else {
                        history(notes, preview: preview?.id)
                    }
                }
                .padding(.horizontal, proxy.size.width < 910 ? 28 : 40).padding(.top, 40)
                if let preview {
                    colors.line.frame(width: 1)
                    overview(windows.current(preview)).frame(width: min(340, max(240, proxy.size.width * 0.25)))
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                        .background(colors.color(0xfaf9f7, 0x262524))
                }
            }
        }
        .font(.system(size: 14)).foregroundStyle(colors.ink).background(colors.paper).tint(colors.ink)
        .buttonStyle(.plain).onAppear { windows.load() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(L10n.text("会议", "Meetings")).font(.system(size: 24, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button {
                searching = true
                inSearch = true
            } label: {
                Label(L10n.text("搜索", "Search"), systemImage: "magnifyingglass")
            }
            .keyboardShortcut("f").accessibilityIdentifier("meeting-search")
            Button(action: windows.start) {
                Label(
                    live ? L10n.text("返回会议", "Return to Meeting") : L10n.text("开始会议", "Start Meeting"),
                    systemImage: "record.circle")
            }
            .keyboardShortcut(searching ? nil : KeyboardShortcut("n", modifiers: .command))
            .accessibilityIdentifier("meeting-start")
        }
        .lineLimit(1).fixedSize(horizontal: false, vertical: true)
        .buttonStyle(MeetingButtonStyle(fill: colors.line))
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(colors.muted)
            TextField(L10n.text("搜索标题、笔记和转写", "Search titles, notes and transcripts"), text: $query)
                .textFieldStyle(.plain).focused($inSearch).onAppear { inSearch = true }
                .onExitCommand(perform: closeSearch)
            Button(action: closeSearch) { Image(systemName: "xmark.circle.fill").foregroundStyle(colors.muted) }
                .accessibilityLabel(L10n.text("关闭搜索", "Close search"))
                .accessibilityIdentifier("meeting-close-search")
        }
        .padding(.horizontal, 12).frame(height: 34)
        .background(colors.soft, in: RoundedRectangle(cornerRadius: 8)).padding(.top, 16)
    }

    private func closeSearch() {
        searching = false
        query = ""
    }

    private func history(_ notes: [MeetingNote], preview: UUID?) -> some View {
        let days = Dictionary(grouping: notes) { Calendar.current.startOfDay(for: $0.startedAt) }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(days.keys.sorted(by: >), id: \.self) { day in
                    Text(dayTitle(day).uppercased(with: locale))
                        .font(.system(size: 12, weight: .semibold)).tracking(1.1)
                        .foregroundStyle(colors.ink.opacity(0.76))
                        .padding(.leading, 5).padding(.top, 26).padding(.bottom, 11)
                    ForEach(days[day] ?? []) { note in
                        row(note, active: preview == note.id)
                    }
                }
            }.accessibilityElement(children: .contain).padding(.bottom, 32)
        }
    }

    private func row(_ note: MeetingNote, active: Bool) -> some View {
        Button {
            selected = note.id
            windows.review(note)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "doc.text").foregroundStyle(colors.ink.opacity(0.8))
                    .frame(width: 36, height: 36).background(colors.line, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 5) {
                    Text(note.displayTitle).lineLimit(1)
                    Text(note.startedAt.formatted(.dateTime.hour().minute().locale(locale)))
                        .font(.system(size: 12)).foregroundStyle(colors.ink.opacity(0.76))
                }
                Spacer(minLength: 0)
                if active {
                    Image(systemName: "arrow.up.forward.square").foregroundStyle(colors.muted)
                }
            }
            .padding(.horizontal, 12).frame(height: 58)
            .background(active ? colors.soft : .clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .onHover { over in
            // Keep this preview selected as the pointer moves to its actions.
            if over { selected = note.id }
        }
        .accessibilityIdentifier("meeting-row-\(note.id)")
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        let date = day.formatted(.dateTime.month().day().locale(locale))
        if calendar.isDateInToday(day) { return L10n.text("今天，\(date)", "Today, \(date)") }
        if calendar.isDateInYesterday(day) { return L10n.text("昨天，\(date)", "Yesterday, \(date)") }
        if !calendar.isDate(day, equalTo: Date(), toGranularity: .year) {
            return day.formatted(.dateTime.year().month().day().locale(locale))
        }
        return day.formatted(.dateTime.weekday().month().day().locale(locale))
    }

    private func overview(_ note: MeetingNote) -> some View {
        let summary = note.summary ?? ""
        let time = note.startedAt.formatted(.dateTime.hour().minute().locale(locale))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Text(note.displayTitle).font(.system(size: 18, weight: .semibold))
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button {
                    windows.review(note)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                }
                .foregroundStyle(colors.muted).help(L10n.text("在独立窗口打开", "Open in window"))
                .accessibilityIdentifier("meeting-popout")
            }
            Text("\(dayTitle(note.startedAt)) · \(time)")
                .foregroundStyle(colors.ink.opacity(0.77)).padding(.top, 12)
            colors.line.frame(height: 1).padding(.horizontal, -24).padding(.vertical, 26)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if note.interrupted {
                        Text(L10n.text("录音已中断，转写可能不完整。", "Recording interrupted. The transcript may be incomplete."))
                            .foregroundStyle(colors.muted).padding(.bottom, 14)
                    }
                    Text(L10n.text("概览", "OVERVIEW")).font(.system(size: 12, weight: .semibold))
                        .tracking(1).foregroundStyle(colors.muted).padding(.bottom, 20)
                    MeetingSummaryActions(note: note, summaries: windows.summaries, colors: colors) { confirmed in
                        windows.generate(note, replaceEdits: confirmed)
                    }
                    if !summary.isEmpty {
                        Text(summary).lineSpacing(7).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true).padding(.top, 18)
                    }
                }
                .accessibilityElement(children: .contain)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 24)
            }
        }.padding(.horizontal, 24).padding(.top, 42).id(note.id)
    }
}

private struct MeetingButtonStyle: ButtonStyle {
    let fill: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.titleAndIcon).font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 12).frame(height: 32)
            .background(fill, in: RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}
