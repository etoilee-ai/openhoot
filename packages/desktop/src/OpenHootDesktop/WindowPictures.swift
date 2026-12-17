import AppKit
import ApplicationServices
import Carbon.HIToolbox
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
    var signal: WindowSignal?
    var windowID: CGWindowID = 0
    var frame: CGRect = .zero
}

struct WindowPictureFailure: LocalizedError, Sendable {
    var errorDescription: String?
    var mayRetrySelection: Bool = false
    /// Local retry constraint only. Never include it in the error text or log.
    var selectionWindow: CGWindowID?

    static var notAllowed: Self {
        let app =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "OpenHoot"
        return Self(
            errorDescription:
                "\(app) may not take pictures of windows: the person can turn it on in System Settings "
                + "→ Privacy & Security → Screen & System Audio Recording, then reopen \(app).")
    }
    static let windowNotFound = Self(
        errorDescription: "The window was not found to take its picture.", mayRetrySelection: true)
    static func windowTransition(_ selectionWindow: CGWindowID?) -> Self {
        Self(
            errorDescription: "The focused window is still changing.", mayRetrySelection: true,
            selectionWindow: selectionWindow)
    }
    static let unverifiedWindow = Self(errorDescription: "The selected window could not be verified.")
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

    /// ScreenCaptureKit can supply only the page title. Chrome Accessibility
    /// also reports memory usage, the browser, and sometimes the profile.
    /// Use the final browser marker so a page containing it stays intact.
    private static func chromeTitle(_ title: String) -> (page: String, context: Substring?) {
        guard let marker = title.range(of: " - Google Chrome", options: .backwards) else { return (title, nil) }
        let context = title[marker.upperBound...]
        if !context.isEmpty && context != " (Incognito)" {
            guard context.hasPrefix(" - ") else { return (title, nil) }
            let profile = context.dropFirst(3)
            guard (1...96).contains(profile.count), !profile.contains(" - "),
                profile.first?.isWhitespace == false, profile.last?.isWhitespace == false,
                profile.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            else { return (title, nil) }
        }
        let page = String(title[..<marker.lowerBound])
        let memory = #" - (?:High memory usage|Memory usage) - [0-9]+(?:[.,][0-9]+)? [KMGT]B\z"#
        guard let badge = page.range(of: memory, options: .regularExpression) else { return (page, context) }
        return (String(page[..<badge.lowerBound]), context)
    }

    static func chromePage(_ title: String) -> String {
        chromeTitle(title).page
    }

    static func sameTitle(_ lhs: String?, _ rhs: String?, in app: RunningApp) -> Bool {
        if lhs == rhs { return true }
        guard app.bundleID == "com.google.Chrome", let lhs, let rhs else { return false }
        // An AX-to-AX check may tolerate a changing memory badge, but must
        // retain the profile and private browsing context of the original view.
        let left = chromeTitle(lhs)
        let right = chromeTitle(rhs)
        return !left.page.isEmpty && left.page == right.page && left.context == right.context
    }

    /// Never carry this local identity into a model request or diagnostic.
    struct ChromeWindow: Equatable, Sendable {
        let tab: VoiceBrowserWindow
        let frame: CGRect
        private let page: String
        private let context: Substring?

        init?(app: RunningApp, id: CGWindowID?, title: String?, frame: CGRect, document: String?) {
            guard app.bundleID == "com.google.Chrome", let id, id != 0, !frame.isEmpty,
                let title, let document, !document.isEmpty
            else { return nil }
            let parsed = WindowPictures.chromeTitle(title)
            guard !parsed.page.isEmpty else { return nil }
            self.tab = VoiceBrowserWindow(pid: app.pid, id: id, document: document)
            self.frame = frame
            self.page = parsed.page
            self.context = parsed.context
        }
    }

    /// Resolve the AX focus in front-to-back order. This identifies the window
    /// for capture and focus checks. Gestures still hit-test every covering row.
    static func frontWindow(of pid: pid_t, focusedFrame: CGRect? = nil) -> CGWindowID? {
        guard
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return frontWindow(in: windows, pid: pid, focusedFrame: focusedFrame)
    }

