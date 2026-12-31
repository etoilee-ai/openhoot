import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation

/// Only an eligible final insertion reaches this controller. Editing always requires a fresh match.
@MainActor
package final class DictationReviewController {
    private var cancelAstra: (@MainActor () -> Void)?
    private let surface: any DictationReviewSurface
    private let copy: (String) -> Bool
    private let previewPause: @MainActor () async -> Void
    private let waitForExpiry: @MainActor (Duration) async -> Void
    private var autoReplace: (@MainActor () -> Bool)?
    private var id: String?
    private var editor: DictationEditor?
    private var batch: DictationCorrections?
    private var lastStatus: DictationReviewStatus?
    private var onStatus: ((DictationReviewStatus) -> Void)?
    private var didChange: ((String, String) -> Void)?
    private var didKeep: ((String, [String]) -> Void)?
    private var didUndo: (() -> Void)?
    private var anchor: CGRect?
    private var targetPID: pid_t?
    private var highlights: Task<Void, Never>?
    private var presentation = UUID()
    private var copyOnly = false
    private var applied = false
    private var action: Task<Void, Never>?
    private var expiry: Task<Void, Never>?

    package convenience init() {
        self.init(surface: DictationReviewWindow(), copy: { TextPasteboard.copy($0, concealed: true) })
    }

    init(
        surface: any DictationReviewSurface, copy: @escaping (String) -> Bool,
        previewPause: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(520)) },
        waitForExpiry: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.surface = surface
        self.copy = copy
        self.previewPause = previewPause
        self.waitForExpiry = waitForExpiry
    }

    package func begin(
        id: String, original: String, editor: DictationEditor, reviewedOriginal: String? = nil,
        astra: @escaping @MainActor () async -> DictationTranscript.AstraReview,
        cancelAstra: (@MainActor () -> Void)? = nil,
        autoReplace: (@MainActor () -> Bool)? = nil,
        status: @escaping (DictationReviewStatus) -> Void = { _ in },
        didKeep: ((String, [String]) -> Void)? = nil,
        didUndo: (() -> Void)? = nil,
        didChange: @escaping (String, String) -> Void
    ) {
        dismiss()
        self.id = id
        self.editor = editor
        self.cancelAstra = cancelAstra
        self.onStatus = status
        self.didChange = didChange
        self.didKeep = didKeep
        self.didUndo = didUndo
        if autoReplace?() == true { self.autoReplace = autoReplace }
        // Arm cancellation before any asynchronous readback. Keyboard selection is
        // unsafe without monitors. Ordinary editors can still offer manual replacement.
        if editor.usesKeyboardVerification || self.autoReplace != nil {
            let observing = surface.observeInput { [weak self] in
                guard self?.id == id else { return }
                self?.dismiss()
            }
            if !observing {
                if editor.usesKeyboardVerification { return dismiss() }
                self.autoReplace = nil
            }
        }
        expire(after: .seconds(35), pending: true)
        action = Task { [weak self] in
            guard !Task.isCancelled, self?.id == id else { return }
            let permitted: Bool
            // An active destination permits reviewing our draft, but cannot prove
            // that an already polished paste landed before dictionary learning.
            if reviewedOriginal == nil, let reviewOwnDraft = editor.reviewOwnDraft {
                permitted = reviewOwnDraft()
            } else {
                permitted = await editor.confirmsDraft(original)
            }
            guard !Task.isCancelled, self?.id == id else { return }
            guard permitted else {
                self?.end(.stale)
                return
            }
            // Only editor verification uses this timer. Review follows the active capture.
            self?.expiry?.cancel()
            if let reviewedOriginal {
                // The first insertion was already the final text. Compare only for name
                // learning. There was no editor replacement to offer to undo.
                let words = await Task.detached(priority: .utility) {
                    DictationCorrections(original: reviewedOriginal, polished: original)?
                        .forConfirmation().wordPairs.map(\.replacement) ?? []
                }.value
                guard !Task.isCancelled, self?.id == id else { return }
                self?.didKeep?(original, words)
                self?.end(.applied)
                return
            }
            self?.update(.checking)
            guard !Task.isCancelled, self?.id == id else { return }
            let result = await astra()
            guard !Task.isCancelled, self?.id == id else { return }
            await self?.receive(result, original: original)
        }
    }

    private func receive(_ result: DictationTranscript.AstraReview, original: String) async {
        if let failure = result.failure {
            let reason: DictationReviewStatus =
                switch failure {
                case .timeout: .astraTimedOut
                case .model: .astraFailed
                case .invalid: .astraInvalid
                case .unavailable: .astraUnavailable
                case .tooLong: .tooLong
                case .unscored: .unscored
                case .disconnected: .astraDisconnected
                case .rateLimited: .astraRateLimited
                case .rerouted: .astraRerouted
                case .notSignedIn: .astraNotSignedIn
                case .unsupported: .astraUnsupported
                case .client: .astraClient
                }
            return end(reason)
        }
        if let polished = result.polishedText {
            if polished == original { return await finishUnchanged(original) }
            guard
                let batch = DictationCorrections(original: original, polished: polished, hints: result.comparisonHints)
            else {
                return end(.astraInvalid)
            }
            self.batch = batch
            return locateBatch()
        }
        guard !result.edits.isEmpty else {
            guard (result.returnedCount ?? 0) == 0 else { return end(.filtered) }
            return await finishUnchanged(original)
        }
        guard let batch = DictationCorrections(original: original, edits: result.edits) else {
            return end(.astraInvalid)
        }
        self.batch = batch
        locateBatch()
    }

    private func finishUnchanged(_ original: String) async {
        // No replacement will verify this paste. Only native readback can confirm it
        // for learning, without selecting or copying text in an opaque editor.
        if didKeep != nil, let editor, let id {
            let confirmed = await editor.confirmsDraft(original)
            guard !Task.isCancelled, self.id == id else { return }
            if confirmed { didKeep?(original, []) }
        }
        end(.astraUnchanged)
    }

    private func locateBatch() {
        guard let id, let editor, let batch else { return }
        action = Task { [weak self] in
            let position = await editor.locate(batch.original, batch.revised)
            guard let self, !Task.isCancelled, self.id == id else { return }
            self.action = nil
            guard let position else { return self.end(.stale) }
            self.anchor = position.anchor
            self.targetPID = position.targetPID
            if batch.isPolish, self.autoReplace?() == false { return self.end(.interrupted) }
            self.copyOnly = !position.canReplace
            if !self.copyOnly, position.canUndo, self.autoReplace?() == true {
                // Whole revisions go straight to the editor. Word comparisons follow the write.
                if batch.isPolish { return self.handle(.approve) }
                self.update(.previewing)
                return self.show(.preview(batch))
            }
            self.autoReplace = nil
            self.update(self.copyOnly ? .copyOnly : .offered)
            self.show(.review(batch, copy: self.copyOnly))
        }
    }

    private func show(_ content: DictationCorrectionStrip.Content, for duration: Duration = .seconds(15)) {
        guard let id else { return }
        let token = UUID()
        let preview = if case .preview = content { true } else { false }
        presentation = token
        highlights?.cancel()
        expire(after: duration)
        surface.show(
            content, at: anchor, targetPID: targetPID,
            clicked: { [weak self] event in
                guard !preview, let self, self.presentation == token else { return }
                self.handle(event)
            },
            dismissed: { [weak self] in
                guard self?.id == id else { return }
                self?.dismiss()
            })
        guard presentation == token, let editor, let batch else { return }
        if batch.isPolish {
            guard case .applied(_, confirmed: true) = content, batch.hasComparisons else { return }
        }
        // The preview dwell starts after the original marks are on screen. When
        // geometry is unavailable the strip itself marks the affected words.
        highlights = Task { [weak self, applied] in
            guard !Task.isCancelled else { return }
            let frames = await editor.highlightBounds(
                applied ? batch.revised : batch.original, batch.wordRanges(applied: applied))
            guard !Task.isCancelled, let self, self.presentation == token else { return }
            self.surface.highlight(frames, applied: applied)
            guard preview else { return }
            await self.previewPause()
            guard !Task.isCancelled, self.presentation == token, !self.applied, !self.copyOnly,
                self.action == nil
            else { return }
            self.highlights = nil
            guard self.autoReplace?() == true else { return self.end(.interrupted) }
            self.handle(.approve)
        }
    }

    private func handle(_ event: DictationCorrectionStrip.Action) {
        guard action == nil, let id, var batch, let editor else { return }
        switch event {
        case .skip(let index):
            guard !applied, !batch.isPolish else { return }
            batch.exclude(index)
            guard !batch.changes.isEmpty else { return dismiss() }
            self.batch = batch
            // The remaining web edit may no longer span a line break.
            if copyOnly {
                highlights?.cancel()
                surface.disarm()
                return locateBatch()
            }
            show(.review(batch, copy: copyOnly))
        case .approve where !applied, .undo where applied:
            // The deadline limits when the user can act. It must not interrupt
            // verification or a paste once the action has been accepted.
            expiry?.cancel()
            highlights?.cancel()
            surface.disarm()
            let undo = applied
            let before = undo ? batch.revised : batch.original
            let after = undo ? batch.original : batch.revised
            let copyRevision = copyOnly && !undo
            action = Task { [weak self] in
                guard !Task.isCancelled, self?.id == id else { return }
                if !undo, let enabled = self?.autoReplace, !enabled() {
                    self?.end(.interrupted)
                    return
                }
                if copyRevision {
                    let valid = await editor.locate(before, after) != nil
                    guard let self, !Task.isCancelled, self.id == id else { return }
                    guard valid else { return self.end(.stale) }
                    self.notice(
                        self.copy(after)
                            ? L10n.text("已复制修改稿", "Revision copied")
                            : L10n.text("复制失败", "Copy failed"))
                    return
                }
                let result = await editor.replace(before, after)
                guard let self, !Task.isCancelled, self.id == id else { return }
                switch result {
                case .changed, .changedWithoutEndCaret:
                    self.didChange?(before, after)
                    if undo {
                        self.didUndo?()
                        return self.end(.undone)
                    }
                    // The text is verified even when the editor cannot restore the caret for Undo.
                    guard result == .changed else {
                        self.didKeep?(after, [])
                        return self.end(.applied)
                    }
                    await self.offerUndo(batch, confirmed: true)
                case .pasteSent:
                    // An opaque editor gives us no receipt. Keep the monitored Undo
                    // opportunity, but never commit history or learning on dispatch.
                    guard !undo, editor.usesKeyboardVerification, editor.reviewOwnDraft?() == true
                    else { return self.end(.uncertain) }
                    await self.offerUndo(batch, confirmed: false)
                case .unsupported:
                    if undo { return self.notice(L10n.text("请在输入框内撤销", "Undo in your editor")) }
                    self.action = nil
                    self.autoReplace = nil
                    self.copyOnly = true
                    self.update(.copyOnly)
                    self.show(.review(batch, copy: true))
                case .stale: self.end(.stale)
                case .uncertain: self.end(.uncertain)
                }
            }
        default: break
        }
    }

    private func offerUndo(_ batch: DictationCorrections, confirmed: Bool) async {
        // The text is already in the editor. Keep tokenization off the UI thread
        // and discard a late comparison if the user has continued typing.
        let confirmation: DictationCorrections
        if batch.isPolish {
            confirmation = await Task.detached(priority: .userInitiated) { batch.forConfirmation() }.value
            guard !Task.isCancelled else { return }
        } else {
            confirmation = batch
        }
        action = nil
        let words = confirmation.wordPairs
        if confirmed {
            // Only final spellings, never a whole rewrite, can become learning candidates.
            didKeep?(confirmation.revised, confirmation.isPolish ? words.map(\.replacement) : [])
        }
        let status: DictationReviewStatus = confirmed ? .applied : .uncertain
        guard !words.isEmpty else { return end(status) }
        applied = true
        autoReplace = nil
        self.batch = confirmation
        update(status)
        show(.applied(confirmation, confirmed: confirmed), for: .seconds(5))
    }

    private func notice(_ text: String) {
        action = nil
        batch = nil
        editor = nil
        show(.notice(text), for: .seconds(2))
    }

    private func update(_ status: DictationReviewStatus) {
        lastStatus = status
        onStatus?(status)
    }

    private func end(_ status: DictationReviewStatus) {
        update(status)
        dismiss()
    }

    private func expire(after duration: Duration, pending: Bool = false) {
        expiry?.cancel()
        expiry = Task { [weak self, waitForExpiry] in
            await waitForExpiry(duration)
            guard !Task.isCancelled, let self else { return }
            if pending, self.editor != nil { self.update(.failed) }
            self.dismiss()
        }
    }

    package func dismiss(newRecording: Bool = false) {
        guard id != nil else { return }
        if lastStatus == .previewing {
            if action != nil { update(.uncertain) } else { update(newRecording ? .newRecording : .interrupted) }
        }
        presentation = UUID()
        highlights?.cancel()
        highlights = nil
        targetPID = nil
        action?.cancel()
        action = nil
        if lastStatus == nil || lastStatus == .checking { update(newRecording ? .newRecording : .interrupted) }
        cancelAstra?()
        lastStatus = nil
        onStatus = nil
        cancelAstra = nil
        autoReplace = nil
        expiry?.cancel()
        expiry = nil
        id = nil
        editor = nil
        batch = nil
        anchor = nil
        applied = false
        copyOnly = false
        didChange = nil
        didKeep = nil
        didUndo = nil
        surface.hide()
    }
}

@MainActor
protocol DictationReviewSurface: AnyObject {
    func observeInput(dismissed: @escaping @MainActor () -> Void) -> Bool
    func show(
        _ content: DictationCorrectionStrip.Content, at anchor: CGRect?, targetPID: pid_t?,
        clicked: @escaping (DictationCorrectionStrip.Action) -> Void, dismissed: @escaping @MainActor () -> Void)
    func highlight(_ frames: [Int: CGRect], applied: Bool)
    func disarm()
    func hide()
}
