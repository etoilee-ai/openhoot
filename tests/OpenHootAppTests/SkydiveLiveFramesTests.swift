import AppKit
import CoreVideo
import ScreenCaptureKit
import Testing

@testable import OpenHootDesktop

/// Synthetic Quartz metadata and memory-backed pixel buffers only. Never start a real stream.
struct SkydiveLiveFramesTests {
    private typealias Window = SkydiveLiveFrames.Window
    private typealias Owner = SkydiveApplications.Owner
    private let pid = getpid() + 1

    @MainActor @Test func literalInputRequiresASingleValidClick() {
        let window = Window(pid: pid, id: 8, bounds: CGRect(x: -300, y: 20, width: 300, height: 400))
        func click(_ fields: [String: Any]) -> Bool { SkydiveWindowTyping.acceptsClick(fields, in: window) }
        #expect(click(["xy": "-170,171"]))
        #expect(click(["window_xy": "130,151", "window_id": "w-8"]))
        #expect(!click(["window_xy": "130,151", "window_id": "w-9"]))
        #expect(!click(["xy": "4,171"]))
        #expect(!click(["xy": "-170,171", "button": "right"]))
        #expect(!click(["xy": "-170,171", "modifiers": ["cmd"]]))
        #expect(!click(["xy": "-170,171", "count": 2]))
        #expect(!click(["ref_id": "@s:e1"]))
    }

    @MainActor @Test func literalInputRequiresAnUninterruptedClickInTheSameWindow() {
        let window = Window(pid: pid, id: 7, bounds: CGRect(x: 1, y: 2, width: 300, height: 400))
        let now = ContinuousClock.now
        let target = SkydiveWindowTyping(window: window, clicked: now - .seconds(1))
        #expect(target.matches("w-7", front: window, now: now, idle: 1.1))
        #expect(!target.matches("w-8", front: window, now: now, idle: 1.1))
        #expect(!target.matches("w-7", front: window, now: now, idle: 0.1))
        #expect(!target.matches("w-7", front: nil, now: now, idle: 1.1))
        let different = Window(pid: pid + 1, id: 7, bounds: window.bounds)
        #expect(!target.matches("w-7", front: different, now: now, idle: 1.1))
        #expect(!target.matches("w-7", front: window, now: now + .seconds(12), idle: 15))
    }

    @MainActor @Test func aDraftCannotMoveToANewFocusOrInputPermit() {
        let window = Window(pid: pid, id: 7, bounds: CGRect(x: 1, y: 2, width: 300, height: 400))
        let context = UUID()
        let permit = SkydiveInputPermit()
        let draft = SkydiveWindowTyping.Draft(
            target: .init(window: window, clicked: .now), context: context, permit: permit)
        #expect(draft.matches(context: context, permit: permit))
        #expect(!draft.matches(context: UUID(), permit: permit))
        let host = SkydiveFocusContext.MenuWindow(window: AXUIElementCreateApplication(getpid()))
        var custom = draft
        custom.host = host
        #expect(custom.matches(context: UUID(), permit: permit, host: host))
        #expect(!custom.matches(context: nil, permit: permit, host: host))
        #expect(!custom.matches(context: UUID(), permit: permit, host: .init(window: AXUIElementCreateSystemWide())))
        #expect(!custom.matches(context: UUID(), permit: SkydiveInputPermit(), host: host))
        #expect(!draft.matches(context: context, permit: SkydiveInputPermit()))
        permit.hold()
        #expect(!draft.matches(context: context, permit: permit))
        permit.resolve(unchanged: false)
        #expect(!draft.matches(context: context, permit: permit))
    }

    @Test func appSelectorRequiresOneOwnerAndIndependentWindowFocus() {
        let bounds = CGRect(x: -90, y: 10, width: 800, height: 500)
        let window = Window(pid: pid, id: 7, bounds: bounds)
        let owners = [Owner(pid, "Editor"), Owner(pid + 1, "Editor Helper")]
        #expect(window.matches(app: "editor", owners: owners) { bounds })
        #expect(!window.matches(app: "Edit", owners: owners) { bounds })
        #expect(!window.matches(app: "Editor Helper", owners: owners) { bounds })
        #expect(!window.matches(app: "Editor", owners: owners + [Owner(pid + 2, "editor")]) { bounds })
        #expect(!window.matches(app: "Editor", owners: owners) { bounds.offsetBy(dx: 1, dy: 0) })
        #expect(!window.matches(app: "Editor", owners: owners) { nil })
    }

