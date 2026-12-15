struct StreamingText {
    let full: String
    let committed: String
    let tentative: String

    var displayed: String { committed + tentative }
    static let empty = Self(full: "", committed: "", tentative: "")

    /// Publish agreement between two actual decodes. A later correction before the
    /// published boundary can still carry new speech in its tentative suffix.
    func updatingWindow(with text: String) -> Self {
        let boundary = Self.boundary(of: committed, in: text)
        var agreed = text.startIndex
        for (previous, current) in zip(full, text) {
            guard previous == current else { break }
            text.formIndex(after: &agreed)
        }
        let end = max(boundary, agreed)
        return Self(full: text, committed: committed + text[boundary..<end], tentative: String(text[end...]))
    }

    /// Find the closest prefix of the new hypothesis to the text already published.
    /// Strip exact agreement first. A prefix longer than twice the unmatched length
    /// costs more edits than deleting the entire unmatched part.
    private static func boundary(of committed: String, in text: String) -> String.Index {
        var start = text.startIndex
        var old = committed.startIndex
        while start < text.endIndex, old < committed.endIndex, text[start] == committed[old] {
            text.formIndex(after: &start)
            committed.formIndex(after: &old)
        }
        if old == committed.endIndex || start == text.endIndex { return start }
        let source = committed[old...]
        let count = source.count
        let candidates = Array(text[start...].prefix(2 * count))
        var costs = Array(0...candidates.count)
        for (i, character) in source.enumerated() {
            var diagonal = costs[0]
            costs[0] = i + 1
            for (j, candidate) in candidates.enumerated() {
                let above = costs[j + 1]
                costs[j + 1] = min(above + 1, costs[j] + 1, diagonal + (character == candidate ? 0 : 1))
                diagonal = above
            }
        }
        let best = costs.indices.min { (costs[$0], abs($0 - count)) < (costs[$1], abs($1 - count)) } ?? 0
        return text.index(start, offsetBy: best)
    }
}
