import OpenHootInterface
import OpenHootPresentation
import SwiftUI

// Keep the user's place when the editor replaces the list, including across main navigation changes.
struct MeetingListState {
    var browsingFolders = false
    var folderID: UUID?
    var highlightedFolder: UUID?
    var selected: UUID?
    var searching = false
    var query = ""

    func matches(_ note: MeetingNote, term: String) -> Bool {
        term.isEmpty || note.displayTitle.localizedCaseInsensitiveContains(term)
            || note.thoughts.localizedCaseInsensitiveContains(term)
            || note.summary?.localizedCaseInsensitiveContains(term) == true
            || note.turns.contains { $0.text.localizedCaseInsensitiveContains(term) }
    }
}

struct MeetingHub: View {
    @Bindable var windows: MeetingWindows
    @FocusState private var inSearch: Bool
    @Environment(\.colorScheme) private var scheme
    private var colors: MeetingNoteColors { .init(scheme: scheme) }
    private var live: Bool { windows.session?.isLive == true }
    private var locale: Locale { AppPreferences.language().locale }
    private var list: MeetingListState { windows.list }
    private var folder: MeetingFolder? { windows.folders.items.first { $0.id == list.folderID } }
    private var grid: Bool { list.browsingFolders && folder == nil }

    var body: some View {
        let term = list.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let recording = live ? windows.session?.noteID : nil
        let saved = windows.history.filter { $0.id != recording }
        let membership = folder?.noteIDs
        let notes =
            grid
            ? []
            : saved.filter { note in
                membership?.contains(note.id) != false && list.matches(note, term: term)
            }
        Group {
            if let session = windows.inline {
                // Folder browsing preserves the return destination. Only a note search limits the arrows.
                let order = term.isEmpty || grid ? saved : notes
                MeetingNoteView(
                    session: session, folders: windows.folders,
                    navigation: navigation(for: session.noteID, in: order),
                    delete: { windows.requestDelete($0) }, back: windows.closeInline
                )
                .id(session.noteID)
                .safeAreaInset(edge: .top) {
                    if windows.actionFailed { readProblem }
                }
            } else {
                library(saved: saved, notes: notes, term: term)
            }
        }
        .font(.system(size: 14)).foregroundStyle(colors.ink).background(colors.paper).tint(colors.ink)
        .buttonStyle(.plain).onAppear { windows.load() }
    }

    private func navigation(for id: UUID, in order: [MeetingNote]) -> MeetingNoteNavigation {
        let index = order.firstIndex { $0.id == id }
        func step(_ offset: Int) -> (() -> Void)? {
            guard let index, order.indices.contains(index + offset) else { return nil }
            let target = order[index + offset]
            return { windows.openInline(target) }
        }
        return MeetingNoteNavigation(previous: step(-1), next: step(1), detach: windows.detach)
    }

    private var readProblem: some View {
        Text(
            L10n.text("笔记已更改或无法读取。请检查文件和访问权限。", "A note changed or can’t be read. Check the file and its permissions.")
        )
        .foregroundStyle(colors.muted).padding(.top, 16)
    }

