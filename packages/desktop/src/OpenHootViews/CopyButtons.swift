import AppKit
import OpenHootDesktop
import OpenHootInterface
import SwiftUI

/// What every copy entry does: the exact text goes to the pasteboard, the entry reads "Copied" for two
/// seconds, and VoiceOver says so, because the label changes under the pointer, not under focus.
@MainActor
package enum CopyFeedback {
    package static var confirmation: String { L10n.text("已复制", "Copied") }

    /// Whether the text is now on the pasteboard; only then does the entry confirm.
    package static func copy(_ text: String) -> Bool {
        guard TextPasteboard.copy(text) else { return false }
        announce(confirmation)
        return true
    }

    /// Request a VoiceOver announcement without moving focus away from the current control.
    package static func announce(_ message: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(
            element: app, notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }
}

extension View {
    /// Returns a copy entry to its normal label two seconds after it confirmed.
    package func copyConfirmation(_ copied: Binding<Bool>) -> some View {
        task(id: copied.wrappedValue) {
            guard copied.wrappedValue else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied.wrappedValue = false }
        }
    }
}

/// The main window's copy button; `compact` is the icon that appears in a card's corner on hover,
/// `iconOnly` the bordered button without its words (the title stays its tooltip and label).
package struct CopyTextButton: View {
    private let text: () -> String
    private let isEmpty: Bool
    package let title: String
    private let compact: Bool
    private let visible: Bool
    private let iconOnly: Bool
    private let primary: Bool
    @State private var copied = false
    @FocusState private var focused: Bool

    package init(
        text: String, title: String, compact: Bool = false, visible: Bool = true, iconOnly: Bool = false,
        primary: Bool = false
    ) {
        self.init(
            text: { text }, isEmpty: text.isEmpty, title: title, compact: compact,
            visible: visible, iconOnly: iconOnly, primary: primary)
    }

    /// Format long transcripts only when the copy action needs the full text.
    package init(
        text: @escaping () -> String, isEmpty: Bool, title: String, compact: Bool = false,
        visible: Bool = true, iconOnly: Bool = false, primary: Bool = false
    ) {
        self.text = text
        self.isEmpty = isEmpty
        self.title = title
        self.compact = compact
        self.visible = visible
        self.iconOnly = iconOnly
        self.primary = primary
    }

    package var body: some View {
        Group {
            if compact {
                button.labelStyle(.iconOnly).buttonStyle(.plain)
                    .frame(width: 28, height: 28).foregroundStyle(MainTheme.muted)
                    .opacity(visible || focused || copied ? 1 : 0)
            } else if iconOnly {
                button.labelStyle(.iconOnly).buttonStyle(MainButtonStyle())
            } else if primary {
                button.labelStyle(.titleOnly).buttonStyle(MainButtonStyle(primary: true, large: true))
            } else {
                button.buttonStyle(MainButtonStyle())
            }
        }
        .disabled(isEmpty)
        .copyConfirmation($copied)
    }
    private var button: some View {
        Button(
            copied ? CopyFeedback.confirmation : title,
            systemImage: copied ? "checkmark" : "doc.on.doc"
        ) {
            copied = CopyFeedback.copy(text())
        }.focused($focused).help(title)
    }
}
