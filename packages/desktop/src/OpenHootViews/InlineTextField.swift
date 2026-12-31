import AppKit
import SwiftUI

/// AppKit's field, for a prompt dark enough to read. The prompt gives way to letters still being
/// composed, and those do not count until they are chosen.
struct InlineTextField: NSViewRepresentable {
    let title: String
    let identifier: String
    @Binding var text: String
    /// A new number puts the cursor in the field.
    var focus = 0
    var font = NSFont.systemFont(ofSize: 14)
    var ink = MainTheme.text
    var muted = MainTheme.muted
    var submit: () -> Void = {}
    let cancel: () -> Void

    final class Field: NSTextField {
        /// The cursor is in the field as soon as it shows.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InlineTextField
        var focus: Int

        init(_ parent: InlineTextField) {
            self.parent = parent
            focus = parent.focus
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField,
                (field.currentEditor() as? NSTextView)?.hasMarkedText() != true
            else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)): parent.cancel()
            case #selector(NSResponder.insertNewline(_:)): parent.submit()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.font = font
        field.textColor = NSColor(ink)
        field.placeholderAttributedString = NSAttributedString(
            string: title, attributes: [.font: font, .foregroundColor: NSColor(muted)])
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.stringValue = text
        field.delegate = context.coordinator
        field.setAccessibilityLabel(title)
        field.setAccessibilityIdentifier(identifier)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = text
        }
        if coordinator.focus != focus {
            coordinator.focus = focus
            if field.currentEditor() == nil { field.window?.makeFirstResponder(field) }
        }
    }
}

/// Reports a click elsewhere in the window. The click still does what it was meant to.
struct OutsideClick: NSViewRepresentable {
    let active: Bool
    let action: () -> Void

    final class Watcher: NSView {
        var action: () -> Void = {}
        private var monitor: Any?

        func watch(_ active: Bool) {
            guard active else { return stop() }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, event.window === window,
                        !self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                    else { return }
                    // The click lands first, so what it hits does not move under it.
                    Task { @MainActor in self.action() }
                }
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Watcher { Watcher() }

    func updateNSView(_ view: Watcher, context: Context) {
        view.action = action
        view.watch(active)
    }

    static func dismantleNSView(_ view: Watcher, coordinator: ()) { view.stop() }
}
