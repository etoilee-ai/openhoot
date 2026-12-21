import AppKit
import CoreVideo
import OpenHootContracts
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

    @Test func movingNativePreviewKeepsItsTimestampOnlyAcrossContinuousFrames() throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        let start = ContinuousClock.now
        output.receive(status: .complete, pixels: pixels, now: start)
        let frame = try #require(output.latest(now: start))
        let read = try #require(output.read(ifCurrent: frame))
        let next = start + .milliseconds(50)
        output.receive(status: .complete, pixels: pixels, now: next)
        #expect(output.accepts(read, nativePreview: true, now: next))
        #expect(!output.accepts(read, nativePreview: false, now: next))
        #expect(!output.accepts(read, nativePreview: true, now: start + .milliseconds(750)))
        #expect(read.frame.capturedAt == start)
        let other = SkydiveLiveFrames.Output(window: window)
        other.receive(status: .complete, pixels: pixels, now: next)
        #expect(!other.accepts(read, nativePreview: true, now: next))
        output.receive(status: .blank, pixels: nil, now: next)
        output.receive(status: .complete, pixels: pixels, now: next + .milliseconds(50))
        #expect(!output.accepts(read, nativePreview: true, now: next + .milliseconds(50)))
    }

    @Test @MainActor func sceneRepaintsKeepTheFirstDeadlineAndReportOnlyTheLatestFrameOnce() async throws {
        let tick = SkydiveLiveFrames.sampleInterval
        let first = ContinuousClock.now - tick * 10
        let context = UUID()
        var reads = [ContinuousClock.Instant]()
        var reports = [Int]()
        let scene = SkydiveLiveObserver.SceneObservation(
            after: "anchor",
            report: { id, time, png in
                #expect(id == context && png == Data([7]))
                reports.append(time)
            },
            read: { time in
                reads.append(time)
                return (context, Int((time - first) / tick), Data([7]))
            })
        scene.offer(first)
        let timer = try #require(scene.task)
        for index in 1...7 { scene.offer(first + tick * index) }
        #expect(scene.task == timer && scene.deadline == first + tick * 2)
        await timer.value
        #expect(reads == [first + tick * 7] && reports == [7])
        scene.offer(first + tick * 8)
        #expect(!scene.pending && scene.task == nil)
    }

    @Test @MainActor func sceneChangeDuringAuthorizationSupersedesOrCancelsTheRead() async throws {
        for discarded in [false, true] {
            let first = ContinuousClock.now - .seconds(1)
            let began = AsyncStream<Void>.makeStream()
            let resume = AsyncStream<Void>.makeStream()
            var reports = [Int]()
            var reads = [ContinuousClock.Instant]()
            let scene = SkydiveLiveObserver.SceneObservation(
                after: "anchor", report: { _, time, _ in reports.append(time) },
                read: { time in
                    reads.append(time)
                    if time == first {
                        began.continuation.finish()
                        for await _ in resume.stream {}
                    }
                    return (UUID(), time == first ? 1 : 2, Data([1]))
                })
            scene.offer(first)
            let worker = try #require(scene.task)
            for await _ in began.stream {}
            scene.offer(first + .milliseconds(100))
            scene.offer(first + .milliseconds(200))
            if discarded { scene.discard() }
            resume.continuation.finish()
            await worker.value
            if discarded {
                #expect(reports.isEmpty && reads == [first])
                #expect(scene.deadline == nil && scene.task == nil)
            } else {
                #expect(reports == [2] && reads == [first, first + .milliseconds(200)])
            }
        }
    }

    @Test @MainActor func aMissedSceneWaitsForNewEvidenceWithoutRestartingTheDelay() async throws {
        let first = ContinuousClock.now - .seconds(1)
        var reports = [Int]()
        let scene = SkydiveLiveObserver.SceneObservation(
            after: "anchor", report: { _, time, _ in reports.append(time) },
            read: { time in
                guard time > first else { return nil }
                return (UUID(), 2, Data([2]))
            })
        scene.offer(first)
        let due = try #require(scene.deadline)
        await scene.task?.value
        #expect(scene.pending && reports.isEmpty)
        scene.offer(first)
        #expect(scene.task == nil)
        scene.offer(first + .milliseconds(300))
        #expect(scene.deadline == due)
        await scene.task?.value
        #expect(reports == [2])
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

    @Test func clickWaitsPastHoverWithoutDelayingTheOtherInputs() throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        func feedback(_ tool: String) -> SkydiveLiveFrames.Feedback {
            SkydiveLiveObserver.PreviewOrigin(id: UUID(), window: window, area: nil, title: nil, tool: tool).feedback
        }
        let click = feedback("desktop_mouse_click")
        #expect(click == .click)
        #expect(feedback("desktop_click") == click)
        #expect(feedback("desktop_drag") == click)
        #expect(feedback("desktop_mouse_move") == .hover)
        #expect(feedback("desktop_hover") == .hover)
        #expect(feedback("desktop_press") == .action)
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        try fill(pixels, with: 52)
        let receipt = ContinuousClock.now
        let tick = SkydiveLiveFrames.sampleInterval
        output.receive(status: .complete, pixels: pixels, now: receipt - tick)
        output.receive(status: .idle, pixels: nil, now: receipt + tick)
        #expect(output.latest(now: receipt + tick, updatedAfter: receipt, for: click) == nil)
        #expect(output.latest(now: receipt + tick, updatedAfter: receipt, for: .screenshot) != nil)

        let second = receipt + tick
        output.receive(status: .complete, pixels: pixels, now: second + tick / 10)
        #expect(output.latest(now: second + tick, updatedAfter: second, for: click) == nil)
        #expect(output.latest(now: second + tick, updatedAfter: second, for: .action) != nil)
        output.receive(status: .complete, pixels: pixels, now: second + tick)
        #expect(output.latest(now: second + tick, updatedAfter: second, for: click)?.capturedAt == second + tick)
    }

    @Test func hoverReturnsTheSettledPanelInsteadOfAnEarlyHighlight() throws {
        for name in ["desktop_mouse_move", "desktop_hover"] {
            let action = SkydiveAction(target: name)
            #expect(action.acceptsPreview(.delivered("moved")))
            #expect(!action.acceptsPreview(.blocked("refused")))
            #expect(!action.canUsePreviewOnly)
        }
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer(width: 64, height: 36)
        let tick = SkydiveLiveFrames.sampleInterval
        let moved = ContinuousClock.now
        func hover(_ time: ContinuousClock.Instant) -> SkydiveLiveFrames.Frame? {
            output.latest(now: time, updatedAfter: moved, for: .hover)
        }
        func paint(_ byte: Int32) throws {
            try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(pixels))
            for y in 6..<9 {
                memset(base.advanced(by: y * CVPixelBufferGetBytesPerRow(pixels)), byte, 8 * 4)
            }
        }
        try fill(pixels, with: 48)
        output.receive(status: .complete, pixels: pixels, now: moved - tick)
        try paint(120)
        let highlight = moved + tick / 2
        output.receive(status: .complete, pixels: pixels, now: highlight)
        #expect(output.latest(now: highlight, updatedAfter: moved, for: .action)?.capturedAt == highlight)
        output.receive(status: .idle, pixels: nil, now: moved + tick * 2)
        #expect(hover(moved + tick * 2) == nil)
        try paint(255)
        let panel = moved + tick * 3
        output.receive(status: .complete, pixels: pixels, now: panel)
        #expect(hover(panel) == nil)
        output.receive(status: .idle, pixels: nil, now: panel + tick)
        let result = try #require(hover(panel + tick))
        #expect(result.capturedAt == panel && !result.transitioning)
    }

    @Test func hoverDeadlineNeverReusesAnOlderFrameOrClaimsAnOngoingTransitionIsStable() throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        let tick = SkydiveLiveFrames.sampleInterval
        let moved = ContinuousClock.now
        let deadline = moved + tick * 5
        try fill(pixels, with: 48)
        output.receive(status: .complete, pixels: pixels, now: moved - tick)
        output.receive(status: .idle, pixels: nil, now: moved + tick)
        #expect(output.latest(now: deadline, updatedAfter: moved, for: .hover) == nil)
        output.receive(status: .complete, pixels: pixels, now: moved + tick * 2)
        let quiet = try #require(output.latest(now: deadline, updatedAfter: moved, for: .hover))
        #expect(!quiet.transitioning && quiet.capturedAt > moved)
        try fill(pixels, with: 180)
        output.receive(status: .complete, pixels: pixels, now: deadline)
        #expect(output.latest(now: deadline, updatedAfter: moved, for: .hover)?.transitioning == true)
        output.close()
        #expect(output.latest(now: deadline, updatedAfter: moved, for: .hover) == nil)
    }

    @Test func idleCanConfirmEarlyPostClickPixelsWithoutRedatingThem() throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        try fill(pixels, with: 52)
        let receipt = ContinuousClock.now
        let early = receipt + SkydiveLiveFrames.sampleInterval / 10
        let later = receipt + SkydiveLiveFrames.sampleInterval
        output.receive(status: .complete, pixels: pixels, now: early)
        #expect(output.latest(now: later, updatedAfter: receipt, for: .click) == nil)
        output.receive(status: .idle, pixels: nil, now: later)
        #expect(output.latest(now: later, updatedAfter: receipt, for: .click)?.capturedAt == early)
    }

    @Test func continuouslyRenderedClickWaitsForPressAndSlidingControlsToSettle() throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer(width: 64, height: 36)
        let tick = SkydiveLiveFrames.sampleInterval
        let release = ContinuousClock.now
        let first = release + tick * 3 / 4
        func sample(_ stamp: ContinuousClock.Instant) throws -> SkydiveLiveFrames.Frame {
            output.receive(status: .complete, pixels: pixels, now: stamp)
            return try #require(output.latest(now: stamp, updatedAfter: release, for: .click))
        }
        try fill(pixels, with: 42)
        output.receive(status: .complete, pixels: pixels, now: first - tick)
        // The mouse-down state is the first sample after release. The
        // caller may use it on timeout only as an unsettled receipt.
        #expect(try sample(first).transitioning)
        #expect(output.latest(now: first, updatedAfter: release, for: .action)?.transitioning == false)
        // Two neighboring controls in a small panel change only 2% of the window.
        do {
            try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(pixels))
            for y in 6..<9 {
                memset(base.advanced(by: y * CVPixelBufferGetBytesPerRow(pixels)), 255, 16 * 4)
            }
        }
        #expect(try sample(first + tick).transitioning)
        #expect(try sample(first + tick * 2).transitioning)
        #expect(try sample(first + tick * 3).transitioning == false)
        let quiet = first + tick * 4
        output.receive(status: .idle, pixels: nil, now: quiet)
        // A quiet app can publish the first useful sample without an extra tick.
        let when = quiet + tick
        output.receive(status: .complete, pixels: pixels, now: when)
        #expect(output.latest(now: when, updatedAfter: quiet, for: .click)?.transitioning == false)
    }

    @Test func emptyFramesDuringAFadeWaitBrieflyButAPlainWindowStillSettles() throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer(width: 64, height: 36)
        let tick = SkydiveLiveFrames.sampleInterval
        let start = ContinuousClock.now
        try fill(pixels, with: 140)
        output.receive(status: .complete, pixels: pixels, now: start)
        #expect(output.latest(now: start)?.transitioning == false)
        try fill(pixels, with: 0)
        for n in 1...6 {
            let when = start + tick * n
            output.receive(status: .complete, pixels: pixels, now: when)
            #expect(output.latest(now: when)?.transitioning == (n < 6))
        }
    }

    @Test func clickFeedbackSeparatesAViewTransitionFromALocalAnimation() throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer(width: 64, height: 36)
        let time = ContinuousClock.now
        let tick = SkydiveLiveFrames.sampleInterval
        try fill(pixels, with: 60)
        output.receive(status: .complete, pixels: pixels, now: time)
        try fill(pixels, with: 80)
        output.receive(status: .complete, pixels: pixels, now: time + tick)
        let fade = try #require(output.latest(now: time + tick, updatedAfter: time, for: .click))
        #expect(fade.transitioning)
        // The stream remains immediately usable by independent observers.
        #expect(output.latest(now: time + tick, updatedAfter: time, for: .action)?.capturedAt == time + tick)
        output.receive(status: .idle, pixels: nil, now: time + tick * 2)
        #expect(output.latest(now: time + tick * 2)?.transitioning == false)
        #expect(output.latest(now: time + tick * 2)?.capturedAt == fade.capturedAt)

        func paint(rows: Int) throws {
            try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(pixels))
            memset(base, 255, CVPixelBufferGetBytesPerRow(pixels) * rows)
        }
        try paint(rows: 1)
        output.receive(status: .complete, pixels: pixels, now: time + tick * 3)
        #expect(output.latest(now: time + tick * 3)?.transitioning == false)
        try paint(rows: 8)
        output.receive(status: .complete, pixels: pixels, now: time + tick * 4)
        #expect(output.latest(now: time + tick * 4)?.transitioning == true)
        output.receive(status: .complete, pixels: pixels, now: time + tick * 5)
        #expect(output.latest(now: time + tick * 5)?.transitioning == false)
    }

    @Test @MainActor func advancingTheStreamRequiresTheSameTargetInTheNewSample() async throws {
        let window = try #require(Window.front(pid: pid, windows: [entry(1)]))
        let output = SkydiveLiveFrames.Output(window: window)
        let pixels = try buffer()
        let time = ContinuousClock.now
        output.receive(status: .complete, pixels: pixels, now: time)
        let first = try #require(output.latest())
        output.receive(status: .complete, pixels: pixels, now: time + .milliseconds(1))
        let next = try #require(output.latest())
        var samples = [ContinuousClock.Instant]()
        let matched = await SkydiveLiveObserver.matchesLatest(
            first, latest: { next },
            compare: { value in
                samples.append(value.capturedAt)
                return true
            })
        #expect(matched && samples == [time, next.capturedAt])
        let moved = await SkydiveLiveObserver.matchesLatest(first, latest: { next }, compare: { $0.capturedAt == time })
        #expect(!moved)
        let other = SkydiveLiveFrames.Frame(
            image: next.image, pid: next.pid, windowID: next.windowID + 1, bounds: next.bounds,
            capturedAt: next.capturedAt)
        let switched = await SkydiveLiveObserver.matchesLatest(first, latest: { other }, compare: { _ in true })
        #expect(!switched)
        let lost = await SkydiveLiveObserver.matchesLatest(first, latest: { nil }, compare: { _ in true })
        #expect(!lost)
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

    private func buffer(width: Int = 8, height: Int = 5) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let result = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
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
