import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct MeetingFolderChip: View {
    let folders: MeetingFolders
    let noteID: UUID
    let compact: Bool
    var active = true
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var showing = false
    @State private var hovered = false

    var body: some View {
        let colors = MeetingNoteColors(scheme: scheme)
        let names = folders.items.filter { $0.noteIDs.contains(noteID) }.map(\.name)
        let unfiled = names.isEmpty
        let prompt = L10n.text("添加到文件夹", "Add to folder")
        let label = unfiled ? prompt : names.joined(separator: ", ")
        let shape = RoundedRectangle(cornerRadius: 5)
        let expanded = active || focused || showing
        let visible = !unfiled || expanded
        Button {
            showing.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "folder").font(.system(size: 11))
                if !compact && expanded {
                    Text(names.first ?? prompt).lineLimit(1).truncationMode(.tail)
                    if names.count > 1 { Text("+\(names.count - 1)").fixedSize() }
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 9).frame(height: 26)
            .foregroundStyle(unfiled ? colors.muted : colors.muted)
            .background(hovered || showing ? colors.fill : .clear, in: shape)
            .overlay {
                if unfiled {
                    shape.strokeBorder(colors.muted.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                } else if expanded {
                    shape.strokeBorder(colors.line)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain).focused($focused)
        .onHover { hovered = $0 }
        .opacity(visible ? 1 : 0).allowsHitTesting(visible)
        .help(label).accessibilityLabel(label)
        .accessibilityIdentifier("meeting-folder-chip-\(noteID)")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            MeetingFolderPicker(folders: folders, noteID: noteID)
        }
    }
}

struct MeetingFolderPicker: View {
    let folders: MeetingFolders
    let noteID: UUID
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var creating = false
    @State private var error: String?
    @FocusState private var searching: Bool
    private var colors: MeetingNoteColors { .init(scheme: scheme) }

    var body: some View {
        let matches = folders.matching(query)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(colors.muted)
                TextField(L10n.text("搜索文件夹", "Search folders"), text: $query)
                    .textFieldStyle(.plain).focused($searching)
                    .accessibilityIdentifier("meeting-folder-search")
            }
            .padding(.horizontal, 12).frame(height: 36)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(colors.line))
            .padding(12)
            colors.line.frame(height: 1)
            privateHeading(colors).padding(.horizontal, 16).padding(.top, 10)
            if matches.isEmpty && !query.isEmpty {
                Text(L10n.text("没有匹配的文件夹", "No matching folders"))
                    .padding(.horizontal, 16).frame(height: 32).foregroundStyle(colors.muted)
            } else if matches.count > 6 {
                ScrollView {
                    LazyVStack(spacing: 0) { ForEach(matches) { option($0) } }
                }
                .frame(height: 6 * 32).padding(.horizontal, 8)
            } else {
                ForEach(matches) { option($0) }
                    .padding(.horizontal, 8)
            }
            FolderNotice(folders: folders, error: error).padding(.horizontal, 16)
            colors.line.frame(height: 1).padding(.top, 8)
            if creating {
                FolderNameEditor(folders: folders, place: .row, initial: query, colors: colors) { name in
                    try folders.create(name, assigning: noteID)
                    query = ""
                } dismiss: {
                    creating = false
                }
                .padding(8)
            } else {
                Button {
                    error = nil
                    creating = true
                } label: {
                    Label(L10n.text("新建文件夹", "Create new folder"), systemImage: "plus")
                        .foregroundStyle(colors.muted)
                        .padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 36).contentShape(Rectangle())
                }
                .buttonStyle(FolderButtonStyle(colors: colors))
                .accessibilityIdentifier("meeting-folder-create")
                .padding(8)
            }
        }
        .frame(width: 320)
        .font(.system(size: 14)).foregroundStyle(colors.ink)
        .background(colors.paper)
        .onAppear { searching = true }
        .disabled(folders.readError)
    }

    private func option(_ folder: MeetingFolder) -> some View {
        let checked = folder.noteIDs.contains(noteID)
        let action = checked ? L10n.text("从文件夹移除", "Remove from folder") : L10n.text("添加到文件夹", "Add to folder")
        return Button {
            do {
                try folders.toggle(folder.id, noteID: noteID)
                error = nil
            } catch { self.error = MeetingFolders.Problem.message(for: error) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").opacity(checked ? 1 : 0).frame(width: 16)
                Text(folder.name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
        }
        .buttonStyle(FolderButtonStyle(colors: colors, selected: checked))
        .help(action).accessibilityLabel(folder.name).accessibilityHint(action)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityIdentifier("meeting-folder-toggle-\(folder.id)")
    }
}

struct MeetingFolderBrowser: View {
    let folders: MeetingFolders
    let notes: [MeetingNote]
    let matches: [MeetingFolder]
    let query: String
    let selected: UUID?
    let select: (UUID) -> Void
    /// The folder being named, for the panel beside the grid.
    var naming: (MeetingFolderDraft?) -> Void = { _ in }
    let open: (UUID) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var draft: MeetingFolderDraft?
    private var colors: MeetingNoteColors { .init(scheme: scheme) }

    var body: some View {
        let current = matches.first { $0.id == selected } ?? matches.first
        let visible = Set(notes.map(\.id))
        GeometryReader { proxy in
            let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: proxy.size.width >= 520 ? 2 : 1)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        FolderNotice(folders: folders, error: nil)
                        if matches.isEmpty, !query.isEmpty, !folders.readError {
                            Text(L10n.text("没有匹配的文件夹", "No matching folders")).foregroundStyle(colors.muted)
                        }
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(matches) { folder in
                                tile(
                                    folder, count: folder.noteIDs.intersection(visible).count,
                                    active: draft == nil && folder.id == current?.id)
                            }
                            if !folders.readError { createTile }
                        }
                        .accessibilityElement(children: .contain)
                    }
                    .padding(.vertical, 24)
                }
                .onAppear {
                    if let selected { reader.scrollTo(selected) }
                }
            }
        }
        .font(.system(size: 14)).buttonStyle(.plain)
        .onChange(of: draft) { naming(draft) }
        .onDisappear { naming(nil) }
    }

    private func editor(_ open: MeetingFolderDraft, name: String, save: @escaping (String) throws -> Void) -> some View
    {
        FolderNameEditor(
            folders: folders, place: .tile, renaming: open.id, initial: name, colors: colors,
            typed: { draft?.name = $0 }, save: save,
            // Naming another folder may already have begun.
            dismiss: { if draft?.opened == open.opened { draft = nil } }
        )
        // The lazy grid keeps a closed editor's state for the next one in its place.
        .id(open.opened)
    }

    @ViewBuilder private var createTile: some View {
        if let draft, draft.id == nil {
            editor(draft, name: query) { select(try folders.create($0)) }
        } else {
            Button {
                draft = MeetingFolderDraft(name: query)
            } label: {
                HStack(spacing: 12) {
                    FolderIcon(symbol: "plus", colors: colors)
                    Text(L10n.text("新建文件夹", "Create folder"))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).frame(height: 64).contentShape(Rectangle())
            }
            .buttonStyle(FolderButtonStyle(colors: colors))
            .accessibilityIdentifier("meeting-folder-create")
        }
    }

    @ViewBuilder private func tile(_ folder: MeetingFolder, count: Int, active: Bool) -> some View {
        if let draft, draft.id == folder.id {
            editor(draft, name: folder.name) {
                try folders.rename(folder.id, to: $0)
                select(folder.id)
            }
        } else {
            shown(folder, count: count, active: active)
        }
    }

    private func shown(_ folder: MeetingFolder, count: Int, active: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                open(folder.id)
            } label: {
                HStack(spacing: 12) {
                    FolderIcon(symbol: "folder", colors: colors)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(folder.name).lineLimit(1)
                        Text(L10n.text("\(count) 场会议", count == 1 ? "1 meeting" : "\(count) meetings"))
                            .font(.system(size: 12)).foregroundStyle(colors.muted)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12).frame(height: 64).contentShape(Rectangle())
            }
            .accessibilityIdentifier("meeting-folder-open-\(folder.id)")
            FolderMenu(folders: folders, folder: folder) {
                draft = MeetingFolderDraft(id: folder.id, name: folder.name)
            }
            .padding(.trailing, 12)
        }
        .background(active ? colors.soft : .clear, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onHover { if $0 { select(folder.id) } }
    }
}

