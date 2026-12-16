import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// A JPEG picture of one app window as the person sees it, for the agent to look at.
/// It shows only that window, never the rest of the screen,
/// and the App never saves it.
struct WindowPicture: Sendable {
    var jpeg: Data
    var width: Int
    var height: Int
    var windowID: CGWindowID = 0
    var frame: CGRect = .zero
}

struct WindowPictureFailure: LocalizedError, Sendable {
    var errorDescription: String?

    static var notAllowed: Self {
        let app =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "OpenHoot"
        return Self(
            errorDescription:
                "\(app) may not take pictures of windows: the person can turn it on in System Settings "
                + "→ Privacy & Security → Screen & System Audio Recording, then reopen \(app).")
    }
    static let windowNotFound = Self(
        errorDescription: "The window was not found to take its picture.")
    static let partHidden = Self(
        errorDescription: "That part is not in view in its window; scroll it into view first.")
}

/// Pictures need the Screen Recording permission; without it OpenHoot Computer Use reads text only.
enum WindowPictures {
    /// Enough to read a window's text, at a bounded cost to the agent.
    static let longestSide = 1_600
    static let liveSide = 1_024
    /// A spoken task's picture rides one core message, which holds 1 MiB with its base64.
    static let largestJPEG = 700_000

    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// The window of `pid` whose frame, in Accessibility's screen points, is `frame`; only the part
    /// at `part` (same coordinates) when given.
    static func take(
        pid: pid_t, frame: CGRect, title: String?, part: CGRect? = nil, requireUniqueMatch: Bool = false,
        liveSample: Bool = false
    ) async throws -> WindowPicture {
        guard allowed else { throw WindowPictureFailure.notAllowed }
        let content = try await SCShareableContent.excludingDesktopWindows(
            true, onScreenWindowsOnly: requireUniqueMatch)
        let windows = content.windows.filter {
            $0.owningApplication?.processID == pid && $0.windowLayer == 0
        }
        guard
            let index = closest(
                windows.map { (frame: $0.frame, title: $0.title) }, to: frame, title: title,
                requireUniqueMatch: requireUniqueMatch)
        else { throw WindowPictureFailure.windowNotFound }
        let window = windows[index]
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = max(1, Int((window.frame.width * scale).rounded()))
        configuration.height = max(1, Int((window.frame.height * scale).rounded()))
        if liveSample && part == nil {
            let sample = fitted(width: configuration.width, height: configuration.height, limit: liveSide)
            configuration.width = sample.width
            configuration.height = sample.height
        }
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        var image = try await SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: configuration)
        if let part {
            let pixels = CGSize(width: image.width, height: image.height)
            guard let rect = crop(part, window: window.frame, pixels: pixels),
                let cropped = image.cropping(to: rect)
            else { throw WindowPictureFailure.partHidden }
            image = cropped
        }
        try Task.checkCancellation()
        guard allowed else { throw WindowPictureFailure.notAllowed }
        var picture = try encode(image)
        picture.windowID = window.windowID
        picture.frame = window.frame
        return picture
    }

    /// The candidate whose frame is the window's, give or take a few points; a single one with the
    /// same title when no frame matches.
    static func closest(
        _ candidates: [(frame: CGRect, title: String?)], to frame: CGRect, title: String?,
        requireUniqueMatch: Bool = false
    )
        -> Int?
    {
        func distance(_ other: CGRect) -> CGFloat {
            abs(other.minX - frame.minX) + abs(other.minY - frame.minY)
                + abs(other.width - frame.width) + abs(other.height - frame.height)
        }
        let near = candidates.indices.filter { distance(candidates[$0].frame) <= 8 }
        // A spoken task has no window picker. Both the title and the frame must identify one window.
        if requireUniqueMatch {
            guard let title, !title.isEmpty else { return nil }
            let matches = near.filter { candidates[$0].title == title }
            return matches.count == 1 ? matches[0] : nil
        }
        if let title, let named = near.first(where: { candidates[$0].title == title }) {
            return named
        }
        if let best = near.min(by: {
            distance(candidates[$0].frame) < distance(candidates[$1].frame)
        }) {
            return best
        }
        let named = candidates.indices.filter { title != nil && candidates[$0].title == title }
        return named.count == 1 ? named[0] : nil
    }

    /// Where `part` lies in a picture of `window` that is `pixels` large; nil when none of it is in
    /// the window.
    static func crop(_ part: CGRect, window: CGRect, pixels: CGSize) -> CGRect? {
        let visible = part.intersection(window)
        guard !visible.isNull, visible.width >= 1, visible.height >= 1, window.width > 0,
            window.height > 0
        else { return nil }
        let x = pixels.width / window.width
        let y = pixels.height / window.height
        let rect = CGRect(
            x: (visible.minX - window.minX) * x, y: (visible.minY - window.minY) * y,
            width: visible.width * x, height: visible.height * y
        ).integral.intersection(CGRect(origin: .zero, size: pixels))
        return rect.isNull || rect.isEmpty ? nil : rect
    }

    /// The size a picture is sent at: as taken, or scaled down to `longestSide`.
    static func fitted(width: Int, height: Int, limit: Int = longestSide) -> (width: Int, height: Int) {
        let longest = max(width, height)
        guard longest > limit else { return (width, height) }
        let scale = Double(limit) / Double(longest)
        return (
            max(1, Int((Double(width) * scale).rounded())),
            max(1, Int((Double(height) * scale).rounded()))
        )
    }

    private static func encode(_ image: CGImage) throws -> WindowPicture {
        let size = fitted(width: image.width, height: image.height)
        guard
            let context = CGContext(
                data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else {
            throw WindowPictureFailure(errorDescription: "The window's picture could not be drawn.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        guard let scaled = context.makeImage() else {
            throw WindowPictureFailure(errorDescription: "The window's picture could not be drawn.")
        }
        for quality in [0.8, 0.6, 0.4] {
            let data = NSMutableData()
            guard
                let destination = CGImageDestinationCreateWithData(
                    data, UTType.jpeg.identifier as CFString, 1, nil)
            else { break }
            CGImageDestinationAddImage(
                destination, scaled,
                [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { break }
            if data.length <= largestJPEG {
                return WindowPicture(jpeg: data as Data, width: size.width, height: size.height)
            }
            if quality == 0.4 {
                throw WindowPictureFailure(
                    errorDescription: "The window's picture is too large to send.")
            }
        }
        throw WindowPictureFailure(errorDescription: "The window's picture could not be encoded.")
    }
}
