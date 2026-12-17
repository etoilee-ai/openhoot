import AppKit
import CoreMedia
import CoreVideo
import OpenHootConnectorContracts
import ScreenCaptureKit
import Synchronization

/// A visual area, never a click target. Coordinates are relative to the full
/// window, from the top left. Only a new inspection may change the area.
struct SteeringRegion: Sendable, Equatable {
    let columns: Range<Int>
    let rows: Range<Int>

    /// Convert the AX control's visible interior to the window signal. A focus ring on
    /// the border or unrelated animation elsewhere does not prove an AX press worked.
    init?(control: CGRect, in frame: CGRect) {
        guard !frame.isEmpty, !frame.isInfinite, frame.width.isFinite, frame.height.isFinite,
            !control.isEmpty, !control.isInfinite
        else { return nil }
        let visible = frame.intersection(control)
        guard !visible.isEmpty else { return nil }
        let inner = visible.insetBy(dx: min(4, visible.width / 8), dy: min(4, visible.height / 8))
        func range(_ start: CGFloat, _ end: CGFloat, _ extent: CGFloat, _ size: Int) -> Range<Int> {
            let lower = (start / extent * CGFloat(size)).rounded(.down)
            let upper = (end / extent * CGFloat(size)).rounded(.up)
            return max(0, Int(lower))..<min(size, Int(upper))
        }
        columns = range(inner.minX - frame.minX, inner.maxX - frame.minX, frame.width, WindowSignal.width)
        rows = range(inner.minY - frame.minY, inner.maxY - frame.minY, frame.height, WindowSignal.height)
        guard !columns.isEmpty, !rows.isEmpty else { return nil }
    }

    init(_ value: String) throws {
        let fields = value.split(separator: ",", omittingEmptySubsequences: false)
        let edges = fields.compactMap { part -> Int? in
            let number = part.trimmingCharacters(in: .whitespaces)
            guard (1...4).contains(number.utf8.count), number.utf8.allSatisfy({ (48...57).contains($0) })
            else { return nil }
            return Int(number)
        }
        guard fields.count == 4, edges.count == 4, edges[2] <= 1000, edges[3] <= 1000,
            edges[2] - edges[0] >= 80, edges[3] - edges[1] >= 80
        else { throw LocalToolError("Identify the entire interactive area as left,top,right,bottom in 0...1000.") }
        columns = (edges[0] * WindowSignal.width / 1000)..<((edges[2] * WindowSignal.width + 999) / 1000)
        rows = (edges[1] * WindowSignal.height / 1000)..<((edges[3] * WindowSignal.height + 999) / 1000)
    }
}

/// Compare downsampled colors, independent of JPEG quality, display scale and window size.
/// A few isolated pixels such as a blinking caret are insufficient to advance the scene.
struct WindowSignal: Sendable {
    static let width = 128
    static let height = 72
    private let pixels: [UInt8]

