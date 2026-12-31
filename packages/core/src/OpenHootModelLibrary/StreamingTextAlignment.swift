package enum StreamingTextAlignment {
    /// Find the closest prefix of the new hypothesis to the text already published.
    /// Strip exact agreement first. A prefix longer than twice the unmatched length
    /// costs more edits than deleting the entire unmatched part.
    package static func boundary(
        of committed: String, in text: String, maximumRevision: Int? = nil
    ) -> String.Index {
        var start = text.startIndex
        var old = committed.startIndex
        while start < text.endIndex, old < committed.endIndex, text[start] == committed[old] {
            text.formIndex(after: &start)
            committed.formIndex(after: &old)
        }
        if old == committed.endIndex || start == text.endIndex { return start }
        let source = committed[old...]
        let count = source.count
        // A live editor can defer a large rewrite to the final transcript.
        if let maximumRevision, count > maximumRevision { return text.endIndex }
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
