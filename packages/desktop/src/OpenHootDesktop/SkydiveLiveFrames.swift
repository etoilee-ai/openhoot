import AppKit
import Carbon.HIToolbox
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import Synchronization

/// The caller owns the listening and screenshot switches. This source only uses an
/// existing grant and never falls back to capturing a whole display.
@MainActor
package final class SkydiveLiveFrames {
    private nonisolated static let frameRate: Int32 = 10
    nonisolated static let sampleInterval = Duration.seconds(1) / Int(frameRate)

    package struct Frame: Sendable {
        package let image: CGImage
        package let pid: pid_t
        package let windowID: CGWindowID
        /// Quartz screen points, origin at the top left. Image coordinates are window-local pixels.
        package let bounds: CGRect
        package let capturedAt: ContinuousClock.Instant
        /// Convert once. A change notification and a tool preview of the same
        /// frame can arrive in either order and must carry identical timestamps.
        package let capturedUptimeMS: Int
        /// A broad change compared with the preceding stream sample. Local
        /// feedback only, never proof of what an action accomplished.
        var transitioning = false

        init(image: CGImage, pid: pid_t, windowID: CGWindowID, bounds: CGRect, capturedAt: ContinuousClock.Instant) {
            self.image = image
            self.pid = pid
            self.windowID = windowID
            self.bounds = bounds
            self.capturedAt = capturedAt
            let ageMS = max(0, Int((ContinuousClock.now - capturedAt) / .milliseconds(1)))
            capturedUptimeMS = max(0, Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) - ageMS)
        }
    }

    struct Window: Equatable, Sendable {
        let pid: pid_t
        let id: CGWindowID
        let bounds: CGRect

        /// An alias may select a process, never a particular window within it.
        func matches(app: String, owners: [SkydiveApplications.Owner], focused: () -> CGRect?) -> Bool {
            SkydiveApplications.Owner.unique(app, in: owners)?.pid == pid && focused() == bounds
        }

        static func front(pid: pid_t, windows: [[String: Any]]) -> Self? {
            guard pid > 0, pid != getpid() else { return nil }
            for window in windows {
                guard window[kCGWindowLayer as String] as? Int == 0,
                    (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
                else { continue }
                // Never skip past a different app, sheet or obscuring window to find a match.
                guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                    let id = window[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID,
                    let rect = window[kCGWindowBounds as String] as? [String: CGFloat],
                    let x = rect["X"], let y = rect["Y"], let width = rect["Width"], let height = rect["Height"],
                    [x, y, width, height].allSatisfy(\.isFinite), width > 1, height > 1
                else { return nil }
                return Window(pid: pid, id: id, bounds: CGRect(x: x, y: y, width: width, height: height))
            }
            return nil
        }

        /// A capture indicator can be a separate layer-zero window owned by the
        /// captured process. Only resolve a title-bar accessory to its immediately
        /// underlying window when Accessibility independently confirms the focus.
        static func focusedFront(pid: pid_t, windows: [[String: Any]], focus: () -> CGRect?) -> Self? {
            guard let top = front(pid: pid, windows: windows) else { return nil }
            guard top.bounds.height <= 44,
                let index = windows.firstIndex(where: { $0[kCGWindowNumber as String] as? CGWindowID == top.id }),
                let next = front(pid: pid, windows: Array(windows.dropFirst(index + 1))),
                next.bounds.contains(top.bounds), top.bounds.maxY <= next.bounds.minY + 44,
                top.bounds.width < next.bounds.width / 2, next.bounds == focus()
            else { return top }
            return next
        }

        /// A relative window query includes the reference window even if it went offscreen.
        /// Require independent visibility as well as the same frontmost identity and bounds.
        func isFront(through windows: [[String: Any]], focus: () -> CGRect?) -> Bool {
            guard let target = windows.last, target[kCGWindowNumber as String] as? CGWindowID == id,
                target[kCGWindowIsOnscreen as String] as? Bool == true
            else { return false }
            return Self.focusedFront(pid: pid, windows: windows, focus: focus) == self
        }

        func configuration(scale: CGFloat) -> SCStreamConfiguration {
            let ratio = min(max(1, scale), 1920 / max(bounds.width, bounds.height))
            let config = SCStreamConfiguration()
            config.width = max(1, Int((bounds.width * ratio).rounded()))
            config.height = max(1, Int((bounds.height * ratio).rounded()))
            config.minimumFrameInterval = CMTime(value: 1, timescale: SkydiveLiveFrames.frameRate)
            config.queueDepth = 3
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.scalesToFit = true
            config.preservesAspectRatio = true
            config.ignoreShadowsSingleWindow = true
            config.includeChildWindows = false
            config.showsCursor = false
            config.capturesAudio = false
            config.captureMicrophone = false
            return config
        }
    }

    private var monitor: Task<Void, Never>?
    private var opening: Task<Void, Never>?
    private var updates: Task<Void, Never>?
    var onChange: ((Frame?) -> Void)?
    private final class Capture {
        let stream: SCStream
        let filter: SCContentFilter
        init(_ stream: SCStream, filter: SCContentFilter) {
            self.stream = stream
            self.filter = filter
        }
        deinit { stream.stopCapture(completionHandler: nil) }
    }

    private var capture: Capture?
    private var output: Output?
    private var retryAfter: ContinuousClock.Instant?

    private var bound: Window?
    package init() {}

    package func start(pid: pid_t) {
        guard !Task.isCancelled, CGPreflightScreenCaptureAccess(), let window = Self.front(), window.pid == pid else {
            return stop()
        }
        bound = window
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.refresh()
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
    }

    package func stop() {
        bound = nil
        monitor?.cancel()
        monitor = nil
        retryAfter = nil
        detach()
    }

    package func latest() -> Frame? {
        guard monitor != nil, !Task.isCancelled else { return nil }
        refresh()
        guard capture != nil else { return nil }
        return output?.latest()
    }

    enum Feedback: Sendable {
        case action, click, hover, screenshot

        var waitsForChange: Bool { self == .hover || self == .click }
    }

    func unchanged(_ frame: Frame, after receipt: ContinuousClock.Instant) -> Bool {
        output?.unchanged(frame, after: receipt) == true
    }

    /// Clicks and hovers need post-input pixels. Other actions may still return a
    /// labelled mid-action frame if the next complete image misses the deadline.
    func feedback(
        after receipt: ContinuousClock.Instant, for purpose: Feedback,
        validate: (Window) async -> Bool = { _ in true }
    ) async -> Frame? {
        guard let output, monitor != nil, !output.closed, !Task.isCancelled,
            await validate(output.window), self.output === output, !Task.isCancelled
        else { return nil }
        await output.waitForSample(after: receipt, for: purpose)
        guard self.output === output, !Task.isCancelled else { return nil }
        refresh()
        guard self.output === output, capture != nil else { return nil }
        return output.latest(updatedAfter: purpose == .action ? nil : receipt, for: purpose)
    }

    /// An explicit request can refresh a quiet stream's exact window. Never
    /// publish an on-demand image to the stream or renew the age of old pixels.
    struct Read {
        let frame: Frame
        let revision: UUID
        let continuity: UUID?

        static func usable(
            _ frame: Frame, in window: Window, since boundary: ContinuousClock.Instant,
            now: ContinuousClock.Instant = .now
        ) -> Bool {
            frame.pid == window.pid && frame.windowID == window.id && frame.bounds == window.bounds
                && frame.capturedAt > boundary && frame.capturedAt <= now
                && now - frame.capturedAt < SkydiveObservedPoints.lifetime
        }
    }

    func read(in window: Window, since boundary: ContinuousClock.Instant) async -> Read? {
        guard bound == window, AXIsProcessTrusted(), let output, output.window == window else { return nil }
        // Waiting for a heartbeat cannot repair a retired frame. Let a
        // newly opened stream deliver its first sample, though.
        let wait = output.latest().map { Read.usable($0, in: window, since: boundary) } ?? (output.revision == nil)
        if wait, let frame = await feedback(after: .now, for: .screenshot),
            Read.usable(frame, in: window, since: boundary), let read = output.read(ifCurrent: frame)
        {
            return read
        }
        guard !Task.isCancelled, self.output === output, bound == window, let capture,
            let revision = output.revision, AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(),
            Self.front() == window, Self.focusedWindowBounds(pid: window.pid) == window.bounds
        else { return nil }
        let config = window.configuration(scale: CGFloat(capture.filter.pointPixelScale))
        let started = ContinuousClock.now
        let image: CGImage? = await withCheckedContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: capture.filter, configuration: config) { image, error in
                continuation.resume(returning: error == nil ? image : nil)
            }
        }
        guard self.capture === capture, self.output === output, !Task.isCancelled,
            AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(), Self.front() == window,
            Self.focusedWindowBounds(pid: window.pid) == window.bounds,
            let latest = output.revision
        else { return nil }
        // If the window moved on, use only a newer complete stream sample.
        if latest != revision {
            guard let frame = output.latest(), Read.usable(frame, in: window, since: started) else { return nil }
            return output.read(ifCurrent: frame)
        }
        guard let image, image.width == config.width, image.height == config.height, started > boundary
        else { return nil }
        let frame = Frame(
            image: image, pid: window.pid, windowID: window.id, bounds: window.bounds, capturedAt: started)
        return Read(frame: frame, revision: revision, continuity: nil)
    }

    func current(_ read: Read, nativePreview: Bool = false) -> Bool {
        guard !Task.isCancelled, monitor != nil, AXIsProcessTrusted() else { return false }
        refresh()
        guard capture != nil, let output else { return false }
        return output.accepts(read, nativePreview: nativePreview)
    }

    private static var frontPID: pid_t? {
        guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication,
            app.isActive, !app.isTerminated, app.processIdentifier != getpid()
        else { return nil }
        return app.processIdentifier
    }

    /// A gesture is already bound to a window. Only that window and the layers above
    /// it can invalidate the target. Query them afresh immediately before each event.
    static func isFront(_ expected: Window) -> Bool {
        guard frontPID == expected.pid,
            let info = CGWindowListCopyWindowInfo(
                [.optionOnScreenAboveWindow, .optionIncludingWindow, .excludeDesktopElements], expected.id)
                as? [[String: Any]]
        else { return false }
        return expected.isFront(through: info) {
            focusedWindowBounds(pid: expected.pid)
        }
    }

    static func front() -> Window? {
        guard let pid = frontPID,
            let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }
        return Window.focusedFront(pid: pid, windows: info) { focusedWindowBounds(pid: pid) }
    }

    static func matchesForeground(_ app: String, window: Window) -> Bool {
        guard frontPID == window.pid else { return false }
        return window.matches(app: app, owners: SkydiveApplications.owners()) { focusedWindowBounds(pid: window.pid) }
            && isFront(window)
    }

    static func focusedWindowBounds(pid: pid_t) -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(application, 0.02) == .success,
            AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        let window = value as! AXUIElement
        var fields: CFArray?
        let keys = [kAXPositionAttribute, kAXSizeAttribute, kAXModalAttribute]
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXUIElementSetMessagingTimeout(window, 0.02) == .success,
            AXUIElementCopyMultipleAttributeValues(window, keys as CFArray, [], &fields) == .success,
            let fields = fields as? [AnyObject], fields.count == 3, fields[2] as? Bool != true,
            CFGetTypeID(fields[0]) == AXValueGetTypeID(), CFGetTypeID(fields[1]) == AXValueGetTypeID(),
            AXValueGetValue(fields[0] as! AXValue, .cgPoint, &point),
            AXValueGetValue(fields[1] as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    private func refresh() {
        guard CGPreflightScreenCaptureAccess() else { return stop() }
        guard let window = Self.front(), window == bound else { return stop() }
        if let output, output.closed {
            detach()
            retryAfter = .now + .seconds(1)
        }
        guard window != output?.window else { return }
        detach()
        guard retryAfter.map({ .now >= $0 }) ?? true else { return }
        let next = Output(window: window)
        output = next
        opening = Task { [weak self] in
            do {
                let filter = try await Self.filter(for: window)
                guard !Task.isCancelled, self?.output === next, CGPreflightScreenCaptureAccess(),
                    window == Self.front()
                else { return next.close() }
                let config = window.configuration(scale: CGFloat(filter.pointPixelScale))
                let capture = SCStream(filter: filter, configuration: config, delegate: next)
                try capture.addStreamOutput(next, type: .screen, sampleHandlerQueue: next.queue)
                try await capture.startCapture()
                guard !Task.isCancelled, self?.output === next, CGPreflightScreenCaptureAccess(),
                    window == Self.front()
                else {
                    next.close()
                    try? await capture.stopCapture()
                    return
                }
                self?.capture = Capture(capture, filter: filter)
                if self?.onChange != nil {
                    self?.updates = Task { [weak self] in
                        for await _ in next.changes.stream {
                            guard !Task.isCancelled, self?.output === next else { return }
                            self?.onChange?(next.latest())
                        }
                    }
                }
            } catch {
                next.close()
            }
        }
    }

    private func detach() {
        updates?.cancel()
        updates = nil
        output?.close()
        output = nil
        opening?.cancel()
        opening = nil
        capture = nil
    }

    nonisolated private static func filter(for target: Window) async throws -> sending SCContentFilter {
        try Task.checkCancellation()
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard
            let window = content.windows.first(where: {
                $0.windowID == target.id && $0.owningApplication?.processID == target.pid && $0.windowLayer == 0
                    && $0.isOnScreen && $0.frame == target.bounds
            })
        else { throw CancellationError() }
        return SCContentFilter(desktopIndependentWindow: window)
    }

    /// A distinct sink per stream keeps callbacks from a retired window out of a new one.
    /// Copy pixels on its serial queue so the main actor never holds a stream buffer.
    final class Output: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
        let window: Window
        // Signal changes without retaining a queue of images or consuming a feedback waiter.
        let changes = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let queue = DispatchQueue(label: "openhoot.skydive.window", qos: .userInitiated)

        /// Compare a single small grid on the stream queue, without an extra
        /// capture, PNG conversion or accessibility round trip. Exact tile
        /// hashes would mistake antialiasing and cursor animation for motion.
        private struct Grid {
            private static let width = 64
            private let pixels: [UInt8]

            init?(_ image: CGImage) {
                let width = Self.width
                let height = 36
                guard
                    let bitmap = CGContext(
                        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                    let base = bitmap.data
                else { return nil }
                bitmap.interpolationQuality = .low
                bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                pixels = Array(
                    UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
                withExtendedLifetime(bitmap) {}
            }

            enum Change { case quiet, local, transition }

            /// A fade can pause on a nearly uniform image, with just the
            /// window chrome and pointer visible. Don't treat that pause as
            /// a new usable scene. Sample the existing grid, never the screen.
            var uniformInterior: Bool {
                let middle = pixels.count / 2 + 4 * (Self.width / 2)
                var outliers = 0
                for i in stride(from: Self.width * 4 * 3, to: pixels.count - Self.width * 4 * 3, by: 4) {
                    if (0..<3).contains(where: { abs(Int(pixels[i + $0]) - Int(pixels[middle + $0])) > 16 }) {
                        outliers += 1
                        if outliers > pixels.count / 200 { return false }
                    }
                }
                return true
            }

            func change(from previous: Self) -> Change {
                let count = pixels.count / 4
                var subtle = 0
                var strong = 0
                // Text and buttons can still be sliding in after a large
                // transition has ended. Look for concentrated groups of
                // changes, distinguishing them from scattered effects.
                var blocks = [Int](repeating: 0, count: count / (8 * 6))
                for i in stride(from: 0, to: pixels.count, by: 4) {
                    let delta = max(
                        abs(Int(pixels[i]) - Int(previous.pixels[i])),
                        abs(Int(pixels[i + 1]) - Int(previous.pixels[i + 1])),
                        abs(Int(pixels[i + 2]) - Int(previous.pixels[i + 2])))
                    guard delta >= 10 else { continue }
                    subtle += 1
                    let pixel = i / 4
                    blocks[(pixel / Self.width / 6) * (Self.width / 8) + pixel % Self.width / 8] += 1
                    if delta >= 24 { strong += 1 }
                }
                // A fade touches much of the viewport. A sliding panel can
                // instead produce a smaller set of high-contrast changes.
                if subtle * 4 >= count || strong * 16 >= count
                    || (strong >= 24 && blocks.lazy.filter { $0 >= 12 }.prefix(2).count == 2)
                {
                    return .transition
                }
                // A small popup can fit into a single block. A lone
                // cursor, caret blink or scattered noise shouldn't qualify.
                return strong >= 8 && blocks.contains(where: { $0 >= 6 }) ? .local : .quiet
            }
        }

        private struct State {
            var closed = false
            var frame: Frame?
            var grid: Grid?
            var previousSample: ContinuousClock.Instant?
            var previousTransition = false
            var panelChangedAt: ContinuousClock.Instant?
            var revision: UUID?
            var continuity = UUID()
            var updated = ContinuousClock.Instant.now
            var waiter: (after: ContinuousClock.Instant, purpose: Feedback, signal: AsyncStream<Void>.Continuation)?

            func ready(after receipt: ContinuousClock.Instant, for purpose: Feedback, allowTransition: Bool = false)
                -> Bool
            {
                guard let frame else { return false }
                switch purpose {
                case .action: return frame.capturedAt > receipt
                case .screenshot: return updated > receipt
                case .hover:
                    // The move itself may paint a highlight before a tooltip
                    // appears. Wait for a local change and its next quiet
                    // sample or heartbeat. Never reuse pre-move pixels.
                    guard frame.capturedAt > receipt && updated >= receipt + sampleInterval / 2 else { return false }
                    if allowTransition { return true }
                    // A change in the first tick alone can be just the
                    // pointer highlight. Give a delayed popup the rest of
                    // the window unless a second change arrives.
                    guard let panelChangedAt, panelChangedAt >= receipt + sampleInterval else { return false }
                    return !frame.transitioning && updated - panelChangedAt >= sampleInterval / 2
                case .click:
                    // An immediate sample can still depict pointer hover or
                    // mouse-down. Give the app half a tick to present its response.
                    // Idle may confirm an early post-release image, never an older one.
                    guard frame.capturedAt > receipt && updated >= receipt + sampleInterval / 2 else { return false }
                    if allowTransition { return true }
                    guard !frame.transitioning else { return false }
                    // A continuously redrawing surface can show a pressed
                    // button for one sample before the response begins. Let
                    // the next tick confirm it, and confirm the end of a
                    // transition too. An idle notification is sufficient.
                    guard let previousSample, frame.capturedAt == updated else { return true }
                    return previousSample > receipt && !previousTransition
                }
            }
        }
        private let state = Mutex(State())

        init(window: Window) { self.window = window }
        var closed: Bool { state.withLock { $0.closed } }
        var revision: UUID? { state.withLock { $0.revision } }

        func unchanged(_ frame: Frame, after receipt: ContinuousClock.Instant) -> Bool {
            state.withLock { value in
                !value.closed && frame.capturedAt < receipt && value.updated > receipt
                    && value.frame?.image === frame.image && value.frame?.capturedAt == frame.capturedAt
            }
        }

        func read(ifCurrent frame: Frame) -> Read? {
            state.withLock { value in
                guard let original = value.frame, original.image === frame.image, let revision = value.revision
                else { return nil }
                return Read(frame: original, revision: revision, continuity: value.continuity)
            }
        }

        /// A busy renderer can publish several frames while a PNG is encoded.
        /// Keep the actual sample time and let the dispatcher's displacement
        /// check compare the targeted pixels. Document reads stay exact.
        func accepts(_ read: Read, nativePreview: Bool, now: ContinuousClock.Instant = .now) -> Bool {
            state.withLock { value in
                if value.revision == read.revision { return true }
                guard nativePreview, read.continuity == value.continuity, let latest = value.frame,
                    latest.capturedAt > read.frame.capturedAt, latest.capturedAt <= now,
                    now - read.frame.capturedAt < .milliseconds(750)
                else { return false }
                return true
            }
        }

        func close() {
            changes.continuation.finish()
            let signal = state.withLock { value in
                defer { value = State(closed: true) }
                return value.waiter?.signal
            }
            signal?.finish()
        }

        /// A click can fall just before the next sample. Allow one more tick in
        /// that case. A ready sample exits immediately, even during validation.
        func waitForSample(after receipt: ContinuousClock.Instant, for purpose: Feedback) async {
            if purpose == .hover {
                await waitForSample(after: receipt, for: purpose, until: receipt + Self.hoverWindow)
                return
            }
            let deadline = receipt + sampleInterval * (purpose == .click ? 2 : 1)
            await waitForSample(after: receipt, for: purpose, until: deadline)
            // Extend only while a post-release frame is still settling.
            if purpose == .click, let frame = latest(updatedAfter: receipt, for: purpose), frame.transitioning {
                await waitForSample(after: receipt, for: purpose, until: receipt + sampleInterval * 6)
            }
        }

        private func waitForSample(
            after receipt: ContinuousClock.Instant, for purpose: Feedback, until deadline: ContinuousClock.Instant
        ) async {
            guard !Task.isCancelled, .now < deadline else { return }
            let (events, signal) = AsyncStream<Void>.makeStream()
            let registered = state.withLock { value in
                guard !value.closed, value.waiter == nil, !value.ready(after: receipt, for: purpose) else {
                    return false
                }
                value.waiter = (receipt, purpose, signal)
                return true
            }
            guard registered else { return }
            let timeout = Task {
                try? await Task.sleep(until: deadline, clock: .continuous)
                signal.finish()
            }
            defer {
                timeout.cancel()
                state.withLock { $0.waiter = nil }
            }
            for await _ in events {}
        }

        private static let hoverWindow = sampleInterval * 5

        func latest(
            now: ContinuousClock.Instant = .now, updatedAfter: ContinuousClock.Instant? = nil,
            for purpose: Feedback = .screenshot
        ) -> Frame? {
            state.withLock { value in
                guard var frame = value.frame, now - value.updated <= .seconds(1) else {
                    value.frame = nil
                    return nil
                }
                // Apply the same freshness rule after timeout as on a wakeup.
                if let updatedAfter, !value.ready(after: updatedAfter, for: purpose) {
                    guard purpose != .hover || now >= updatedAfter + Self.hoverWindow,
                        value.ready(after: updatedAfter, for: purpose, allowTransition: true)
                    else { return nil }
                    if purpose == .click {
                        frame.transitioning = true
                    } else if purpose == .hover, let changed = value.panelChangedAt, changed > updatedAfter,
                        value.updated - changed < sampleInterval / 2
                    {
                        frame.transitioning = true
                    }
                }
                return frame
            }
        }

        func stream(_ stream: SCStream, didStopWithError error: Error) { close() }

        func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen, !closed else { return }
            let attachments =
                CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]]
            let status = (attachments?.first?[.status] as? Int).flatMap(SCFrameStatus.init(rawValue:))
            let now = ContinuousClock.now
            let ticks = mach_absolute_time()
            let displayed = attachments?.first?[.displayTime] as? UInt64
            let captured = status == .idle ? now : Self.sampleTime(displayed: displayed, ticks: ticks, now: now)
            receive(status: status, pixels: buffer.isValid ? buffer.imageBuffer : nil, now: captured)
        }

        static func sampleTime(displayed: UInt64?, ticks: UInt64, now: ContinuousClock.Instant)
            -> ContinuousClock.Instant
        {
            guard let displayed, displayed > 0, displayed <= ticks else { return now }
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            let age = Double(ticks - displayed) * Double(timebase.numer) / Double(timebase.denom)
            // Old buffers must never look like new observations even if the callback was delayed.
            return now - .nanoseconds(Int64(min(age, 60_000_000_000)))
        }

        func receive(status: SCFrameStatus?, pixels: CVPixelBuffer?, now: ContinuousClock.Instant = .now) {
            defer {
                let signal = state.withLock { value -> AsyncStream<Void>.Continuation? in
                    guard let waiter = value.waiter, now > waiter.after,
                        value.ready(after: waiter.after, for: waiter.purpose) || (value.frame == nil && status != .idle)
                    else { return nil }
                    return waiter.signal
                }
                signal?.finish()
            }
            if status == .idle {
                // An idle heartbeat confirms unchanged pixels without resending them.
                state.withLock {
                    guard !$0.closed, let frame = $0.frame, now > $0.updated else { return }
                    $0.updated = now
                    if now - frame.capturedAt >= sampleInterval / 2 { $0.frame?.transitioning = false }
                }
                return
            }
            guard status != .stopped else { return close() }
            guard status == .complete || status == .started, let pixels, let image = Self.copyImage(pixels) else {
                state.withLock {
                    $0.frame = nil
                    $0.grid = nil
                    $0.panelChangedAt = nil
                    $0.revision = nil
                    $0.continuity = UUID()
                }
                return
            }
            let frame = Frame(
                image: image, pid: window.pid, windowID: window.id, bounds: window.bounds, capturedAt: now)
            let grid = Grid(image)
            state.withLock {
                if !$0.closed {
                    if status == .started { $0.continuity = UUID() }
                    var sample = frame
                    $0.previousSample = nil
                    if status == .complete, let previous = $0.grid, let grid {
                        let change = grid.change(from: previous)
                        sample.transitioning =
                            change == .transition
                            || ($0.frame?.transitioning == true
                                && $0.panelChangedAt.map { now - $0 < sampleInterval * 5 } == true
                                && grid.uniformInterior)
                        if change != .quiet { $0.panelChangedAt = now }
                        if let last = $0.frame, last.capturedAt == $0.updated,
                            now - last.capturedAt <= sampleInterval * 2
                        {
                            $0.previousSample = last.capturedAt
                            $0.previousTransition = last.transitioning
                        }
                    } else {
                        $0.panelChangedAt = nil
                    }
                    $0.grid = grid
                    $0.frame = sample
                    $0.revision = UUID()
                    $0.updated = now
                }
            }
            changes.continuation.yield()
        }

        private static func copyImage(_ pixels: CVPixelBuffer) -> CGImage? {
            guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
                CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess
            else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let width = CVPixelBufferGetWidth(pixels)
            let height = CVPixelBufferGetHeight(pixels)
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            guard let base = CVPixelBufferGetBaseAddress(pixels),
                let provider = CGDataProvider(data: Data(bytes: base, count: stride * height) as CFData)
            else { return nil }
            return CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }
}
