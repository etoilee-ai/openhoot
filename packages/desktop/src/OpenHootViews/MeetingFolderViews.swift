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
            .foregroundStyle(unfiled ? colors.muted : colors.ink.opacity(0.8))
            .background(hovered || showing ? colors.line : .clear, in: shape)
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
                FolderForm(initial: query, colors: colors) { name in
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
        .background(colors.color(0xffffff, 0x262524))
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
    let query: String
    let selected: UUID?
    let select: (UUID) -> Void
    let open: (UUID) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var creating = false
    private var colors: MeetingNoteColors { .init(scheme: scheme) }

    var body: some View {
        let matches = folders.matching(query)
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
                                    active: folder.id == current?.id)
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
    }

    @ViewBuilder private var createTile: some View {
        if creating {
            FolderForm(initial: query, colors: colors) { name in
                select(try folders.create(name))
            } dismiss: {
                creating = false
            }
            .padding(12)
        } else {
            Button {
                creating = true
            } label: {
                HStack(spacing: 12) {
                    icon("plus")
                    Text(L10n.text("新建文件夹", "Create folder"))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).frame(height: 64).contentShape(Rectangle())
            }
            .buttonStyle(FolderButtonStyle(colors: colors))
            .accessibilityIdentifier("meeting-folder-create")
        }
    }

    private func icon(_ symbol: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return Image(systemName: symbol).font(.system(size: 12))
            .frame(width: 32, height: 32)
            .background(colors.color(0xffffff, 0x262524), in: shape)
            .overlay(shape.strokeBorder(colors.line))
    }

    private func tile(_ folder: MeetingFolder, count: Int, active: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                open(folder.id)
            } label: {
                HStack(spacing: 12) {
                    icon("folder")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(folder.name).lineLimit(1)
                        Text(L10n.text("\(count) 场会议", count == 1 ? "1 meeting" : "\(count) meetings"))
                            .font(.system(size: 12)).foregroundStyle(colors.ink.opacity(0.8))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12).frame(height: 64).contentShape(Rectangle())
            }
            .accessibilityIdentifier("meeting-folder-open-\(folder.id)")
            FolderMenu(folders: folders, folder: folder).padding(.trailing, 12)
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
            HStack(spacing: 4) {
                Text(folder.name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                FolderMenu(folders: folders, folder: folder, onDelete: back)
            }
        }
        .padding(.top, 24)
    }
}

private struct FolderMenu: View {
    let folders: MeetingFolders
    let folder: MeetingFolder
    var onDelete: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    @State private var renaming = false
    @State private var removing = false
    @State private var error: String?

    var body: some View {
        let colors = MeetingNoteColors(scheme: scheme)
        Menu {
            Button(L10n.text("重命名", "Rename")) { renaming = true }
            Button(L10n.text("删除文件夹", "Delete folder"), role: .destructive) { removing = true }
        } label: {
            Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(L10n.text("更多操作", "More actions"))
        .accessibilityIdentifier("meeting-folder-more-\(folder.id)")
        .popover(isPresented: $renaming) {
            FolderForm(initial: folder.name, colors: colors) { name in
                try folders.rename(folder.id, to: name)
            } dismiss: {
                renaming = false
            }
            .padding(12).frame(width: 320)
            .background(colors.paper)
        }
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

private struct FolderForm: View {
    let initial: String
    let colors: MeetingNoteColors
    let save: (String) throws -> Void
    let dismiss: () -> Void
    @State private var name = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                TextField(L10n.text("文件夹名称", "Folder name"), text: $name)
                    .textFieldStyle(.plain).focused($focused).onSubmit(submit).onExitCommand(perform: dismiss)
                    .padding(.horizontal, 10).frame(height: 36)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(colors.line))
                    .accessibilityIdentifier("meeting-folder-name")
                Button(action: dismiss) { Image(systemName: "xmark").frame(width: 28, height: 28) }
                    .accessibilityLabel(L10n.text("取消", "Cancel"))
                    .accessibilityIdentifier("meeting-folder-cancel")
                Button(action: submit) { Image(systemName: "checkmark").frame(width: 28, height: 28) }
                    .accessibilityLabel(L10n.text("保存", "Save"))
                    .accessibilityIdentifier("meeting-folder-save")
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .buttonStyle(FolderButtonStyle(colors: colors))
            if let error { Text(error).foregroundStyle(.red).font(.system(size: 12)) }
        }
        .onAppear {
            name = initial
            focused = true
        }
    }

    private func submit() {
        do {
            try save(name)
            dismiss()
        } catch { self.error = MeetingFolders.Problem.message(for: error) }
    }
}
