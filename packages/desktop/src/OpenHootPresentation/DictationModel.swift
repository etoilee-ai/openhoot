import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

/// Only an ordinary delivery may update this value. Raw values are content-free diagnostic codes.
package enum DictationReviewStatus: String, Sendable {
    case unavailable, failed, unchanged, filtered, noEditor, stale, offered, copyOnly, applied, undone, uncertain
    case lowRisk, unscored, tooLong, astraUnchanged, astraInvalid, astraFailed, astraUnavailable, astraTimedOut
    case checking, interrupted, newRecording, astraDisconnected, astraRateLimited, astraRerouted, astraNotSignedIn
    case astraUnsupported, astraClient, previewing

    package var description: AppText {
        switch self {
        case .unavailable: AppText("未收到校对前的原文，请检查本地润色模型", "No draft to review. Check the local polish model.")
        case .failed: AppText("校对未完成，已保留原文", "Review didn’t finish. The transcript was kept.")
        case .unchanged: AppText("模型未改动原文", "The model made no changes.")
        case .lowRisk: AppText("第一遍识别出错风险较低，已跳过校对", "Low error risk on the first pass. Review skipped.")
        case .unscored: AppText("未获得识别置信度，未发送录音", "No confidence score. Audio stayed on this Mac.")
        case .tooLong: AppText("录音过长，未发送给 Astra", "The recording was too long to send to Astra.")
        case .checking: AppText("正在校对", "Review in progress")
        case .interrupted: AppText("校对已中断，已保留原文", "Review interrupted. Kept the original.")
        case .newRecording: AppText("开始了新录音，上一条校对已停止", "A new recording stopped this review.")
        case .astraDisconnected: AppText("Astra 连接中断", "The Astra connection was lost.")
        case .astraRateLimited: AppText("请求受限，请稍后重试", "Rate limit reached. Try again later.")
        case .astraRerouted: AppText("请求被转到其他模型，未采用结果", "The request was rerouted. Its result was discarded.")
        case .astraNotSignedIn: AppText("请重新登录 Codex", "Sign in to Codex again.")
        case .astraUnsupported:
            AppText("当前 Codex 无法使用 Astra 音频输入", "Astra audio input is unavailable in this Codex session.")
        case .astraClient: AppText("本机 Codex 客户端出错", "The local Codex client failed.")
        case .astraUnchanged: AppText("Astra 没有换词建议", "Astra suggested no changes.")
        case .astraInvalid: AppText("无法安全匹配校对内容，已保留原文", "Couldn’t verify the edits. Kept the original.")
        case .astraFailed: AppText("Astra 校对失败，已保留原文", "Astra review failed. Kept the original.")
        case .astraUnavailable:
            AppText("Astra 不可用，请检查本机 Codex 登录", "Astra unavailable. Check your local Codex sign-in.")
        case .astraTimedOut: AppText("Astra 校对超时，已保留原文", "Astra review timed out. Kept the original.")
        case .filtered: AppText("模型有改动，但没有符合条件的换词建议", "The model made edits, but none qualified as word replacements.")
        case .noEditor: AppText("未能确认写入的输入框", "Couldn’t verify the destination.")
        case .stale: AppText("输入框、光标或原文已变化，未替换", "The field, caret or text changed. Nothing was replaced.")
        case .offered: AppText("已显示换词建议", "Word suggestions were shown.")
        case .previewing: AppText("即将替换高亮用词", "Previewing word replacements.")
        case .copyOnly: AppText("已显示建议，此处仅支持复制修改稿", "Suggestions were shown. Only copying is available here.")
        case .applied: AppText("已替换用词", "Words were replaced.")
        case .undone: AppText("已撤销替换", "The replacement was undone.")
        case .uncertain: AppText("未能确认替换结果，请检查输入框", "Couldn’t confirm the replacement. Check the field.")
        }
    }
}

/// Only session metadata belongs here. Do not retain drafts, byte offsets,
/// editor identities, client error strings or the review request.
package struct DictationReviewDiagnostic: Identifiable, Equatable, Sendable {
    package let id: String
    package let date: Date
    package var status: DictationReviewStatus = .checking
    package var score: Double?
    package var englishTerm = false
    package var submitted = false
    package var returned: Int?
    package var shown = 0
    package var highlighted: Int?
    package var applied = 0

    package init(id: String, date: Date = Date()) {
        self.id = id
        self.date = date
    }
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
        /// The draft is in the editor. Keep the small finishing indicator while checking
        /// eligibility without blocking the next recording or claiming a review has started.
        case verifyingReview
        case reviewing, reviewed, reviewFailed, polishFailed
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

    /// Only a complete pre-polish transcript can be pasted early. Live drafts remain display-only.
    package func canReview(_ value: DictationTranscript, enabled: Bool, sensitive: Bool) -> Bool {
        enabled && !sensitive && owns(value) && value.polishing && !value.ended && !value.failed
            && value.unconfirmed.isEmpty && !value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Claim the one delivery before yielding to the clipboard or focused app.
    package func takeTextForInsertion(_ value: DictationTranscript, reviewing: Bool = false) -> String? {
        guard owns(value), value.ended || (reviewing && value.polishing && value.unconfirmed.isEmpty),
            !value.failed
        else { return nil }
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

    /// Only an ordinary insertion with a live review controller can bridge into a check.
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
        case .astraUnchanged: show(.reviewed)
        case .failed, .astraInvalid, .astraFailed, .astraUnavailable, .astraTimedOut, .astraDisconnected,
            .astraRateLimited, .astraRerouted, .astraNotSignedIn, .astraUnsupported, .astraClient:
            show(.reviewFailed)
        default:
            // The strip owns suggestions. Skipped, interrupted and stale checks simply leave.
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
        let shouldAnnounce =
            phase != result && [.pasteUnconfirmed, .reviewed, .reviewFailed, .polishFailed].contains(result)
        phase = result
        hideTimer?.cancel()
        hideTimer = Task { [weak self] in
            try? await Task.sleep(for: result == .reviewed ? .milliseconds(900) : .seconds(Self.resultDuration))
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
        case .reviewed: AppText("已校对", "Checked")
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
        case .unheard, .pasteUnconfirmed, .reviewing, .reviewed, .reviewFailed, .polishFailed: caption?.text
        }
    }
}