    private func library(saved: [MeetingNote], notes: [MeetingNote], term: String) -> some View {
        let selected = notes.first { $0.id == list.selected }
        let preview = list.browsingFolders ? (grid ? nil : selected) : selected ?? notes.first
        let matches = grid ? windows.folders.matching(term) : []
        let info = grid ? matches.first { $0.id == list.highlightedFolder } ?? matches.first : folder
        return GeometryReader { proxy in
            let sidebar = proxy.size.width >= 720 && (preview != nil || info != nil)
            let width = min(340, max(240, proxy.size.width * 0.25))
            let compact = proxy.size.width - (sidebar ? width : 0) < 520
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    MeetingSharing(summaries: windows.summaries, colors: colors)
                    if list.searching { searchField }
                    HStack(spacing: 24) {
                        libraryTab(L10n.text("过往笔记", "Past notes"), folders: false)
                        libraryTab(L10n.text("文件夹", "Folders"), folders: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(alignment: .bottom) { colors.line.frame(height: 1) }
                    .padding(.top, list.searching ? 10 : 28)
                    if windows.readError { readProblem }
                    if grid {
                        MeetingFolderBrowser(
                            folders: windows.folders, notes: saved, matches: matches, query: list.query,
                            selected: list.highlightedFolder, select: { windows.list.highlightedFolder = $0 }
                        ) { id in
                            windows.list = MeetingListState(browsingFolders: true, folderID: id, highlightedFolder: id)
                        }
                    } else {
                        if let folder {
                            MeetingFolderHeader(folders: windows.folders, folder: folder) {
                                windows.list = MeetingListState(browsingFolders: true, highlightedFolder: folder.id)
                            }
                        }
                        if notes.isEmpty {
                            emptyList(search: !term.isEmpty)
                            Spacer()
                        } else {
                            history(notes, preview: preview?.id, compact: compact)
                        }
                    }
                }
                .padding(.horizontal, proxy.size.width < 910 ? 28 : 40).padding(.top, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if sidebar {
                    colors.line.frame(width: 1)
                    Group {
                        if let preview {
                            overview(windows.current(preview))
                        } else if let info {
                            folderInfo(info, count: saved.filter { info.noteIDs.contains($0.id) }.count)
                        }
                    }
                    .frame(width: width, alignment: .leading)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .background(colors.color(0xfaf9f7, 0x262524))
                }
            }
        }
    }

    private func libraryTab(_ label: String, folders: Bool) -> some View {
        let active = list.browsingFolders == folders
        return Button {
            windows.list = MeetingListState(browsingFolders: folders)
        } label: {
            Text(label).font(.system(size: 14, weight: .semibold))
                .padding(.vertical, 14).contentShape(Rectangle())
                .overlay(alignment: .bottom) { if active { colors.ink.frame(height: 2) } }
        }
        .accessibilityIdentifier(folders ? "meeting-folders" : "meeting-past")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func folderInfo(_ folder: MeetingFolder, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(folder.name).font(.system(size: 18, weight: .semibold)).lineLimit(3)
            Text(L10n.text("\(count) 篇笔记", count == 1 ? "1 note" : "\(count) notes"))
            Label(L10n.text("私密", "PRIVATE"), systemImage: "lock")
                .font(.system(size: 12, weight: .semibold)).tracking(1)
                .foregroundStyle(colors.muted).padding(.top, 44)
            Text(L10n.text("仅保存在这台 Mac 上", "Only on this Mac")).padding(.top, 8)
        }
        .padding(.horizontal, 24).padding(.top, 42)
        .accessibilityElement(children: .combine).accessibilityIdentifier("meeting-folder-info")
    }

    private func emptyList(search: Bool) -> some View {
        let message: String
        if search {
            message = L10n.text("没有匹配的笔记", "No matching notes")
        } else if folder != nil {
            message = L10n.text("此文件夹中还没有笔记。", "No notes in this folder yet.")
        } else {
            message = L10n.text(
                "会议结束后，笔记会保存在这台 Mac 上。",
                "After you stop recording, your notes will appear here on this Mac.")
        }
        return Text(message).foregroundStyle(colors.muted).padding(.top, 28)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(L10n.text("会议", "Meetings")).font(.system(size: 24, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button {
                windows.list.searching = true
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
            .keyboardShortcut(list.searching || grid ? nil : KeyboardShortcut("n", modifiers: .command))
            .accessibilityIdentifier("meeting-start")
        }
        .lineLimit(1).fixedSize(horizontal: false, vertical: true)
        .buttonStyle(MeetingButtonStyle(fill: colors.line))
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(colors.muted)
            TextField(
                grid
                    ? L10n.text("搜索文件夹", "Search folders")
                    : L10n.text("搜索标题、笔记和转写", "Search titles, notes and transcripts"), text: $windows.list.query
            )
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
        windows.list.searching = false
        windows.list.query = ""
    }

    private func history(_ notes: [MeetingNote], preview: UUID?, compact: Bool) -> some View {
        let days = Dictionary(grouping: notes) { Calendar.current.startOfDay(for: $0.startedAt) }
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(days.keys.sorted(by: >), id: \.self) { day in
                        Text(dayTitle(day).uppercased(with: locale))
                            .font(.system(size: 12, weight: .semibold)).tracking(1.1)
                            .foregroundStyle(colors.ink.opacity(0.76))
                            .padding(.leading, 5).padding(.top, 26).padding(.bottom, 11)
                        ForEach(days[day] ?? []) { note in
                            MeetingRow(
                                windows: windows, note: note, active: preview == note.id,
                                compact: compact, folderID: folder?.id, colors: colors
                            )
                            .id(note.id)
                        }
                    }
                }.accessibilityElement(children: .contain).padding(.bottom, 32)
            }
            .onAppear {
                if let selected = list.selected { reader.scrollTo(selected) }
            }
        }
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
                    if !summary.isEmpty {
                        Text(summary).lineSpacing(7).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true).padding(.bottom, 18)
                    }
                    MeetingSummaryActions(note: note, summaries: windows.summaries, colors: colors) { confirmed in
                        windows.generate(note, replaceEdits: confirmed)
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

private struct MeetingRow: View {
    let windows: MeetingWindows
    let note: MeetingNote
    let active: Bool
    let compact: Bool
    let folderID: UUID?
    let colors: MeetingNoteColors
    @State private var menu = false
    @State private var error: String?
    @FocusState private var focused: Bool
    @FocusState private var rowFocused: Bool

    var body: some View {
        let visible = active || rowFocused || focused || menu
        HStack(spacing: 8) {
            Button {
                windows.list.selected = note.id
                windows.openInline(note)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "doc.text").foregroundStyle(colors.ink.opacity(0.8))
                        .frame(width: 36, height: 36).background(colors.line, in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(note.displayTitle).lineLimit(1)
                        Text(
                            note.startedAt.formatted(.dateTime.hour().minute().locale(AppPreferences.language().locale))
                        )
                        .font(.system(size: 12)).foregroundStyle(colors.ink.opacity(0.76))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12).frame(height: 58).contentShape(Rectangle())
            }
            .focused($rowFocused)
            .onChange(of: rowFocused) { if rowFocused { windows.list.selected = note.id } }
            .accessibilityIdentifier("meeting-row-\(note.id)")
            MeetingFolderChip(folders: windows.folders, noteID: note.id, compact: compact, active: visible)
                .frame(maxWidth: compact ? 36 : 150, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
            Button {
                menu = true
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(MeetingHoverStyle(fill: colors.ink.opacity(0.07)))
            .focused($focused)
            .opacity(visible ? 1 : 0)
            .help(L10n.text("更多操作", "More actions"))
            .accessibilityLabel(L10n.text("更多操作", "More actions"))
            .accessibilityIdentifier("meeting-actions-\(note.id)")
            .popover(isPresented: $menu, arrowEdge: .bottom) {
                MeetingRowMenu(windows: windows, note: note) { menu = false }
            }
        }
        .padding(.trailing, 12)
        .background(active ? colors.soft : .clear, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onHover { if $0 { windows.list.selected = note.id } }
        .contextMenu {
            if let folderID {
                Button(L10n.text("从文件夹移除", "Remove from folder")) {
                    guard windows.folders.items.contains(where: { $0.id == folderID && $0.noteIDs.contains(note.id) })
                    else { return }
                    do { try windows.folders.toggle(folderID, noteID: note.id) } catch {
                        self.error = MeetingFolders.Problem.message(for: error)
                    }
                }
            }
            Button(L10n.text("删除", "Delete"), role: .destructive) { windows.requestDelete(note) }
        }
        .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(L10n.text("好", "OK")) { error = nil }
        }
    }
}

struct MeetingRowMenu: View {
    let windows: MeetingWindows
    let note: MeetingNote
    var copy: @MainActor (String) -> Bool = CopyFeedback.copy
    let dismiss: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var copiedTranscript = false
    @State private var copiedSummary = false

    // The popover can outlive a row update or an edit in the detached note.
    private var latest: MeetingNote {
        windows.current(windows.history.first { $0.id == note.id } ?? note)
    }

    private func copyableSummary(in note: MeetingNote) -> String? {
        guard let text = note.summary, text.contains(where: { !$0.isWhitespace }) else { return nil }
        return text
    }

    var body: some View {
        let colors = MeetingNoteColors(scheme: scheme)
        let current = latest
        let hasTranscript = !current.turns.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            Button {
                let transcript = latest.transcript
                guard !transcript.isEmpty else { return }
                copiedSummary = false
                copiedTranscript = copy(transcript)
            } label: {
                item(
                    copiedTranscript ? L10n.text("已复制转写", "Transcript copied") : L10n.text("复制转写", "Copy Transcript"),
                    icon: copiedTranscript ? "checkmark" : "text.bubble")
            }
            .copyConfirmation($copiedTranscript)
            .disabled(!hasTranscript).opacity(hasTranscript ? 1 : 0.4)
            .help(L10n.text("复制带说话人标签的转写", "Copy the transcript with speaker labels"))
            .accessibilityIdentifier("meeting-row-copy-transcript")
            if copyableSummary(in: current) != nil {
                Button {
                    guard let summary = copyableSummary(in: latest) else { return }
                    copiedTranscript = false
                    copiedSummary = copy(summary)
                } label: {
                    item(
                        copiedSummary ? L10n.text("已复制摘要", "Summary copied") : L10n.text("复制摘要", "Copy Summary"),
                        icon: copiedSummary ? "checkmark" : "doc.text")
                }
                .copyConfirmation($copiedSummary)
                .help(L10n.text("仅复制摘要", "Copy only the summary"))
                .accessibilityIdentifier("meeting-row-copy-summary")
            }
            ShareLink(item: MeetingExport(note: current), preview: SharePreview(Text(current.displayTitle))) {
                item(L10n.text("分享", "Share"), icon: "square.and.arrow.up")
            }
            .accessibilityIdentifier("meeting-row-share")
            Button(role: .destructive) {
                dismiss()
                windows.requestDelete(note)
            } label: {
                item(L10n.text("删除", "Delete"), icon: "trash").foregroundStyle(.red)
            }
            .accessibilityIdentifier("meeting-delete")
        }
        .buttonStyle(MeetingHoverStyle(fill: colors.soft))
        .font(.system(size: 14)).foregroundStyle(colors.ink)
        .padding(6).frame(width: 192).background(colors.paper)
    }

    private func item(_ name: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 16)
            Text(name)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).frame(height: 38).contentShape(Rectangle())
    }
}
