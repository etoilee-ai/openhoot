import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

/// Only an ordinary delivery may update this value. Raw values are content-free diagnostic codes.
package enum DictationReviewStatus: String, Sendable {
    case failed, filtered, stale, offered, copyOnly, applied, undone, uncertain
    case unscored, tooLong, astraUnchanged, astraInvalid, astraFailed, astraUnavailable, astraTimedOut
    case checking, interrupted, newRecording, astraDisconnected, astraRateLimited, astraRerouted, astraNotSignedIn
    case astraUnsupported, astraClient, previewing, lunaReleased
}

/// The capsule at the bottom of the screen where speaking shows as a waveform: white for
/// dictation, flowing blue to purple for a spoken task (owner 2026-12-02).
/// A card on the island that listens for a reply shows that
/// itself, without the capsule (owner 2026-12-04). After speaking it turns until what was said is
/// handled: dictation's text typed, a spoken task's text typed or its agent task on the island
/// (owner 2026-12-05). While it listens, it can also show the current draft beside the waveform.
@MainActor
@Observable
package final class DictationModel {
    package enum Kind: Equatable {
        /// Dictation: the words are typed where the person is typing.
        case input
        /// A spoken task listening for its request.
        case task
    }

    /// What Esc or ✕ does to a dictation.
    package enum CancelStep: Equatable {
        case none
        /// Leave at once. Nothing was said, or the helper has no recording to finish.
        case discard
        /// Keep what the helper makes of it, for Undo.
        case keep
        /// Pressed again: give the canceled one up.
        case drop
    }

    /// Where the finished text went.
    package enum Delivery: Equatable {
        case typed, unconfirmed, copied, failed
    }

    package enum Phase: Equatable {
        case hidden
        /// Listening: the waveform answers the sound of the speaker.
        case listening
        /// Dictation stopped and its last words are still being recognised; or a spoken task's
        /// request is said and is being handled.
        case finishing
        /// Verify the flagged insertion without blocking a new recording.
        case verifyingReview
        case reviewing, reviewFailed, polishFailed
        /// Automatic delivery was unavailable. The text is on the clipboard.
        /// Dictation is never refused (owner 2026-12-03).
        case copied
        /// The shortcut was sent, but the editor may not have received the words.
        case pasteUnconfirmed
        /// Recognition failed: nothing typed.
        case failed
        /// A paste or clipboard fallback could not deliver the recognised words.
        case deliveryFailed
        /// A spoken task heard nothing to do (owner 2026-12-05, before on the island).
        case unheard
        /// The words went to the field: a tick, then nothing.
        case pasted
        /// Stopped by Esc or ✕. Dictation can still be brought back for a moment.
        case canceled
        /// Pasted with many changes, which the person can look at.
        case changed
    }

    /// After this long without any sound, the capsule says so.
    package static let silenceHint: TimeInterval = 4
    /// After this long waiting for the last words, the capsule says what it is doing.
    package static let waitHint: TimeInterval = 4
    /// A recording shows its length from here on.
    package static let clockDelay: TimeInterval = 30
    /// How soon after a cancel Undo answers.
    package static let undoDelay: TimeInterval = 0.5
    /// Louder than a quiet room, on the meter's 0 to 1. About -38 dBFS.
    package static let soundLevel: Float = 0.3

    /// How long a result says what happened to the text before the capsule leaves.
    package static func duration(of phase: Phase) -> TimeInterval {
        switch phase {
        case .pasted: 0.77
        case .canceled: 3
        case .changed: 2.5
        default: 2
        }
    }

    package private(set) var kind = Kind.input
    package private(set) var phase = Phase.hidden
    package private(set) var text = ""
    package private(set) var unconfirmed = ""
    /// The draft's words that the last two drafts agree on. The recogniser marks nothing as settled
    /// until a long pause, so agreement is what tells steady words from ones that may still change.
    package private(set) var firm = ""
    package private(set) var startedAt = Date()
    /// Onboarding's shortcut practice: the capsule shows the gesture and nothing is transcribed,
    /// so silence never turns it amber.
    package private(set) var practice = false
    /// Every capture sends a fresh id on `capture.start`; the helper echoes it on `dictation`.
    @ObservationIgnored package private(set) var id = UUID().uuidString
    @ObservationIgnored private var insertionStarted = false
    /// The text has arrived. What changed in it may still be worked out.
    @ObservationIgnored private var placed = false
    /// When dictation stopped listening, for Home's speaking time.
    @ObservationIgnored package private(set) var stoppedAt: Date?
    @ObservationIgnored private var hideTimer: Task<Void, Never>?
    /// The microphone's first frame, and whether any sound followed.
    @ObservationIgnored private var listeningSince: Date?
    @ObservationIgnored private var soundHeard = false
    /// The helper's events for a canceled dictation, until it is brought back or dropped.
    @ObservationIgnored private var held: [DictationTranscript] = []
    @ObservationIgnored private var canceledAt: Date?
    /// The canceled dictation with this id is given up for good.
    @ObservationIgnored package var onDrop: ((String) -> Void)?
    /// What changed between the words as spoken and the text that was typed, while on offer.
    package private(set) var changes: DictationChanges?
    /// The words as spoken behind `changes`.
    package private(set) var spokenWords = ""
    /// The card with the changes is open; it stays until closed.
    package private(set) var changesOpen = false
    /// The field still holds exactly the typed text, so the words as spoken can take its place.
    package var restorable = false
    /// They could not, and are on the clipboard instead.
    private var restoreFailed = false
    private let announce: @MainActor (String) -> Void

    package init(announce: @escaping @MainActor (String) -> Void = { _ in }) {
        self.announce = announce
    }

    package var visible: Bool { phase != .hidden }

    /// The confirmed words followed by the current provisional text.
    package var said: String { text + unconfirmed }

    /// The current recording's draft while the capsule is listening.
    package var liveCaption: String? {
        guard phase == .listening, !practice else { return nil }
        let words = said.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }

    /// The rest of the draft, which may still change.
    package var loose: String { String(said.dropFirst(firm.count)) }

    package func begin(_ kind: Kind = .input, practice: Bool = false, at now: Date = Date()) {
        leave()
        self.kind = kind
        self.practice = practice
        id = UUID().uuidString
        text = ""
        unconfirmed = ""
        firm = ""
        startedAt = now
        stoppedAt = nil
        listeningSince = nil
        soundHeard = false
        insertionStarted = false
        placed = false
        phase = .listening
    }

    /// The words are still coming, so another recording would drop them.
    package var awaitsText: Bool { phase == .finishing && !placed }

    /// The text is in the field, and the next recording can begin.
    package func place(id: String) {
        guard self.id == id, insertionStarted else { return }
        placed = true
    }

    /// How long the person spoke: from the start to the stop, or to now while still listening.
    package func speakingTime(at now: Date = Date()) -> TimeInterval {
        max(0, (stoppedAt ?? now).timeIntervalSince(startedAt))
    }

    /// Whether an event is this dictation's while it still waits for words. The end of one that
    /// was cancelled, gave up waiting or gave way to a spoken task can arrive after the next began.
    package func owns(_ value: DictationTranscript) -> Bool {
        kind == .input && !practice && !insertionStarted
            && (phase == .listening || phase == .finishing) && value.id == id
    }

    /// Decide before insertion so ordinary drafts need no review editor or capsule.
    package func canReview(_ value: DictationTranscript, enabled: Bool, sensitive: Bool) -> Bool {
        enabled && !sensitive && value.reviewTranscript?.isEmpty == false && flaggedInsertion(value)
    }

    /// Each review path requires a complete and scored draft.
    package func flaggedInsertion(_ value: DictationTranscript) -> Bool {
        guard owns(value), value.ended, !value.failed, value.unconfirmed.isEmpty,
            value.reviewRisk?.shouldReview == true,
            let first = value.text.unicodeScalars.first, let last = value.text.unicodeScalars.last
        else { return false }
        // The verified insertion must match the final draft byte for byte after trimming.
        let trimmed = CharacterSet.whitespacesAndNewlines
        return !trimmed.contains(first) && !trimmed.contains(last)
    }

    /// Claim the one delivery before yielding to the clipboard or focused app.
    package func takeTextForInsertion(_ value: DictationTranscript) -> String? {
        guard owns(value), value.ended, !value.failed else { return nil }
        let text = value.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        insertionStarted = true
        return text
    }

    package func heard(_ value: DictationTranscript) {
        guard owns(value) else { return }
        draft(value)
    }

    private func draft(_ value: DictationTranscript) {
        firm = Self.agreed(said, value.text + value.unconfirmed)
        text = value.text
        unconfirmed = value.unconfirmed
    }

    /// The common start of two drafts, cut back to a whole word in scripts that separate words.
    nonisolated static func agreed(_ before: String, _ now: String) -> String {
        var common = now.commonPrefix(with: before)
        guard common.count < now.count, let next = now.dropFirst(common.count).first else { return common }
        func joins(_ character: Character) -> Bool {
            (character.isLetter || character.isNumber)
                && !character.unicodeScalars.contains(where: OpenHootInputTally.ideographic)
        }
        guard joins(next) else { return common }
        while let last = common.last, joins(last) { common.removeLast() }
        return common
    }

    /// Tasks receive only tagged drafts in the capsule. The helper handles their finished text
    /// separately from dictation delivery.
    package func heardTaskDraft(_ value: DictationTranscript) {
        guard kind == .task, phase == .listening || phase == .finishing, !practice, value.id == id,
            !value.ended, !value.polishing, !value.failed
        else { return }
        draft(value)
    }

    // MARK: Sound

    /// Every microphone frame. Not observed: the capsule looks twice a second.
    package func sound(level: Float, at now: Date = Date()) {
        guard phase == .listening else { return }
        if listeningSince == nil { listeningSince = now }
        if level >= Self.soundLevel { soundHeard = true }
    }

    /// Nothing but silence since the microphone opened. A spoken task's silence is the core's to judge.
    package func silent(at now: Date = Date()) -> Bool {
        guard phase == .listening, kind == .input, !practice, !soundHeard, said.isEmpty, let listeningSince
        else { return false }
        return now.timeIntervalSince(listeningSince) >= Self.silenceHint
    }

    /// The wait for the last words has become noticeable.
    package func waiting(at now: Date = Date()) -> Bool {
        guard phase == .finishing || phase == .verifyingReview, let stoppedAt else { return false }
        return now.timeIntervalSince(stoppedAt) >= Self.waitHint
    }

    // MARK: Cancel and Undo

    /// Whether a canceled recording has anything to bring back.
    private var heardAnything: Bool { soundHeard || !said.isEmpty }

    /// `finishes`: the helper can still turn this recording into text.
    package func cancelStep(finishes: Bool) -> CancelStep {
        guard kind == .input, !practice, !insertionStarted else { return .none }
        switch phase {
        case .canceled: return .drop
        case .listening, .finishing: return finishes && heardAnything ? .keep : .discard
        default: return .none
        }
    }

    /// Esc or ✕. The helper goes on to the final text, which is kept here and not typed, so Undo
    /// loses nothing. A spoken task only says that it was canceled.
    package func cancel(at now: Date = Date()) {
        guard phase == .listening || phase == .finishing, !practice, !insertionStarted else { return }
        if stoppedAt == nil { stoppedAt = now }
        held = []
        canceledAt = now
        show(.canceled)
    }

    /// Keeps an event of the canceled dictation instead of handling it.
    package func hold(_ value: DictationTranscript) -> Bool {
        guard phase == .canceled, kind == .input, value.id == id else { return false }
        held.append(value)
        return true
    }

    /// Undo: waits for the text again. Returns the events that arrived meanwhile, to handle now.
    /// It appears where ✕ was, so the second click of a double click does not count.
    package func undoCancel(at now: Date = Date()) -> [DictationTranscript]? {
        guard phase == .canceled, kind == .input else { return nil }
        if let canceledAt, now.timeIntervalSince(canceledAt) < Self.undoDelay { return nil }
        hideTimer?.cancel()
        hideTimer = nil
        phase = .finishing
        defer { held = [] }
        return held
    }

    // MARK: Delivery

    /// Says what happened to the finished text. `offer` is set when much of it changed.
    package func delivered(
        _ delivery: Delivery, polishFailed: Bool = false, offer: DictationOffer? = nil, restorable: Bool = false
    ) {
        switch delivery {
        case .typed where polishFailed: show(.polishFailed)
        case .typed:
            guard let offer else { return show(.pasted) }
            self.offer(offer.changes, spoken: offer.spoken, restorable: restorable)
        case .unconfirmed: show(.pasteUnconfirmed)
        case .copied: show(.copied)
        case .failed: show(.deliveryFailed)
        }
    }

    // MARK: Changes

    /// Offers a look at what changed, once the text is in the field.
    package func offer(_ changes: DictationChanges, spoken: String, restorable: Bool) {
        self.changes = changes
        spokenWords = spoken
        self.restorable = restorable
        changesOpen = false
        show(.changed)
    }

    package func openChanges() {
        guard phase == .changed else { return }
        hideTimer?.cancel()
        hideTimer = nil
        changesOpen = true
    }

    /// "Use as spoken" could not edit the field. The words are on the clipboard.
    package func showRestoreFailed() {
        guard phase == .changed else { return }
        restoreFailed = true
        show(.copied)
        if let caption { announce(caption.text) }
    }

    /// The offer to look at the changes stays while the pointer is on it, and starts over once it
    /// leaves. A canceled dictation leaves in any case: the pointer is still where ✕ was.
    package func pointer(inside: Bool) {
        guard phase == .changed, !changesOpen else { return }
        if inside {
            hideTimer?.cancel()
            hideTimer = nil
        } else if hideTimer == nil {
            startTimer()
        }
    }

    /// The capsule leaves by itself.
    var hides: Bool { hideTimer != nil }

    package func finishing(at now: Date = Date()) {
        guard kind == .input, phase == .listening else { return }
        stoppedAt = now
        phase = .finishing
    }

    /// Both insertion paths keep the capsule visible while the editor verifies the draft.
    package func waitForReview(id: String) {
        guard self.id == id, kind == .input, !practice, insertionStarted, phase == .finishing else { return }
        phase = .verifyingReview
    }

    /// Follow the controller's actual decision. The same ID also receives later strip
    /// actions, which must never reopen a capsule or interrupt another recording.
    package func reviewStatus(_ status: DictationReviewStatus, id: String) {
        guard self.id == id, kind == .input, !practice else { return }
        if phase == .verifyingReview {
            guard status == .checking else { return hide() }
            phase = .reviewing
            if let spoken { announce(spoken) }
            return
        }
        guard phase == .reviewing else { return }
        switch status {
        case .checking: break
        case .failed, .astraInvalid, .astraFailed, .astraUnavailable, .astraTimedOut, .astraDisconnected,
            .astraRateLimited, .astraRerouted, .astraNotSignedIn, .astraUnsupported, .astraClient:
            show(.reviewFailed)
        default:
            // Close silently on release or completion. The strip owns any suggestions.
            hide()
        }
    }

    /// A spoken task's request is said: the capsule turns while it is handled, as dictation turns
    /// for its last words (owner 2026-12-05).
    package func handling() {
        guard kind == .task, phase == .listening, !practice else { return }
        stoppedAt = Date()
        phase = .finishing
    }

    /// They went on after an endpoint while the spoken task still listens.
    package func listenAgain() {
        guard kind == .task, phase == .finishing else { return }
        stoppedAt = nil
        phase = .listening
    }

    /// Says what happened to the text, then leaves.
    package func show(_ result: Phase) {
        let shouldAnnounce =
            phase != result && [.pasteUnconfirmed, .reviewFailed, .polishFailed, .canceled].contains(result)
        if result != .canceled { drop() }
        if result != .changed { closeChanges() }
        phase = result
        startTimer()
        // VoiceOver focus stays in the editor, so changing the capsule's label alone can go unheard.
        if shouldAnnounce, let spoken { announce(spoken) }
    }

    private func startTimer() {
        hideTimer?.cancel()
        hideTimer = Task { [weak self, duration = Self.duration(of: phase)] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    /// Typed in, nothing heard, or a spoken task done listening: the capsule just leaves.
    package func hide() {
        leave()
        phase = .hidden
    }

    private func leave() {
        hideTimer?.cancel()
        hideTimer = nil
        restoreFailed = false
        closeChanges()
        drop()
    }

    private func closeChanges() {
        changesOpen = false
        changes = nil
        spokenWords = ""
        restorable = false
    }

    /// The canceled dictation can no longer come back. A spoken task never could.
    private func drop() {
        guard phase == .canceled else { return }
        held = []
        // Before the callback: it can end up here again.
        phase = .hidden
        if kind == .input { onDrop?(id) }
    }

    /// A short message tells the user what to check without exposing dictated text.
    package var caption: AppText? {
        switch phase {
        case .reviewing: AppText("校对中…", "Checking…")
        case .reviewFailed: AppText("校对未完成", "Review incomplete")
        case .polishFailed: AppText("润色未完成，已保留原文", "Polish incomplete. Kept original wording.")
        case .copied:
            restoreFailed ? AppText("没能换回，原话已复制", "Couldn’t replace it. Copied as spoken.") : AppText("已复制", "Copied")
        case .failed:
            kind == .task ? AppText("没能处理", "Couldn't handle it") : AppText("没能识别", "Transcription failed")
        case .deliveryFailed: AppText("未能写入或复制到剪贴板", "Couldn’t insert or copy to the clipboard")
        case .pasteUnconfirmed: AppText("请检查是否已粘贴", "Check whether the text was pasted")
        case .unheard: AppText("没听到要做的事", "Didn’t catch a task")
        case .canceled: AppText("已取消", "Canceled")
        case .changed: changes.map { AppText("改了 \($0.count) 处", $0.count == 1 ? "1 change" : "\($0.count) changes") }
        default: nil
        }
    }

    /// VoiceOver announces capture status without repeating each provisional word.
    package var spoken: String? {
        switch phase {
        case .hidden: nil
        case .listening:
            switch kind {
            case .task: L10n.text("正在听你要做的事", "Listening for your request")
            case .input: L10n.text("正在听", "Listening")
            }
        case .finishing, .verifyingReview:
            switch kind {
            case .task: L10n.text("正在处理", "Working on it")
            case .input: L10n.text("正在整理", "Tidying")
            }
        case .copied: L10n.text("已复制到剪贴板，请检查后粘贴", "Copied to clipboard. Check the field before pasting.")
        case .failed:
            switch kind {
            case .task: L10n.text("没能处理", "Couldn't handle it")
            case .input: L10n.text("没能识别，未写入", "Couldn't transcribe. Nothing was typed")
            }
        case .pasted: L10n.text("已写入", "Typed")
        case .deliveryFailed, .unheard, .pasteUnconfirmed, .reviewing, .reviewFailed, .polishFailed, .canceled,
            .changed:
            caption?.text
        }
    }
}