    @Test func localizedSelectorAndBundleIDRequireUniqueProcessAndFocusedBounds() {
        let bounds = CGRect(x: -90, y: 10, width: 800, height: 500)
        let window = Window(pid: pid, id: 7, bounds: bounds)
        let bundle = SkydiveApplications.Candidate(
            url: URL(fileURLWithPath: "/Applications/Example.app"), identifier: "org.example.editor",
            title: "Editor", aliases: ["编辑器"])
        let first = Owner(pid, "Editor", identifier: bundle.identifier, candidate: bundle)
        let second = Owner(pid + 1, "Other", identifier: bundle.identifier, candidate: bundle)
        for target in ["编辑器", "Ｅｄｉｔｏｒ.app", "org.EXAMPLE.editor"] {
            #expect(window.matches(app: target, owners: [first]) { bounds })
            #expect(!window.matches(app: target, owners: [second]) { bounds })
            #expect(!window.matches(app: target, owners: [first, second]) { bounds })
            #expect(!window.matches(app: target, owners: [first]) { bounds.offsetBy(dx: 0, dy: 1) })
            #expect(!window.matches(app: target, owners: [first]) { nil })
        }
        let collision = Owner(pid + 1, "编辑器", identifier: "org.other")
        #expect(!window.matches(app: "编辑器", owners: [first, collision]) { bounds })
        let mismatch = Owner(pid, "Other", identifier: "org.other", candidate: bundle)
        #expect(!window.matches(app: "编辑器", owners: [mismatch]) { bounds })
    }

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

