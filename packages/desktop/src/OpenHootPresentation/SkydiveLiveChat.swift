import Foundation
import Observation
import OpenHootInterface

/// Public Live Chat rows only. The archive never feeds the model.
@MainActor @Observable
package final class SkydiveLiveChat {
    /// Each row owns its rendering updates. A partial transcript changes one row, not the list.
    @MainActor @Observable
    package final class Entry: Identifiable {
        package enum Kind: String { case user, assistant, step, notice }
        package enum State: String {
            case running, completed, observed, noResult, notExecuted, dispatched, uncertain, failed, cancelled
        }
        package enum Activity: String { case observation, action, unknown }

        package let id: UUID
        package let kind: Kind
        package fileprivate(set) var text: String
        @ObservationIgnored fileprivate let start = ContinuousClock.now
        @ObservationIgnored fileprivate var finish: ContinuousClock.Instant?
        @ObservationIgnored var commandID: UUID?
        package fileprivate(set) var state: State {
            didSet { if oldValue == .running && state != .running { finish = .now } }
        }
        package fileprivate(set) var activity: Activity?
        package fileprivate(set) var status: String?
        package fileprivate(set) var diagnostic: String?
        package fileprivate(set) var taskFailed = false
        package fileprivate(set) var milliseconds: Int?

        fileprivate init(_ kind: Kind, text: String, state: State, id: UUID = UUID()) {
            self.id = id
            self.kind = kind
            self.text = text
            self.state = state
        }
    }

    package private(set) var entries: [Entry] = []
    // Keep row identities in insertion order even when the live viewport evicts
    // completed steps while an earlier step is still running.
    @ObservationIgnored private var archive: [Entry]?

    @ObservationIgnored private var archiveStart = ContinuousClock.now
    @ObservationIgnored package var commandID: UUID?

    func startArchive() {
        archiveStart = .now
        archive = []
    }

    func finishArchive() -> [SkydiveChatRecord.Row] {
        guard archive != nil else { return [] }
        cancel()
        defer { archive = nil }
        return archive?.map { $0.record(since: archiveStart) } ?? []
    }

    // The island follows this row even while later tool and response rows are appended.
    private var draft: Entry?
    var draftText: String? { draft?.text }
    @ObservationIgnored private var response: Entry?

    /// Bound the live viewport during long listening sessions. Never evict a pending operation.
    private func append(_ entry: Entry) {
        if entry.kind != .user { entry.commandID = commandID }
        entries.append(entry)
        archive?.append(entry)
        if entries.count > 200, let oldest = entries.firstIndex(where: { $0.state != .running }) {
            entries.remove(at: oldest)
        }
    }

    package func transcribing(_ text: String) {
        draft = update(draft, kind: .user, text: text, final: false)
    }

    package func recognized(_ text: String) {
        draft = update(draft, kind: .user, text: text, final: true)
    }

    /// A failed endpoint is display-only. Detach it from both streaming rows.
    package func speechMissed(_ notice: String) {
        if let draft {
            self.draft = nil
            draft.status = L10n.text("未确认，未执行", "Unconfirmed · Not executed")
            draft.state = .noResult
        } else {
            append(Entry(.assistant, text: notice, state: .noResult))
        }
    }

    package func responding(_ text: String) {
        response = update(response, kind: .assistant, text: text, final: false)
    }

    package func reply(_ text: String) {
        response = update(response, kind: .assistant, text: text, final: true)
    }

    /// Input and output streams are cumulative. Preserve row identity when the final text arrives.
    private func update(_ current: Entry?, kind: Entry.Kind, text: String, final: Bool) -> Entry? {
        if text.isEmpty {
            if let current {
                entries.removeAll { $0 === current }
                archive?.removeAll { $0 === current }
            }
            return nil
        }
        if let current {
            if current.text != text { current.text = text }
            if final { current.state = .completed }
            return final ? nil : current
        }
        let row = Entry(kind, text: text, state: final ? .completed : .running)
        append(row)
        return final ? nil : row
    }

    @discardableResult
    package func begin(_ name: String) -> UUID {
        let row = Entry(.step, text: name, state: .running)
        append(row)
        return row.id
    }

    package func end(_ id: UUID, status: String, failed: Bool = false, milliseconds: Int? = nil) {
        end(id, status: status, state: failed ? .failed : .completed, milliseconds: milliseconds)
    }

    /// A failed turn does not retroactively change a successful tool receipt.
    func markTaskFailed(at id: UUID) {
        entries.last(where: { $0.id == id })?.taskFailed = true
    }

    func confirmTyping(_ id: UUID) {
        guard let row = entries.last(where: { $0.id == id }), row.text == "desktop_type",
            row.state == .uncertain || row.state == .dispatched
        else { return }
        row.status = L10n.text("文字已核实", "Text verified")
        row.diagnostic = nil
        row.activity = .action
        row.state = .completed
    }

    func end(
        _ id: UUID, status: String, state: Entry.State, activity: Entry.Activity? = nil,
        diagnostic: String? = nil, milliseconds: Int?
    ) {
        guard let row = entries.last(where: { $0.id == id }), row.kind == .step, row.state == .running else { return }
        row.status = status
        row.milliseconds = milliseconds
        row.activity = activity
        row.diagnostic = diagnostic
        row.state = state
    }

    package func cancel(preservingDraft: Bool = false, notice: String? = nil) {
        if !preservingDraft { transcribing("") }
        response = nil
        for entry in entries where entry.state == .running && entry !== draft {
            entry.state = .cancelled
            entry.status =
                entry.kind == .assistant
                ? L10n.text("回复未完成", "Partial reply") : L10n.text("已中断", "Interrupted")
        }
        // The model may be between tools. Keep one explanation outside the
        // disclosure group, even when every visible step already has a receipt.
        if let notice { append(Entry(.notice, text: notice, state: .cancelled)) }
    }

    package func clear() {
        draft = nil
        response = nil
        entries.removeAll()
        commandID = nil
        archive = nil
    }
}

extension SkydiveLiveChat.Entry {
    fileprivate func record(since origin: ContinuousClock.Instant) -> SkydiveChatRecord.Row {
        .init(
            id: id, kind: kind.rawValue, text: text, detail: nil, state: state.rawValue,
            activity: activity?.rawValue, status: status, diagnostic: diagnostic, taskFailed: taskFailed,
            milliseconds: milliseconds, startOffsetMS: Int((start - origin) / .milliseconds(1)),
            endOffsetMS: Int(((finish ?? start) - origin) / .milliseconds(1)), commandID: commandID)
    }

    convenience init(record: SkydiveChatRecord.Row) {
        self.init(
            Kind(rawValue: record.kind) ?? .notice, text: record.text,
            state: State(rawValue: record.state) ?? .noResult, id: record.id)
        activity = record.activity.flatMap(Activity.init(rawValue:))
        status = record.status
        // Older local archives may also have a separate step description.
        let descriptions = [record.detail, record.diagnostic].compactMap { $0 }.filter { !$0.isEmpty }
        diagnostic = descriptions.isEmpty ? nil : descriptions.joined(separator: "\n")
        taskFailed = record.taskFailed
        milliseconds = record.milliseconds
        commandID = record.commandID
    }
}
