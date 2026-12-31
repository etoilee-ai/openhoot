import AppKit
import Carbon.HIToolbox
import OpenHootModelLibrary

/// One recording owns at most one range. Never paste a second copy after an uncertain edit.
@MainActor
package final class InlineDictation {
    /// A sent paste can become readable later. A deferred update has posted nothing.
    enum Update: Sendable { case verified, posted, deferred, rejected, uncertain }

    /// A quit only needs to wait while a draft could still be in the editor.
    @MainActor
    package final class Cleanup {
        private var queue = [InlineDictation]()
        package private(set) var pending: Task<Void, Never>?

        package init() {}

        package func discard(_ draft: InlineDictation) {
            draft.stopUpdating()
            guard draft.writer != nil || (!draft.interrupted && draft.written?.isEmpty == false) else { return }
            queue.append(draft)
            guard pending == nil else { return }
            pending = Task {
                while !queue.isEmpty {
                    let next = queue.removeFirst()
                    await next.discard()
                }
                pending = nil
            }
        }
    }

    @MainActor
    struct Target {
        let app: String
        let bundleID: String?
        let editor: DictationEditor
        let update: @MainActor (String, String) async -> Update

        static func local(_ view: NSTextView, active: @escaping @MainActor (NSTextView) -> Bool) -> Self? {
            let start = view.selectedRange().location
            let delegate = view.delegate
            let current: @MainActor (NSTextView) -> Bool = { [weak delegate] field in
                active(field) && field.delegate === delegate && field.isEditable && !field.hasMarkedText()
                    && !(field.delegate is NSSecureTextField) && (!field.isFieldEditor || field.delegate != nil)
                    && !IsSecureEventInputEnabled() && field.selectedRanges.count == 1
            }
            guard current(view), view.selectedRange().length == 0, let count = view.textStorage?.length,
                let initial = InlineField(start: CFRange(location: start, length: 0), text: "", count: count)
            else { return nil }
            @MainActor func matches(_ draft: InlineField) -> Bool {
                guard current(view), let storage = view.textStorage, storage.length == draft.count,
                    view.selectedRange() == draft.caret
                else { return false }
                return storage.mutableString.substring(with: draft.range).utf16.elementsEqual(draft.text.utf16)
            }
            return Target(
                app: NSRunningApplication.current.localizedName ?? "",
                bundleID: NSRunningApplication.current.bundleIdentifier,
                editor: .local(view, start: start, active: current)
            ) { before, after in
                guard let old = initial.replacing(with: before), let next = initial.replacing(with: after),
                    matches(old)
                else { return .rejected }
                if let edit = old.edit(to: after) {
                    view.insertText(edit.text, replacementRange: edit.selection)
                }
                return matches(next) ? .verified : .uncertain
            }
        }
    }

    private let destination: Task<Target?, Never>
    private var writer: Task<Void, Never>?
    private var pending: String?
    private var transcript = LiveTranscript()
    private var written: String?
    private var interrupted = false
    private var stopped = false

    /// Chromium can expose only the page until an assistive app asks it to build its tree.
    /// Request the tree on activation without reading content or moving the recording's target.
    package static func prepareFrontmostEditor() {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid > 0, pid != getpid(),
            AXIsProcessTrusted(), !IsSecureEventInputEnabled()
        else { return }
        Task.detached {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, AppElements.messagingTimeout)
            guard await PasteVerification.frontmost(pid) else { return }
            AppElements().expose(app, wait: false)
        }
    }

    package convenience init(origin: CaptureOrigin) {
        self.init {
            guard let pid = origin.pid, let app = NSWorkspace.shared.frontmostApplication,
                app.processIdentifier == pid, !IsSecureEventInputEnabled()
            else { return nil }
            if pid == getpid() {
                guard let view = NSApp.keyWindow?.firstResponder as? NSTextView else { return nil }
                return Target.local(view) { NSApp.isActive && NSApp.keyWindow?.firstResponder === $0 }
            }
            let check = PasteVerification()
            let shortcut = CaptureShortcuts.saved().openHootInput
            guard await check.prepareInline(pid: pid, origin: origin.field.value) else { return nil }
            return Target(
                app: app.localizedName ?? "", bundleID: app.bundleIdentifier, editor: .external(check)
            ) {
                await check.updateInline(from: $0, to: $1, holding: shortcut)
            }
        }
    }

    init(prepare: @escaping @MainActor () async -> Target?) {
        destination = Task { await prepare() }
    }

    /// The recognizer can revise earlier words. Track its boundary separately from the
    /// growing draft and from the exact string that has reached the editor.
    private struct LiveTranscript {
        private var recognized = ""
        private var draft = ""

        mutating func append(_ packet: String) -> String? {
            // An automatic period often disappears on the next packet. Wait for more
            // speech or the final transcript before publishing trailing punctuation.
            var words = packet[...]
            while let last = words.last, last.isWhitespace || ".,!?;:。，！？；：、…".contains(last) {
                words.removeLast()
            }
            let count = words.count
            let previous = recognized.count
            guard count > 0, count >= previous else { return nil }
            let current = String(words)
            // A repeated hypothesis can unblock a draft that was never posted.
            if current == recognized { return draft }
            defer { recognized = current }
            guard count > previous else { return nil }
            // Bound the edit-distance calculation on the main actor. Large rewrites
            // can wait for finish. A subsequent extension can still append immediately.
            let boundary = StreamingTextAlignment.boundary(of: recognized, in: current, maximumRevision: 128)
            guard boundary < current.endIndex else { return nil }
            draft += current[boundary...]
            return draft
        }
    }

    /// Align every packet before coalescing writes. Only finish or discard can revise
    /// text that has already reached the editor.
    package func preview(_ text: String) {
        guard !stopped, !interrupted, let draft = transcript.append(text) else { return }
        pending = draft
        guard writer == nil else { return }
        writer = Task {
            defer { writer = nil }
            guard let target = await destination.value else { return }
            while let next = pending, !stopped {
                pending = nil
                let previous = written ?? ""
                // A suffix that changes the last grapheme would require selecting it.
                guard next != previous, next.hasPrefix(previous) else { continue }
                switch await target.update(previous, next) {
                case .verified, .posted: written = next
                case .deferred: continue
                case .rejected:
                    interrupted = written != nil
                    stopUpdating()
                    return
                case .uncertain:
                    interrupted = true
                    return
                }
            }
        }
    }

    package func stopUpdating() {
        stopped = true
        pending = nil
    }

    package func discard() async {
        stopUpdating()
        await writer?.value
        guard !interrupted, let written, !written.isEmpty, let target = await destination.value else { return }
        _ = await target.update(written, "")
    }

    /// Only an untouched destination can use normal final insertion.
    func finish(_ text: String, review: Bool, board: NSPasteboard) async
        -> (TextInsertion.Outcome, DictationEditor?, String?)?
    {
        stopUpdating()
        let generation = board.changeCount
        await writer?.value
        guard interrupted || written != nil, let target = await destination.value else { return nil }
        if !interrupted, let written {
            switch await target.update(written, text) {
            case .verified: return (.inserted(app: target.app), review ? target.editor : nil, target.bundleID)
            case .posted: return (.unconfirmedPaste(concealed: true), nil, nil)
            case .rejected, .uncertain, .deferred: break
            }
        }
        guard generation == board.changeCount else { return (.copyFailed(concealed: true), nil, nil) }
        return (TextInsertion.copy(text, to: board, concealed: true), nil, nil)
    }
}
