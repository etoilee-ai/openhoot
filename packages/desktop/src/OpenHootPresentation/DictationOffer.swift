import Foundation

/// Polish, the dictionary or both changed so much that the capsule offers a look at it once the
/// text is in the field. A few changes are not worth interrupting for.
package struct DictationOffer: Equatable, Sendable {
    package static let fewestLetters = 30
    package static let fewestChanges = 6

    package let changes: DictationChanges
    package let spoken: String

    /// Quick to answer, before the text is typed and the comparison is done.
    package static func possible(spoken: String, typed: String) -> Bool {
        spoken != typed
            && spoken.lazy.filter { $0.isLetter || $0.isNumber }.prefix(fewestLetters).count == fewestLetters
    }

    /// Nil when too little changed. Long texts take a while to compare.
    package init?(spoken: String, typed: String) {
        guard Self.possible(spoken: spoken, typed: typed) else { return nil }
        let changes = DictationChanges(spoken: spoken, text: typed)
        guard changes.count >= Self.fewestChanges || changes.rewritten else { return nil }
        self.changes = changes
        self.spoken = spoken
    }
}
