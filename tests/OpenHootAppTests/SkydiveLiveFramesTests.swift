import AppKit
import CoreVideo
import ScreenCaptureKit
import Testing

@testable import OpenHootDesktop

/// Synthetic Quartz metadata and memory-backed pixel buffers only. Never start a real stream.
struct SkydiveLiveFramesTests {
    private typealias Window = SkydiveLiveFrames.Window
    private let pid = getpid() + 1

    private func entry(_ id: CGWindowID, owner: pid_t? = nil, x: CGFloat = -880, width: CGFloat = 800) -> [String: Any]
    {
        [
            kCGWindowOwnerPID as String: owner ?? pid, kCGWindowNumber as String: id, kCGWindowLayer as String: 0,
            kCGWindowBounds as String: ["X": x, "Y": -50, "Width": width, "Height": 500] as [String: CGFloat],
        ]
    }

    @Test func onlyTheFrontWindowMatchesAndGeometryIsPartOfItsIdentity() throws {
        let entry = entry(1)
        var overlay = self.entry(4, owner: getpid())
        overlay[kCGWindowLayer as String] = 26
        var invisible = self.entry(5, owner: pid + 1)
        invisible[kCGWindowAlpha as String] = 0.0
        let window = try #require(Window.front(pid: pid, windows: [overlay, invisible, entry, self.entry(2)]))
        #expect(window.id == 1 && window.pid == pid)
        #expect(window.bounds == CGRect(x: -880, y: -50, width: 800, height: 500))
        #expect(Window.front(pid: pid, windows: [self.entry(2), entry]) != window)
        #expect(Window.front(pid: pid, windows: [self.entry(1, x: 12)]) != window)
        #expect(Window.front(pid: pid, windows: [self.entry(1, width: 900)]) != window)
        #expect(Window.front(pid: pid, windows: [self.entry(3, owner: pid + 1), entry]) == nil)
        #expect(Window.front(pid: pid, windows: [self.entry(0), entry]) == nil)
        #expect(Window.front(pid: getpid(), windows: [self.entry(3, owner: getpid())]) == nil)
        #expect(Window.front(pid: pid, windows: [self.entry(2, width: .infinity)]) == nil)
    }

