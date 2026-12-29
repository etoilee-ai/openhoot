import AppKit
import Carbon.HIToolbox

/// "Use as spoken": puts the recognised words in place of the text that was just typed. It works
/// until the person does anything else, because the editor must still hold exactly that text with
/// the cursor at its end.
@MainActor
package final class DictationRestore {
    package enum Result: Equatable {
        case restored
        /// The edit was sent, but the field did not confirm it.
        case unconfirmed
        /// Nothing was changed.
        case failed
    }

    package let id: String
    package let typed: String
    package let spoken: String
    private let editor: DictationEditor?
    private var monitors: [Any] = []
    private var observer: NSObjectProtocol?

    package init(id: String, typed: String, spoken: String, editor: DictationEditor?) {
        self.id = id
        self.typed = typed
        self.spoken = spoken
        // Selecting by keyboard is only safe while a review watches the input.
        self.editor = editor?.usesKeyboardVerification == true ? nil : editor
    }

    /// The field confirms the typed text and accepts this edit.
    package func ready() async -> Bool {
        await editor?.locate(typed, spoken)?.canReplace == true
    }

    package func replace() async -> Result {
        switch await editor?.replace(typed, spoken) {
        case .changed, .changedWithoutEndCaret: .restored
        case .uncertain: .unconfirmed
        case .stale, .unsupported, nil: .failed
        }
    }

    /// Calls `touched` once, at the first key, click or change of app after the paste.
    package func watch(_ touched: @escaping @MainActor () -> Void) {
        stop()
        let done: @MainActor () -> Void = { [weak self] in
            guard let self, observer != nil else { return }
            stop()
            touched()
        }
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let others = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            if Self.touches(event, ownPanel: false) { done() }
        }
        let own = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            if Self.touches(event, ownPanel: event.window?.canBecomeKey == false) { done() }
            return event
        }
        monitors = [others, own].compactMap { $0 }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { done() } }
    }

    /// Esc closes the card without reaching the text, and a click on the card leaves the field alone.
    static func touches(_ event: NSEvent, ownPanel: Bool) -> Bool {
        guard event.type == .keyDown else { return !ownPanel }
        return event.keyCode != UInt16(kVK_Escape) && !DictationEditor.isReplacement(event)
    }

    package func stop() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }
}
