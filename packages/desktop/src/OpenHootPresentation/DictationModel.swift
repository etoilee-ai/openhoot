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
    }

    /// After this long listening without any words, the waveform turns amber and nearly still.
    package static let silenceHint: TimeInterval = 4
    /// How long the result says what happened to the text before the capsule leaves.
    package static let resultDuration: TimeInterval = 2

    package private(set) var kind = Kind.input
    package private(set) var phase = Phase.hidden
    package private(set) var text = ""
    package private(set) var unconfirmed = ""
    package private(set) var startedAt = Date()
    /// Onboarding's shortcut practice: the capsule shows the gesture and nothing is transcribed,
    /// so silence never turns it amber.
    package private(set) var practice = false
    /// Every capture sends a fresh id on `capture.start`; the helper echoes it on `dictation`.
    @ObservationIgnored package private(set) var id = UUID().uuidString
    @ObservationIgnored private var insertionStarted = false
    /// When dictation stopped listening, for Home's speaking time.
    @ObservationIgnored package private(set) var stoppedAt: Date?
    @ObservationIgnored private var hideTimer: Task<Void, Never>?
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

    package func begin(_ kind: Kind = .input, practice: Bool = false, at now: Date = Date()) {
        hideTimer?.cancel()
        hideTimer = nil
        self.kind = kind
        self.practice = practice
        id = UUID().uuidString
        text = ""
        unconfirmed = ""
        startedAt = now
        stoppedAt = nil
        insertionStarted = false
        phase = .listening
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

    /// A flagged draft still needs a verified insertion before review.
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
        text = value.text
        unconfirmed = value.unconfirmed
    }

    /// Tasks receive only tagged drafts in the capsule. The helper handles their finished text
    /// separately from dictation delivery.
    package func heardTaskDraft(_ value: DictationTranscript) {
        guard kind == .task, phase == .listening || phase == .finishing, !practice, value.id == id,
            !value.ended, !value.polishing, !value.failed
        else { return }
        text = value.text
        unconfirmed = value.unconfirmed
    }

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
        phase = .finishing
    }

    /// They went on after an endpoint while the spoken task still listens.
    package func listenAgain() {
        guard kind == .task, phase == .finishing else { return }
        phase = .listening
    }

    /// Says what happened to the text, then leaves.
    package func show(_ result: Phase) {
        let shouldAnnounce = phase != result && [.pasteUnconfirmed, .reviewFailed, .polishFailed].contains(result)
        phase = result
        hideTimer?.cancel()
        hideTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.resultDuration))
            guard !Task.isCancelled else { return }
            self?.phase = .hidden
        }
        // VoiceOver focus stays in the editor, so changing the capsule's label alone can go unheard.
        if shouldAnnounce, let spoken { announce(spoken) }
    }

    /// Typed in, nothing heard, cancelled, or a spoken task done listening: the capsule just leaves.
    package func hide() {
        hideTimer?.cancel()
        hideTimer = nil
        phase = .hidden
    }

    /// Nothing heard yet for a while: the waveform turns amber and nearly still.
    package func quiet(at now: Date = Date()) -> Bool {
        phase == .listening && kind == .input && !practice && said.isEmpty
            && now.timeIntervalSince(startedAt) >= Self.silenceHint
    }

    /// A short message tells the user what to check without exposing dictated text.
    package var caption: AppText? {
        switch phase {
        case .reviewing: AppText("校对中", "Checking")
        case .reviewFailed: AppText("校对未完成", "Review incomplete")
        case .polishFailed: AppText("润色未完成，已保留原文", "Polish incomplete. Kept original wording.")
        case .copied: AppText("已复制到剪贴板", "Copied to clipboard")
        case .pasteUnconfirmed: AppText("请检查是否已粘贴", "Check whether the text was pasted")
        case .unheard: AppText("没听到要做的事", "Didn't catch a task")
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
        case .deliveryFailed: L10n.text("未能写入或复制到剪贴板", "Couldn’t insert or copy to the clipboard")
        case .failed:
            switch kind {
            case .task: L10n.text("没能处理", "Couldn't handle it")
            case .input: L10n.text("没能识别，未写入", "Couldn't transcribe. Nothing was typed")
            }
        case .unheard, .pasteUnconfirmed, .reviewing, .reviewFailed, .polishFailed:
            caption?.text
        }
    }
}
