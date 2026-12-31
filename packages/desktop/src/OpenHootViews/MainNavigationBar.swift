import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The pages stay centered while a recording adds Stop beside the language menu.
struct MainNavigationBar: View {
    let model: ActivityOverlayModel
    let state: MainWindowState
    let updates: AppUpdates?
    /// Little room beside the pages: the right side says less.
    let narrow: Bool
    /// The update card under the bar is open.
    @Binding var updateOpen: Bool
    let stopCapture: () -> Void

    static var height: CGFloat { 76 }
    static var controlHeight: CGFloat { 34 }

    var body: some View {
        // Give both sides equal space so showing an update or starting a capture never shifts the pages.
        let gap = narrow ? MainTheme.controlGap : MainTheme.rowInset
        HStack(spacing: gap) {
            HStack(spacing: 8) {
                BrandMark()
                Text(verbatim: "OpenHoot").font(.system(size: 17, weight: .bold)).tracking(-0.3)
            }
            .accessibilityElement(children: .combine)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            HStack(spacing: narrow ? MainTheme.rowInset : MainTheme.sectionGap) {
                ForEach(MainSection.allCases) {
                    MainNavigationItem(section: $0, model: model, state: state, updates: updates)
                }
            }
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.text("主导航", "Main"))
            HStack(spacing: gap) {
                if let updates, updates.showCard {
                    let title = L10n.text("有新版本", "Update ready")
                    Button {
                        updateOpen.toggle()
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Text(title).fixedSize()
                            Image(systemName: "arrow.down.circle")
                        }
                    }
                    .help(title).accessibilityLabel(title)
                    .buttonStyle(.plain).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(MainTheme.accent)
                    .accessibilityValue(
                        updateOpen ? L10n.text("已展开", "Expanded") : L10n.text("已折叠", "Collapsed"))
                }
                NavigationLanguageMenu(short: narrow)
                if model.captureControl != .start { stopButton.fixedSize() }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: Self.controlHeight)
        .padding(.top, Self.height - Self.controlHeight - 8).padding(.bottom, 8)
    }

    private var stopButton: some View {
        let unavailable = !model.connected || model.captureControl == .stopping
        let shortcut = model.captureShortcut?.text
        return Button(action: stopCapture) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3).fill(MainTheme.stop).frame(width: 9, height: 9)
                Text(L10n.text("停止", "Stop"))
            }
        }
        .buttonStyle(CapturePillStyle()).focusEffectDisabled().disabled(unavailable)
        .opacity(unavailable ? 0.5 : 1)
        .help(shortcut ?? "")
        .accessibilityHint(shortcut.map { L10n.text("快捷键：\($0)", "Shortcut: \($0)") } ?? "")
    }
}

/// The interface language, on every page: a person who cannot read the interface finds it by the globe.
private struct NavigationLanguageMenu: View {
    /// The globe alone.
    let short: Bool
    /// The chosen language; none follows the system, as before the person chooses (owner 2026-12-04).
    @AppStorage(AppPreferences.languageKey) private var chosen: String?
    @State private var hovering = false

    private var choice: AppLanguage? { chosen.flatMap(AppLanguage.init(rawValue:)) }
    private var language: AppLanguage { choice ?? AppPreferences.systemLanguage() }

    var body: some View {
        let title = L10n.text("界面语言", "Interface language")
        Menu {
            Picker(title, selection: Binding(get: { choice }, set: { chosen = $0?.rawValue })) {
                Text(L10n.text("跟随系统", "System")).tag(AppLanguage?.none)
                ForEach(AppLanguage.allCases) { Text($0.name).tag(AppLanguage?.some($0)) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "globe").font(.system(size: 15, weight: .medium))
                if !short {
                    Text(language == .chinese ? "中文" : "EN").font(.system(size: 14, weight: .medium))
                }
            }
            .foregroundStyle(hovering ? MainTheme.text : MainTheme.muted)
            .frame(height: 34).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .onHover { hovering = $0 }
        .help(title).accessibilityLabel(title).accessibilityValue(language.name)
        .accessibilityIdentifier("interface-language")
    }
}

private struct MainNavigationItem: View {
    let section: MainSection
    let model: ActivityOverlayModel
    let state: MainWindowState
    let updates: AppUpdates?
    @State private var hovering = false

    private var selected: Bool { state.selection == section }
    private var asking: Int { model.tasks.filter { $0.status == .asking }.count }
    /// What waits for the person on this page. Work that runs on its own does not.
    private var notice: String? {
        if section == .tasks, asking > 0 {
            return L10n.text("\(asking) 个等你回复", "\(asking) need your reply")
        }
        if section == .settings, let updates, updates.readyVersion != nil, !updates.showCard {
            return L10n.text("新版本已准备好", "A new version is ready")
        }
        return nil
    }

    var body: some View {
        Button {
            if section == .settings {
                state.showSettings(.main)
            } else {
                state.selection = section
            }
            if section == .insights { state.insightsRange = .week }
        } label: {
            Text(section.title).font(.system(size: 14, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected || hovering ? MainTheme.text : MainTheme.muted)
                // The dot sits outside the title, so the titles stay put when it comes and goes.
                .overlay(alignment: .topTrailing) {
                    if let notice {
                        Circle().fill(MainTheme.accent).frame(width: 6, height: 6)
                            .offset(x: 7, y: -1).accessibilityLabel(notice)
                    }
                }
                .fixedSize().frame(height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A page's name, large and black, with at most one quiet line beside it.
struct MainPageHeader<Title: View, Accessory: View>: View {
    @ViewBuilder let title: () -> Title
    @ViewBuilder let accessory: () -> Accessory

    static var height: CGFloat { 52 }
    static var size: CGFloat { 44 }

    var body: some View {
        HStack(alignment: .bottom, spacing: MainTheme.sectionGap) {
            title().font(.system(size: Self.size, weight: .semibold)).tightened(by: 1.5)
                .lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
                // Large letters carry their own side bearing; the strokes start on the page's edge.
                .padding(.leading, -2)
            Spacer(minLength: 0)
            accessory().font(.system(size: 14)).foregroundStyle(MainTheme.muted).lineLimit(1)
                .padding(.bottom, 8)
        }
        .frame(height: Self.height).padding(.top, 16)
    }
}

/// The black line a page's content starts under.
struct MainPageRule: View {
    var body: some View {
        Rectangle().fill(MainTheme.text).frame(height: 1).accessibilityHidden(true)
    }
}
