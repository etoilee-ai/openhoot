import Foundation

/// A verified column and a full window have separate budgets. Visible content
/// passes through unchanged, including messages that contain sensitive text.
enum VisibleBody {
    static let maxLines = 48
    static let maxBytes = 16_384
    static let windowBytes = 65_536

    /// Preserve the whole visible reading order, including the heading. Only the wire
    /// budget applies. Repeated labels in different columns can be useful evidence.
    static func window(_ rows: [String]) -> [String] {
        var result = [String]()
        var remaining = windowBytes
        for row in rows {
            for line in row.split(whereSeparator: \.isNewline) {
                let text = line.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty, text.utf8.count <= remaining else { continue }
                result.append(text)
                remaining -= text.utf8.count
            }
        }
        return result
    }

    static func nearest(_ texts: [(CGFloat, String)]) -> [String] {
        var result = [String]()
        var remaining = maxBytes
        for (_, text) in texts.sorted(by: { $0.0 > $1.0 }) {
            for line in text.split(whereSeparator: \.isNewline).reversed() {
                let value = line.trimmingCharacters(in: .whitespaces)
                guard !value.isEmpty, !result.contains(value) else { continue }
                let bytes = value.utf8.count
                guard bytes <= remaining else { continue }
                remaining -= bytes
                result.append(value)
                if result.count == maxLines || remaining == 0 { return result }
            }
        }
        return result
    }
}