    static func frontWindow(in windows: [[String: Any]], pid: pid_t, focusedFrame: CGRect?) -> CGWindowID? {
        frontWindow(in: windows, pid: pid, focusedFrame: focusedFrame, confirmsFocus: hasFocus)
    }

    /// AX owns keyboard focus. A browser can put its own popups above
    /// the document, including across a screen or toolbar boundary.
    private static func hasFocus(_ pid: pid_t, _ frame: CGRect) -> Bool {
        guard AXIsProcessTrusted(), NSRunningApplication(processIdentifier: pid)?.isActive == true else { return false }
        let app = AXUIElementCreateApplication(pid)
        let timeout: Float = 0.025
        var value: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(app, timeout) == .success,
            AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return false }
        let window = value as! AXUIElement
        let names = [kAXPositionAttribute, kAXSizeAttribute]
        var attributes: CFArray?
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXUIElementSetMessagingTimeout(window, timeout) == .success,
            AXUIElementCopyMultipleAttributeValues(window, names as CFArray, [], &attributes) == .success,
            let fields = attributes as? [AnyObject], fields.count == 2,
            fields.allSatisfy({ CFGetTypeID($0) == AXValueGetTypeID() }),
            AXValueGetValue(fields[0] as! AXValue, .cgPoint, &origin),
            AXValueGetValue(fields[1] as! AXValue, .cgSize, &size)
        else { return false }
        return CGRect(origin: origin, size: size) == frame
    }

    /// Resolve a content ID for gestures and tab tracking, not for typing.
    /// A preceding surface is relevant at its hit points only. The gesture
    /// executor gets the original, unfiltered rows for that check.
    static func frontWindow(
        in windows: [[String: Any]], pid: pid_t, focusedFrame: CGRect?,
        confirmsFocus: (pid_t, CGRect) -> Bool
    ) -> CGWindowID? {
        var needsFocus = false
        var candidate: CGWindowID?
        for row in windows
        where (row[kCGWindowOwnerPID as String] as? pid_t) == pid
            && (row[kCGWindowLayer as String] as? Int) == 0
        {
            guard let id = row[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID else { return nil }
            guard let focusedFrame else { return id }
            if row[kCGWindowAlpha as String] as? Double == 0 || row[kCGWindowIsOnscreen as String] as? Bool == false {
                continue
            }
            guard let raw = row[kCGWindowBounds as String] as? [String: Any],
                let frame = CGRect(dictionaryRepresentation: raw as CFDictionary)
            else { return nil }
            if frame.isEmpty { continue }
            if frame == focusedFrame {
                if !needsFocus { return id }
                guard candidate == nil else { return nil }
                candidate = id
            } else if !focusedFrame.contains(frame) || frame.width == focusedFrame.width
                || frame.height == focusedFrame.height
            {
                needsFocus = true
            }
        }
        guard let focusedFrame, let candidate, confirmsFocus(pid, focusedFrame) else { return nil }
        return candidate
    }

    /// The capture caller already read the AX frame. Only ambiguous CG ordering
    /// (such as a detached toolbar) needs another AX lookup in frontWindow.
    static func verifyContent(_ window: SCWindow, pid: pid_t, frame: CGRect) async throws {
        guard allowed else { throw WindowPictureFailure.notAllowed }
        guard window.owningApplication?.processID == pid, window.isOnScreen, window.windowLayer == 0,
            window.windowID != kCGNullWindowID, AXIsProcessTrusted(), !IsSecureEventInputEnabled()
        else { throw WindowPictureFailure.unverifiedWindow }
        guard let current = frontWindow(of: pid, focusedFrame: frame) else {
            VoiceDiagnostics.record("window_front_unresolved")
            throw WindowPictureFailure.windowTransition(window.windowID)
        }
        try verifyCapture(
            window: current, frame: window.frame, focusedFrame: frame,
            focused: await RunningApps.isFrontmost(pid), expected: window.windowID)
    }

    /// A missing row or a moving frame can be sampled again after a fresh AX
    /// check. A different window at the same position is never a substitute.
    static func verifyCapture(
        window: CGWindowID, frame: CGRect, focusedFrame: CGRect, focused: Bool,
        expected: CGWindowID? = nil
    ) throws {
        guard window != kCGNullWindowID, expected == nil || expected == window else {
            VoiceDiagnostics.record("window_front_replaced")
            throw WindowPictureFailure.unverifiedWindow
        }
        guard frame == focusedFrame, focused else {
            VoiceDiagnostics.record(frame == focusedFrame ? "window_front_unresolved" : "window_frame_moving")
            throw WindowPictureFailure.windowTransition(frame == focusedFrame ? window : nil)
        }
    }

    /// The window of `pid` whose frame, in Accessibility's screen points, is `frame`; only the part
    /// at `part` (same coordinates) when given.
    static func take(
        pid: pid_t, frame: CGRect, title: String?, part: CGRect? = nil, requireUniqueMatch: Bool = false,
        liveSample: Bool = false, expectedWindow: CGWindowID? = nil
    ) async throws -> WindowPicture {
        let capture = try await selectWindow(
            pid: pid, frame: frame, title: title, requireUniqueMatch: requireUniqueMatch)
        let window = capture.window
        if let expectedWindow {
            try verifyCapture(
                window: window.windowID, frame: window.frame, focusedFrame: frame,
                focused: hasFocus(pid, frame), expected: expectedWindow)
        }
        let configuration = SCStreamConfiguration()
        let filter = capture.filter(configuration)
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = max(1, Int((window.frame.width * scale).rounded()))
        configuration.height = max(1, Int((window.frame.height * scale).rounded()))
        // Match the video sampler's color space and scale at capture. A second
        // resample of a Retina still can look like movement on a stationary surface.
        if part == nil && (liveSample || requireUniqueMatch) {
            configuration.colorSpaceName = CGColorSpace.sRGB
            let sample = fitted(
                width: configuration.width, height: configuration.height,
                limit: liveSample ? liveSide : longestSide)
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
        if requireUniqueMatch {
            try await verifyContent(window, pid: pid, frame: frame)
        }
        var picture = try encode(image)
        picture.windowID = window.windowID
        picture.frame = window.frame
        return picture
    }

    /// Screenshot and video must refer to the same pixels as input. macOS
    /// can composite Chrome's detached full-screen toolbar into screenshots
    /// of the content window, squeezing the page and adding black padding.
    /// Keep the allow-list at one window even for a display-relative crop.
    struct Capture {
        let window: SCWindow
        let display: SCDisplay?

        static func sourceRect(window: CGRect, on display: CGRect) -> CGRect {
            window.offsetBy(dx: -display.minX, dy: -display.minY)
        }

        func filter(_ options: SCStreamConfiguration) -> SCContentFilter {
            guard let display else { return SCContentFilter(desktopIndependentWindow: window) }
            let filter = SCContentFilter(display: display, including: [window])
            filter.includeMenuBar = false
            options.includeChildWindows = false
            options.ignoreShadowsDisplay = true
            options.sourceRect = Self.sourceRect(window: window.frame, on: display.frame)
            return filter
        }
    }

    static func selectWindow(
        pid: pid_t, frame: CGRect, title: String?, requireUniqueMatch: Bool
    ) async throws -> Capture {
        guard allowed else { throw WindowPictureFailure.notAllowed }
        let front: CGWindowID?
        if requireUniqueMatch {
            // The caller already read the AX frame. Pin its CG identity now and confirm
            // focus after enumeration, without a second synchronous AX round trip here.
            guard let id = frontWindow(of: pid, focusedFrame: frame) else {
                throw WindowPictureFailure.windowTransition(nil)
            }
            front = id
        } else {
            front = nil
        }
        let content = try await SCShareableContent.excludingDesktopWindows(
            true, onScreenWindowsOnly: requireUniqueMatch)
        try Task.checkCancellation()
        let windows = content.windows.filter {
            $0.owningApplication?.processID == pid && $0.windowLayer == 0
        }
        if let front {
            // SC titles can lag AX during navigation, and enumerated order is not z-order.
            let index = try captureIndex(
                windows.map { ($0.windowID, $0.owningApplication?.processID, $0.frame, $0.isOnScreen) },
                pid: pid, frame: frame, front: front)
            let window = windows[index]
            try await verifyContent(window, pid: pid, frame: frame)
            let chrome = window.owningApplication?.bundleIdentifier == "com.google.Chrome"
            let display = chrome ? content.displays.first { $0.frame.contains(window.frame) } : nil
            return Capture(window: window, display: display)
        }
        let index = try resolve(
            windows.map { (frame: $0.frame, title: $0.title) }, to: frame, title: title,
            requireUniqueMatch: false, chrome: false)
        return Capture(window: windows[index], display: nil)
    }

    /// Only the original CG ID can resolve stacked windows with identical frames.
    /// A missing SC row can be retried against that same ID, never a sibling.
    static func captureIndex(
        _ candidates: [(id: CGWindowID, pid: pid_t?, frame: CGRect, visible: Bool)],
        pid: pid_t, frame: CGRect, front: CGWindowID
    ) throws -> Int {
        guard front != kCGNullWindowID, pid > 0, !frame.isEmpty else { throw WindowPictureFailure.unverifiedWindow }
        let matches = candidates.indices.filter { candidates[$0].id == front }
        guard let index = matches.first else {
            VoiceDiagnostics.record("window_capture_missing")
            throw WindowPictureFailure.windowTransition(front)
        }
        let match = candidates[index]
        guard matches.count == 1, match.pid == pid, match.visible else { throw WindowPictureFailure.unverifiedWindow }
        guard match.frame == frame else {
            VoiceDiagnostics.record("window_frame_moving")
            throw WindowPictureFailure.windowTransition(nil)
        }
        return index
    }

    /// The candidate whose frame is the window's, give or take a few points; a single one with the
    /// same title when no frame matches.
    static func closest(
        _ candidates: [(frame: CGRect, title: String?)], to frame: CGRect, title: String?,
        requireUniqueMatch: Bool = false, chrome: Bool = false
    )
        -> Int?
    {
        try? resolve(candidates, to: frame, title: title, requireUniqueMatch: requireUniqueMatch, chrome: chrome)
    }

    static func resolve(
        _ candidates: [(frame: CGRect, title: String?)], to frame: CGRect, title: String?,
        requireUniqueMatch: Bool, chrome: Bool
    ) throws -> Int {
        func distance(_ other: CGRect) -> CGFloat {
            abs(other.minX - frame.minX) + abs(other.minY - frame.minY)
                + abs(other.width - frame.width) + abs(other.height - frame.height)
        }
        let near = candidates.indices.filter { distance(candidates[$0].frame) <= 8 }
        // For callers with no window IDs. Foreground capture uses captureIndex instead.
        if requireUniqueMatch {
            guard let title, !title.isEmpty else {
                VoiceDiagnostics.record("window_title_missing")
                throw WindowPictureFailure.unverifiedWindow
            }
            guard !near.isEmpty else {
                VoiceDiagnostics.record("window_frame_mismatch")
                throw WindowPictureFailure.windowNotFound
            }
            let page = chrome ? chromePage(title) : title
            let matches = near.filter {
                candidates[$0].title == title || (!page.isEmpty && candidates[$0].title == page)
            }
            guard matches.count == 1 else {
                VoiceDiagnostics.record(matches.isEmpty ? "window_title_mismatch" : "window_match_ambiguous")
                if matches.isEmpty && near.count == 1 { throw WindowPictureFailure.windowNotFound }
                throw WindowPictureFailure.unverifiedWindow
            }
            return matches[0]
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
        guard named.count == 1 else { throw WindowPictureFailure.unverifiedWindow }
        return named[0]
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

    static func encode(_ image: CGImage, motion: Bool = false) throws -> WindowPicture {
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
        for quality in motion ? [0.59, 0.43] : [0.8, 0.6, 0.4] {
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
                return WindowPicture(
                    jpeg: data as Data, width: size.width, height: size.height, signal: WindowSignal(scaled))
            }
            if quality == 0.4 {
                throw WindowPictureFailure(
                    errorDescription: "The window's picture is too large to send.")
            }
        }
        throw WindowPictureFailure(errorDescription: "The window's picture could not be encoded.")
    }
}
