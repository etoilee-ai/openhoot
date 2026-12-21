import AppKit

/// Puts text the user asked to copy on a pasteboard, character for character.
package enum TextPasteboard {
    /// Replaces the pasteboard's contents with `text` as its only, plain-string item, so a paste never
    /// picks up an older rich-text copy. Empty text leaves the pasteboard alone. `concealed` text
    /// (said at a password field) carries the nspasteboard.org markers that keep it out of clipboard
    /// managers' history, and stays off Universal Clipboard.
    @discardableResult
    package static func copy(
        _ text: String, to pasteboard: NSPasteboard = .general, concealed: Bool = false
    ) -> Bool {
        guard !text.isEmpty else { return false }
        guard concealed else {
            pasteboard.clearContents()
            return pasteboard.setString(text, forType: .string)
        }
        guard let item = concealedItem(text) else { return false }
        _ = pasteboard.prepareForNewContents(with: .currentHostOnly)
        return pasteboard.writeObjects([item])
    }

    static func concealedItem(_ text: String) -> NSPasteboardItem? {
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string),
            item.setData(Data(), forType: concealedType),
            item.setData(Data(), forType: transientType)
        else { return nil }
        return item
    }

    package static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    /// nspasteboard.org: the content is a password or similar.
    package static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
}
