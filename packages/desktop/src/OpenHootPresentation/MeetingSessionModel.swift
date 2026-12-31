import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

extension MeetingSource {
    package var label: String {
        switch self {
        case .microphone: L10n.text("你", "You")
        case .system: L10n.text("对方", "Them")
        case .participant(let name): name
        }
    }
}

extension MeetingTurn {
    var labeledText: String { "\(source.label): \(text)" }
}

/// Keep the on-disk schema independent of window and capture state.
package struct MeetingNote: Codable, Identifiable, Equatable, Sendable {
    package var id = UUID()
    package var title = ""
    package var thoughts = ""
    package var startedAt = Date()
    package var duration: TimeInterval = 0
    package var turns: [MeetingTurn] = []
    package var interrupted = false
    package var summary: String?
    package var summaryEdited: Bool?

    package init() {}

    package var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let first = turns.first(where: \.isFinal) { return String(first.text.prefix(64)) }
        return L10n.text("新笔记", "New note")
    }

    package var transcript: String {
        turns.map(\.labeledText).joined(separator: "\n\n")
    }

    fileprivate var isEmpty: Bool {
        func blank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }
        return blank(title) && blank(thoughts) && blank(summary ?? "") && turns.allSatisfy { blank($0.text) }
    }
}

package enum MeetingTab: CaseIterable { case thoughts, transcript, summary }
package enum MeetingPhase { case starting, recording, stopping, ended, blocked }

/// The desktop owns devices and the authenticated helper connection. No meeting frame goes
/// through the untagged dictation channel.
@MainActor
package protocol MeetingInput: AnyObject {
    var meetingAgent: ExecutorsSnapshot.ID? { get }
    func reserveMeeting() -> AppText?
    func sendMeeting(_ message: AppMessage)
    func openMeetingAudio(_ session: MeetingSessionModel)
    func closeMeetingAudio(deliverTail: Bool)
    func releaseMeeting()
}

