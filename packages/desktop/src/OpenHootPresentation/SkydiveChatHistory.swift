import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

/// A read-only transcript browser. Nothing in a saved row can start work.
@MainActor @Observable
package final class SkydiveChatHistory {
    package typealias Report = (records: [SkydiveChatRecord], unreadable: Int)
    package typealias Save = @Sendable (SkydiveChatRecord) throws -> Void
    package typealias Load = @Sendable () throws -> Report
    package typealias Delete = @Sendable (UUID) throws -> Void

    package private(set) var records: [SkydiveChatRecord] = [] {
        didSet { cases = Cases(records) }
    }
    package private(set) var cases = Cases([])

    /// A local index of sessions. Count each session at most once per tool,
    /// including recovered steps, independently of the recorded task outcome.
    package struct Cases {
        package enum Filter: Hashable {
            case all, incomplete
            case step(String)
        }
        package private(set) var incomplete = Set<UUID>()
        package private(set) var steps = [String: Set<UUID>]()

        init(_ records: [SkydiveChatRecord]) {
            for record in records {
                for row in record.entries {
                    if row.taskFailed { incomplete.insert(record.id) }
                    guard row.hasStepIssue else { continue }
                    steps[row.text, default: []].insert(record.id)
                }
            }
        }

        func includes(_ id: UUID, filter: Filter) -> Bool {
            switch filter {
            case .all: true
            case .incomplete: incomplete.contains(id)
            case .step(let name): steps[name]?.contains(id) == true
            }
        }
    }
    package private(set) var loading = false
    package private(set) var savingEnabled = true
    package private(set) var error: String?
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored private var storage: (save: Save, load: Load, delete: Delete)?
    @ObservationIgnored private var current:
        (
            id: UUID, start: Date, provider: SkydiveChatRecord.Provider, selection: SkydiveCodexSelection,
            chat: SkydiveLiveChat
        )?
    @ObservationIgnored private var unsaved = [SkydiveChatRecord]()
    private let queue = DispatchQueue(label: "OpenHoot.SkydiveChatHistory", qos: .utility)

    package init() {}

    package func connect(save: @escaping Save, load: @escaping Load, delete: @escaping Delete) {
        storage = (save, load, delete)
    }

    func loadPreferences(from defaults: UserDefaults) {
        self.defaults = defaults
        savingEnabled = defaults.object(forKey: AppPreferences.skydiveSaveChatsKey) as? Bool ?? true
    }

    package func setSavingEnabled(_ enabled: Bool) {
        savingEnabled = enabled
        defaults?.set(enabled, forKey: AppPreferences.skydiveSaveChatsKey)
        if !enabled {
            current?.chat.discardArchive()
            current = nil
        }
    }

    func begin(
        _ id: UUID, provider: SkydiveChatRecord.Provider, selection: SkydiveCodexSelection, chat: SkydiveLiveChat
    ) {
        guard savingEnabled, storage != nil else { return }
        current = (id, .now, provider, selection, chat)
        chat.startArchive()
    }

    func finish(chat: SkydiveLiveChat) {
        guard let current, let storage else { return }
        self.current = nil
        let rows = chat.finishArchive()
        guard !rows.isEmpty else { return }
        let record = SkydiveChatRecord(
            id: current.id, startedAt: current.start, endedAt: .now, provider: current.provider,
            model: current.selection.model,
            effort: current.selection.effort.rawValue, fast: current.selection.fast, entries: rows)
        queue.async { [weak self] in
            do {
                try storage.save(record)
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.unsaved.insert(record, at: 0)
                    self.records.insert(record, at: 0)
                    self.error = self.saveError
                }
            }
        }
    }

    /// Finish already queued local writes when the app quits.
    package func flush() { queue.sync {} }

    private var saveError: String {
        L10n.text("部分对话未能保存，退出应用后会丢失。", "Some chats could not be saved and will be lost when you quit.")
    }

    package func refresh() {
        guard let storage, !loading else { return }
        loading = true
        queue.async { [weak self] in
            let report = try? storage.load()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.loading = false
                guard let report else {
                    self.error = L10n.text("无法读取对话历史。", "Couldn’t load chat history.")
                    return
                }
                self.records = self.unsaved + report.records
                self.error = self.unsaved.isEmpty ? nil : self.saveError
                if report.unreadable > 0 {
                    let notice = L10n.text(
                        "有 \(report.unreadable) 条对话无法读取。", "Couldn’t read \(report.unreadable) saved chats.")
                    self.error = [self.error, notice].compactMap { $0 }.joined(separator: " ")
                }
            }
        }
    }

    package func delete(_ id: UUID) {
        guard let storage, records.contains(where: { $0.id == id }) else { return }
        if unsaved.contains(where: { $0.id == id }) {
            unsaved.removeAll { $0.id == id }
            records.removeAll { $0.id == id }
            if unsaved.isEmpty { error = nil }
            return
        }
        queue.async { [weak self] in
            do {
                try storage.delete(id)
                DispatchQueue.main.async { [weak self] in
                    self?.records.removeAll { $0.id == id }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.error = L10n.text("无法删除这条对话。", "Couldn’t delete this chat.")
                }
            }
        }
    }

    package func matching(_ query: String, filter: Cases.Filter = .all) -> [SkydiveChatRecord] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty || filter != .all else { return records }
        func matches(_ value: String?) -> Bool { value?.localizedStandardContains(term) == true }
        return records.filter { record in
            guard cases.includes(record.id, filter: filter) else { return false }
            return term.isEmpty || matches(record.provider?.rawValue) || matches(record.model) || matches(record.effort)
                || record.entries.contains {
                    matches($0.text) || matches($0.status) || matches($0.detail) || matches($0.diagnostic)
                        || matches($0.arguments) || matches($0.outputSummary)
                }
        }
    }

    package func entries(for record: SkydiveChatRecord) -> [SkydiveLiveChat.Entry] {
        record.entries.compactMap { row in
            guard row.kind != "decision", row.kind != "learning" else { return nil }
            let entry = SkydiveLiveChat.Entry(record: row)
            if entry.kind == .strategy && entry.activity?.stageLabel == nil { return nil }
            return entry
        }
    }
}