struct MeetingFolderHeader: View {
    let folders: MeetingFolders
    let folder: MeetingFolder
    let back: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var renaming = false

    var body: some View {
        let colors = MeetingNoteColors(scheme: scheme)
        VStack(alignment: .leading, spacing: 16) {
            Button(action: back) {
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .medium))
                    .frame(width: 28, height: 28).contentShape(Rectangle())
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(colors.line))
            }
            .buttonStyle(FolderButtonStyle(colors: colors))
            .accessibilityLabel(L10n.text("返回文件夹列表", "Back to folders"))
            .accessibilityIdentifier("meeting-folder-back")
            if renaming {
                FolderNameEditor(
                    folders: folders, place: .title, renaming: folder.id, initial: folder.name, colors: colors
                ) {
                    try folders.rename(folder.id, to: $0)
                } dismiss: {
                    renaming = false
                }
            } else {
                HStack(spacing: 4) {
                    Text(folder.name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    FolderMenu(folders: folders, folder: folder, rename: { renaming = true }, onDelete: back)
                }
            }
        }
        .padding(.top, 24)
    }
}

private struct FolderMenu: View {
    let folders: MeetingFolders
    let folder: MeetingFolder
    let rename: () -> Void
    var onDelete: () -> Void = {}
    @State private var removing = false
    @State private var error: String?