    @Test func streamCoalescesCompleteFramesAndDoesNotSignalAnIdleHeartbeat() async throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        for _ in 0..<8 { output.receive(status: .complete, pixels: pixels) }
        var iterator = output.changes.stream.makeAsyncIterator()
        let first: Void? = await iterator.next()
        #expect(first != nil)
        output.receive(status: .idle, pixels: nil)
        output.close()
        let next: Void? = await iterator.next()
        #expect(next == nil)
    }

    @Test func explicitReadKeepsTheOriginalTimestampAndRequiresTheSameWindowAndRevision() throws {
        typealias Read = SkydiveLiveFrames.Read
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        let time = ContinuousClock.now
        let before = time - .milliseconds(1)
        #expect(output.revision == nil)
        output.receive(status: .complete, pixels: pixels, now: time)
        let frame = try #require(output.latest(now: time))
        let read = try #require(output.read(ifCurrent: frame))
        output.receive(status: .idle, pixels: nil, now: time + .milliseconds(100))
        #expect(output.revision == read.revision)
        #expect(Read.usable(frame, in: window, since: before, now: time))
        #expect(!Read.usable(frame, in: window, since: time, now: time + .milliseconds(100)))
        #expect(!Read.usable(frame, in: window, since: before, now: time + SkydiveObservedPoints.lifetime))
        let other = Window(pid: pid, id: window.id + 1, bounds: window.bounds)
        #expect(!Read.usable(frame, in: other, since: before, now: time))
        // A silent window can request a fresh image without reviving the
        // old one. A blank or suspended stream must retire the read entirely.
        #expect(output.latest(now: time + .seconds(2)) == nil)
        #expect(output.read(ifCurrent: frame) == nil && output.revision == read.revision)
        output.receive(status: .blank, pixels: nil, now: time + .seconds(3))
        #expect(output.revision == nil)
        output.receive(status: .complete, pixels: pixels, now: time + .seconds(4))
        #expect(output.revision != nil && output.revision != read.revision)
        #expect(output.read(ifCurrent: frame) == nil)
        output.close()
        #expect(output.revision == nil)
    }

    @MainActor @Test func idleConfirmationReusesPreparedTextWithoutRenewingTheImage() throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        let context = UUID()
        let inserted = ContinuousClock.now - .milliseconds(300)
        let key = inserted + .milliseconds(150)
        let confirmed = key + .milliseconds(30)
        output.receive(status: .complete, pixels: pixels, now: inserted + .milliseconds(60))
        let frame = try #require(output.latest(now: key))
        let prepared = SkydiveLiveObserver.PreparedText(
            context: context, window: window, capturedAt: frame.capturedAt, imageID: ObjectIdentifier(frame.image),
            expires: key + .seconds(3), text: .init(size: window.bounds.size, labels: []))
        #expect(output.latest(now: key, updatedAfter: key) == nil)
        output.receive(status: .idle, pixels: nil, now: confirmed)
        let same = try #require(output.latest(now: confirmed, updatedAfter: key))
        #expect(prepared.matches(same, context: context, now: confirmed))
        #expect(SkydiveLiveFrames.Read.usable(same, in: window, since: inserted, now: confirmed))
        // The idle update cannot redate the image or renew a pointer target.
        #expect(!SkydiveLiveFrames.Read.usable(same, in: window, since: key, now: confirmed))
        #expect(!prepared.matches(same, context: context, now: prepared.expires))
        let changed = confirmed + .milliseconds(40)
        output.receive(status: .complete, pixels: pixels, now: changed)
        let newer = try #require(output.latest(now: changed, updatedAfter: key))
        #expect(!prepared.matches(newer, context: context, now: changed))
        #expect(output.read(ifCurrent: same) == nil)
        output.close()
    }

    @Test @MainActor func changesWhileBusyWakeOneReadOfTheLatestFrameAndResetCancelsIt() async throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        let captured = ContinuousClock.now
        output.receive(status: .complete, pixels: pixels, now: captured)
        let first = try #require(output.latest(now: captured))
        let context = UUID()
        let worker = SkydiveFramePreparation()
        let gate = AsyncStream<Void>.makeStream()
        let sampled = AsyncStream<Void>.makeStream()
        var samples = [ObjectIdentifier]()
        worker.submit(first, context: context) {
            for await _ in gate.stream { break }
        }
        let observation = captured + .milliseconds(3)
        for offset in 1...3 {
            output.receive(status: .complete, pixels: pixels, now: captured + .milliseconds(offset))
            worker.whenReady {
                if let frame = output.latest(now: observation) { samples.append(ObjectIdentifier(frame.image)) }
                sampled.continuation.finish()
            }
        }
        let latest = try #require(output.latest(now: observation))
        #expect(samples.isEmpty)
        gate.continuation.finish()
        for await _ in sampled.stream {}
        #expect(samples == [ObjectIdentifier(latest.image)])
        worker.submit(latest, context: context) {}
        worker.whenReady { samples.append(ObjectIdentifier(first.image)) }
        worker.reset()
        await Task.yield()
        #expect(samples.count == 1)
    }

    @Test @MainActor func foregroundReadJoinsOnlyItsFrameAndRetiredWorkCannotReplaceIt() async throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        output.receive(status: .complete, pixels: pixels)
        let first = try #require(output.latest())
        output.receive(status: .complete, pixels: pixels)
        let next = try #require(output.latest())
        let context = UUID()
        let worker = SkydiveFramePreparation()
        let gate = AsyncStream<Void>.makeStream()
        var events = [String]()
        worker.submit(first, context: context) {
            for await _ in gate.stream { break }
            if !Task.isCancelled { events.append("first") }
        }
        worker.submit(first, context: context) { events.append("duplicate") }
        worker.submit(next, context: context) { events.append("queued") }
        await worker.join(next, context: context)
        await worker.join(first, context: UUID())
        #expect(events.isEmpty)
        gate.continuation.finish()
        await worker.join(first, context: context)
        #expect(events == ["first"])
        worker.reset()
        worker.submit(first, context: context) { events.append("cancelled") }
        worker.reset()
        worker.submit(next, context: context) { events.append("latest") }
        await worker.join(next, context: context)
        #expect(events == ["first", "latest"])
    }

    @Test func localRecognitionSkipsUnchangedPixelsAndIncludesCompleteLinesOnRetinaDisplays() throws {
        typealias Bands = SkydiveLiveText.Bands
        let image = try #require(
            CGContext(
                data: nil, width: 100, height: 960, bitsPerComponent: 8, bytesPerRow: 400,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let text = SkydiveWindowText(
            size: CGSize(width: 50, height: 480),
            labels: [.init(text: "Header", rect: CGRect(x: 1, y: 190, width: 38, height: 15))])
        func bands() -> Bands? { image.makeImage().flatMap { Bands($0) } }
        let original = try #require(bands())
        #expect(original.crop(since: original, text: text) == .zero)
        image.setFillColor(gray: 1, alpha: 1)
        image.fill(CGRect(x: 72, y: 510, width: 1, height: 1))
        let edited = try #require(bands())
        let crop = try #require(edited.crop(since: original, text: text))
        #expect(crop.minY == 380 && crop.maxY == 528)
        image.fill(CGRect(x: 0, y: 0, width: 100, height: 960))
        let replaced = try #require(bands())
        #expect(replaced.crop(since: edited, text: text) == nil)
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
        let prior = try #require(output.latest())
        #expect(!output.unchanged(prior, after: receipt))
        // An idle signal may already have arrived while decoding the receipt.
        output.receive(status: .idle, pixels: nil, now: receipt + .milliseconds(1))
        #expect(output.unchanged(prior, after: receipt))
        let sample = Task {
            await output.waitForSample(after: receipt, for: .action)
            return output.latest()?.capturedAt
        }
        await Task.yield()
        output.receive(status: .idle, pixels: nil, now: receipt + .milliseconds(2))
        await Task.yield()
        let next = receipt + .milliseconds(3)
        output.receive(status: .complete, pixels: pixels, now: next)
        #expect(!output.unchanged(prior, after: receipt))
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
