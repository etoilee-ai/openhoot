import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

package struct SettingsControlRow<Control: View>: View {
    let title: String
    let description: String?
    /// The description reports a problem rather than what the setting does.
    let warning: Bool
    let control: Control
    @Environment(\.settingsPlain) private var plain

    package init(
        _ title: String, description: String?, warning: Bool = false,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.description = description
        self.warning = warning
        self.control = control()
    }

    package var body: some View {
        HStack(spacing: MainTheme.cardInset) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: plain ? 15 : 14, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let description {
                    Text(description).font(.system(size: plain ? 13 : 12.5))
                        .foregroundStyle(warning ? MainTheme.danger : MainTheme.muted)
                        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            control.layoutPriority(1)
        }
        .padding(.horizontal, plain ? 0 : MainTheme.cardInset)
        .padding(.vertical, MainTheme.rowInset)
        .frame(minHeight: 72)
    }
}

/// The prompt or confirmation `recordActions.dialog` names, over the main window.
package struct RecordDeletionView: View {
    package let recordActions: RecordActions
    package let dialog: RecordDeletionDialog

    package var body: some View {
        let text = dialog.text()
        ZStack {
            Color.black.opacity(0.22).ignoresSafeArea().contentShape(Rectangle())
            VStack(alignment: .leading, spacing: 14) {
                Text(text.title).font(.system(size: 16, weight: .bold)).foregroundStyle(MainTheme.text)
                Text(text.message).font(.system(size: 13.5)).foregroundStyle(MainTheme.muted)
                    .lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Spacer()
                    // The safe choice comes first and takes Return, so a stray key press never turns
                    // anything on or deletes anything.
                    Button(text.defaultButton, action: dismiss)
                        .buttonStyle(MainButtonStyle())
                        .keyboardShortcut(.defaultAction)
                    Button(text.otherButton, action: confirm)
                        .buttonStyle(MainButtonStyle(primary: !text.destructive, destructive: text.destructive))
                }
            }
            .padding(24).frame(width: 440)
            .background(MainTheme.panel, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MainTheme.line))
            .shadow(color: .black.opacity(0.16), radius: 24, y: 12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private func dismiss() {
        guard recordActions.dialog == dialog else { return }
        recordActions.dialog = nil
    }

    private func confirm() {
        guard recordActions.dialog == dialog else { return }
        recordActions.confirmDialog()
    }
}

/// §8.2: the runner finished before the cancel reached it, or the result came after `Dismiss`.
package struct LateResultView: View {
    package let late: TaskRemoteSnapshot.Late
    package let cancelled: Bool
    package var font: Font = .caption
    @Environment(\.colorScheme) private var colorScheme
    @State private var shown = false

    package init(late: TaskRemoteSnapshot.Late, cancelled: Bool, font: Font = .caption) {
        self.late = late
        self.cancelled = cancelled
        self.font = font
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(RemoteText.late(cancelled: cancelled))
                    .foregroundStyle(colorScheme == .dark ? Palette.muted : MainTheme.muted)
                if !shown, !late.summary.isEmpty {
                    Button(L10n.text("查看结果", "View result")) { shown = true }.buttonStyle(.plain)
                        .foregroundStyle(
                            colorScheme == .dark ? Color(red: 0.4, green: 0.72, blue: 1) : MainTheme.accent)
                }
            }
            if shown { Text(late.summary).textSelection(.enabled) }
        }.font(font)
            .foregroundStyle(colorScheme == .dark ? Palette.text : MainTheme.text)
    }
}

/// `Status unknown`: a dashed circle with a question mark (§8.1).
package struct StatusUnknownSymbol: View {
    package var size: CGFloat = 16

    package init(size: CGFloat = 16) { self.size = size }

    package var body: some View {
        ZStack {
            Image(systemName: "circle.dashed").font(.system(size: size))
            Image(systemName: "questionmark").font(.system(size: size * 0.5, weight: .bold))
        }
        .accessibilityLabel(RemotePhase.unknown.word())
    }
}
