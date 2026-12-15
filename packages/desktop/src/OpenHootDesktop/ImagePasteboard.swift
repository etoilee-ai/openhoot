import AppKit

/// Puts an image the user asked to copy on a pasteboard, ready to paste into a chat, a document or
/// an image editor.
package enum ImagePasteboard {
    /// Replaces the pasteboard's contents with the image as PNG, and as compressed TIFF for apps
    /// that only read the older format.
    @discardableResult
    package static func copy(_ image: NSBitmapImageRep, to pasteboard: NSPasteboard = .general)
        -> Bool
    {
        guard image.pixelsWide > 0, image.pixelsHigh > 0,
            let png = image.representation(using: .png, properties: [:])
        else { return false }
        pasteboard.clearContents()
        guard pasteboard.setData(png, forType: .png) else { return false }
        if let tiff = image.tiffRepresentation(using: .lzw, factor: 0) {
            pasteboard.setData(tiff, forType: .tiff)
        }
        return true
    }
}
