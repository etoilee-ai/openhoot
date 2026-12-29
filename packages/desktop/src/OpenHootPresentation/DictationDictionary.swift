import Foundation
import Observation
import OpenHootContracts

/// Names, products and terms the person wants spelled their way, with what the speech model tends
/// to hear instead. It corrects dictated text on this Mac before the text is typed.
@MainActor
@Observable
package final class DictationDictionary {
    package struct Word: Codable, Equatable, Identifiable, Sendable {
        package let id: String
        package var word: String
        /// What the speech model writes in its place.
        package var heardAs: [String]
        /// Epoch milliseconds, like task times.
        package let added: Double

        package init(id: String = UUID().uuidString, word: String, heardAs: [String] = [], added: Double) {
            self.id = id
            self.word = word
            self.heardAs = heardAs
            self.added = added
        }

        /// As people write a short list in the script of its first form.
        package var heardText: String {
            heardAs.joined(separator: heardAs.first?.last.map(DictationDictionary.ideograph) == true ? "、" : ", ")
        }

        /// "openhoot" becomes "OpenHoot". A capitalised word such as Mail, or one in capitals such
        /// as IT, can also be an ordinary word, so its case is left alone.
        fileprivate var fixesCase: Bool {
            word.dropFirst().contains(where: \.isUppercase) && word.contains(where: \.isLowercase)
        }

        /// Whether dictated text can change because of this word. Without a heard form, most words
        /// are only counted.
        package var corrects: Bool { fixesCase || !heardAs.isEmpty }
    }

    package enum Added: Equatable, Sendable {
        case words([String])
        /// Everything was already listed; the id of the last match.
        case existing(String)
        case nothing
    }

    private struct Saved: Codable {
        var version = 1
        var words: [Word]
    }

    package private(set) var words: [Word]
    /// Words deleted since launch, newest last, for Undo.
    package private(set) var deleted: [Word] = []
    @ObservationIgnored private var replacements: [Replacement]
    @ObservationIgnored private let save: (Data) -> Void

    package init(words: [Word] = [], save: @escaping (Data) -> Void = { _ in }) {
        self.words = words
        self.save = save
        replacements = Self.replacements(words)
    }

    package static func decode(_ data: Data) throws -> [Word] {
        try JSONDecoder().decode(Saved.self, from: data).words
    }

    // MARK: Editing

    /// One line of the add field, or a pasted list with one word on each line.
    package func add(_ lines: String, heardAs: String = "", at: Date = Date()) -> Added {
        let heard = Self.list(heardAs)
        var fresh: [Word] = []
        var existing: Word?
        for line in lines.components(separatedBy: .newlines) {
            let word = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            if let match = (words + fresh).first(where: { Self.same($0.word, word) }) {
                existing = match
                continue
            }
            // A pasted list keeps its order when the newest come first.
            let added = at.timeIntervalSince1970 * 1000 - Double(fresh.count)
            fresh.append(Word(word: word, heardAs: heard.filter { $0 != word }, added: added))
        }
        guard !fresh.isEmpty else { return existing.map { .existing($0.id) } ?? .nothing }
        words += fresh
        changed()
        return .words(fresh.map(\.id))
    }

    /// The listed word that is written the same, ignoring case and full-width letters.
    package func match(_ word: String, except id: String? = nil) -> Word? {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.first { $0.id != id && Self.same($0.word, word) }
    }

    /// Change a word and what it is heard as. An empty or already listed name keeps the old one.
    package func rename(_ id: String, to word: String, heardAs: String) {
        guard let index = words.firstIndex(where: { $0.id == id }) else { return }
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        var revised = words[index]
        if !word.isEmpty, match(word, except: id) == nil { revised.word = word }
        revised.heardAs = Self.list(heardAs).filter { $0 != revised.word }
        guard revised != words[index] else { return }
        words[index] = revised
        changed()
    }

    package func remove(_ id: String) {
        guard let index = words.firstIndex(where: { $0.id == id }) else { return }
        deleted.append(words.remove(at: index))
        changed()
    }

    /// Restores the last deleted word; its id, or nil with nothing to restore.
    @discardableResult package func undoRemove() -> String? {
        guard let word = deleted.popLast() else { return nil }
        if let match = words.first(where: { Self.same($0.word, word.word) }) { return match.id }
        words.append(word)
        changed()
        return word.id
    }

    private func changed() {
        replacements = Self.replacements(words)
        guard let data = try? JSONEncoder().encode(Saved(words: words)) else { return }
        save(data)
    }

    /// Separated by commas or 、, as people write a short list in either language.
    package static func list(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    nonisolated private static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    }

    // MARK: Correcting

    private struct Replacement {
        let heard: String
        /// Nil keeps what stands there: a listed word that is already right.
        let word: String?
        let options: String.CompareOptions
    }

    /// The text with every heard form replaced. Longer forms win, a replacement is never itself
    /// corrected again, and neither is a listed word that contains a heard form.
    package func correct(_ text: String) -> String {
        guard !text.isEmpty, !replacements.isEmpty else { return text }
        var result = ""
        var start = text.startIndex
        var copied = start
        while start < text.endIndex {
            var match: (range: Range<String.Index>, word: String?)?
            for item in replacements {
                guard let range = Self.find(item.heard, in: text, from: start, options: item.options) else { continue }
                // Replacements are ordered longest first, so an equal start keeps the longer form.
                if let current = match, current.range.lowerBound <= range.lowerBound { continue }
                match = (range, item.word)
            }
            guard let match else { break }
            start = match.range.upperBound
            guard let word = match.word else { continue }
            Self.append(text[copied..<match.range.lowerBound], to: &result)
            Self.append(word[...], to: &result)
            copied = start
        }
        Self.append(text[copied...], to: &result)
        return result
    }

    /// Dictated text has one space where Chinese meets Latin letters or digits, and none between
    /// Chinese characters. A replacement in the other script keeps it that way.
    private static func append(_ next: Substring, to text: inout String) {
        guard let first = next.first(where: { $0 != " " }), let last = text.last(where: { $0 != " " }) else {
            text += next
            return
        }
        let gap = text.last == " " || next.first == " "
        if !gap, (spaced(last) && ideograph(first)) || (ideograph(last) && spaced(first)) {
            text += " "
        } else if gap, ideograph(last), ideograph(first) {
            while text.last == " " { text.removeLast() }
            text += next.drop { $0 == " " }
            return
        }
        text += next
    }

    nonisolated private static func ideograph(_ character: Character) -> Bool {
        character.isLetter && character.unicodeScalars.contains(where: OpenHootInputTally.ideographic)
    }

    /// How many of these texts contain the word, for the Heard column.
    nonisolated package static func uses(_ word: String, in texts: [String]) -> Int {
        texts.reduce(0) { $0 + (find(word, in: $1, from: $1.startIndex, options: .caseInsensitive) == nil ? 0 : 1) }
    }

    /// `uses` for each word, by id. A cancelled task gets what was counted so far.
    nonisolated package static func uses(of words: [Word], in texts: [String]) -> [String: Int] {
        var found: [String: Int] = [:]
        for word in words where !Task.isCancelled { found[word.id] = uses(word.word, in: texts) }
        return found
    }

    private static func replacements(_ words: [Word]) -> [Replacement] {
        var list: [Replacement] = []
        for word in words {
            list += word.heardAs.map { Replacement(heard: $0, word: word.word, options: .caseInsensitive) }
            list.append(
                Replacement(
                    heard: word.word, word: word.fixesCase ? word.word : nil, options: .caseInsensitive))
        }
        // Of two equally long ones, a word that is only kept comes last.
        return list.map { (item: $0, length: $0.heard.count) }
            .sorted { ($0.length, $0.item.word == nil ? 0 : 1) > ($1.length, $1.item.word == nil ? 0 : 1) }
            .map(\.item)
    }

    /// A whole-word match, except beside Chinese, Japanese and Korean, which put no spaces between words.
    nonisolated private static func find(
        _ word: String, in text: String, from start: String.Index, options: String.CompareOptions
    ) -> Range<String.Index>? {
        var start = start
        // Searching a Swift string takes about ten times as long, which a long text would show.
        let searched = text as NSString
        while start < text.endIndex,
            let range = Range(
                searched.range(of: word, options: options, range: NSRange(start..<text.endIndex, in: text)), in: text)
        {
            let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            if !joins(before, word.first) && !joins(word.last, after) { return range }
            start = text.index(after: range.lowerBound)
        }
        return nil
    }

    nonisolated private static func joins(_ a: Character?, _ b: Character?) -> Bool {
        guard let a, let b else { return false }
        return spaced(a) && spaced(b)
    }

    /// Letters and digits of scripts that separate words with spaces.
    nonisolated private static func spaced(_ character: Character) -> Bool {
        (character.isLetter || character.isNumber)
            && !character.unicodeScalars.contains(where: OpenHootInputTally.ideographic)
    }
}

extension DictationTranscript.AstraReview {
    /// Proofreading hears the sound without knowing the dictionary, so its edits are spelled by it
    /// too, and one that only undoes a dictionary word is dropped.
    @MainActor package func corrected(by correct: (String) -> String) -> Self {
        guard failure == nil, !releasedByLuna, !edits.isEmpty else { return self }
        let edits = edits.map { Edit(original: $0.original, replacement: correct($0.replacement)) }
        return Self(edits: edits.filter { $0.original != $0.replacement }, returnedCount: returnedCount)
    }
}
