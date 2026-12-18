import Foundation
import ImageIO
import OpenHootContracts

/// A transport-only representation of two already authorized control frames.
/// Local frame comparisons and coordinate bindings keep their original PNGs.
struct SkydiveMotionImages: Sendable {
    private struct Frame: Sendable {
        let text: String
        let url: String

        init?(_ message: [String: Any]) {
            guard message.count == 2, message["role"] as? String == "user",
                let parts = message["content"] as? [[String: String]], parts.count == 2,
                parts[0].count == 2, parts[0]["type"] == "input_text", let text = parts[0]["text"],
                parts[1].count == 2, parts[1]["type"] == "input_image", let url = parts[1]["image_url"]
            else { return nil }
            self.text = text
            self.url = url
        }

        func message(_ image: String) -> [String: any Sendable] {
            [
                "role": "user",
                "content": [["type": "input_text", "text": text], ["type": "input_image", "image_url": image]],
            ]
        }

        func compressed(previous: Bool) throws -> String? {
            try Task.checkCancellation()
            let prefix = "data:image/png;base64,"
            let limit = SkydiveRequest.screenshotChunkBytes
            guard url.hasPrefix(prefix), url.utf8.count <= prefix.utf8.count + (limit + 2) / 3 * 4,
                let png = Data(base64Encoded: String(url.dropFirst(prefix.count))), png.count <= limit,
                let source = CGImageSourceCreateWithData(png as CFData, nil),
                CGImageSourceGetType(source) as String? == "public.png", CGImageSourceGetCount(source) == 1,
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...1280).contains(width),
                let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...1280).contains(height)
            else { throw SkydiveCodexIssue.isolation }
            let shrink = previous && max(width, height) > 384
            let image: CGImage?
            if shrink {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 384,
                ]
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            } else {
                image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            }
            try Task.checkCancellation()
            guard let image, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
                throw SkydiveCodexIssue.isolation
            }
            let output = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)
            else { return nil }
            let quality = previous ? 0.80 : 0.90
            CGImageDestinationAddImage(
                writer, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(writer), output.length > 0 else { return nil }
            if !shrink && output.length >= png.count { return url }
            guard output.length <= limit else { return nil }
            return "data:image/jpeg;base64," + (output as Data).base64EncodedString()
        }
    }

    private let before: Frame
    private let current: Frame

    init?(_ input: Any?) {
        guard let messages = input as? [[String: Any]], messages.count == 2,
            let before = Frame(messages[0]), let current = Frame(messages[1])
        else { return nil }
        self.before = before
        self.current = current
    }

    @concurrent func messages() async throws -> [[String: any Sendable]] {
        // Never substitute the older view for an invalid current frame.
        if let latest = try current.compressed(previous: false), let old = try? before.compressed(previous: true) {
            return [before.message(old), current.message(latest)]
        }
        try Task.checkCancellation()
        return [current.message(current.url)]
    }
}