    init?(_ image: CGImage) {
        var bytes = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: Self.width, height: Self.height, bitsPerComponent: 8,
                    bytesPerRow: Self.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
            return true
        }
        guard drawn else { return nil }
        pixels = bytes
    }

    /// Ignore the outer bars when detecting an as-yet empty page.
    /// This delays a blank receipt briefly, never authorizes a user action.
    var hasInteriorContent: Bool {
        let start = Self.width * (Self.height / 5) * 4
        var count = 0
        for i in stride(from: start, to: pixels.count - start, by: 4) {
            if distance(i, from: self, at: start) > 45 { count += 1 }
            if count >= 32 { return true }
        }
        return false
    }

    private func distance(_ i: Int, from prior: Self, at j: Int) -> Int {
        abs(Int(pixels[i]) - Int(prior.pixels[j]))
            + abs(Int(pixels[i + 1]) - Int(prior.pixels[j + 1]))
            + abs(Int(pixels[i + 2]) - Int(prior.pixels[j + 2]))
    }

    /// Detect a solid local change such as a popup in a large window. Sliding
    /// bands avoid losing a small dialog which straddles two tile boundaries.
    func hasChangedPanel(from prior: Self) -> Bool {
        var columns = Array(repeating: 0, count: Self.width)
        for y in 0..<Self.height {
            var band = 0
            for x in 0..<Self.width {
                let i = (y * Self.width + x) * 4
                if distance(i, from: prior, at: i) > 60 { columns[x] += 1 }
                if y >= 8 {
                    let above = i - 8 * Self.width * 4
                    if distance(above, from: prior, at: above) > 60 { columns[x] -= 1 }
                }
                band += columns[x]
                if x >= 12 { band -= columns[x - 12] }
                if band >= 64 { return true }
            }
        }
        return false
    }

    /// A drawn stroke should have a visible local effect without replacing the page.
    func stableCanvas(comparedTo prior: Self) -> Bool {
        var changed = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            if distance(i, from: prior, at: i) > 45 { changed += 1 }
        }
        return (1..<(Self.width * Self.height / 16)).contains(changed)
    }

    func differs(from prior: Self, in region: SteeringRegion? = nil) -> Bool {
        let columns = region?.columns ?? 0..<Self.width
        let rows = region?.rows ?? 0..<Self.height
        var count = 0
        for row in rows {
            for column in columns {
                let i = (row * Self.width + column) * 4
                if distance(i, from: prior, at: i) > 45 { count += 1 }
                if count >= 7 { return true }
            }
        }
        return false
    }

    /// A page-wide transition invalidates even a locally unchanged surface.
    func invalidates(_ prior: Self, in region: SteeringRegion?) -> Bool {
        if differs(from: prior, in: region) { return true }
        guard region != nil else { return false }
        var count = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            if distance(i, from: prior, at: i) > 45 { count += 1 }
            if count >= Self.width * Self.height / 3 { return true }
        }
        return false
    }
}

/// Bound latency on an unchanged view or continuously animated surface.
/// Only an actual post-input sample can be used for the next decision.
struct FrameStability {
    private var lastChange: Duration?

    /// A compositor can publish a duplicate immediately after input and then
    /// go silent. Do not treat that early sample as proof the action had no effect.
    func requiresStill(lastSample: Duration) -> Bool {
        lastChange == nil && lastSample < .milliseconds(95)
    }

    mutating func observe(at elapsed: Duration, changed: Bool) -> Bool {
        if changed { lastChange = elapsed }
        if elapsed >= .milliseconds(420) { return true }
        guard let lastChange else { return elapsed >= .milliseconds(225) }
        return elapsed >= .milliseconds(95) && elapsed - lastChange >= .milliseconds(64)
    }
}

