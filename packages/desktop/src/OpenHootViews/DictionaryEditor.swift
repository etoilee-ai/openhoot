import Foundation
import Observation
import OpenHootPresentation

/// What the Dictionary page is doing with the words: adding, choosing, renaming, ordering, searching.
@MainActor
@Observable
final class DictionaryEditor {
    enum Order: CaseIterable { case word, heard, added }

    /// Said beside the add button.
    enum Message: Hashable {
        case added(Int)
        case existing
    }

    struct Row: Identifiable, Equatable {
        let word: DictationDictionary.Word
        /// History texts that contain it; nil until counted.
        let uses: Int?
        /// Of the word that most texts contain, 0 to 1.
        let share: Double
        var id: String { word.id }
    }

    let dictionary: DictationDictionary
    /// History texts that contain each word, by id; nil until counted.
    var uses: [String: Int]?
    private(set) var order = Order.added
    private(set) var ascending = false
    var selection: String?
    /// Searching closes the line for a new word.
    var query = "" {
        didSet { if !query.isEmpty { adding = false } }
    }

    private(set) var adding = false
    private(set) var draft = ""
    var heardDraft = ""
    private(set) var message: Message?

    private(set) var renaming: String?
    var name = ""
    var heardName = ""

    init(_ dictionary: DictationDictionary) { self.dictionary = dictionary }

    // MARK: Rows

    var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The words that match the search, by their spelling or by what is heard instead.
    var rows: [Row] {
        let most = uses?.values.max() ?? 0
        let query = search
        return sorted.filter { word in
            query.isEmpty || !Self.matches(query, in: word.word).isEmpty
                || word.heardAs.contains { !Self.matches(query, in: $0).isEmpty }
        }
        .map { word in
            let uses = uses?[word.id]
            return Row(word: word, uses: uses, share: most > 0 ? Double(uses ?? 0) / Double(most) : 0)
        }
    }

    private var sorted: [DictationDictionary.Word] {
        // Whatever the order, the newer of two equal words comes first.
        let words = dictionary.words.sorted { $0.added > $1.added }
        switch order {
        case .added: return ascending ? words.reversed() : words
        case .heard:
            let uses = uses ?? [:]
            return sort(words) { (uses[$0.id] ?? 0) - (uses[$1.id] ?? 0) }
        case .word:
            let keys = Dictionary(uniqueKeysWithValues: words.map { ($0.id, Self.spelling($0.word)) })
            return sort(words) { (keys[$0.id] ?? "").compare(keys[$1.id] ?? "", options: .numeric).rawValue }
        }
    }

    /// `difference` is negative when the first word comes before the second.
    private func sort(
        _ words: [DictationDictionary.Word],
        difference: (DictationDictionary.Word, DictationDictionary.Word) -> Int
    ) -> [DictationDictionary.Word] {
        words.enumerated().sorted { a, b in
            let value = difference(a.element, b.element)
            return value == 0 ? a.offset < b.offset : ascending ? value < 0 : value > 0
        }
        .map(\.element)
    }

    /// Chinese is ordered by its pinyin, among the other words.
    static func spelling(_ word: String) -> String {
        (word.applyingTransform(.toLatin, reverse: false) ?? word)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func matches(_ query: String, in text: String) -> [Range<String.Index>] {
        guard !query.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var start = text.startIndex
        while start < text.endIndex,
            let range = text.range(
                of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                range: start..<text.endIndex),
            !range.isEmpty
        {
            ranges.append(range)
            start = range.upperBound
        }
        return ranges
    }

    /// Another click on the same column turns its order round.
    func sort(by order: Order) {
        ascending = self.order == order ? !ascending : order == .word
        self.order = order
    }

    /// The chosen word while the list shows it. Renaming can take it out of the search.
    var chosen: String? { selection.flatMap { id in rows.contains { $0.id == id } ? id : nil } }

    // MARK: Adding

    /// The line for a new word is always there while the dictionary is empty.
    var addsWords: Bool { (adding || dictionary.words.isEmpty) && search.isEmpty }

    /// Most words are only corrected through what is heard instead.
    var needsHeardAs: Bool {
        let word = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !word.isEmpty && !DictationDictionary.Word(word: word, added: 0).corrects
    }

    func openAdding() {
        adding = true
        query = ""
        message = nil
    }

    func closeAdding() {
        adding = false
        draft = ""
        heardDraft = ""
        message = nil
    }

    /// The first word leaves the line open for the next. Text with line breaks is a pasted list,
    /// which is added at once.
    func type(_ text: String) {
        message = nil
        draft = text
        adding = true
        if text.contains(where: \.isNewline) { add(text) }
    }

    func add() { add(draft, heardAs: heardDraft) }

    func addSearched() { add(search) }

    private func add(_ text: String, heardAs: String = "") {
        switch dictionary.add(text, heardAs: heardAs) {
        case .words(let ids):
            selection = ids.first
            order = .added
            ascending = false
            query = ""
            draft = ""
            heardDraft = ""
            message = ids.count > 1 ? .added(ids.count) : nil
        case .existing(let id):
            selection = id
            message = .existing
        case .nothing: draft = ""
        }
    }

    func clearMessage() { message = nil }

    // MARK: Changing

    func rename(_ id: String) {
        guard let word = dictionary.words.first(where: { $0.id == id }) else { return }
        saveName()
        selection = id
        name = word.word
        heardName = word.heardText
        renaming = id
    }

    /// A name that is already listed keeps the old one and shows the other word.
    func saveName() {
        guard let id = renaming else { return }
        renaming = nil
        let other = dictionary.match(name, except: id)
        dictionary.rename(id, to: name, heardAs: heardName)
        if let other { selection = other.id }
    }

    func cancelName() { renaming = nil }

    func choose(_ id: String) {
        if renaming != id { saveName() }
        selection = id
    }

    func remove(_ id: String) {
        if renaming == id { renaming = nil }
        dictionary.remove(id)
        if selection == id { selection = nil }
        if dictionary.words.isEmpty { query = "" }
    }

    func undoRemove() {
        guard let id = dictionary.undoRemove() else { return }
        selection = id
        if !rows.contains(where: { $0.id == id }) { query = "" }
    }

    /// The row above or below the chosen one; without a choice, the first.
    func move(_ step: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == selection }.map { min(max($0 + step, 0), rows.count - 1) } ?? 0
        selection = rows[index].id
    }
}
