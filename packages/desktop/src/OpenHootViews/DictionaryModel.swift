import Foundation
import Observation
import OpenHootDesktop
import OpenHootInterface

@MainActor @Observable
final class DictionaryModel {
    typealias Entry = ProofreadingDictionary.Entry
    typealias Source = ProofreadingDictionary.Source
    static let undoLifetime = Duration.seconds(5)
    static let landingLifetime = Duration.milliseconds(950)

    let dictionary: ProofreadingDictionary
    let usage = DictionaryUsage()
    enum Column { case heard, added }
    struct Order: Hashable {
        let column: Column
        let descending: Bool
    }
    private(set) var order = Order(column: .heard, descending: true)
    var query = ""
    private(set) var composing = false
    var draftEnabled = true
    private(set) var filter: Source?
    private(set) var editing: Entry?
    private(set) var issue: AppText?
    private(set) var removed: Entry?
    private(set) var draft = ""
    private(set) var landed: String?
    @ObservationIgnored private var landingTimer: Task<Void, Never>?

    init(dictionary: ProofreadingDictionary) {
        self.dictionary = dictionary
    }

    private var proposed: Entry {
        var entry = editing ?? Entry(term: draft, enabled: true)
        entry.term = draft
        entry.enabled = draftEnabled
        return entry
    }

    var canAdd: Bool {
        guard dictionary.loadError == nil, let value = try? proposed.validated() else { return false }
        let key = value.key
        return value != editing && !dictionary.entries.contains { $0.id != value.id && $0.key == key }
    }

    func reload() {
        dictionary.reload()
        guard dictionary.loadError == nil else { return }
        clear()
        removed = nil
    }

    func sort(by next: Column) {
        landingTimer?.cancel()
        landed = nil
        order = Order(column: next, descending: order.column != next || !order.descending)
    }

    func rows(counts: [UUID: Int]) -> [Entry] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return dictionary.entries.filter { entry in
            (filter == nil || entry.source == filter)
                && (text.isEmpty || entry.term.localizedStandardContains(text)
                    || entry.alias.localizedStandardContains(text))
        }.sorted { lhs, rhs in
            if order.column == .heard {
                let a = counts[lhs.id, default: 0]
                let b = counts[rhs.id, default: 0]
                if a != b { return order.descending ? a > b : a < b }
            }
            // Break usage ties by recency. Undated entries keep their relative file order.
            guard let a = lhs.addedAt, let b = rhs.addedAt else { return lhs.addedAt != nil }
            return order.column == .heard || order.descending ? a > b : a < b
        }
    }

    func add() {
        clear()
        composing = true
    }

    func type(_ text: String) {
        draft = text
        issue = nil
    }

    func clear() {
        editing = nil
        composing = false
        draftEnabled = true
        type("")
    }

    func edit(_ key: String) {
        guard dictionary.loadError == nil,
            let entry = dictionary.entries.first(where: { $0.id.uuidString == key })
        else { return }
        editing = entry
        composing = true
        draftEnabled = entry.enabled
        type(entry.term)
    }

    func selectSource(_ source: Source?) {
        guard filter != source else { return }
        filter = source
        if let editing, let source, editing.source != source { clear() }
    }

    private func reveal(_ entry: Entry) {
        query = ""
        if let filter, filter != entry.source { selectSource(nil) }
        let key = entry.id.uuidString
        landed = key
        landingTimer?.cancel()
        landingTimer = Task { [weak self] in
            do { try await Task.sleep(for: Self.landingLifetime) } catch { return }
            guard let self, self.landed == key else { return }
            self.landed = nil
        }
    }

    /// Return on an existing spelling takes the user to that term without changing its settings.
    func submit() {
        guard dictionary.loadError == nil, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        do {
            let entry = try proposed.validated()
            let key = entry.key
            if editing == nil, let found = dictionary.entries.first(where: { $0.key == key }) {
                clear()
                return reveal(found)
            }
            try dictionary.save(entry)
            if removed?.key == key { removed = nil }
            clear()
            reveal(entry)
        } catch { issue = AppText(error: error) }
    }

    func remove(_ key: String) {
        guard let entry = dictionary.entries.first(where: { $0.id.uuidString == key }) else { return }
        do {
            try dictionary.remove(entry.id)
            if editing?.id == entry.id { clear() }
            removed = entry
            issue = nil
        } catch { issue = AppText(error: error) }
    }

    func dismissUndo() { removed = nil }

    func undo() {
        guard let removed else { return }
        do {
            try dictionary.save(removed)
            self.removed = nil
            issue = nil
            reveal(removed)
        } catch { issue = AppText(error: error) }
    }
}