    var body: some View {
        Menu {
            Button(L10n.text("重命名", "Rename"), action: rename)
            Button(L10n.text("删除文件夹", "Delete folder"), role: .destructive) { removing = true }
        } label: {
            Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(L10n.text("更多操作", "More actions"))
        .accessibilityIdentifier("meeting-folder-more-\(folder.id)")
        .alert(L10n.text("删除文件夹？", "Delete folder?"), isPresented: $removing) {
            Button(L10n.text("取消", "Cancel"), role: .cancel) {}
            Button(L10n.text("删除", "Delete"), role: .destructive) {
                do {
                    try folders.delete(folder.id)
                    onDelete()
                } catch { self.error = MeetingFolders.Problem.message(for: error) }
            }
        } message: {
            Text(
                L10n.text(
                    "删除「\(folder.name)」后，所有笔记都会保留。",
                    "Deleting “\(folder.name)” keeps all your notes."))
        }
        .alert(
            L10n.text("无法删除文件夹", "Couldn’t delete folder"),
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
        } message: {
            Text(error ?? "")
        }
    }
}

private func privateHeading(_ colors: MeetingNoteColors) -> some View {
    HStack(spacing: 8) {
        Image(systemName: "lock").frame(width: 16).accessibilityHidden(true)
        Text(L10n.text("私密", "PRIVATE")).font(.system(size: 12, weight: .semibold)).tracking(1)
    }
    .foregroundStyle(colors.muted).frame(height: 32)
}

private struct FolderButtonStyle: ButtonStyle {
    let colors: MeetingNoteColors
    var selected = false
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                selected || hovered || configuration.isPressed ? colors.soft : .clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .onHover { hovered = $0 }
    }
}

private struct FolderNotice: View {
    let folders: MeetingFolders
    let error: String?