@MainActor @Observable
package final class MeetingSessionModel {
    package let summaries: MeetingSummaries
    private(set) var titleRevision = 0
    package let noteID: UUID
    package private(set) var note: MeetingNote
    package private(set) var hasSavedCopy: Bool
    package var tab: MeetingTab = .transcript
    package private(set) var phase: MeetingPhase = .ended
    package private(set) var level = 0.0
    package var isLive: Bool { phase == .recording || phase == .starting || phase == .stopping }
    package var hasLiveRecording: Bool { isLive && started }
    package var title: String {
        get { note.title }
        set {
            titleRevision += 1
            note.title = newValue
            scheduleSave()
        }
    }
    package var thoughts: String {
        get { note.thoughts }
        set {
            note.thoughts = newValue
            scheduleSave()
        }
    }
    package var summary: String {
        get { note.summary ?? "" }
        set {
            guard !isLive, summaries.pending(note.id) == nil, newValue != summary else { return }
            note.summary = newValue
            note.summaryEdited = true
            scheduleSave()
        }
    }

    // Merge into the current note, never the snapshot passed to the agent. Publish
    // generated changes only after saving so even a hidden editor can fail safely.
    func apply(_ result: MeetingGenerationResult, titleRevision: Int) -> Bool {
        var updated = note
        if let title = result.title, self.titleRevision == titleRevision { updated.title = title }
        if let summary = result.summary {
            updated.summary = summary
            updated.summaryEdited = nil
        }
        do {
            try save(updated)
            hasSavedCopy = true
            autosave?.cancel()
            note = updated
            dirty = false
            saveFailed = false
            return true
        } catch {
            saveFailed = dirty
            return false
        }
    }

    package var problem: String? {
        if saveFailed {
            return L10n.text("无法保存笔记。请检查本机存储空间和权限。", "Cannot save the note. Check disk space and permissions.")
        }
        if savedCopyChanged {
            return L10n.text(
                "笔记已更改或无法读取，未发送文字。请重新打开笔记。", "The note changed or can’t be read. No text was sent. Reopen the note.")
        }
        return failure?.text
    }

    package private(set) var savedCopyChanged = false
    private var dirty = false
    private var saveFailed = false
    private var failure: AppText?
    @ObservationIgnored private unowned let input: any MeetingInput
    @ObservationIgnored package var validateSavedCopy: () -> Bool = { false }
    @ObservationIgnored package var removeCheckpoint: (() throws -> Void)?
    @ObservationIgnored private let save: (MeetingNote) throws -> Void
    @ObservationIgnored package private(set) var activity = MeetingActivity()
    @ObservationIgnored package var onRecordingStop: (() -> Void)?
    @ObservationIgnored package var onRecordingStart: (() -> Void)?
    @ObservationIgnored package var onFinish: (() -> Void)?
    @ObservationIgnored private var autosave: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    private var request: UUID?
    private var disclosedAgent: ExecutorsSnapshot.ID?
    private var audioOpen = false
    private var started = false
    private var stoppedRecording = false
    private var finishingRecording = false

    package init(
        note: MeetingNote, input: any MeetingInput, summaries: MeetingSummaries? = nil,
        hasSavedCopy: Bool = false, save: @escaping (MeetingNote) throws -> Void
    ) {
        self.summaries = summaries ?? MeetingSummaries(input: input)
        noteID = note.id
        self.note = note
        self.hasSavedCopy = hasSavedCopy
        self.input = input
        self.save = save
    }

    package func begin(disclosing agent: ExecutorsSnapshot.ID?) {
        guard !isLive, !summaries.deleted.contains(note.id) else { return }
        disclosedAgent = agent == summaries.agent ? agent : nil
        failure = input.reserveMeeting()
        guard failure == nil else {
            phase = .blocked
            return
        }
        summaries.beginRecording(disclosing: disclosedAgent)
        phase = .starting
        let id = UUID()
        request = id
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, request == id else { return }
            audioFailed(AppText("本地转写服务没有响应。", "The local transcription service did not respond."))
        }
        input.sendMeeting(.meetingStart(id: id))
    }

    package func retry() {
        guard phase == .blocked else { return }
        begin(disclosing: disclosedAgent)
    }

    package func receive(_ update: MeetingUpdate) {
        guard request == update.id else { return }
        if !update.ended, phase == .starting, !audioOpen {
            deadline?.cancel()
            audioOpen = true
            input.openMeetingAudio(self)
        }
        if !update.ended || !update.turns.isEmpty {
            let drafts = note.turns.lastIndex(where: \.isFinal).map { $0 + 1 } ?? 0
            activity.received(update.turns, replacing: note.turns[drafts...])
            note.turns.removeSubrange(drafts...)
            note.turns.append(contentsOf: update.turns)
            if update.turns.contains(where: \.isFinal) { scheduleSave() }
        }
        if update.ended { finish(update.problem?.appText) }
    }

    package func audioReady(at date: Date = Date()) {
        guard phase == .starting else { return }
        started = true
        note.startedAt = date
        phase = .recording
        onRecordingStart?()
        dirty = true
        flush()
    }

    package func audio(_ data: Data, level: Double) {
        guard let request, audioOpen else { return }
        // Stop or a capture failure may drain the first packet before audioReady.
        // Count it for the final save and interruption flag without changing phase.
        if !started && !data.isEmpty { started = true }
        activity.received(data)
        self.level = level
        input.sendMeeting(.meetingAudio(id: request, pcm: data))
    }

    package func audioFailed(_ message: AppText) {
        guard isLive else { return }
        failure = message
        stop()
    }

    package func stop() {
        guard let request, phase != .stopping else { return }
        checkpointTime()
        stoppedRecording = phase == .recording
        phase = .stopping
        if stoppedRecording { onRecordingStop?() }
        // A synchronous tail callback must still be tagged and accepted before meeting.stop.
        if audioOpen {
            input.closeMeetingAudio(deliverTail: true)
            audioOpen = false
        }
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled else { return }
            self?.finish(AppText("转写收尾超时，最后一句可能不完整。", "Transcription timed out. The last words may be missing."))
        }
        input.sendMeeting(.meetingStop(id: request))
    }

    package func disconnected() {
        guard isLive else { return }
        finish(AppText("本地转写服务已断开。", "The local transcription service disconnected."))
    }

    private func finish(_ problem: AppText?) {
        checkpointTime()
        request = nil
        deadline?.cancel()
        if audioOpen { input.closeMeetingAudio(deliverTail: false) }
        audioOpen = false
        failure = failure ?? problem
        if phase == .recording { onRecordingStop?() }
        phase = !started && failure != nil ? .blocked : .ended
        if failure == nil { note.turns.removeAll { !$0.isFinal } }
        note.interrupted = failure != nil && started
        finishingRecording = phase == .ended
        if finishingRecording || !note.turns.isEmpty { dirty = true }
        input.releaseMeeting()
        let saved = flush()
        summaries.endRecording(self, successful: saved && hasSavedCopy && stoppedRecording && failure == nil)
        onFinish?()
    }

    private func checkpointTime() {
        if phase == .recording { note.duration = max(0, Date().timeIntervalSince(note.startedAt)) }
    }

    package func elapsed(at date: Date) -> String {
        let seconds = Int(max(0, phase == .recording ? date.timeIntervalSince(note.startedAt) : note.duration))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    package func discardEdits() {
        autosave?.cancel()
        dirty = false
    }

    private func scheduleSave() {
        guard !summaries.deleted.contains(note.id) else { return }
        dirty = true
        autosave?.cancel()
        autosave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    // Dirty notes check the editor's version under the file lock in save().
    // A clean editor can still be stale when a replacement confirmation arrives.
    func prepareForGeneration() -> Bool {
        if dirty { return flush() }
        savedCopyChanged = !validateSavedCopy()
        return !savedCopyChanged
    }

    @discardableResult
    package func flush() -> Bool {
        autosave?.cancel()
        checkpointTime()
        guard dirty, !summaries.deleted.contains(note.id) else { return true }
        var copy = note
        if isLive { copy.interrupted = started }
        do {
            // Only the final flush can retire a new recording's checkpoint. Retry on failure,
            // rechecking the text in case the user added something before trying again.
            if finishingRecording, let removeCheckpoint, copy.isEmpty {
                try removeCheckpoint()
                hasSavedCopy = false
                if !copy.interrupted { summaries.discard(noteID) }
            } else {
                try save(copy)
                hasSavedCopy = true
            }
            finishingRecording = false
            savedCopyChanged = false
            dirty = false
            saveFailed = false
        } catch { saveFailed = true }
        return !saveFailed
    }
}
