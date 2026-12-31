import OpenHootModelLibrary

struct StreamingText {
    let full: String
    let committed: String
    let tentative: String

    var displayed: String { committed + tentative }
    static let empty = Self(full: "", committed: "", tentative: "")

    /// Publish agreement between two actual decodes. A later correction before the
    /// published boundary can still carry new speech in its tentative suffix.
    func updatingWindow(with text: String) -> Self {
        let boundary = StreamingTextAlignment.boundary(of: committed, in: text)
        var agreed = text.startIndex
        for (previous, current) in zip(full, text) {
            guard previous == current else { break }
            text.formIndex(after: &agreed)
        }
        let end = max(boundary, agreed)
        return Self(full: text, committed: committed + text[boundary..<end], tentative: String(text[end...]))
    }
}
