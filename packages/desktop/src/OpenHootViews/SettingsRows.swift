import OpenHootInterface
import SwiftUI

/// One part of Settings: an ink rule, its name at the left and its rows at the right.
package struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    package init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    package var body: some View {
        VStack(spacing: 0) {
            PageRule()
            HStack(alignment: .top, spacing: 24) {
                TightText(title, size: 22, tracking: -0.4).padding(.top, 12)
                    .frame(width: 184, alignment: .leading).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    content()
                    Hairline()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

/// Between two rows.
package struct SettingsDivider: View {
    package init() {}
    package var body: some View { Hairline() }
}

extension View {
    /// Rows of a page that has no named parts: they take its full width.
    func settingsRows() -> some View {
        VStack(spacing: 0) {
            PageRule()
            self
            Hairline()
        }
    }
}

/// A setting: its name, what it does in at most two or three short lines, and its control.
package struct SettingsControlRow<Control: View>: View {
    let title: String
    let note: Text?
    /// The note reports a problem rather than what the setting does.
    var warning = false
    var alignment = VerticalAlignment.center
    let control: Control

    package init(
        _ title: String, description: String?, warning: Bool = false, @ViewBuilder control: () -> Control
    ) {
        self.title = title
        note = description.map { Text($0) }
        self.warning = warning
        self.control = control()
    }

    init(
        _ title: String, note: Text, alignment: VerticalAlignment = .center, @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.note = note
        self.alignment = alignment
        self.control = control()
    }

    package var body: some View {
        HStack(alignment: alignment, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 15, weight: .semibold)).padding(.top, 1)
                if let note {
                    note.font(.system(size: 13)).lineSpacing(2)
                        .foregroundStyle(warning ? MainTheme.danger : MainTheme.muted)
                        .fixedSize(horizontal: false, vertical: true).padding(.bottom, 1)
                        .frame(maxWidth: 480, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .padding(.vertical, 14)
    }
}

/// A row that opens its own page, with what is chosen there at the right. A sentence that needs
/// more room, such as an error, goes under the name instead.
package struct SettingsLinkRow: View {
    let title: String
    let value: String
    let action: () -> Void
    @State private var hovering = false

    package init(_ title: String, value: String, action: @escaping () -> Void) {
        self.title = title
        self.value = value
        self.action = action
    }

    package var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                SettingsControlRow(title, description: nil) {
                    HStack(spacing: 8) {
                        Text(value).font(.system(size: 14)).lineLimit(1)
                        SettingsChevron()
                    }
                    .foregroundStyle(hovering ? MainTheme.text : MainTheme.muted)
                }
                SettingsControlRow(title, description: value) {
                    SettingsChevron().foregroundStyle(hovering ? MainTheme.text : MainTheme.muted)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityHint(L10n.text("打开\(title)", "Opens \(title)"))
    }
}

/// A row that opens in place.
struct SettingsDisclosureRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                open.toggle()
            } label: {
                SettingsControlRow(title, description: nil) {
                    SettingsChevron(open: open).foregroundStyle(hovering ? MainTheme.text : MainTheme.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovering = $0 }
            .accessibilityValue(open ? L10n.text("已展开", "Expanded") : L10n.text("已收起", "Collapsed"))
            if open { content().padding(.bottom, 14) }
        }
    }
}

struct SettingsChevron: View {
    var open = false

    var body: some View {
        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
            .frame(width: 12, height: 12).accessibilityHidden(true)
    }
}

/// The title of a page opened from Settings, with the way back above it.
struct SettingsBreadcrumb: View {
    let title: String
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: back) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(SettingsPage.main.title)
                }
            }
            .buttonStyle(PlainWordStyle()).accessibilityIdentifier("settings.back")
            PageHeader(title: title)
        }
    }
}