    var body: some View {
        if folders.readError {
            Text(L10n.text("无法读取文件夹。原有数据已保留。", "Couldn’t read folders. Your data is unchanged."))
                .foregroundStyle(.red)
        } else if let error {
            Text(error).foregroundStyle(.red)
        }
    }
}

private struct FolderIcon: View {
    let symbol: String
    let colors: MeetingNoteColors

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        Image(systemName: symbol).font(.system(size: 12))
            .frame(width: 32, height: 32)
            .background(colors.paper, in: shape)
            .overlay(shape.strokeBorder(colors.line))
    }
}

/// A folder's name while it is typed. No `id` means the folder is new.
struct MeetingFolderDraft: Equatable {
    var id: UUID?
    var name: String
    let opened = UUID()
}

/// Names a folder where its name will stand. Return or a click elsewhere keeps the name, Escape
/// drops it. A name that can't be used stays open and says why.
private struct FolderNameEditor: View {
    enum Place { case tile, row, title }

    let folders: MeetingFolders
    let place: Place
    var renaming: UUID?
    let initial: String
    let colors: MeetingNoteColors
    var typed: (String) -> Void = { _ in }
    let save: (String) throws -> Void
    let dismiss: () -> Void
    @State private var name: String?
    @State private var error: String?
    @State private var focus = 0
    @State private var finished = false

    private var text: String { name ?? initial }
    private var blank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var problem: String? {
        error
            ?? (folders.taken(text, excluding: renaming)
                ? MeetingFolders.Problem.message(for: MeetingFolders.Problem.duplicate) : nil)
    }

    var body: some View {
        content
            .background { OutsideClick(active: true, action: leave) }
            // Opening another page or closing the popover is a click elsewhere too.
            .onDisappear {
                if !finished, !blank, problem == nil { commit() }
                close()
            }
    }

    @ViewBuilder private var content: some View {
        switch place {
        case .tile:
            HStack(spacing: 12) {
                FolderIcon(symbol: "folder", colors: colors)
                VStack(alignment: .leading, spacing: 4) {
                    field
                    note
                }
            }
            .padding(.horizontal, 12).frame(minHeight: 64)
            .background(colors.soft, in: RoundedRectangle(cornerRadius: 12))
        case .row:
            HStack(spacing: 8) {
                Image(systemName: "folder").frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    field
                    note
                }
            }
            .padding(.horizontal, 10).frame(minHeight: 36)
        case .title:
            // The note uses the space above the list, so nothing moves.
            field.frame(height: 28)
                .overlay(alignment: .bottomLeading) { note.fixedSize().offset(y: 14) }
        }
    }

    private var field: some View {
        InlineTextField(
            title: L10n.text("文件夹名称", "Folder name"), identifier: "meeting-folder-name",
            text: Binding(
                get: { text },
                set: {
                    name = $0
                    error = nil
                    typed($0)
                }),
            focus: focus,
            font: .systemFont(ofSize: place == .title ? 16 : 14, weight: place == .title ? .semibold : .regular),
            ink: colors.ink, muted: colors.muted, submit: commit, cancel: close
        )
        .frame(height: place == .title ? 20 : 17)
    }

    private var note: some View {
        Text(
            problem
                ?? (renaming == nil
                    ? L10n.text("按回车创建", "Press Return to create") : L10n.text("按回车保存", "Press Return to save"))
        )
        .font(.system(size: 12)).foregroundStyle(problem == nil ? colors.muted : colors.danger)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("meeting-folder-note")
    }

    private func commit() {
        guard !finished, !blank, problem == nil || error != nil else { return }
        if renaming != nil, text.trimmingCharacters(in: .whitespacesAndNewlines) == initial { return close() }
        do {
            try save(text)
            close()
        } catch { self.error = MeetingFolders.Problem.message(for: error) }
    }

    private func leave() {
        guard !finished else { return }
        guard !blank else { return close() }
        commit()
        if !finished { focus += 1 }
    }

    private func close() {
        guard !finished else { return }
        finished = true
        dismiss()
    }
}
