import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation

/// The helper and the paste can finish in either order. Only a verified draft may go to Astra.
@MainActor
package final class DictationReviewController {
    package typealias Astra = @MainActor (DictationTranscript) async -> DictationTranscript.AstraReview
    private var astra: Astra?
    private var cancelAstra: (@MainActor () -> Void)?
    private var tooLong = false
    private var pendingAstra: DictationTranscript?
    private let surface: any DictationReviewSurface
    private let copy: (String) -> Bool
    private let previewPause: @MainActor () async -> Void
    private var autoReplace: (@MainActor () -> Bool)?
    private var id: String?
    private var original = ""
    private var batch: DictationCorrections?
    private var noChanges: DictationReviewStatus?
    private var editor: DictationEditor?
    private var report: ((DictationReviewStatus) -> Void)?
    private var diagnostic: DictationReviewDiagnostic?
    private var record: ((DictationReviewDiagnostic) -> Void)?
    private var submitted: (@MainActor () -> Bool)?
    private var didChange: ((String, String) -> Void)?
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
        previewPause: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(520)) }
    ) {
        self.surface = surface
        self.copy = copy
        self.previewPause = previewPause
    }

    package func begin(
        id: String, original: String,
        astra: Astra? = nil, cancelAstra: (@MainActor () -> Void)? = nil, tooLong: Bool = false,
        autoReplace: (@MainActor () -> Bool)? = nil,
        submitted: (@MainActor () -> Bool)? = nil,
        diagnostic: ((DictationReviewDiagnostic) -> Void)? = nil,
        report: ((DictationReviewStatus) -> Void)? = nil,
        didChange: @escaping (String, String) -> Void
    ) {
        dismiss()
        self.id = id
        self.original = original
        self.astra = astra
        if astra != nil, autoReplace?() == true { self.autoReplace = autoReplace }
        self.cancelAstra = cancelAstra
        self.tooLong = tooLong
        if astra != nil, let diagnostic {
            self.diagnostic = .init(id: id)
            self.record = diagnostic
            self.submitted = submitted
        }
        self.report = report
        self.didChange = didChange
        expire(after: .seconds(35), pending: true)
    }

    package func delivered(id: String, editor: DictationEditor?, concealed: Bool = false) {
        guard self.id == id, self.editor == nil else { return }
        guard !concealed else { return dismiss() }
        guard let editor else { return end(.noEditor) }
        self.editor = editor
        ready()
    }

    package func finished(_ value: DictationTranscript) {
        guard let id, value.id == id, value.ended, batch == nil, noChanges == nil, action == nil,
            pendingAstra == nil
        else { return }
        if value.failed || value.text.isEmpty || value.polishFailed {
            noChanges = .failed
            return ready()
        }
        if astra != nil {
            if let risk = value.reviewRisk, (0...1).contains(risk.score) {
                diagnostic?.score = risk.score
                diagnostic?.englishTerm = risk.score < DictationRisk.reviewThreshold && risk.shouldReview
            }
            if tooLong {
                noChanges = .tooLong
            } else if let risk = value.reviewRisk, (0...1).contains(risk.score) {
                if !risk.shouldReview {
                    noChanges = .lowRisk
                } else if value.reviewTranscript?.isEmpty == false, value.text.utf8.elementsEqual(original.utf8) {
                    pendingAstra = value
                } else {
                    noChanges = .astraInvalid
                }
            } else {
                noChanges = .unscored
            }
            return ready()
        }
        let polished = value.text
        if polished == original {
            noChanges = .unchanged
            return ready()
        }
        action = Task { [weak self, original] in
            let changes = await Self.compare(original, polished)
            guard let self, !Task.isCancelled, self.id == id else { return }
            self.action = nil
            if changes == nil { self.noChanges = .filtered }
            self.batch = changes
            self.ready()
        }
    }

    // Foundation can take a frame or more to load the first Mandarin transliterator.
    private nonisolated static func compare(_ original: String, _ polished: String) async -> DictationCorrections? {
        guard !Task.isCancelled else { return nil }
        return DictationCorrections(original: original, polished: polished)
    }

    private func receive(_ result: DictationTranscript.AstraReview) {
        action = nil
        diagnostic?.returned = result.returnedCount
        if let failure = result.failure {
            noChanges =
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
        } else if result.edits.isEmpty {
            noChanges = .astraUnchanged
        } else {
            batch = DictationCorrections(original: original, edits: result.edits)
            if batch == nil { noChanges = .astraInvalid }
        }
        ready()
    }

    private func ready() {
        // Even a negative result waits until the paste has ruled out a private destination.
        guard let editor, let id else { return }
        if let noChanges { return end(noChanges) }
        if let astra, let transcript = pendingAstra {
            pendingAstra = nil
            action = Task { [weak self, original] in
                let verified = await editor.confirmsDraft(original)
                guard !Task.isCancelled, self?.id == id else { return }
                guard verified else {
                    self?.end(.stale)
                    return
                }
                // Watch from the verified paste, including the wait for Astra. A
                // user who returns to the same caret has still taken over the draft.
                if let self, self.autoReplace != nil,
                    !self.surface.observeInput(dismissed: { [weak self] in
                        guard self?.id == id else { return }
                        self?.dismiss()
                    })
                {
                    self.autoReplace = nil
                }
                self?.update(.checking)
                let result = await astra(transcript)
                guard !Task.isCancelled, self?.id == id else { return }
                self?.receive(result)
            }
            return
        }
        guard let batch else { return }
        action = Task { [weak self] in
            let position = await editor.locate(batch.original, batch.revised)
            guard let self, !Task.isCancelled, self.id == id else { return }
            self.action = nil
            guard let position else { return self.end(.stale) }
            self.anchor = position.anchor
            self.targetPID = position.targetPID
            self.copyOnly = !position.canReplace
            if self.diagnostic?.shown == 0 { self.diagnostic?.shown = batch.changes.count }
            if !self.copyOnly, position.canUndo, self.autoReplace?() == true {
                self.update(.previewing)
                return self.show(.preview(batch))
            }
            self.autoReplace = nil
            self.update(self.copyOnly ? .copyOnly : .offered)
            self.show(.review(batch, copy: self.copyOnly))
        }
    }

    private func show(_ content: DictationCorrectionStrip.Content, for duration: Duration = .seconds(15)) {
        let token = UUID()
        let preview = if case .preview = content { true } else { false }
        presentation = token
        highlights?.cancel()
        expire(after: duration)
        surface.show(
            content, at: anchor, targetPID: targetPID,
            clicked: { [weak self] event in
                guard !preview, self?.presentation == token else { return }
                self?.handle(event)
            },
            dismissed: { [weak self] in self?.dismiss() })
        guard presentation == token, let editor, let batch else { return }
        // The preview dwell starts after the original marks are on screen. When
        // geometry is unavailable the strip itself marks the affected words.
        highlights = Task { [weak self, applied] in
            guard !Task.isCancelled else { return }
            let frames = await editor.highlightBounds(
                applied ? batch.revised : batch.original, batch.wordRanges(applied: applied))
            guard !Task.isCancelled, let self, self.presentation == token else { return }
            let count = self.surface.highlight(frames, applied: applied)
            // Record the first preview only. Exclusions and the confirmation flash
            // must not change the count associated with the original suggestions.
            if !applied, var entry = self.diagnostic, entry.highlighted == nil, entry.shown == batch.changes.count {
                entry.highlighted = count
                self.diagnostic = entry
                self.record?(entry)
            }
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
            guard !applied else { return }
            batch.exclude(index)
            guard !batch.changes.isEmpty else { return dismiss() }
            self.batch = batch
            // The remaining web edit may no longer span a line break.
            if copyOnly {
                highlights?.cancel()
                surface.disarm()
                return ready()
            }
            show(.review(batch, copy: copyOnly))
        case .approve where !applied, .undo where applied:
            highlights?.cancel()
            surface.disarm()
            let undo = applied
            let before = undo ? batch.revised : batch.original
            let after = undo ? batch.original : batch.revised
            let copyRevision = copyOnly && !undo
            let count = batch.changes.count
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
                self.action = nil
                switch result {
                case .changed:
                    self.didChange?(before, after)
                    if undo { return self.end(.undone) }
                    self.diagnostic?.applied = count
                    self.update(.applied)
                    self.applied = true
                    self.autoReplace = nil
                    self.show(.applied(batch), for: .seconds(5))
                case .unsupported:
                    if undo { return self.notice(L10n.text("请在输入框内撤销", "Undo in your editor")) }
                    self.autoReplace = nil
                    self.copyOnly = true
                    self.update(.copyOnly)
                    self.show(.review(batch, copy: true))
                case .stale: self.end(.stale)
                case .uncertain:
                    self.update(.uncertain)
                    self.notice(L10n.text("请检查输入框", "Check the text in your editor"))
                }
            }
        default: break
        }
    }

    private func notice(_ text: String) {
        action = nil
        batch = nil
        editor = nil
        show(.notice(text), for: .seconds(2))
    }

    private func update(_ status: DictationReviewStatus) {
        if var entry = diagnostic {
            entry.status = status
            entry.submitted = submitted?() ?? false
            diagnostic = entry
            record?(entry)
        }
        if ![.checking, .interrupted, .newRecording].contains(status) { report?(status) }
    }

    private func end(_ status: DictationReviewStatus) {
        update(status)
        dismiss()
    }

    private func expire(after duration: Duration, pending: Bool = false) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            if pending, self.editor != nil { self.update(.failed) }
            self.dismiss()
        }
    }

    package func dismiss(newRecording: Bool = false) {
        if diagnostic?.status == .previewing {
            if action != nil { update(.uncertain) } else { update(newRecording ? .newRecording : .interrupted) }
        }
        presentation = UUID()
        highlights?.cancel()
        highlights = nil
        targetPID = nil
        action?.cancel()
        action = nil
        cancelAstra?()
        if editor != nil, diagnostic?.status == .checking { update(newRecording ? .newRecording : .interrupted) }
        diagnostic = nil
        submitted = nil
        record = nil
        cancelAstra = nil
        astra = nil
        autoReplace = nil
        tooLong = false
        pendingAstra = nil
        expiry?.cancel()
        expiry = nil
        id = nil
        original = ""
        editor = nil
        batch = nil
        noChanges = nil
        report = nil
        anchor = nil
        applied = false
        copyOnly = false
        didChange = nil
        surface.hide()
    }
}

@MainActor
protocol DictationReviewSurface: AnyObject {
    func observeInput(dismissed: @escaping @MainActor () -> Void) -> Bool
    func show(
        _ content: DictationCorrectionStrip.Content, at anchor: CGRect?, targetPID: pid_t?,
        clicked: @escaping (DictationCorrectionStrip.Action) -> Void, dismissed: @escaping @MainActor () -> Void)
    func highlight(_ frames: [Int: CGRect], applied: Bool) -> Int
    func disarm()
    func hide()
}