/// A short, window-only video burst for one authorized operation. ScreenCaptureKit
/// owns its buffers. Keep only the latest complete frame and never record audio.
final class WindowMotion: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    /// The callback queue may deliver a previously displayed frame after the
    /// event was posted. Compare WindowServer's display time on the same clock.
    struct Post: Sendable {
        let at: ContinuousClock.Instant
        let ticks: UInt64

        init(at: ContinuousClock.Instant = .now, ticks: UInt64 = mach_absolute_time()) {
            self.at = at
            self.ticks = ticks
        }

        func accepts(displayed: UInt64?, received: ContinuousClock.Instant) -> Bool {
            guard let displayed else { return false }
            return displayed > ticks && received > at
        }
    }

    struct Frame: Sendable {
        let at: ContinuousClock.Instant
        let displayed: UInt64?
        let image: CGImage
        let signal: WindowSignal
    }

    struct Observation {
        let picture: WindowPicture
        let changed: Bool
        let samples: Int
    }

    private struct State {
        var failed = false
        var heartbeat: ContinuousClock.Instant?
        var frame: Frame?
        var count = 0
    }

    private let state = Mutex(State())

    var isLive: Bool {
        state.withLock {
            guard !$0.failed, $0.frame != nil, let heartbeat = $0.heartbeat else { return false }
            return heartbeat.duration(to: .now) < .milliseconds(400)
        }
    }

    /// The model may still be deciding. Read the newest signal without retaining a frame queue.
    var currentSignal: (at: ContinuousClock.Instant, signal: WindowSignal)? {
        state.withLock {
            guard !$0.failed, let frame = $0.frame else { return nil }
            return (frame.at, frame.signal)
        }
    }

    func beginObservation() {
        let frames = state.withLock { state in
            let n = state.count
            state.count = 0
            return n
        }
        VoiceDiagnostics.record("video_frames", count: frames)
    }

    func discard() {
        state.withLock {
            $0.failed = true
            $0.frame = nil
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        state.withLock { $0.failed = true }
    }

    func stream(
        _ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {
        let at = ContinuousClock.now
        guard type == .screen, buffer.isValid,
            let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let status = info.first?[.status] as? Int
        else { return }
        if status == SCFrameStatus.idle.rawValue {
            state.withLock { $0.heartbeat = at }
            return
        }
        guard status == SCFrameStatus.complete.rawValue else {
            if status == SCFrameStatus.blank.rawValue || status == SCFrameStatus.suspended.rawValue { discard() }
            return
        }
        guard let pixels = buffer.imageBuffer,
            CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
            CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess
        else { return }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let row = CVPixelBufferGetBytesPerRow(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        guard let base = CVPixelBufferGetBaseAddress(pixels),
            let provider = CGDataProvider(data: Data(bytes: base, count: height * row) as CFData),
            let image = CGImage(
                width: CVPixelBufferGetWidth(pixels), height: height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.union(
                    CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
            let signal = WindowSignal(image)
        else { return }
        let displayed = (info.first?[.displayTime] as? NSNumber)?.uint64Value
        state.withLock {
            guard !$0.failed else { return }
            $0.heartbeat = at
            $0.frame = Frame(at: at, displayed: displayed, image: image, signal: signal)
            $0.count += 1
        }
    }

    private func latest() throws -> Frame? {
        let value = state.withLock { $0 }
        guard !value.failed else { throw DesktopView.stale }
        return value.frame
    }

    func start(_ view: DesktopView) async throws -> SCStream {
        let capture = try await WindowPictures.selectWindow(
            pid: view.app.pid, frame: view.frame, title: view.title, requireUniqueMatch: true)
        let window = capture.window
        guard view.window == window.windowID, window.frame == view.frame else { throw DesktopView.stale }
        return try await start(capture, limit: 896)
    }

    private func start(_ capture: WindowPictures.Capture, limit: Int) async throws -> SCStream {
        let options = SCStreamConfiguration()
        let window = capture.window
        let filter = capture.filter(options)
        let scale = CGFloat(filter.pointPixelScale)
        let size = WindowPictures.fitted(
            width: Int((window.frame.width * scale).rounded()), height: Int((window.frame.height * scale).rounded()),
            limit: limit)
        options.width = size.width
        options.height = size.height
        options.colorSpaceName = CGColorSpace.sRGB
        options.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        options.queueDepth = 3
        options.pixelFormat = kCVPixelFormatType_32BGRA
        options.showsCursor = false
        options.ignoreShadowsSingleWindow = true
        options.capturesAudio = false
        let stream = SCStream(
            filter: filter, configuration: options, delegate: self)
        try stream.addStreamOutput(
            self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "OpenHoot.WindowMotion", qos: .userInitiated))
        try Task.checkCancellation()
        try await stream.startCapture()
        return stream
    }

    /// A short burst after ordinary input avoids returning a transition frame.
    /// The caller checks the foreground app, window and secure field again.
    func feedback(
        app: RunningApp, frame: CGRect, title: String?, liveSample: Bool, check: LocalAccessCheck
    ) async throws -> WindowPicture {
        let capture = try await WindowPictures.selectWindow(
            pid: app.pid, frame: frame, title: title, requireUniqueMatch: true)
        let window = capture.window
        // Chrome already passed this check in selectWindow. Keep the same
        // window binding on both sides of the stream for every application.
        let chrome = window.owningApplication?.bundleIdentifier == "com.google.Chrome"
        if !chrome {
            guard window.frame == frame, WindowPictures.frontWindow(of: app.pid, focusedFrame: frame) == window.windowID
            else { throw DesktopView.stale }
        }
        let started = ContinuousClock.now
        let stream = try await start(capture, limit: liveSample ? WindowPictures.liveSide : WindowPictures.longestSide)
        let image: CGImage
        do {
            image = try await stableImage(waitForContent: liveSample, region: nil, check: check)
        } catch {
            try? await stream.stopCapture()
            throw error
        }
        try await stream.stopCapture()
        try check()
        if chrome {
            try await WindowPictures.verifyContent(window, pid: app.pid, frame: frame)
        } else if WindowPictures.frontWindow(of: app.pid, focusedFrame: frame) != window.windowID {
            throw DesktopView.stale
        }
        var picture = try WindowPictures.encode(image)
        picture.windowID = window.windowID
        picture.frame = window.frame
        VoiceDiagnostics.record(
            "feedback_frame", since: started, count: state.withLock { $0.count }, bytes: picture.jpeg.count)
        return picture
    }

    private func stableImage(waitForContent: Bool, region: SteeringRegion?, check: LocalAccessCheck) async throws
        -> CGImage
    {
        var last: Frame?
        var stillSince = ContinuousClock.now
        let deadline = stillSince + .milliseconds(waitForContent ? 880 : 410)
        repeat {
            try check()
            if let frame = try latest(), frame.at != last?.at {
                if last.map({ frame.signal.differs(from: $0.signal, in: region) }) ?? true { stillSince = .now }
                last = frame
            }
            if let last, stillSince.duration(to: .now) >= .milliseconds(65),
                !waitForContent || last.signal.hasInteriorContent
            {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        } while .now < deadline
        guard let last else { throw DesktopView.stale }
        return last.image
    }

    func waitForFrame(check: LocalAccessCheck) async throws {
        let deadline = ContinuousClock.now + .milliseconds(450)
        repeat {
            try check()
            if try latest() != nil { return }
            try await Task.sleep(for: .milliseconds(7))
        } while .now < deadline
        throw DesktopView.stale
    }

    /// Read the newest complete video frame after the asynchronous focus check.
    /// The caller compares and posts synchronously in one main-actor turn.
    func inputFrame(_ view: DesktopView, region: SteeringRegion?) throws -> Frame? {
        guard let expected = view.signal, let frame = try latest() else { throw DesktopView.stale }
        if !frame.signal.invalidates(expected, in: region) { return frame }
        VoiceDiagnostics.record("changed_before_input", tool: "steer")
        return nil
    }

    func refresh(_ view: DesktopView, region: SteeringRegion?, check: LocalAccessCheck) async throws -> WindowPicture {
        let image = try await stableImage(waitForContent: false, region: region, check: check)
        var picture = try WindowPictures.encode(image, motion: true)
        picture.windowID = view.window
        picture.frame = view.frame
        return picture
    }

    func after(
        _ view: DesktopView, region: SteeringRegion?, before: Frame, posted: Post,
        check: LocalAccessCheck
    )
        async throws
        -> Observation
    {
        var settled = FrameStability()
        var last = before
        repeat {
            try check()
            let elapsed = posted.at.duration(to: .now)
            var changed = false
            if let fresh = try latest(), fresh.at > last.at,
                posted.accepts(displayed: fresh.displayed, received: fresh.at)
            {
                changed = fresh.signal.differs(from: last.signal, in: region)
                last = fresh
            }
            if settled.observe(at: elapsed, changed: changed) { break }
            try await Task.sleep(for: .milliseconds(9))
        } while true
        try check()
        var picture: WindowPicture
        if posted.accepts(displayed: last.displayed, received: last.at),
            !settled.requiresStill(lastSample: posted.at.duration(to: last.at))
        {
            picture = try WindowPictures.encode(last.image, motion: true)
            picture.windowID = view.window
            picture.frame = view.frame
        } else {
            // The only frame may predate the key or precede the first repaint.
            // Recheck the exact same window once without replaying the input.
            picture = try await WindowPictures.take(
                pid: view.app.pid, frame: view.frame, title: view.title, requireUniqueMatch: true, liveSample: true,
                expectedWindow: view.window)
            try check()
        }
        guard let signal = picture.signal, picture.windowID == view.window, picture.frame == view.frame
        else { throw DesktopView.stale }
        let samples = state.withLock { state in
            let count = state.count
            state.count = 0
            return count
        }
        return Observation(
            picture: picture, changed: signal.differs(from: before.signal, in: region), samples: samples)
    }
}