    @Test func titleBarAccessoryNeedsIndependentEvidenceOfFocusAndCannotHideAnOcclusion() throws {
        let main = entry(1)
        let bounds = try #require(Window.front(pid: pid, windows: [main])?.bounds)
        var badge = entry(3)
        badge[kCGWindowBounds as String] = ["X": -850, "Y": -46, "Width": 80, "Height": 22] as [String: CGFloat]
        #expect(Window.focusedFront(pid: pid, windows: [badge, main], focus: { bounds })?.id == 1)
        #expect(Window.focusedFront(pid: pid, windows: [badge, main], focus: { nil })?.id == 3)
        #expect(
            Window.focusedFront(pid: pid, windows: [badge, entry(4, owner: pid + 1), main], focus: { bounds })?.id == 3)
        badge[kCGWindowBounds as String] = ["X": -850, "Y": 20, "Width": 80, "Height": 22] as [String: CGFloat]
        #expect(Window.focusedFront(pid: pid, windows: [badge, main], focus: { bounds })?.id == 3)
    }

    @Test func relativeWindowChecksRejectHiddenMovedOrObscuredTargets() throws {
        var main = entry(1)
        let target = try #require(Window.front(pid: pid, windows: [main]))
        func matches(_ rows: [[String: Any]]) -> Bool {
            target.isFront(through: rows) { target.bounds }
        }
        #expect(!matches([]))
        #expect(!matches([main]))
        main[kCGWindowIsOnscreen as String] = false
        #expect(!matches([main]))
        main[kCGWindowIsOnscreen as String] = true
        #expect(matches([main]))
        var moved = entry(1, x: -800)
        moved[kCGWindowIsOnscreen as String] = true
        #expect(!matches([moved]))
        #expect(!matches([entry(2), main]))
        #expect(!matches([entry(3, owner: pid + 1), main]))
        var badge = entry(4)
        badge[kCGWindowBounds as String] = ["X": -850, "Y": -46, "Width": 80, "Height": 22] as [String: CGFloat]
        #expect(matches([badge, main]))
        #expect(!target.isFront(through: [badge, main], focus: { nil }))
    }

    @Test func previewCoordinatesCannotCrossWindowsEvenLateInABatch() {
        let window = Window(pid: pid, id: 41, bounds: CGRect(x: -600, y: 150, width: 400, height: 300))
        func permits(_ fields: [String: Any]) -> Bool {
            SkydiveObservedPoints.insideWindow(window, fields: fields, front: { window })
        }
        #expect(permits(["xy": "-500,200"]))
        #expect(permits(["window_id": "w-41", "window_xy": "100,50"]))
        #expect(!permits(["window_id": "w-42", "window_xy": "100,50"]))
        #expect(!permits(["from_xy": "-400,210", "to_xy": "-200,180"]))
        #expect(
            !permits([
                "commands_json":
                    #"[{"command":"mouse-click","args":{"xy":"-380,300"}},{"command":"drag","args":{"from_xy":"-380,300","to_xy":"1,300"}}]"#
            ]))
        #expect(!SkydiveObservedPoints.insideWindow(window, fields: ["xy": "-490,220"], front: { nil }))
    }

    @Test func captureHasNoAudioCursorOrOtherWindowsAndMaintainsWindowAspectRatio() {
        let window = Window(pid: pid, id: 1, bounds: CGRect(x: -2800, y: 300, width: 2560, height: 1440))
        let config = window.configuration(scale: 2)
        #expect(config.width == 1920 && config.height == 1080)
        #expect(config.minimumFrameInterval.seconds == 0.1)
        #expect(config.queueDepth == 3 && config.pixelFormat == kCVPixelFormatType_32BGRA)
        #expect(config.ignoreShadowsSingleWindow && config.preservesAspectRatio)
        #expect(
            !config.capturesAudio && !config.captureMicrophone && !config.showsCursor && !config.includeChildWindows)
    }

    @Test func latestOwnsItsPixelsAndExpiresWithoutANewCompleteFrame() throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let time = ContinuousClock.now
        let pixels = try buffer()
        try fill(pixels, with: 63)
        output.receive(status: .complete, pixels: pixels, now: time)
        let first = try #require(output.latest(now: time))
        #expect(first.pid == pid && first.windowID == 1 && first.bounds == window.bounds)
        try fill(pixels, with: 96)
        output.receive(status: .idle, pixels: nil, now: time + .milliseconds(250))
        #expect(output.latest(now: time + .milliseconds(250))?.capturedAt == time)
        output.receive(status: .complete, pixels: pixels, now: time + .milliseconds(500))
        let second = try #require(output.latest(now: time + .milliseconds(600)))
        #expect(second.capturedAt == time + .milliseconds(500))
        let original = try #require(first.image.dataProvider?.data)
        let next = try #require(second.image.dataProvider?.data)
        #expect((original as Data).first == 63)
        #expect((next as Data).first == 96)
        #expect(output.latest(now: time + .seconds(2)) == nil)
    }

    @Test func staticWindowHeartbeatKeepsPixelsWithoutReusingRetiredBuffers() throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let time = ContinuousClock.now
        let pixels = try buffer()
        try fill(pixels, with: 85)
        output.receive(status: .complete, pixels: pixels, now: time)
        for offset in 1...8 { output.receive(status: .idle, pixels: nil, now: time + .milliseconds(offset * 250)) }
        #expect(output.latest(now: time + .seconds(2))?.capturedAt == time)
        output.receive(status: .blank, pixels: nil, now: time + .seconds(2))
        output.receive(status: .idle, pixels: nil, now: time + .seconds(3))
        #expect(output.latest(now: time + .seconds(3)) == nil)
    }

    @Test @MainActor func inputFeedbackRequiresNewPixelsInTheSameLiveContext() async throws {
        let observer = SkydiveLiveObserver()
        #expect(await observer.inputBaseline() == nil)
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let time = ContinuousClock.now
        let pixels = try buffer()
        try fill(pixels, with: 85)
        output.receive(status: .complete, pixels: pixels, now: time)
        let first = try #require(output.latest(now: time))
        let id = UUID()
        let measured = await SkydiveLiveObserver.InputBaseline.measure(first)
        let baseline = SkydiveLiveObserver.InputBaseline(context: id, before: try #require(measured), boundary: time)
        output.receive(status: .idle, pixels: nil, now: time + .milliseconds(250))
        let idle = try #require(output.latest(now: time + .milliseconds(250)))
        #expect(await baseline.change(in: idle, context: id) == nil)

        try fill(pixels, with: 125)
        output.receive(status: .complete, pixels: pixels, now: time + .milliseconds(500))
        let changed = try #require(output.latest(now: time + .milliseconds(500)))
        #expect(await baseline.change(in: changed, context: UUID()) == nil)
        let difference = await baseline.change(in: changed, context: id)
        #expect(difference?.contains("Changed tiles") == true)
        #expect(await observer.inputChange(since: baseline) == nil)
    }

    @Test @MainActor func appLaunchSpeechCanPrewarmTheCatalog() {
        #expect(SkydiveLiveObserver.mayLaunch("帮我打开"))
        #expect(SkydiveLiveObserver.mayLaunch("Please switch to"))
        #expect(!SkydiveLiveObserver.mayLaunch("搜索"))
    }

    @Test func receiptCanObserveTheLastPixelsAndIdleNeverRedatesTheFrame() async throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        try fill(pixels, with: 52)
        let receipt = ContinuousClock.now
        output.receive(status: .complete, pixels: pixels, now: receipt - .milliseconds(20))
        // An idle signal may already have arrived while decoding the receipt.
        output.receive(status: .idle, pixels: nil, now: receipt + .milliseconds(1))
        let sample = Task {
            await output.waitForSample(after: receipt, for: .action)
            return output.latest()?.capturedAt
        }
        await Task.yield()
        output.receive(status: .idle, pixels: nil, now: receipt + .milliseconds(2))
        await Task.yield()
        let next = receipt + .milliseconds(3)
        output.receive(status: .complete, pixels: pixels, now: next)
        #expect(await sample.value == next)
        output.receive(status: .idle, pixels: nil, now: next + .milliseconds(1))
        await output.waitForSample(after: next, for: .screenshot)
        #expect(output.latest()?.capturedAt == next)
        output.close()
        await output.waitForSample(after: .now, for: .action)
        #expect(output.latest() == nil)
    }

    @Test func displayTimePrecedesCallbackTimeForQueuedSamples() {
        let now = ContinuousClock.now
        let ticks = mach_absolute_time()
        let sample = SkydiveLiveFrames.Output.sampleTime(displayed: ticks - 1000, ticks: ticks, now: now)
        #expect(sample < now)
        #expect(SkydiveLiveFrames.Output.sampleTime(displayed: nil, ticks: ticks, now: now) == now)
        #expect(SkydiveLiveFrames.Output.sampleTime(displayed: ticks + 1, ticks: ticks, now: now) == now)
    }

    @Test func invalidAndRetiredStreamsDiscardLateFrames() throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        try fill(pixels, with: 127)
        for status: SCFrameStatus? in [.suspended, .blank, nil] {
            output.receive(status: .complete, pixels: pixels)
            #expect(output.latest() != nil)
            output.receive(status: status, pixels: pixels)
            #expect(output.latest() == nil)
        }
        output.receive(status: .complete, pixels: pixels)
        output.receive(status: .stopped, pixels: nil)
        output.receive(status: .complete, pixels: pixels)
        #expect(output.closed && output.latest() == nil)
        let replacement = SkydiveLiveFrames.Output(window: window)
        replacement.receive(status: .complete, pixels: pixels)
        replacement.close()
        replacement.receive(status: .complete, pixels: pixels)
        #expect(replacement.latest() == nil)
    }

    private func buffer() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let result = CVPixelBufferCreate(nil, 8, 5, kCVPixelFormatType_32BGRA, nil, &buffer)
        try #require(result == kCVReturnSuccess)
        return try #require(buffer)
    }

    private func fill(_ pixels: CVPixelBuffer, with byte: Int32) throws {
        try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { throw CocoaError(.fileReadUnknown) }
        memset(base, byte, CVPixelBufferGetDataSize(pixels))
    }
}
